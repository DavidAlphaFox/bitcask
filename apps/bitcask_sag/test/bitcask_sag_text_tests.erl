%% -------------------------------------------------------------------
%% bitcask_sag_text_tests：Aho–Corasick（bitcask_sag_aho）与最小 jieba 切词器（bitcask_sag_segment）。
%% 移植自 Keelson clj-text 的 aho_corasick_test / segment_test。
%% -------------------------------------------------------------------
-module(bitcask_sag_text_tests).

-include_lib("eunit/include/eunit.hrl").

u(S) -> unicode:characters_to_binary(S).

%% ===================================================================
%% Aho–Corasick
%% ===================================================================

index_of(Text, P, From) ->
    T = lists:nthtail(From, Text),
    case string:str(T, P) of
        0 -> -1;
        I -> From + I - 1
    end.

index_of_all(Text, P) -> index_of_all(Text, P, 0, []).
index_of_all(Text, P, From, Acc) ->
    case From > length(Text) orelse index_of(Text, P, From) of
        true -> lists:reverse(Acc);
        -1 -> lists:reverse(Acc);
        I -> index_of_all(Text, P, I + 1, [I | Acc])
    end.

first_positions_matches_index_of_test() ->
    rand:seed(exsss, {42, 42, 42}),
    Alphabet = "林舟陈伯九爷ab",
    RandStr = fun(N) -> [lists:nth(rand:uniform(length(Alphabet)), Alphabet) || _ <- lists:seq(1, N)] end,
    lists:foreach(
      fun(_) ->
              Pats = [RandStr(rand:uniform(3)) || _ <- lists:seq(1, rand:uniform(6))],
              Text = RandStr(rand:uniform(40) - 1),
              A = bitcask_sag_aho:build(Pats),
              Got = bitcask_sag_aho:first_positions(A, Text),
              lists:foreach(fun({I, P}) ->
                                    case index_of(Text, P, 0) of
                                        -1 -> ?assertNot(maps:is_key(I, Got));
                                        W -> ?assertEqual(W, maps:get(I, Got))
                                    end
                            end, lists:zip(lists:seq(0, length(Pats) - 1), Pats))
      end, lists:seq(1, 200)).

all_starts_overlapping_test() ->
    A = bitcask_sag_aho:build([<<"aa">>, <<"a">>, u("陈伯")]),
    R = bitcask_sag_aho:all_starts(A, u("aaa陈伯陈伯")),
    ?assertEqual([0, 1], maps:get(0, R)),
    ?assertEqual([0, 1, 2], maps:get(1, R)),
    ?assertEqual([3, 5], maps:get(2, R)),
    ?assertEqual(index_of_all("aaa陈伯陈伯", "aa"), maps:get(0, R)).

