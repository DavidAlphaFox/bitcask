%% -------------------------------------------------------------------
%% bitcask_sag_pipeline_tests：流水线（bitcask_sag:run/3、related/3）在内存参考后端上的判据，外加内存后端跑共享协议判据。
%% 移植自 Keelson clj-sag 的 pipeline_test / memory_test。
%% -------------------------------------------------------------------
-module(bitcask_sag_pipeline_tests).

-include_lib("eunit/include/eunit.hrl").

-define(C, bitcask_sag_corpus).

%% 池（问 alpha）= u5（最短）、u1、u2、u3（同长，按 id）；u4 / u6 / u7 不含 alpha
fixture() ->
    Seg = bitcask_sag_segment:segmenter(#{}),
    C = bitcask_sag_memory:new(#{segmenter => Seg}),
    [true = ?C:put_units(C, Id, [#{id => Id, body => B}], Id)
     || {Id, B} <- [{<<"u1">>, <<"alpha beta">>}, {<<"u2">>, <<"alpha gamma">>}, {<<"u3">>, <<"alpha delta">>},
                    {<<"u4">>, <<"zeta omega">>}, {<<"u5">>, <<"alpha">>}, {<<"u6">>, <<"beta kappa">>},
                    {<<"u7">>, <<"theta iota">>}]],
    {C, Seg}.

ids(#{hits := Hs}) -> [maps:get(id, H) || H <- Hs].
pool_ids(C) -> [maps:get(id, H) || H <- ?C:search(C, #{any => [<<"alpha">>]}, #{})].

edge_lane(C) -> bitcask_sag_lanes:edge_lane(#{graph => C, etypes => [<<"REL">>], direction => out, via => <<"lane:relation">>}).

run(C, Q, O) -> {ok, R} = bitcask_sag:run(C, Q, O), R.

hit(Id, #{hits := Hs}) -> hd([H || H <- Hs, maps:get(id, H) =:= Id]).

memory_protocol_suite_test_() ->
    {timeout, 60,
     fun() ->
             Made = ets:new(made, [public, bag]),
             Make = fun(Opts) -> C = bitcask_sag_memory:new(Opts), ets:insert(Made, {c, C}), C end,
             try bitcask_sag_protocol_suite:all(Make)
             after [bitcask_sag_memory:close(C) || {c, C} <- ets:lookup(Made, c)], ets:delete(Made)
             end
     end}.

no_judge_structure_ordering_test() ->
    {C, Seg} = fixture(),
    [bitcask_sag_memory:add_edge(C, S, <<"REL">>, <<"u4">>) || S <- [<<"u5">>, <<"u1">>, <<"u2">>, <<"u3">>]],
    Pool = pool_ids(C),
    R = run(C, <<"alpha">>, #{segmenter => Seg, lanes => [edge_lane(C)], protect => 2, terms => 0}),
    ?assertEqual([<<"u5">>, <<"u1">>, <<"u2">>, <<"u3">>], Pool),
    ?assertEqual(lists:sublist(Pool, 2) ++ [<<"u4">>] ++ lists:nthtail(2, Pool), ids(R)),   %% 保护块 → 扩展候选 → 池尾
    ?assertEqual(<<"lane:relation">>, maps:get(via, lists:nth(3, maps:get(hits, R)))),
    ?assert(lists:all(fun(H) -> maps:get(judged, H) =:= false end, maps:get(hits, R))),
    ?assertEqual(0, maps:get(judged, maps:get(trace, R))),
    ?assertEqual(<<"alpha">>, maps:get(body, maps:get(unit, hd(maps:get(hits, R))))),
    bitcask_sag_memory:close(C).

expansion_modes_test() ->
    {C, Seg} = fixture(),
    bitcask_sag_memory:add_edge(C, <<"u1">>, <<"REL">>, <<"u4">>),
    bitcask_sag_memory:add_edge(C, <<"u1">>, <<"REL">>, <<"u7">>),
    Run = fun(Mode) -> run(C, <<"alpha">>, #{segmenter => Seg, lanes => [edge_lane(C)], protect => 0, expand => Mode}) end,
    Expanded = fun(R) -> [I || I <- ids(R), lists:member(I, [<<"u4">>, <<"u6">>, <<"u7">>])] end,
    %% 桥接词 beta 从种子 u1 找到 u6（不含 alpha、池里没有）
    ?assert(lists:any(fun(T) -> maps:get(term, T) =:= <<"beta">> end, maps:get(terms, maps:get(trace, Run(structure))))),
    ?assertEqual([<<"u4">>, <<"u7">>, <<"u6">>], lists:sublist(ids(Run(structure)), 3)),   %% structure：图通道整条在前
    ?assertEqual([<<"u4">>, <<"u6">>, <<"u7">>], Expanded(Run(interleave))),              %% interleave：与桥接词轮转
    ?assertEqual(<<"u4">>, hd(ids(Run(interleave)))),
    ?assertEqual([<<"u6">>], Expanded(Run(terms_only))),                                  %% terms_only：只用桥接词
    ?assertEqual(<<"term">>, maps:get(via, hit(<<"u6">>, Run(structure)))),
    ?assertEqual(<<"beta">>, maps:get(why, hit(<<"u6">>, Run(structure)))),
    bitcask_sag_memory:close(C).

text_judge(Calls) ->
    #{name => <<"fake">>,
      score => fun(Req, Texts) ->
                       ets:insert(Calls, {erlang:unique_integer([monotonic]), Req}),
                       [case re:run(T, <<"beta|omega">>) of nomatch -> -1.0; _ -> 2.0 end || T <- Texts]
               end}.

calls(Tab) -> [Req || {_, Req} <- lists:sort(ets:tab2list(Tab))].

judged_ordering_and_shared_context_test() ->
    {C, Seg} = fixture(),
    Calls = ets:new(calls, [public]),
    bitcask_sag_memory:add_edge(C, <<"u1">>, <<"REL">>, <<"u4">>),
    R = run(C, <<"alpha">>, #{segmenter => Seg, lanes => [edge_lane(C)], judge => text_judge(Calls), terms => 0}),
    ?assertEqual([<<"u1">>], maps:get(seeds, maps:get(trace, R))),              %% 只有 logit ≥ 0 的当种子
    ?assertEqual([<<"u1">>, <<"u4">>], lists:sublist(ids(R), 2)),               %% 判过的按 logit 排（同分按 id）
    ?assertEqual([<<"u2">>, <<"u3">>, <<"u5">>], lists:sort(lists:nthtail(2, ids(R)))),
    ?assert(lists:all(fun(H) -> maps:get(judged, H) end, maps:get(hits, R))),
    [Q1, Q2] = calls(Calls),
    ?assertEqual([], maps:get(context, Q1)),                                     %% 第一轮没有共享上下文
    ?assertEqual([<<"alpha beta">>], maps:get(context, Q2)),                     %% 第二轮带已接受的证据
    ?assertNotEqual(nomatch, binary:match(maps:get(criterion, Q1), <<"必需的事实"/utf8>>)),
    ?assertEqual(<<"fake">>, maps:get(scorer, maps:get(trace, R))),
    ets:delete(Calls),
    bitcask_sag_memory:close(C).

second_round_failure_keeps_logits_separate_test() ->
    {C, Seg} = fixture(),
    N = counters:new(1, []),
    J = #{name => <<"flaky">>,
          score => fun(_, Texts) ->
                           counters:add(N, 1, 1),
                           case counters:get(N, 1) of
                               1 -> [case re:run(T, <<"beta">>) of nomatch -> -1.0; _ -> 2.0 end || T <- Texts];
                               _ -> error(model_down)
                           end
                   end},
    bitcask_sag_memory:add_edge(C, <<"u1">>, <<"REL">>, <<"u4">>),
    R = run(C, <<"alpha">>, #{segmenter => Seg, lanes => [edge_lane(C)], judge => J, terms => 0}),
    %% 第一轮判过的按 logit 排；第二轮没判上的扩展候选（分是图分，与 logit 不可比）接在判过的后面
    ?assertEqual([<<"u1">>, <<"u2">>, <<"u3">>, <<"u5">>, <<"u4">>], ids(R)),
    ?assertNot(maps:get(judged, lists:last(maps:get(hits, R)))),
    bitcask_sag_memory:close(C).

budget_cut_and_degrade_test() ->
    {C, Seg} = fixture(),
    bitcask_sag_memory:add_edge(C, <<"u5">>, <<"REL">>, <<"u4">>),
    R1 = run(C, <<"alpha">>, #{segmenter => Seg, lanes => [edge_lane(C)], budget_ms => -1}),
    ?assert(maps:get(cut, maps:get(trace, R1))),
    ?assertEqual(pool_ids(C), ids(R1)),                                          %% 超时 ⇒ 跳过扩展、交池
    R2 = run(C, <<"alpha">>, #{segmenter => Seg, lanes => [edge_lane(C)],
                               judge => #{name => <<"boom">>, score => fun(_, _) -> error(model_down) end}}),
    ?assertEqual(0, maps:get(judged, maps:get(trace, R2))),                      %% 打分器挂了 ⇒ 当没判
    ?assert(lists:member(<<"u4">>, ids(R2))),                                    %% 扩展照做
    R3 = run(C, <<"alpha">>, #{segmenter => Seg, lanes => [fun(_, _) -> error(lane_down) end]}),
    ?assertEqual(pool_ids(C), lists:sublist(ids(R3), 4)),
    bitcask_sag_memory:close(C).

stale_index_test() ->
    {C, Seg} = fixture(),
    Once = atomics:new(1, []),
    Writer = fun(_, _) ->
                     case atomics:compare_exchange(Once, 1, 0, 1) of
                         ok -> ?C:put_units(C, <<"new">>, [#{id => <<"new">>, body => <<"zzz">>}],
                                           integer_to_binary(erlang:unique_integer()));
                         _ -> ok
                     end,
                     #{}
             end,
    R = run(C, <<"alpha">>, #{segmenter => Seg, lanes => [Writer]}),
    ?assertEqual(1, maps:get(restarts, maps:get(trace, R))),                     %% 索引在检索中途变了 ⇒ 从头再跑一次
    atomics:put(Once, 1, 0),
    ?assertMatch({error, {stale, _, _}}, bitcask_sag:run(C, <<"alpha">>, #{segmenter => Seg, lanes => [Writer], on_stale => abort})),
    bitcask_sag_memory:close(C).

per_doc_limit_pool_fn_and_exclude_test() ->
    Seg = bitcask_sag_segment:segmenter(#{}),
    C = bitcask_sag_memory:new(#{segmenter => Seg}),
    ?C:put_units(C, <<"f1">>, [#{id => <<"f1#1">>, body => <<"alpha one">>}, #{id => <<"f1#2">>, body => <<"alpha two">>}], <<"a">>),
    ?C:put_units(C, <<"f2">>, [#{id => <<"f2#1">>, body => <<"alpha three">>}], <<"b">>),
    ?assertEqual([<<"f1#1">>, <<"f2#1">>], ids(run(C, <<"alpha">>, #{segmenter => Seg, per_doc => 1}))),
    %% pool_fn 顶替缺省初召；fetch 不到的单元当没有
    ?assertEqual([<<"f2#1">>, <<"f1#2">>],
                 ids(run(C, <<"alpha">>, #{pool_fn => fun(_, _) -> [#{id => <<"f2#1">>}, #{id => <<"f1#2">>}, #{id => <<"gone">>}] end}))),
    ?assertEqual([<<"f1#2">>, <<"f2#1">>], ids(run(C, <<"alpha">>, #{segmenter => Seg, exclude => [<<"f1#1">>]}))),
    bitcask_sag_memory:close(C).

final_pass_keeps_previous_score_test() ->
    {C, Seg} = fixture(),
    J = #{name => <<"ctx">>,
          score => fun(Req, Texts) ->
                           [case {re:run(T, <<"beta|omega">>), maps:get(context, Req)} of
                                {{match, _}, _} -> 2.0;
                                {nomatch, [_ | _]} -> 0.5;
                                {nomatch, []} -> -1.0
                            end || T <- Texts]
                   end},
    bitcask_sag_memory:add_edge(C, <<"u1">>, <<"REL">>, <<"u4">>),
    R = run(C, <<"alpha">>, #{segmenter => Seg, lanes => [edge_lane(C)], judge => J, terms => 0, final_pass => true}),
    U2 = hit(<<"u2">>, R),
    ?assertEqual(0.5, maps:get(score, U2)),                                      %% 复判带着第二轮的证据重判
    ?assertEqual(-1.0, maps:get(previous_score, U2)),
    bitcask_sag_memory:close(C).

related_fast_tier_test() ->
    {C, _} = fixture(),
    bitcask_sag_memory:add_edge(C, <<"u1">>, <<"REL">>, <<"u4">>),
    bitcask_sag_memory:add_edge(C, <<"u1">>, <<"REL">>, <<"u7">>),
    bitcask_sag_memory:add_edge(C, <<"u2">>, <<"REL">>, <<"u4">>),
    ?assertEqual([#{id => <<"u4">>, score => 2.0, why => [<<"u1 —REL→ u4"/utf8>>, <<"u2 —REL→ u4"/utf8>>], via => <<"lane:relation">>}],
                 bitcask_sag:related(C, [<<"u1">>, <<"u2">>], #{lanes => [edge_lane(C)], exclude => [<<"u7">>]})),
    bitcask_sag_memory:close(C).

%% 判定缓存与流水线一起：同一个问题连着问，第二次一条都不用判。
judge_cache_in_pipeline_test() ->
    {C, Seg} = fixture(),
    Calls = ets:new(calls, [public]),
    J = bitcask_sag_judge:with_cache(text_judge(Calls)),
    O = #{segmenter => Seg, judge => J, terms => 0},
    R1 = run(C, <<"alpha">>, O),
    N1 = ets:info(Calls, size),
    R2 = run(C, <<"alpha">>, O),
    ?assertEqual(N1, ets:info(Calls, size)),
    ?assertEqual(ids(R1), ids(R2)),
    ets:delete(Calls),
    bitcask_sag_memory:close(C).
