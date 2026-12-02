%% -------------------------------------------------------------------
%% bitcask_sag_core_tests：算法单元判据 —— 融合（fuse）、打分器组合子（judge）、桥接词（terms，含 SAG-Wiki oracle 夹具）、
%% 图通道（lanes）。移植自 Keelson clj-sag 的 fuse_test / judge_test / terms_test / lanes_test。
%%
%% oracle 夹具：test/data/sag2_v10_oracle.json（MIT，出处与版权见 test/data/NOTICE）。夹具冻结的是 Rust / JS 的切词，
%% 本库的切词不同 ⇒ ① 全部用例的 term_scores 只核**公式**；② 用例 1、2（纯拉丁词 + 人名，切词无歧义）从语料起走整条路径。
%% -------------------------------------------------------------------
-module(bitcask_sag_core_tests).

-include_lib("eunit/include/eunit.hrl").

u(S) -> unicode:characters_to_binary(S).

close(A, B) -> abs(A - B) < 1.0e-9.

%% ===================================================================
%% fuse
%% ===================================================================

rrf_order_test() ->
    %% b：1/62 + 1/61；a：1/61 + 1/63；c：1/63 + 1/62；d：1/64
    ?assertEqual([b, a, c, d], bitcask_sag_fuse:rrf([[a, b, c, d], [b, c, a]])),
    ?assertEqual([x, y], bitcask_sag_fuse:rrf([[x], [y]])),        %% 同分按首次出现
    ?assertEqual([a], bitcask_sag_fuse:rrf([[a, a]])).             %% 一路里重复只算第一次