empty_and_duplicates_test() ->
    A = bitcask_sag_aho:build([<<>>, <<"x">>, <<"x">>]),
    ?assertEqual(#{}, bitcask_sag_aho:first_positions(A, <<>>)),
    ?assertEqual(#{1 => 2, 2 => 2}, bitcask_sag_aho:first_positions(A, <<"abx">>)).

leftmost_longest_test() ->
    A = bitcask_sag_aho:build([u("柳青"), u("柳青岚"), u("岚山"), u("青岚")]),
    ?assertEqual([{1, 4, 1}], bitcask_sag_aho:leftmost_longest(A, u("见柳青岚山"))),
    ?assertEqual([{0, 2, 0}, {3, 5, 2}], bitcask_sag_aho:leftmost_longest(A, u("柳青和岚山"))).

%% ===================================================================
%% 切词器
%% ===================================================================

-define(LINES, ["北京 1000 ns", "数据库 800 n", "数据 500 n", "库 50 n", "朝阳区 300 ns", "朝阳 200 ns", "区 100 n", "的 5000 uj"]).

with_dict(Lines, Stop, Fun) ->
    Dir = filename:join(tmp_root(), "sag_seg_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(Dir),
    try
        ok = file:write_file(filename:join(Dir, "jieba.dict.utf8"), u([[L, "\n"] || L <- Lines])),
        case Stop of
            undefined -> ok;
            _ -> ok = file:write_file(filename:join(Dir, "stop_words.utf8"), u([[S, "\n"] || S <- Stop]))
        end,
        Fun(Dir)
    after
        bitcask_sag_segment:forget_dict(Dir),
        file:del_dir_r(Dir)
    end.

tmp_root() ->
    case os:getenv("TMPDIR") of
        false -> "/tmp";
        "" -> "/tmp";
        T -> T
    end.

dag_max_probability_test() ->
    with_dict(?LINES, ["的"],
              fun(Dir) ->
                      S = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:load_dict(Dir)}),
                      ?assertEqual([u("北京"), u("数据库")], bitcask_sag_segment:segment(S, u("北京数据库"))),
                      ?assertEqual([u("北京"), u("朝阳区")], bitcask_sag_segment:segment(S, u("北京朝阳区"))),
                      %% 拉丁整串一词、转小写；标点断开
                      ?assertEqual([<<"sqlite">>, <<"fts5">>, u("北京")], bitcask_sag_segment:segment(S, u("SQLite FTS5，北京"))),
                      %% 连续 2–4 个非停用单字并成一个词；停用词不并
                      ?assertEqual([u("北京"), u("谢无咎"), u("的"), u("数据")], bitcask_sag_segment:segment(S, u("北京谢无咎的数据")))
              end).

names_are_recognised_whole_test() ->
    with_dict(?LINES, undefined,
              fun(Dir) ->
                      S = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:load_dict(Dir),
                                                          names => [u("柳青岚"), <<"Alice Paul">>, <<"x">>]}),
                      ?assertEqual([u("柳青岚"), u("北京")], bitcask_sag_segment:segment(S, u("柳青岚北京"))),
                      ?assertEqual([<<"alice paul">>, <<"met">>, <<"bob">>], bitcask_sag_segment:segment(S, <<"Alice Paul met Bob">>)),
                      ?assert(bitcask_sag_segment:is_name(S, <<"alice paul">>)),
                      ?assertNot(bitcask_sag_segment:is_name(S, <<"x">>))     %% 短于 2 的名字不收
              end).

no_dict_mode_test() ->
    S = bitcask_sag_segment:segmenter(#{}),
    ?assertEqual([u("谢无咎"), <<"hello">>], bitcask_sag_segment:segment(S, u("谢无咎 Hello"))),
    ?assertEqual(bitcask_sag_segment:oov_idf(), bitcask_sag_segment:dict_idf(S, u("谢无咎"))).

dict_idf_and_cache_test() ->
    with_dict(?LINES, ["的"],
              fun(Dir) ->
                      D = bitcask_sag_segment:dict(Dir),
                      ?assertEqual(D, bitcask_sag_segment:dict(Dir)),        %% 同目录只加载一次（同一个引用）
                      S = bitcask_sag_segment:segmenter(#{dict => D, names => [u("朝阳")]}),
                      ?assert(bitcask_sag_segment:dict_idf(S, u("的")) < bitcask_sag_segment:dict_idf(S, u("北京"))),
                      ?assertEqual(bitcask_sag_segment:oov_idf(), bitcask_sag_segment:dict_idf(S, u("未登录"))),
                      ?assert(bitcask_sag_segment:dict_idf(S, u("朝阳")) >= bitcask_sag_segment:oov_idf()),
                      ?assert(bitcask_sag_segment:is_stop(S, u("的"))),
                      ?assertEqual(undefined, bitcask_sag_segment:load_dict(filename:join(Dir, "nope")))
              end).

%% bitcask 自带的 jieba 词典（priv/dict）能直接用。
bundled_dict_test_() ->
    {timeout, 60,
     fun() ->
             case filelib:is_file(filename:join(bitcask_sag_segment:default_dict_dir(), "jieba.dict.utf8")) of
                 false -> ok;
                 true ->
                     S = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:dict(), names => [u("谢无咎")]}),
                     Ts = bitcask_sag_segment:segment(S, u("谢无咎在北京天安门")),
                     ?assertEqual(u("谢无咎"), hd(Ts)),
                     ?assert(lists:member(u("北京"), Ts)),
                     ?assert(bitcask_sag_segment:is_stop(S, u("的")))
             end
     end}.

