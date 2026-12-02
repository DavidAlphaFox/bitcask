%% -------------------------------------------------------------------
%% bitcask_analyze_tests:
%%   M31 — libbitcask 13.2.0（S80）接入：
%%     * bitcask:analyze/2,3：用本库分析器切词（索引侧 / 查询侧同义词展开、偏移、
%%       normalized、jieba、空串、错误形态）；
%%     * bitcask:term_stats/2,3：N / Σdl / df（默认字段 / 命名字段 / 没有的字段、
%%       与 search_text 的 BM25 分对得上、错误形态）。
%% -------------------------------------------------------------------
-module(bitcask_analyze_tests).

-include_lib("eunit/include/eunit.hrl").

-define(IDX, [read_write, {analyzer, whitespace}]).

with_dir(Fun) -> bitcask_test_util:with_dir("bitcask_analyze_", Fun).

terms(#{tokens := Toks}) -> [T || {T, _, _, _, _} <- Toks].

%% 原词的切片（normalized 上的 [S, E)）应等于词本身（未开词干时）。
assert_slices(#{normalized := N, tokens := Toks}) ->
    [?assertEqual(T, binary:part(N, S, E - S)) || {T, _, S, E, original} <- Toks],
    ok.

%% ===================================================================
%% analyze
%% ===================================================================

analyze_index_side_test() ->
    with_dir(fun(D) ->
        R = bitcask:open(D, ?IDX),
        {ok, A} = bitcask:analyze(R, <<"Hello  World hello">>),
        ?assertEqual(<<"hello  world hello">>, maps:get(normalized, A)),
        ?assertEqual([{<<"hello">>, 0, 0, 5, original},
                      {<<"world">>, 1, 7, 12, original},
                      {<<"hello">>, 2, 13, 18, original}],
                     maps:get(tokens, A)),
        %% analyze/2 即 index 侧
        ?assertEqual({ok, A}, bitcask:analyze(R, <<"Hello  World hello">>, index)),
        %% 无同义词词典时 query 侧与 index 侧相同
        ?assertEqual({ok, A}, bitcask:analyze(R, <<"Hello  World hello">>, query)),
        %% 空串
        ?assertEqual({ok, #{normalized => <<>>, tokens => []}}, bitcask:analyze(R, <<>>)),
        ok = bitcask:close(R)
    end).

analyze_query_side_synonym_test() ->
    with_dir(fun(D) ->
        Syn = filename:join(D, "syn.txt"),
        ok = file:write_file(Syn, <<"car,auto,automobile\n">>),
        R = bitcask:open(filename:join(D, "db"), ?IDX ++ [{synonym_file, Syn}]),
        {ok, I} = bitcask:analyze(R, <<"red car">>, index),
        ?assertEqual([<<"red">>, <<"car">>], terms(I)),
        {ok, Q} = bitcask:analyze(R, <<"red car">>, query),
        Toks = maps:get(tokens, Q),
        ?assertEqual({<<"red">>, 0, 0, 3, original}, hd(Toks)),
        %% car 的组：原词在前、同义词沿用源词的位置与偏移
        CarGroup = tl(Toks),
        ?assertEqual({<<"car">>, 1, 4, 7, original}, hd(CarGroup)),
        ?assertEqual(lists:sort([<<"auto">>, <<"automobile">>]),
                     lists:sort([T || {T, 1, 4, 7, synonym} <- CarGroup])),
        ?assertEqual(3, length(CarGroup)),
        %% 查询侧展开的词集 = search_text 实际查的词集：用同义词写的文档能被查到
        ok = bitcask:put(R, <<"d1">>, <<"an automobile here">>),
        ?assertMatch({ok, [{<<"d1">>, _, _}]}, bitcask:search_text(R, <<"car">>)),
        ok = bitcask:close(R)
    end).

analyze_jieba_offsets_test_() ->
    {timeout, 60, fun() ->
        with_dir(fun(D) ->
            R = bitcask:open(D, [read_write, {analyzer, jieba}]),
            Text = <<"我爱北京天安门"/utf8>>,
            {ok, A} = bitcask:analyze(R, Text),
            ?assertEqual(Text, maps:get(normalized, A)),
            Ts = terms(A),
            ?assert(length(Ts) >= 2),
            ?assert(lists:member(<<"北京"/utf8>>, Ts)),
            assert_slices(A),
            %% 位置单调不减
            Ps = [P || {_, P, _, _, _} <- maps:get(tokens, A)],
            ?assertEqual(lists:sort(Ps), Ps),
            ok = bitcask:close(R)
        end)
    end}.

analyze_errors_test() ->
    with_dir(fun(D) ->
        K = bitcask:open(filename:join(D, "kv"), [read_write]),
        ?assertEqual({error, no_index}, bitcask:analyze(K, <<"x">>)),
        ?assertEqual({error, no_index}, bitcask:term_stats(K, [<<"x">>])),
        ok = bitcask:close(K),
        R = bitcask:open(filename:join(D, "idx"), ?IDX),
        ?assertError(function_clause, bitcask:analyze(R, <<"x">>, sideways)),
        ?assertError(badarg, bitcask:analyze(R, "not a binary")),
        ?assertError(function_clause, bitcask:term_stats(R, <<"x">>)),
        ?assertError(badarg, bitcask:term_stats(R, ["str"])),
        ?assertError(badarg, bitcask:term_stats(R, [<<"a">> | <<"b">>])),
        ?assertError(badarg, bitcask:term_stats(R, field, [<<"a">>])),
        ok = bitcask:close(R),
        %% 关闭后 fail-fast
        ?assertError(badarg, bitcask:analyze(R, <<"x">>)),
        ?assertError(badarg, bitcask:term_stats(R, [<<"x">>]))
    end).

%% ===================================================================
%% term_stats
%% ===================================================================

term_stats_default_field_test() ->
    with_dir(fun(D) ->
        R = bitcask:open(D, ?IDX),
        ?assertEqual({ok, #{doc_count => 0, sum_doc_len => 0, df => [0]}},
                     bitcask:term_stats(R, [<<"rust">>])),
        ok = bitcask:put(R, <<"a">>, <<"rust is fast">>),
        ok = bitcask:put(R, <<"b">>, <<"rust and go">>),
        ok = bitcask:put(R, <<"c">>, <<"python">>),
        %% 写完立即可见（读屏障）；df 与输入同序，重复词各给一次
        {ok, S} = bitcask:term_stats(R, [<<"rust">>, <<"python">>, <<"nope">>, <<"rust">>]),
        ?assertEqual(#{doc_count => 3, sum_doc_len => 7, df => [2, 1, 0, 2]}, S),
        %% undefined / <<>> 都是默认字段；空词表
        ?assertEqual({ok, S}, bitcask:term_stats(R, undefined,
                                                 [<<"rust">>, <<"python">>, <<"nope">>, <<"rust">>])),
        ?assertEqual({ok, #{doc_count => 3, sum_doc_len => 7, df => []}},
                     bitcask:term_stats(R, <<>>, [])),
        %% 词逐字节精确查、不过分析器：大写查不到
        ?assertMatch({ok, #{df := [0]}}, bitcask:term_stats(R, [<<"Rust">>])),
        ok = bitcask:close(R)
    end).

term_stats_named_field_test() ->
    with_dir(fun(D) ->
        R = bitcask:open(D, ?IDX),
        ok = bitcask:put(R, <<"a">>, #{text => <<"body one">>,
                                       fields => #{<<"title">> => <<"rust book">>}}),
        ok = bitcask:put(R, <<"b">>, #{text => <<"body two">>,
                                       fields => #{<<"title">> => <<"go">>}}),
        {ok, T} = bitcask:term_stats(R, <<"title">>, [<<"rust">>, <<"go">>, <<"body">>]),
        ?assertEqual([1, 1, 0], maps:get(df, T)),
        ?assertEqual(3, maps:get(sum_doc_len, T)),
        ?assertEqual({ok, #{doc_count => 0, sum_doc_len => 0, df => [0]}},
                     bitcask:term_stats(R, <<"nosuchfield">>, [<<"rust">>])),
        ok = bitcask:close(R)
    end).

%% term_stats 的数与 search_text 打分用的一致：单词查询的分 = idf · tf(k1+1) / (tf + k1(1 − b + b·dl/avgdl))。
term_stats_matches_bm25_test() ->
    with_dir(fun(D) ->
        R = bitcask:open(D, ?IDX),
        Docs = [{<<"a">>, <<"alpha beta gamma alpha">>},
                {<<"b">>, <<"beta delta">>},
                {<<"c">>, <<"alpha">>},
                {<<"d">>, <<"epsilon zeta eta theta iota">>}],
        [ok = bitcask:put(R, K, V) || {K, V} <- Docs],
        {ok, #{doc_count := N, sum_doc_len := SumDl, df := [Df]}} =
            bitcask:term_stats(R, [<<"alpha">>]),
        ?assertEqual({4, 12, 2}, {N, SumDl, Df}),
        {ok, Hits} = bitcask:search_text(R, <<"alpha">>, 10),
        Idf = math:log(1 + (N - Df + 0.5) / (Df + 0.5)),
        AvgDl = SumDl / N,
        Expect = fun(Tf, Dl) -> Idf * Tf * 2.2 / (Tf + 1.2 * (0.25 + 0.75 * Dl / AvgDl)) end,
        Want = #{<<"a">> => Expect(2, 4), <<"c">> => Expect(1, 1)},
        ?assertEqual(lists:sort(maps:keys(Want)), lists:sort([K || {K, _, _} <- Hits])),
        [?assert(abs(Score - maps:get(K, Want)) =< 1.0e-4 * maps:get(K, Want))
         || {K, _, Score} <- Hits],
        ok = bitcask:close(R)
    end).
