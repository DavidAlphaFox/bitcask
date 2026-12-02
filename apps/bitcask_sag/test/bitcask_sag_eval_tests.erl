%% bitcask_sag_eval（S2-9 指标与跑法）。
-module(bitcask_sag_eval_tests).

-include_lib("eunit/include/eunit.hrl").

-define(E, bitcask_sag_eval).

close(A, B) -> abs(A - B) < 1.0e-9.

metrics_test() ->
    Gold = [g1, g2, g3],
    Ids = [x, g1, y, g2],
    ?assert(close(1 / 3, ?E:recall_at(Ids, Gold, 2))),
    ?assert(close(2 / 3, ?E:recall_at(Ids, Gold, 4))),
    ?assertEqual(0.0, ?E:all_evidence_at(Ids, Gold, 4)),
    ?assertEqual(1.0, ?E:all_evidence_at([g3 | Ids], Gold, 5)),
    ?assertEqual(undefined, ?E:recall_at(Ids, [], 2)),
    S = ?E:score_case(Ids, #{gold => Gold}, [2, 4]),
    ?assert(close(0.5, maps:get(rr, S))),
    ?assertEqual(#{2 => 0.0, 4 => 0.0}, maps:get(all_evidence, S)),
    %% 重复的 id 先去重（不同来源才算名次）
    ?assert(close(1.0, maps:get(2, maps:get(recall, ?E:score_case([g1, g1, g2], #{gold => [g1, g2]}, [2]))))).

source_ids_test() ->
    Hits = [#{id => <<"d1#0">>, doc => <<"d1">>}, #{id => <<"self#0">>, doc => <<"self">>}, #{id => <<"d1#1">>, doc => <<"d1">>},
            #{id => <<"d2">>}],
    ?assertEqual([<<"d1">>, <<"d2">>], ?E:source_ids(Hits, undefined, [<<"self">>])),
    ?assertEqual([<<"d1#0">>, <<"self#0">>, <<"d1#1">>, <<"d2">>], ?E:source_ids(Hits, fun(H) -> maps:get(id, H) end, [])),
    ?assertEqual([a, b], ?E:source_ids([a, b, a])).

evaluate_and_report_test() ->
    Cases = [#{id => 1, query => <<"q1">>, gold => [a]}, #{id => 2, query => <<"q2">>, gold => [b, c]}],
    Seen = ets:new(seen, [public, ordered_set]),
    Res = ?E:evaluate(Cases, [{<<"perfect">>, fun(#{gold := G}) -> #{ids => G, judgments => 10} end},
                              {<<"half">>, fun(_) -> #{ids => [a, b], cut => true, judgments => 4} end},
                              {<<"boom">>, fun(#{id := 2}) -> error(bad); (_) -> [a] end}],
                      #{ks => [1, 2], on_method => fun(N, _) -> ets:insert(Seen, {erlang:unique_integer([monotonic]), N}) end}),
    ?assertEqual([<<"perfect">>, <<"half">>, <<"boom">>], [N || {_, N} <- ets:tab2list(Seen)]),
    [{_, P}, {_, H}, {_, B}] = maps:get(summary, Res),
    ?assert(close(0.75, maps:get(1, maps:get(recall, P)))),             %% 题 1 = 1，题 2（两个目标）= 0.5
    ?assert(close(1.0, maps:get(2, maps:get(all_evidence, P)))),
    ?assert(close(0.5, maps:get(1, maps:get(all_evidence, P)))),
    ?assert(close(10.0, maps:get(judgments, P))),
    ?assertEqual(10, maps:get(judgments_max, P)),
    ?assertEqual(2, maps:get(cut, H)),
    ?assert(close(0.5, maps:get(2, maps:get(all_evidence, H)))),        %% 题 1 全中、题 2 只中 b
    ?assertEqual(1, maps:get(errors, B)),
    ?assert(close(1.0, maps:get(1, maps:get(recall, B)))),               %% 出错的题不进平均
    Md = ?E:report_md(Res, <<"# 标题"/utf8>>),
    ?assertNotEqual(nomatch, binary:match(Md, <<"| 方法 | R@1 | R@2 | AE@1 | AE@2 | MRR |"/utf8>>)),
    ?assertNotEqual(nomatch, binary:match(Md, <<"| perfect | 75.00 | 100.00 | 50.00 | 100.00 | 1.000 | 10.0 |">>)),
    ?assertNotEqual(nomatch, binary:match(Md, <<"| boom |">>)),
    %% 存档读得回来
    Dir = filename:join(["/tmp", "sagevaltest" ++ integer_to_list(erlang:unique_integer([positive]))]),
    try
        Path = ?E:write_results(?E:results(Res, Cases, #{corpus => t}), Dir, <<"测 试/1"/utf8>>),
        ?assertNotEqual(nomatch, string:find(Path, "-测_试_1.eterm")),
        {ok, [Back]} = file:consult(Path),
        ?assertEqual(t, maps:get(corpus, Back)),
        ?assertEqual(2, length(maps:get(cases, Back))),
        ?assert(maps:is_key(<<"perfect">>, maps:get(per_case, Back)))
    after
        file:del_dir_r(Dir)
    end.

sample_test() ->
    Cs = [#{src => S, query => iolist_to_binary([S, integer_to_list(I)])} || S <- [<<"a">>, <<"b">>], I <- lists:seq(1, 5)],
    ?assertEqual(?E:sample(Cs, 4, 2), ?E:sample(lists:reverse(Cs), 4, 2)),
    ?assertEqual(4, length(?E:sample(Cs, 4, 2))),
    ?assertEqual(4, length(?E:sample(Cs, undefined, 2))),
    ?assertEqual(10, length(?E:sample(Cs, undefined, undefined))).

%% 端到端：内存后端上 SAG2 比只用初召多够到第二跳（R@k / AE@k 量得出来）。
pipeline_end_to_end_test() ->
    Seg = bitcask_sag_segment:segmenter(#{}),
    C = bitcask_sag_memory:new(#{segmenter => Seg}),
    Docs = [{<<"a">>, <<"Alpha">>, <<"The xylophone inventor was born in Quuxtown.">>},
            {<<"b">>, <<"Quuxtown">>, <<"Quuxtown lies in the province of Zorbia.">>},
            {<<"c">>, <<"Other">>, <<"Unrelated filler text.">>}],
    [true = bitcask_sag_corpus:put_units(C, Id, [#{id => Id, title => T, body => B}], Id) || {Id, T, B} <- Docs],
    Probs = #{<<"Alpha">> => 0.9, <<"Quuxtown">> => 0.8},
    J = #{name => <<"t">>, score => fun(_, Ts) -> [bitcask_sag_judge:prob_to_logit(maps:get(hd(binary:split(X, <<"\n">>)), Probs, 0.01)) || X <- Ts] end},
    Case = #{id => 1, query => <<"Which province contains the birthplace of the xylophone inventor?">>, gold => [<<"a">>, <<"b">>]},
    Bm25 = fun(#{query := Q}) -> ?E:source_ids(bitcask_sag_corpus:search(C, bitcask_sag_query:query(Seg, Q), #{k => 10})) end,
    Sag = fun(#{query := Q}) ->
                  {ok, R} = bitcask_sag:run(C, Q, maps:merge(bitcask_sag:paper_defaults(), #{segmenter => Seg, judge => J, k => 10})),
                  #{ids => ?E:source_ids(maps:get(hits, R)), judgments => maps:get(judged, maps:get(trace, R))}
          end,
    #{summary := [{bm25, S1}, {sag2, S2}]} = ?E:evaluate([Case], [{bm25, Bm25}, {sag2, Sag}], #{ks => [2]}),
    ?assertEqual(1.0, maps:get(2, maps:get(all_evidence, S2))),
    ?assert(maps:get(2, maps:get(recall, S2)) >= maps:get(2, maps:get(recall, S1))),
    ?assert(maps:get(judgments, S2) > 0),
    bitcask_sag_memory:close(C).

%% System One 打分器的请求体与论文参考实现记下的 Jev 请求（oracle 夹具用例 0 的最终轮）逐项相同（候选按位置编号）。
systemone_request_matches_reference_test() ->
    {ok, B} = file:read_file(filename:join([filename:dirname(?FILE), "data", "sag2_v10_oracle.json"])),
    O = json:decode(B),
    Docs = maps:get(<<"corpus">>, O),
    C = bitcask_sag_memory:new(#{}),
    Id = fun(T) -> hd([integer_to_binary(I) || {I, D} <- lists:enumerate(Docs), maps:get(<<"title">>, D) =:= T]) end,
    [true = bitcask_sag_corpus:put_units(C, integer_to_binary(I), [#{id => integer_to_binary(I), title => maps:get(<<"title">>, D),
                                                                      body => maps:get(<<"text">>, D)}], integer_to_binary(I))
     || {I, D} <- lists:enumerate(Docs)],
    Rq = lists:last(maps:get(<<"requests">>, hd(maps:get(<<"cases">>, O)))),
    State = json:decode(maps:get(<<"state">>, Rq)),
    Ev = maps:get(<<"previously_retrieved_evidence">>, State),
    Cands = [Q || {_, Q} <- lists:sort(fun({A, _}, {B2, _}) -> cand_no(A) =< cand_no(B2) end, maps:to_list(maps:get(<<"questions">>, Rq)))],
    Req = #{question => maps:get(<<"original_question">>, State), criterion => bitcask_sag:paper_criterion(en),
            criteria => bitcask_sag_pipeline:paper_criteria(en), context_note => bitcask_sag_pipeline:paper_context_note(en),
            context_ids => [Id(maps:get(<<"title">>, E)) || E <- Ev],
            prior_scores => [bitcask_sag_judge:prob_to_logit(maps:get(<<"previous_jev_score">>, E)) || E <- Ev]},
    Texts = [<<(maps:get(<<"candidate_title">>, I))/binary, "\n", (maps:get(<<"candidate_passage">>, I))/binary>>
             || #{<<"instructions">> := I} <- Cands],
    Got = bitcask_sag_systemone_judge:request(#{corpus => C}, Req, Texts),
    ?assertEqual(State, json:decode(iolist_to_binary(json:encode(maps:get(<<"state">>, Got))))),
    GotQs = [Q || {_, Q} <- lists:sort(fun({A, _}, {B2, _}) -> cand_no(A) =< cand_no(B2) end, maps:to_list(maps:get(<<"questions">>, Got)))],
    ?assertEqual(Cands, json:decode(iolist_to_binary(json:encode(GotQs)))),
    ?assertNot(maps:is_key(<<"model">>, Got)),
    %% 键序同参考实现（Laya 对键序敏感）：在编码后的文本里逐个比位置
    Enc = bitcask_sag_systemone_judge:encode(Got),
    Pos = fun(S) -> {P, _} = binary:match(Enc, S), P end,
    [?assert(Pos(A) < Pos(B2)) || {A, B2} <- [{<<"\"state\"">>, <<"\"questions\"">>},
                                             {<<"\"original_question\"">>, <<"\"previously_retrieved_evidence\"">>},
                                             {<<"\"previously_retrieved_evidence\"">>, <<"\"evidence_score_note\"">>},
                                             {<<"\"question\"">>, <<"\"candidate_title\"">>},
                                             {<<"\"candidate_title\"">>, <<"\"candidate_passage\"">>},
                                             {<<"\"true\"">>, <<"\"false\"">>},
                                             {<<"\"candidate_1\"">>, <<"\"candidate_2\"">>}]],
    ?assertEqual(json:decode(iolist_to_binary(json:encode(Got))), json:decode(Enc)),
    %% 回答 ⇒ logit；缺题 ⇒ 报错
    ?assertEqual([bitcask_sag_judge:prob_to_logit(0.25)], bitcask_sag_systemone_judge:parse(#{<<"answers">> => #{<<"candidate_1">> => #{<<"noul">> => 0.25}}}, 1)),
    ?assertError({systemone_missing, _}, bitcask_sag_systemone_judge:parse(#{<<"answers">> => #{}}, 1)),
    %% context => none / N、context_chars
    ?assertEqual([], maps:get(<<"previously_retrieved_evidence">>, maps:get(<<"state">>, bitcask_sag_systemone_judge:request(#{corpus => C, context => none}, Req, Texts)))),
    [E1] = maps:get(<<"previously_retrieved_evidence">>, maps:get(<<"state">>, bitcask_sag_systemone_judge:request(#{corpus => C, context => 1, context_chars => 5}, Req, Texts))),
    ?assertEqual(5, string:length(maps:get(<<"passage">>, E1))),
    bitcask_sag_memory:close(C).

cand_no(<<"candidate_", N/binary>>) -> binary_to_integer(N).