%% query：NFKC + 小写 + 去停用词 / 非字母数字 + 去重
query_terms_test() ->
    S = bitcask_sag_segment:segmenter(#{names => [u("林舟")], stop => [<<"the">>]}),
    ?assertEqual([<<"alpha">>, u("林舟"), <<"full">>], bitcask_sag_query:terms(S, u("Alpha, the 林舟 alpha ＦＵＬＬ ！"))),
    ?assertEqual(#{any => [<<"x1">>], text => <<"X1">>}, bitcask_sag_query:query(S, <<"X1">>)),
    ?assertEqual(2, length(bitcask_sag_query:terms(S, <<"a b c">>, #{limit => 2}))).

%% ===================================================================
%% S2-5：jieba 搜索模式 + 拉丁连写词（论文附录 D）
%% ===================================================================

oracle_tokenizer() ->
    {ok, B} = file:read_file(filename:join([filename:dirname(?FILE), "data", "sag2_v10_oracle.json"])),
    maps:get(<<"tokenizer">>, json:decode(B)).

keep_connected_rules_test() ->
    S = bitcask_sag_segment:segmenter(#{latin => keep_connected}),
    ?assertEqual([<<"half">>, <<"ounce">>, <<"half-ounce">>, u("café"), <<"a.h.g">>, <<"alston">>],
                 bitcask_sag_segment:segment(S, u("half-ounce café. A.H.G. Alston"))),
    ?assertEqual([<<"jean">>, <<"luc">>, <<"jean-luc">>, <<"picard">>], bitcask_sag_segment:segment(S, <<"Jean-Luc Picard">>)),
    %% split（缺省）照旧拆开
    ?assertEqual([<<"half">>, <<"ounce">>, <<"a">>, <<"h">>, <<"g">>],
                 bitcask_sag_segment:segment(bitcask_sag_segment:segmenter(#{}), <<"half-ounce A.H.G.">>)).

%% 与论文参考实现（oracle 夹具记下的切词）逐词一致的用例；不一致的只在 unicode61 拆 café 那一处（参考实现的伪迹）。
keep_connected_matches_reference_test_() ->
    {timeout, 60,
     fun() ->
             S = bitcask_sag_segment:segmenter(#{latin => keep_connected, mode => search, dict => maybe_bundled()}),
             Cases = oracle_tokenizer(),
             [C3, C4] = [lists:nth(3, Cases), lists:nth(4, Cases)],
             ?assertEqual(maps:get(<<"tokens">>, C4), bitcask_sag_segment:segment(S, maps:get(<<"text">>, C4))),
             case maps:get(dict, S) of
                 undefined -> ok;
                 _ -> ?assertEqual(maps:get(<<"tokens">>, C3), bitcask_sag_segment:segment(S, maps:get(<<"text">>, C3)))
             end,
             C1 = lists:nth(1, Cases),
             ?assertEqual(maps:get(<<"tokens">>, C1) -- [<<"caf">>, u("é")],
                          bitcask_sag_segment:segment(S, maps:get(<<"text">>, C1)) -- [u("café")])
     end}.

maybe_bundled() ->
    case filelib:is_file(filename:join(bitcask_sag_segment:default_dict_dir(), "jieba.dict.utf8")) of
        true -> bitcask_sag_segment:dict();
        false -> undefined
    end.

search_mode_test() ->
    with_dict(?LINES ++ ["中华 100 ns", "华人 100 n", "人民 100 n", "共和 100 n", "共和国 100 ns", "中华人民共和国 100 ns",
                         "图书 100 n", "书馆 100 n", "图书馆 100 n"], undefined,
              fun(Dir) ->
                      D = bitcask_sag_segment:load_dict(Dir),
                      P = bitcask_sag_segment:segmenter(#{dict => D}),
                      S = bitcask_sag_segment:segmenter(#{dict => D, mode => search}),
                      ?assertEqual([u("中华人民共和国"), u("图书馆")], bitcask_sag_segment:segment(P, u("中华人民共和国图书馆"))),
                      ?assertEqual([u("中华"), u("华人"), u("人民"), u("共和"), u("共和国"), u("中华人民共和国"),
                                    u("图书"), u("书馆"), u("图书馆")],
                                   bitcask_sag_segment:segment(S, u("中华人民共和国图书馆"))),
                      %% 没有词典 ⇒ 同 precise
                      ?assertEqual(bitcask_sag_segment:segment(bitcask_sag_segment:segmenter(#{}), u("图书馆")),
                                   bitcask_sag_segment:segment(bitcask_sag_segment:segmenter(#{mode => search}), u("图书馆")))
              end).

fingerprint_and_names_test() ->
    A = bitcask_sag_segment:segmenter(#{names => [<<"alice paul">>]}),
    ?assertEqual(bitcask_sag_segment:fingerprint(A), bitcask_sag_segment:fingerprint(bitcask_sag_segment:segmenter(#{names => [<<"alice paul">>]}))),
    ?assertNotEqual(bitcask_sag_segment:fingerprint(A), bitcask_sag_segment:fingerprint(bitcask_sag_segment:segmenter(#{mode => search}))),
    ?assertNotEqual(bitcask_sag_segment:fingerprint(A),
                    bitcask_sag_segment:fingerprint(bitcask_sag_segment:segmenter(#{names => [<<"alice paul">>], latin => keep_connected}))),
    %% with_names / without_names
    ?assertEqual(bitcask_sag_segment:fingerprint(A), bitcask_sag_segment:fingerprint(bitcask_sag_segment:segmenter(#{}))),   %% 名字表不算
    ?assertEqual([<<"alice">>, <<"paul">>], bitcask_sag_segment:segment(bitcask_sag_segment:without_names(A), <<"Alice Paul">>)),
    %% 不含空白的名字（中文名）照旧整个认
    Z = bitcask_sag_segment:without_names(bitcask_sag_segment:segmenter(#{names => [<<"alice paul">>, u("林舟")]})),
    ?assertEqual([u("林舟")], bitcask_sag_segment:names(Z)),
    B = bitcask_sag_segment:with_names(bitcask_sag_segment:segmenter(#{}), [<<"Bob Smith">>]),
    ?assertEqual([<<"bob smith">>, <<"met">>], bitcask_sag_segment:segment(B, <<"Bob Smith met">>)),
    ?assertEqual([<<"alice paul">>], bitcask_sag_segment:names(A)).

query_helpers_test() ->
    ?assertEqual(<<"rene descartes">>, bitcask_sag_query:fold(u("René  Descartes"))),
    ?assertEqual(u("rené descartes"), bitcask_sag_query:title_norm(u(" René   Descartes "))),
    ?assertEqual([<<"ernest hemingway">>, <<"hemingway foundation">>, <<"ernest">>, <<"hemingway">>, <<"foundation">>],
                 bitcask_sag_query:sub_phrases(<<"ernest hemingway foundation">>)),
    Seg = bitcask_sag_segment:segmenter(#{}),
    ?assertEqual({word, <<"alpha">>}, bitcask_sag_query:term_tokens(Seg, <<"alpha">>)),
    ?assertEqual({phrase, [<<"alice">>, <<"paul">>]}, bitcask_sag_query:term_tokens(Seg, <<"alice paul">>)).

%% ===================================================================
%% 英文口径：stop_words / fold（贴近 FTS5 unicode61）
%% ===================================================================

english_stop_words_test() ->
    E = bitcask_sag_segment:segmenter(#{stop_words => english}),
    ?assert(bitcask_sag_segment:is_stop(E, <<"the">>)),
    ?assertNot(bitcask_sag_segment:is_stop(E, <<"first">>)),
    ?assertNot(bitcask_sag_segment:is_stop(E, <<"name">>)),
    ?assertEqual([<<"first">>, <<"name">>, <<"band">>],
                 bitcask_sag_query:terms(E, <<"What is the first name of the band?">>)),
    N = bitcask_sag_segment:segmenter(#{stop_words => none, stop => [<<"band">>]}),
    ?assertNot(bitcask_sag_segment:is_stop(N, <<"the">>)),
    ?assert(bitcask_sag_segment:is_stop(N, <<"band">>)),                 %% 追加的照加
    case maybe_bundled() of
        undefined -> ok;
        D ->
            J = bitcask_sag_segment:segmenter(#{dict => D}),               %% 缺省 = 词典的表（含 first）
            ?assert(bitcask_sag_segment:is_stop(J, <<"first">>)),
            ?assertNot(bitcask_sag_segment:is_stop(bitcask_sag_segment:segmenter(#{dict => D, stop_words => english}), <<"first">>))
    end,
    ?assertError({badarg, {stop_words, nope}}, bitcask_sag_segment:segmenter(#{stop_words => nope})).

fold_test() ->
    F = bitcask_sag_segment:segmenter(#{fold => true}),
    ?assertEqual([<<"cafe">>, <<"rene">>, <<"descartes">>], bitcask_sag_segment:segment(F, u("Café René Descartes"))),
    %% 名字表也折：René Descartes 认成整名 rene descartes
    FN = bitcask_sag_segment:segmenter(#{fold => true, names => [u("René Descartes")]}),
    ?assertEqual([<<"rene descartes">>, <<"was">>], bitcask_sag_segment:segment(FN, u("René Descartes was"))),
    ?assertEqual([<<"rene descartes">>], bitcask_sag_segment:segment(FN, <<"Rene Descartes">>)),
    %% with_names / without_names 保留 fold 与 stop_words
    W = bitcask_sag_segment:without_names(bitcask_sag_segment:segmenter(#{fold => true, stop_words => english})),
    ?assertEqual([<<"cafe">>], bitcask_sag_segment:segment(W, u("café"))),
    ?assert(bitcask_sag_segment:is_stop(W, <<"the">>)),
    %% 缺省不折
    ?assertEqual([u("café")], bitcask_sag_segment:segment(bitcask_sag_segment:segmenter(#{}), u("Café"))).

fingerprint_compat_test() ->
    %% 缺省（stop_words = dict、fold = false）的指纹与加这两个开关之前逐位相同 ⇒ 已有目录照常打开
    Old = fun(Seg) ->
                  binary:encode_hex(crypto:hash(sha256, term_to_binary(
                      {sag_segmenter, 1, maps:get(mode, Seg), maps:get(latin, Seg), lists:sort(maps:keys(maps:get(stop, Seg))), none})), lowercase)
          end,
    S0 = bitcask_sag_segment:segmenter(#{stop => [<<"x">>], latin => keep_connected}),
    ?assertEqual(Old(S0), bitcask_sag_segment:fingerprint(S0)),
    FP = fun(O) -> bitcask_sag_segment:fingerprint(bitcask_sag_segment:segmenter(O)) end,
    ?assertNotEqual(FP(#{}), FP(#{fold => true})),
    ?assertNotEqual(FP(#{}), FP(#{stop_words => english})),
    ?assertNotEqual(FP(#{fold => true}), FP(#{stop_words => english})),
    ?assertEqual(FP(#{stop_words => english, fold => true}), FP(#{fold => true, stop_words => english})).