round_robin_and_distinct_test() ->
    ?assertEqual([1, 4, 6, 2, 5, 3], bitcask_sag_fuse:round_robin([[1, 2, 3], [4, 5], [], [6]])),
    ?assertEqual([], bitcask_sag_fuse:round_robin([])),
    ?assertEqual([#{id => 1, v => a}, #{id => 2, v => b}],
                 bitcask_sag_fuse:distinct_by(fun(#{id := I}) -> I end, [#{id => 1, v => a}, #{id => 2, v => b}, #{id => 1, v => c}])).

%% ===================================================================
%% judge
%% ===================================================================

logit_conversion_test() ->
    ?assertEqual(0.0, bitcask_sag_judge:prob_to_logit(0.5)),
    ?assert(abs(bitcask_sag_judge:prob_to_logit(0.8) + bitcask_sag_judge:prob_to_logit(0.2)) < 1.0e-12),
    ?assert(is_float(bitcask_sag_judge:prob_to_logit(1.0))),            %% p 夹住，不出无穷
    ?assert(abs(0.8 - bitcask_sag_judge:sigmoid(bitcask_sag_judge:prob_to_logit(0.8))) < 1.0e-12).

safe_score_contract_test() ->
    Req = #{question => <<"q">>},
    ?assertEqual([], bitcask_sag_judge:safe_score(undefined, Req, [])),
    ?assertEqual(undefined, bitcask_sag_judge:safe_score(undefined, Req, [<<"a">>])),
    ?assertEqual([1.0, -1.0], bitcask_sag_judge:safe_score(#{score => fun(_, _) -> [1, -1] end}, Req, [<<"a">>, <<"b">>])),
    ?assertEqual(undefined, bitcask_sag_judge:safe_score(#{score => fun(_, _) -> [1] end}, Req, [<<"a">>, <<"b">>])),
    ?assertEqual(undefined, bitcask_sag_judge:safe_score(#{score => fun(_, _) -> [nan, 1] end}, Req, [<<"a">>, <<"b">>])),
    ?assertEqual(undefined, bitcask_sag_judge:safe_score(#{score => fun(_, _) -> error(x) end}, Req, [<<"a">>])),
    ?assertEqual(undefined, bitcask_sag_judge:safe_score(#{score => fun(_, _) -> exit(x) end}, Req, [<<"a">>])).

cache_scores_only_misses_test() ->
    Calls = ets:new(calls, [public, duplicate_bag]),
    J = bitcask_sag_judge:with_cache(#{name => <<"t">>,
                                       score => fun(_, Ts) -> ets:insert(Calls, {c, Ts}), [byte_size(T) || T <- Ts] end}),
    Score = maps:get(score, J),
    Req = #{question => <<"q">>, context => [], criterion => <<"c">>},
    ?assertEqual([1.0, 2.0], Score(Req, [<<"a">>, <<"bb">>])),
    ?assertEqual([2.0, 3.0, 1.0], Score(Req, [<<"bb">>, <<"ccc">>, <<"a">>])),
    ?assertEqual([[<<"a">>, <<"bb">>], [<<"ccc">>]], [Ts || {c, Ts} <- ets:lookup(Calls, c)]),  %% 第二次只判没缓存的
    %% 问题 / 上下文不同 ⇒ 键不同
    Score(Req#{context => [<<"x">>]}, [<<"a">>]),
    ?assertEqual([<<"a">>], lists:last([Ts || {c, Ts} <- ets:lookup(Calls, c)])),
    ets:delete(Calls).

lru_evicts_oldest_test() ->
    C = bitcask_sag_cache:new(2),
    bitcask_sag_cache:store(C, a, 1),
    bitcask_sag_cache:store(C, b, 2),
    ?assertEqual({ok, 1}, bitcask_sag_cache:lookup(C, a)),            %% a 变成最新
    bitcask_sag_cache:store(C, c, 3),                                 %% 淘汰 b
    ?assertEqual(error, bitcask_sag_cache:lookup(C, b)),
    ?assertEqual({ok, 1}, bitcask_sag_cache:lookup(C, a)),
    ?assertEqual({ok, 3}, bitcask_sag_cache:lookup(C, c)),
    ?assertEqual(2, bitcask_sag_cache:size(C)),
    ok = bitcask_sag_cache:clear(C),
    ?assertEqual(0, bitcask_sag_cache:size(C)),
    ok = bitcask_sag_cache:delete(C).

batching_and_halving_test() ->
    Sizes = ets:new(sizes, [public, duplicate_bag]),
    J = bitcask_sag_judge:with_batching(#{name => <<"t">>,
                                          score => fun(_, Ts) -> ets:insert(Sizes, {s, length(Ts)}), [0.5 || _ <- Ts] end},
                                        #{max_batch => 2}),
    ?assertEqual(5, length((maps:get(score, J))(#{question => <<"q">>}, [<<"a">>, <<"b">>, <<"c">>, <<"d">>, <<"e">>]))),
    ?assertEqual([2, 2, 1], [N || {s, N} <- ets:lookup(Sizes, s)]),
    ets:delete_all_objects(Sizes),
    %% 批太大 ⇒ 对半拆开重发；拆到 1 条还不行原样抛
    J2 = bitcask_sag_judge:with_batching(
           #{name => <<"t">>,
             score => fun(_, Ts) ->
                              ets:insert(Sizes, {s, length(Ts)}),
                              case length(Ts) > 1 of
                                  true -> throw({batch_too_large, many});
                                  false -> [float(byte_size(hd(Ts)))]
                              end
                      end}, #{max_batch => 8}),
    ?assertEqual([1.0, 2.0, 3.0], (maps:get(score, J2))(#{question => <<"q">>}, [<<"a">>, <<"bb">>, <<"ccc">>])),
    ?assertEqual([3, 1, 2, 1, 1], [N || {s, N} <- ets:lookup(Sizes, s)]),
    Bad = bitcask_sag_judge:with_batching(#{name => <<"b">>, score => fun(_, _) -> error(batch_too_large) end}),
    ?assertError(batch_too_large, (maps:get(score, Bad))(#{question => <<"q">>}, [<<"a">>])),
    ets:delete(Sizes).

first_available_order_test() ->
    A = #{name => <<"laya">>, score => fun(_, _) -> [] end, available => fun() -> false end},
    B = #{name => <<"rerank">>, score => fun(_, _) -> [] end},
    C = #{name => <<"boom">>, score => fun(_, _) -> [] end, available => fun() -> error(x) end},
    ?assertEqual(<<"rerank">>, maps:get(name, bitcask_sag_judge:first_available([A, C, B]))),
    ?assertEqual(undefined, bitcask_sag_judge:first_available([A, C])).

%% ===================================================================
%% terms
%% ===================================================================

bm25_idf_formula_test() ->
    ?assert(close(math:log(16.0), bitcask_sag_terms:bm25_idf(23, 1))),
    ?assert(close(math:log(1.0 + 13.5 / 10.5), bitcask_sag_terms:bm25_idf(23, 10))).

sentences_split_test() ->
    ?assertEqual([<<"Alice Paul">>, <<"Bob Smith.">>], bitcask_sag_terms:sentences(<<"Alice Paul. Bob Smith.">>)),
    ?assertEqual([<<"A.H.G. Alston was born">>], bitcask_sag_terms:sentences(<<"A.H.G. Alston was born">>)),  %% 单个大写字母后的句点不断句
    ?assertEqual([u("林舟拜师"), u("陈伯答应了"), u("第二天")], bitcask_sag_terms:sentences(u("林舟拜师。陈伯答应了；\n第二天"))).

latin_names_like_sag_wiki_test() ->
    ?assertEqual([<<"Bob Smith">>, <<"New Jersey">>], bitcask_sag_terms:latin_names(<<"Bob Smith settled in New Jersey.">>)),
    ?assertEqual([u("René Descartes"), <<"La Haye">>], bitcask_sag_terms:latin_names(u("René Descartes was born in La Haye en Touraine."))).

oracle() ->
    {ok, B} = file:read_file(filename:join([filename:dirname(?FILE), "data", "sag2_v10_oracle.json"])),
    json:decode(B).

oracle_term_score_formula_test() ->
    O = oracle(),
    N = length(maps:get(<<"corpus">>, O)),
    Rows = [T || C <- maps:get(<<"cases">>, O), R <- maps:get(<<"rounds">>, maps:get(<<"result">>, C)),
                 T <- maps:get(<<"term_scores">>, R, [])],
    ?assert(length(Rows) > 0),
    lists:foreach(fun(T) ->
                          Want = maps:get(<<"seed_weight">>, T) * (1.0 + math:log(maps:get(<<"term_frequency">>, T)))
                              * bitcask_sag_terms:bm25_idf(N, maps:get(<<"document_frequency">>, T))
                              * (1.0 + maps:get(<<"query_context_score">>, T)),
                          ?assert(close(maps:get(<<"score">>, T), Want))
                  end, Rows).

oracle_corpus() ->
    Docs = maps:get(<<"corpus">>, oracle()),
    Names = bitcask_sag_fuse:dedupe(lists:append([bitcask_sag_terms:latin_names(<<(maps:get(<<"title">>, D))/binary, ". ",
                                                                                (maps:get(<<"text">>, D))/binary>>) || D <- Docs])),
    Seg = bitcask_sag_segment:segmenter(#{names => Names}),
    C = bitcask_sag_memory:new(#{segmenter => Seg}),
    lists:foreach(fun({I, D}) ->
                          Id = integer_to_binary(I),
                          true = bitcask_sag_corpus:put_units(C, Id, [#{id => Id, title => maps:get(<<"title">>, D),
                                                                        body => maps:get(<<"text">>, D)}], <<"h", Id/binary>>)
                  end, lists:zip(lists:seq(1, length(Docs)), Docs)),
    {C, Seg}.

idf_fn(C) ->
    fun(Ts) ->
            #{n := N, df := Df} = bitcask_sag_corpus:term_stats(C, Ts),
            maps:from_list([{T, bitcask_sag_terms:bm25_idf(N, D)} || T <- Ts, D <- [maps:get(T, Df, 0)], D > 0])
    end.

oracle_cases_end_to_end_test() ->
    {C, Seg} = oracle_corpus(),
    Cases = maps:get(<<"cases">>, oracle()),
    lists:foreach(
      fun(Q) ->
              [Cs] = [X || X <- Cases, maps:get(<<"query">>, X) =:= Q],
              Want = maps:get(<<"term_scores">>, lists:nth(2, maps:get(<<"rounds">>, maps:get(<<"result">>, Cs)))),
              Seed = integer_to_binary(maps:get(<<"seed_document_id">>, hd(Want))),
              #{Seed := #{body := Body}} = bitcask_sag_corpus:fetch(C, [Seed]),
              Got = bitcask_sag_terms:bridge_terms(Q, [#{id => Seed, text => Body, w => 1.0}],
                                                   #{segmenter => Seg, idf_fn => idf_fn(C),
                                                     question_terms => bitcask_sag_query:terms(Seg, Q),
                                                     n => maps:get(<<"expansion_term_limit">>, maps:get(<<"options">>, Cs)),
                                                     ctx_mode => sum}),
              ?assertEqual([maps:get(<<"term">>, W) || W <- Want], [maps:get(term, G) || G <- Got]),
              lists:foreach(fun({W, G}) ->
                                    ?assert(close(maps:get(<<"score">>, W), maps:get(score, G))),
                                    ?assertEqual(maps:get(<<"term_frequency">>, W), maps:get(tf, G)),
                                    ?assert(close(maps:get(<<"query_context_score">>, W), maps:get(ctx, G)))
                            end, lists:zip(Want, Got))
      end, [<<"Anchor birthplace depicts">>, <<"Anchor">>]),
    bitcask_sag_memory:close(C).

normalized_ctx_and_filters_test() ->
    Seg = bitcask_sag_segment:segmenter(#{names => [u("陈伯")]}),
    Idf = fun(Ts) -> maps:from_list([{T, 2.0} || T <- Ts]) end,
    R = bitcask_sag_terms:bridge_terms(u("林舟 拜师"), [#{id => <<"s">>, text => u("林舟 拜师 陈伯。陈伯 2024 x。"), w => 1.0}],
                                       #{segmenter => Seg, idf_fn => Idf, n => 10}),
    %% 问题词、纯数字、单字不当桥接词；整名当一个词
    ?assertEqual([u("陈伯")], [maps:get(term, X) || X <- R]),
    %% normalized 下 ctx ∈ [0, 1]：陈伯所在第一句含全部问题词 ⇒ 1
    ?assert(close(1.0, maps:get(ctx, hd(R)))),
    ?assertEqual(2, maps:get(tf, hd(R))),
    %% idf_fn 不给分的词（df = 0）不收
    ?assertEqual([], bitcask_sag_terms:bridge_terms(u("林舟"), [#{id => <<"s">>, text => u("陈伯"), w => 1.0}],
                                                    #{segmenter => Seg, idf_fn => fun(_) -> #{} end})).

%% ===================================================================
%% lanes
%% ===================================================================

edge_lane_weights_why_and_filter_test() ->
    G = bitcask_sag_memory:new(),
    bitcask_sag_memory:add_edge(G, u("林舟"), <<"REL">>, u("陈伯"), #{label => u("师徒"), ended => false}),
    bitcask_sag_memory:add_edge(G, u("林舟"), <<"REL">>, u("旧友"), #{label => u("朋友"), ended => true}),
    bitcask_sag_memory:add_edge(G, u("九爷"), <<"REL">>, u("陈伯"), #{label => u("兄弟"), ended => false}),
    Lane = bitcask_sag_lanes:edge_lane(#{graph => G, etypes => [<<"REL">>], via => <<"lane:relation">>,
                                         keep => fun(#{props := P}) -> not maps:get(ended, P) end,
                                         why => fun(#{from := F, props := P, id := I}) -> <<F/binary, "—"/utf8, (maps:get(label, P))/binary, "—"/utf8, I/binary>> end}),
    R = Lane(#{}, [#{id => u("林舟")}, #{id => u("九爷")}]),
    ?assertEqual([u("陈伯")], maps:keys(R)),                                %% 已终结的关系由 keep 滤掉
    #{score := S, why := W, via := V} = maps:get(u("陈伯"), R),
    ?assertEqual(2.0, S),                                                   %% 两个种子各连一条 ⇒ 分相加
    ?assertEqual([u("林舟—师徒—陈伯"), u("九爷—兄弟—陈伯")], W),
    ?assertEqual(<<"lane:relation">>, V),
    bitcask_sag_memory:close(G).

co_lane_damps_hubs_test() ->
    G = bitcask_sag_memory:new(),
    %% 节 s1 / s2 都提到种子 A 与 X；s1 还提到 H，而 H 被 20 节提到（常驻主角）
    [begin bitcask_sag_memory:add_edge(G, S, <<"M">>, <<"A">>), bitcask_sag_memory:add_edge(G, S, <<"M">>, <<"X">>) end
     || S <- [<<"s1">>, <<"s2">>]],
    bitcask_sag_memory:add_edge(G, <<"s1">>, <<"M">>, <<"H">>),
    [bitcask_sag_memory:add_edge(G, <<"o", (integer_to_binary(I))/binary>>, <<"M">>, <<"H">>) || I <- lists:seq(0, 19)],
    R = (bitcask_sag_lanes:co_lane(#{graph => G, etype => <<"M">>}))(#{}, [#{id => <<"A">>}]),
    ?assertEqual([<<"H">>, <<"X">>], lists:sort(maps:keys(R))),
    ?assert(maps:get(score, maps:get(<<"H">>, R)) < maps:get(score, maps:get(<<"X">>, R))),   %% 枢纽被压低
    ?assertEqual(0.3, maps:get(score, maps:get(<<"X">>, R))),                                    %% 最大值归一到 weight
    bitcask_sag_memory:close(G).

shared_lane_damps_and_skips_big_tags_test() ->
    G = bitcask_sag_memory:new(),
    Add = fun(U, T) -> bitcask_sag_memory:add_edge(G, U, <<"TAG">>, T) end,
    [Add(U, <<"t-small">>) || U <- [<<"S">>, <<"A">>]],
    [Add(U, <<"t-big">>) || U <- [<<"S">>, <<"B">>] ++ [<<"m", (integer_to_binary(I))/binary>> || I <- lists:seq(0, 9)]],
    [Add(U, <<"t-hub">>) || U <- [<<"S">>, <<"C">>] ++ [<<"n", (integer_to_binary(I))/binary>> || I <- lists:seq(0, 299)]],
    R = (bitcask_sag_lanes:shared_lane(#{graph => G, etype => <<"TAG">>, max_cover => 200}))(#{}, [#{id => <<"S">>}]),
    ?assert(maps:get(score, maps:get(<<"A">>, R)) > maps:get(score, maps:get(<<"B">>, R))),  %% 覆盖少的标签分高
    ?assertNot(maps:is_key(<<"C">>, R)),                                                          %% 覆盖超过 max_cover 的整个跳过
    ?assertNot(maps:is_key(<<"S">>, R)),                                                          %% 种子自己不收
    bitcask_sag_memory:close(G).

merge_and_run_lanes_test() ->
    L1 = fun(_, _) -> #{<<"x">> => #{score => 1.0, why => [<<"a">>], via => <<"lane:edge">>},
                        <<"s">> => #{score => 9.0, why => [], via => <<"lane:edge">>}} end,
    L2 = fun(_, _) -> #{<<"x">> => #{score => 0.3, why => [<<"b">>], via => <<"lane:co">>},
                        <<"y">> => #{score => 0.5, why => [<<"c">>], via => <<"lane:co">>}} end,
    Boom = fun(_, _) -> error(graph_read_failed) end,
    M = bitcask_sag_lanes:run_lanes([L1, L2, Boom], #{exclude => [<<"y">>]}, [#{id => <<"s">>}]),
    %% 种子与 exclude 剔除；挂掉的通道当空；via 取分高的一路
    ?assertEqual(#{<<"x">> => #{score => 1.3, why => [<<"a">>, <<"b">>], via => <<"lane:edge">>}}, M),
    ?assertEqual([#{id => <<"x">>, score => 1.3, why => [<<"a">>, <<"b">>], via => <<"lane:edge">>}], bitcask_sag_lanes:top(M, 4)).
