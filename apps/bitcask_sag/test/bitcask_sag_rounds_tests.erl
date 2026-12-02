%% -------------------------------------------------------------------
%% bitcask_sag_rounds_tests：S2-1～S2-4 —— 论文档多轮引擎（doc/sag2-paper-design-zh.md §3）、预设、判据、with_concurrency，
%% 以及 SAG-Wiki oracle 夹具（论文作者的参考实现，MIT，见 test/data/NOTICE）的多轮对拍。
%% 紧凑档（defaults/0）的回归在 bitcask_sag_pipeline_tests 里，不改。
%% -------------------------------------------------------------------
-module(bitcask_sag_rounds_tests).

-include_lib("eunit/include/eunit.hrl").

-define(C, bitcask_sag_corpus).

ids(#{hits := Hs}) -> [maps:get(id, H) || H <- Hs].
rounds(#{trace := #{rounds := Rs}}) -> Rs.
run(C, Q, O) -> {ok, R} = bitcask_sag:run(C, Q, O), R.

%% 按 id 给分的假打分器（logit），每次请求记进 ETS。
table_judge(Scores, Default, Tab) ->
    #{name => <<"table">>,
      score => fun(Req, Texts) ->
                       ets:insert(Tab, {erlang:unique_integer([monotonic]), Req, Texts}),
                       [score_for(T, Scores, Default) || T <- Texts]
               end}.

%% 送判文字 = 标题 \n 正文；测试语料把 id 放在标题里（不放正文：正文的词会变成桥接词），按它查表。
score_for(Text, Scores, Default) ->
    [Id | _] = binary:split(Text, <<"\n">>),
    maps:get(Id, Scores, Default).

put_docs(C, Docs) -> [true = ?C:put_units(C, Id, [#{id => Id, title => Id, body => B}], Id) || {Id, B} <- Docs].

reqs(Tab) -> [Req || {_, Req, _} <- lists:sort(ets:tab2list(Tab))].

%% 一条链：问 alpha；d1 含 alpha + bravo，d2 bravo + charlie，d3 charlie + delta，d4 delta + echo；f* 是填充。
chain() ->
    Seg = bitcask_sag_segment:segmenter(#{}),
    C = bitcask_sag_memory:new(#{segmenter => Seg}),
    put_docs(C, [{<<"d1">>, <<"alpha bravo">>}, {<<"d2">>, <<"bravo charlie">>}, {<<"d3">>, <<"charlie delta">>},
                 {<<"d4">>, <<"delta echo">>}, {<<"f1">>, <<"alpha zulu">>}, {<<"f2">>, <<"alpha yankee">>},
                 {<<"f3">>, <<"xray whiskey">>}]),
    {C, Seg}.

chain_scores() -> #{<<"d1">> => 2.0, <<"d2">> => 1.5, <<"d3">> => 1.0, <<"d4">> => 0.5}.

paper(Seg, J, Extra) ->
    maps:merge(maps:merge(bitcask_sag:paper_defaults(),
                          #{segmenter => Seg, judge => J, pool => 3, judge1 => 3, judge2 => 3, seeds => 1, terms => 2,
                            k => 10, ctx_mode => sum}),
               Extra).

%% ===================================================================
%% 多轮机制
%% ===================================================================

hops_reach_further_test() ->
    {C, Seg} = chain(),
    Tab = ets:new(reqs, [public]),
    J = table_judge(chain_scores(), -3.0, Tab),
    R1 = run(C, <<"alpha">>, paper(Seg, J, #{hops => 1})),
    R2 = run(C, <<"alpha">>, paper(Seg, J, #{hops => 2})),
    R3 = run(C, <<"alpha">>, paper(Seg, J, #{hops => 3})),
    ?assert(lists:member(<<"d2">>, ids(R1))),
    ?assertNot(lists:member(<<"d3">>, ids(R1))),               %% 一轮够不到第二跳
    ?assert(lists:member(<<"d3">>, ids(R2))),
    ?assertNot(lists:member(<<"d4">>, ids(R2))),
    ?assert(lists:member(<<"d4">>, ids(R3))),                  %% 三轮到第三跳
    ?assertEqual([<<"d1">>, <<"d2">>, <<"d3">>, <<"d4">>], lists:sublist(ids(R3), 4)),   %% 判过的按分排
    ?assertEqual(4, length(rounds(R3))),                        %% 第 0 轮 + 3 个扩展轮
    %% 每轮的种子不重复（Expanded）
    Seeds = lists:append([maps:get(seeds, Rd) || Rd <- rounds(R3)]),
    ?assertEqual(length(Seeds), length(lists:usort(Seeds))),
    ?assertEqual([<<"d1">>, <<"d2">>, <<"d3">>], Seeds),
    %% 判定次数 = 各轮池子大小之和
    ?assertEqual(lists:sum([length(maps:get(pool, Rd)) || Rd <- rounds(R3)]), maps:get(judgments, maps:get(trace, R3))),
    ?assertEqual(hops, maps:get(stop, maps:get(trace, R3))),
    ets:delete(Tab),
    bitcask_sag_memory:close(C).

pool_composition_and_contexts_test() ->
    {C, Seg} = chain(),
    Tab = ets:new(reqs, [public]),
    J = table_judge(chain_scores(), -3.0, Tab),
    R = run(C, <<"alpha">>, paper(Seg, J, #{hops => 2, protect => 2})),
    [R0, Rd1, Rd2] = rounds(R),
    P = lists:sublist(maps:get(candidates, R0), 2),
    %% 第 1 轮：池子 = unique(P ++ A ++ C)；上下文 = A ++ 前 seeds 个 C（含还没判的）
    A1 = maps:get(seeds, Rd1),
    ?assertEqual(bitcask_sag_fuse:dedupe(P ++ A1 ++ maps:get(candidates, Rd1)), maps:get(pool, Rd1)),
    [Q0, Q1, Q2] = reqs(Tab),
    ?assertEqual(0, maps:get(round, Q0)),
    ?assertEqual([], maps:get(context, Q0)),
    ?assertEqual(1, maps:get(round, Q1)),
    ?assertEqual(bitcask_sag_fuse:dedupe(A1 ++ lists:sublist(maps:get(candidates, Rd1), 1)), maps:get(context_ids, Q1)),
    ?assertNot(maps:is_key(prior_scores, Q1)),
    %% 第 2 轮 = 最终轮：上下文 = 上一轮排名前 final_context 条 + 暂定分；新段落 + 上一轮排名补满到 |U|
    ?assert(maps:get(final, Rd2)),
    ?assertEqual(final, maps:get(round, Q2)),
    Prev = maps:get(pool, Rd1),
    ?assertEqual(lists:sort(Prev), lists:sort(maps:get(context_ids, Q2))),
    Hist = #{<<"d1">> => 2.0, <<"d2">> => 1.5, <<"d3">> => 1.0},
    [?assertEqual(maps:get(Id, Hist, -3.0), S) || {Id, S} <- lists:zip(maps:get(context_ids, Q2), maps:get(prior_scores, Q2))],
    ?assertEqual(lists:reverse(lists:sort(maps:get(prior_scores, Q2))), maps:get(prior_scores, Q2)),   %% 按上一轮排名
    U2 = bitcask_sag_fuse:dedupe(P ++ maps:get(seeds, Rd1) ++ maps:get(seeds, Rd2) ++ maps:get(candidates, Rd2)),
    ?assertEqual(length(U2), length(maps:get(pool, Rd2))),
    %% 论文判据与附加说明进了请求
    ?assertNotEqual(nomatch, binary:match(maps:get(criterion, Q1), <<"necessary evidence">>)),
    ?assert(maps:is_key(true, maps:get(criteria, Q1))),
    ?assert(is_binary(maps:get(context_note, Q2))),
    ets:delete(Tab),
    bitcask_sag_memory:close(C).

final_new_cap_test() ->
    {C, Seg} = chain(),
    Tab = ets:new(reqs, [public]),
    J = table_judge(chain_scores(), -3.0, Tab),
    %% d1 有 bravo，C 里 d2 是唯一新的；让池子多拉几篇新的：judge2 3、填充文档也含 bravo
    put_docs(C, [{<<"g1">>, <<"bravo">>}, {<<"g2">>, <<"bravo">>}, {<<"g3">>, <<"bravo">>}]),
    R = run(C, <<"alpha">>, paper(Seg, J, #{hops => 1, final_new_cap => 1})),
    [_, Rd1] = rounds(R),
    New = [Id || Id <- maps:get(pool, Rd1), lists:member(Id, maps:get(candidates, Rd1))],
    ?assertEqual(1, length(New)),                              %% 最终轮只接纳 1 个新段落
    ?assert(length(maps:get(candidates, Rd1)) > 1),
    ets:delete(Tab),
    bitcask_sag_memory:close(C).

max_judgments_and_budget_test() ->
    {C, Seg} = chain(),
    Tab = ets:new(reqs, [public]),
    J = table_judge(chain_scores(), -3.0, Tab),
    R = run(C, <<"alpha">>, paper(Seg, J, #{hops => 3, max_judgments => 5})),
    ?assert(maps:get(judgments, maps:get(trace, R)) =< 5),
    ?assertEqual(max_judgments, maps:get(stop, maps:get(trace, R))),
    R2 = run(C, <<"alpha">>, paper(Seg, J, #{hops => 3, budget_ms => -1})),
    ?assertEqual(budget, maps:get(stop, maps:get(trace, R2))),
    ?assertEqual(1, maps:get(cut, maps:get(trace, R2))),
    ?assertEqual(1, length(rounds(R2))),                       %% 只有第 0 轮
    ets:delete(Tab),
    bitcask_sag_memory:close(C).

stop_reasons_test() ->
    {C, Seg} = chain(),
    Tab = ets:new(reqs, [public]),
    J = table_judge(chain_scores(), -3.0, Tab),
    %% f3 没有和别人共享的词：从它出发没有候选
    R = run(C, <<"xray">>, paper(Seg, J, #{hops => 2})),
    ?assertEqual(no_candidate, maps:get(stop, maps:get(trace, R))),
    %% 第 1 轮照记（激活词 + 空候选、没送判），然后停：没候选 ⇒ 不做最终轮
    ?assertMatch([_, #{candidates := [], pool := [], judged := 0}], rounds(R)),
    ?assertEqual(1, maps:get(judgments, maps:get(trace, R))),
    R2 = run(C, <<"nothere">>, paper(Seg, J, #{})),
    ?assertEqual([], ids(R2)),
    ets:delete(Tab),
    bitcask_sag_memory:close(C).

tie_break_first_rank_test() ->
    Seg = bitcask_sag_segment:segmenter(#{}),
    C = bitcask_sag_memory:new(#{segmenter => Seg}),
    %% z9 比 a1 短 ⇒ BM25 名次在前；判分相同时论文按首次检索名次排、紧凑档按 id
    put_docs(C, [{<<"a1">>, <<"alpha x y z">>}, {<<"z9">>, <<"alpha">>}]),
    J = #{name => <<"flat">>, score => fun(_, Ts) -> [1.0 || _ <- Ts] end},
    R = run(C, <<"alpha">>, #{segmenter => Seg, judge => J, tie_break => rrf_first_rank, terms => 0}),
    ?assertEqual([<<"z9">>, <<"a1">>], ids(R)),
    ?assertEqual([<<"a1">>, <<"z9">>], ids(run(C, <<"alpha">>, #{segmenter => Seg, judge => J, terms => 0}))),
    bitcask_sag_memory:close(C).

no_judge_falls_back_to_retrieval_order_test() ->
    {C, Seg} = chain(),
    R = run(C, <<"alpha">>, paper(Seg, undefined, #{hops => 2})),
    ?assert(lists:member(<<"d2">>, ids(R))),                   %% 没打分器照样按检索序选种子、扩展
    ?assert(lists:all(fun(H) -> maps:get(judged, H) =:= false end, maps:get(hits, R))),
    Boom = #{name => <<"boom">>, score => fun(_, _) -> error(down) end},
    R2 = run(C, <<"alpha">>, paper(Seg, Boom, #{hops => 2})),
    ?assert(lists:member(<<"d2">>, ids(R2))),
    ?assertEqual(0, maps:get(judgments, maps:get(trace, R2))),
    bitcask_sag_memory:close(C).

stale_restart_in_rounds_test() ->
    {C, Seg} = chain(),
    Once = atomics:new(1, []),
    J = #{name => <<"w">>,
          score => fun(_, Ts) ->
                           case atomics:compare_exchange(Once, 1, 0, 1) of
                               ok -> ?C:put_units(C, <<"n">>, [#{id => <<"n">>, body => <<"zzz">>}],
                                                  integer_to_binary(erlang:unique_integer()));
                               _ -> ok
                           end,
                           [0.0 || _ <- Ts]
                   end},
    R = run(C, <<"alpha">>, paper(Seg, J, #{hops => 2})),
    ?assertEqual(1, maps:get(restarts, maps:get(trace, R))),
    atomics:put(Once, 1, 0),
    ?assertMatch({error, {stale, _, _}}, bitcask_sag:run(C, <<"alpha">>, paper(Seg, J, #{hops => 2, on_stale => abort}))),
    bitcask_sag_memory:close(C).

%% ===================================================================
%% 预设、判据、并发
%% ===================================================================

presets_test() ->
    ?assertEqual(bitcask_sag:defaults(), bitcask_sag:compact_defaults()),
    P = bitcask_sag:paper_defaults(),
    ?assertEqual({100, 100, 10, 20, 5, 2, 100}, {maps:get(pool, P), maps:get(judge2, P), maps:get(seeds, P), maps:get(terms, P),
                                                 maps:get(protect, P), maps:get(hops, P), maps:get(k, P)}),
    ?assertEqual({pool, paper, paper, rrf_first_rank, undefined, sum},
                 {maps:get(rescore, P), maps:get(context_mode, P), maps:get(final, P), maps:get(tie_break, P),
                  maps:get(accept_floor, P), maps:get(ctx_mode, P)}),
    T = bitcask_sag:tool_defaults(),
    ?assertEqual({1, 20}, {maps:get(hops, T), maps:get(k, T)}),
    %% 墙钟预算：缺省值随预设，调用时可覆盖
    ?assertEqual({20000, infinity, 60000}, {maps:get(budget_ms, bitcask_sag:compact_defaults()), maps:get(budget_ms, P),
                                            maps:get(budget_ms, T)}),
    ?assertNotEqual(nomatch, binary:match(bitcask_sag:paper_criterion(en), <<"necessary evidence in a fully supported answer chain">>)),
    ?assertNotEqual(nomatch, binary:match(bitcask_sag:paper_criterion(zh), <<"必要证据"/utf8>>)).

with_concurrency_test() ->
    Live = counters:new(2, []),                                %% 1 = 在途，2 = 峰值
    Score = fun(_, Ts) ->
                    counters:add(Live, 1, 1),
                    Now = counters:get(Live, 1),
                    Now > counters:get(Live, 2) andalso counters:put(Live, 2, Now),
                    timer:sleep(30),
                    counters:sub(Live, 1, 1),
                    [float(byte_size(T)) || T <- Ts]
            end,
    J = bitcask_sag_judge:with_batching(#{name => <<"c">>, score => Score}, #{max_batch => 1, concurrency => 4}),
    Texts = [binary:copy(<<"x">>, N) || N <- lists:seq(1, 8)],
    ?assertEqual([float(N) || N <- lists:seq(1, 8)], (maps:get(score, J))(#{question => <<"q">>}, Texts)),   %% 按原序
    ?assert(counters:get(Live, 2) > 1),                        %% 真的并发了
    ?assert(counters:get(Live, 2) =< 4),
    Bad = bitcask_sag_judge:with_concurrency(#{name => <<"b">>, score => fun(_, _) -> throw(nope) end}, 3),
    ?assertThrow(nope, (maps:get(score, Bad))(#{question => <<"q">>}, [<<"a">>])).

%% ===================================================================
%% S2-4：SAG-Wiki oracle 夹具多轮对拍
%%
%% 夹具的打分器是合成的：每篇一个固定概率（evidence 里的 previous_jev_score：d03 0.95、d01 0.8、d08 0.7、d07 0.08、其余 0.01）。
%% 第 0 轮的池子用夹具记下的（pool_fn）——它取决于参考实现的 FTS5 切词（名字不并词、篇长不同），不是本轮要核的；
%% 之后每轮的激活词、候选集合、池子集合、上下文、暂定分、判定次数都由本库的多轮引擎算出来与夹具比。
%% id 补成两位（d01…d23），让按 id 的同分规则与参考实现的 rowid 一致。
%% 缺省切词跑用例 0、1；拉丁连写词（S2-5 keep_connected）下用例 3（激活 en、la haye，有词没新候选 ⇒ 记一轮后停）也对上。
%% 用例 2 不跑：参考实现把 A.H.G. Alston 识别成 a.h 与 g alston 两个名字，是它大写名字正则的伪迹，不照搬。
%% ===================================================================

oracle() ->
    {ok, B} = file:read_file(filename:join([filename:dirname(?FILE), "data", "sag2_v10_oracle.json"])),
    json:decode(B).

did(N) -> iolist_to_binary(io_lib:format("d~2..0B", [N])).

oracle_probs() -> #{did(3) => 0.95, did(1) => 0.8, did(8) => 0.7, did(7) => 0.08}.

oracle_multi_round_test_() -> oracle_cases(split, [0, 1]).

%% S2-5：拉丁连写词（keep_connected）下用例 0、1、3 对上。
oracle_connected_test_() -> oracle_cases(keep_connected, [0, 1, 3]).

oracle_cases(Latin, CaseIxs) ->
    {timeout, 60,
     fun() ->
             O = oracle(),
             Docs = maps:get(<<"corpus">>, O),
             Names = bitcask_sag_fuse:dedupe(lists:append([bitcask_sag_terms:latin_names(<<(maps:get(<<"title">>, D))/binary, ". ",
                                                                                             (maps:get(<<"text">>, D))/binary>>)
                                                            || D <- Docs])),
             Seg = bitcask_sag_segment:segmenter(#{names => Names, latin => Latin}),
             C = bitcask_sag_memory:new(#{segmenter => Seg}),
             lists:foreach(fun({I, D}) ->
                                   Id = did(I),
                                   true = ?C:put_units(C, Id, [#{id => Id, title => maps:get(<<"title">>, D),
                                                                 body => maps:get(<<"text">>, D)}], Id)
                           end, lists:zip(lists:seq(1, length(Docs)), Docs)),
             TitleOf = maps:from_list([{maps:get(<<"title">>, D), did(I)} || {I, D} <- lists:zip(lists:seq(1, length(Docs)), Docs)]),
             Probs = oracle_probs(),
             lists:foreach(fun(CaseIx) -> oracle_case(C, Seg, lists:nth(CaseIx + 1, maps:get(<<"cases">>, O)), Probs, TitleOf, CaseIx) end,
                           CaseIxs),
             bitcask_sag_memory:close(C)
     end}.

oracle_case(C, Seg, Case, Probs, TitleOf, CaseIx) ->
    Q = maps:get(<<"query">>, Case),
    Opts = maps:get(<<"options">>, Case),
    Rounds = maps:get(<<"rounds">>, maps:get(<<"result">>, Case)),
    Ids = fun(L) -> lists:sort([did(N) || N <- L]) end,
    Pool0 = [did(N) || N <- maps:get(<<"ids">>, hd(Rounds))],
    Tab = ets:new(reqs, [public]),
    J = #{name => <<"jev-synthetic">>,
          score => fun(Req, Texts) ->
                           ets:insert(Tab, {erlang:unique_integer([monotonic]), Req, Texts}),
                           [bitcask_sag_judge:prob_to_logit(maps:get(id_of_text(T, TitleOf), Probs, 0.01)) || T <- Texts]
                   end},
    B = maps:get(<<"candidate_k">>, Opts),
    R = run(C, Q, maps:merge(bitcask_sag:paper_defaults(),
                              #{segmenter => Seg, judge => J, pool => B, judge1 => B, judge2 => B,
                                seeds => maps:get(<<"seed_k">>, Opts), terms => maps:get(<<"expansion_term_limit">>, Opts),
                                hops => maps:get(<<"max_hops">>, Opts), k => B,
                                pool_fn => fun(_, _) -> [#{id => Id} || Id <- Pool0] end})),
    Mine = rounds(R),
    ?assertEqual({CaseIx, length(Rounds)}, {CaseIx, length(Mine)}),
    lists:foreach(
      fun({Want, Got}) ->
              Rd = maps:get(round, Got),
              ?assertEqual({CaseIx, Rd, terms, maps:get(<<"terms">>, Want)}, {CaseIx, Rd, terms, maps:get(terms, Got)}),
              ?assertEqual({CaseIx, Rd, candidates, Ids(maps:get(<<"ids">>, Want))},
                           {CaseIx, Rd, candidates, lists:sort(maps:get(candidates, Got))})
      end, lists:zip(Rounds, Mine)),
    %% 每个请求（= 每轮池子）的候选集合与夹具的 Jev 请求一致
    WantPools = [lists:sort([did(binary_to_integer(K)) || <<"candidate_", K/binary>> <- maps:keys(maps:get(<<"questions">>, Rq))])
                 || Rq <- maps:get(<<"requests">>, Case)],
    ?assertEqual({CaseIx, WantPools}, {CaseIx, [lists:sort(maps:get(pool, Rd)) || Rd <- Mine, maps:get(pool, Rd) =/= []]}),
    ?assertEqual({CaseIx, maps:get(<<"judgments">>, maps:get(<<"result">>, Case))},
                 {CaseIx, maps:get(judgments, maps:get(trace, R))}),
    %% 最终轮的上下文：上一轮排名的标题与暂定分（概率）与夹具逐条一致（早停的用例没有最终轮）
    case maps:get(final, lists:last(Mine)) of
        true ->
            Last = lists:last(maps:get(<<"requests">>, Case)),
            Evidence = maps:get(<<"previously_retrieved_evidence">>, json:decode(maps:get(<<"state">>, Last))),
            WantCtx = [{maps:get(TT, TitleOf), maps:get(<<"previous_jev_score">>, E)} || #{<<"title">> := TT} = E <- Evidence],
            FinalReq = lists:last(reqs(Tab)),
            GotCtx = lists:zip(maps:get(context_ids, FinalReq),
                               [round(bitcask_sag_judge:sigmoid(S) * 100) / 100 || S <- maps:get(prior_scores, FinalReq)]),
            ?assertEqual({CaseIx, WantCtx}, {CaseIx, GotCtx});
        false -> ?assertEqual({CaseIx, 1}, {CaseIx, length(maps:get(<<"requests">>, Case))})
    end,
    %% 第 1 轮上下文：夹具 = 累积种子 + 交织序第 1 个新候选；用例 0 的交织序与参考实现一致，逐条比
    case CaseIx of
        0 ->
            Rq1 = lists:nth(2, maps:get(<<"requests">>, Case)),
            Ev1 = maps:get(<<"previously_retrieved_evidence">>, json:decode(maps:get(<<"state">>, Rq1))),
            ?assertEqual([maps:get(TT, TitleOf) || #{<<"title">> := TT} <- Ev1], maps:get(context_ids, lists:nth(2, reqs(Tab))));
        _ -> ok
    end,
    ets:delete(Tab).

%% 送判文字 = 标题 \n 正文；按标题认篇。
id_of_text(T, TitleOf) ->
    [Title | _] = binary:split(T, <<"\n">>),
    maps:get(Title, TitleOf).

%% ===================================================================
%% S2-6～S2-8 在内存参考后端上：短语口径、df_field、标题能力
%% ===================================================================

memory_phrase_and_titles_test() ->
    Seg = bitcask_sag_segment:segmenter(#{names => [<<"alice paul">>]}),
    C = bitcask_sag_memory:new(#{segmenter => Seg, name_mode => phrase, df_field => body}),
    ?assert(?C:has_capability(C, phrase_names)),
    ?C:put_units(C, <<"d">>, [#{id => <<"x">>, title => <<"Alice Paul">>, body => <<"Alice Paul met Bob">>},
                              #{id => <<"y">>, body => <<"paul and alice">>},
                              #{id => <<"z">>, title => <<"alice">>, body => <<"bob">>}], <<"h">>),
    ?assertEqual([<<"x">>], [maps:get(id, H) || H <- ?C:search(C, #{must => <<"alice paul">>}, #{})]),
    ?assertEqual(#{n => 3, df => #{<<"alice paul">> => 1, <<"alice">> => 2}}, ?C:term_stats(C, [<<"alice paul">>, <<"alice">>])),
    ?assertEqual([<<"Alice Paul">>], ?C:title_phrases(C, [<<"Alice Paul">>, <<"Bob">>])),
    bitcask_sag_memory:close(C),
    %% 缺省（token、default）：名字整名入索引、df 任一字段（S2 之前的行为）
    C2 = bitcask_sag_memory:new(#{segmenter => Seg}),
    ?assertNot(?C:has_capability(C2, phrase_names)),
    ?C:put_units(C2, <<"d">>, [#{id => <<"x">>, body => <<"Alice Paul met Bob">>}, #{id => <<"z">>, title => <<"alice">>, body => <<"bob">>}], <<"h">>),
    ?assertEqual(#{n => 2, df => #{<<"alice paul">> => 1, <<"alice">> => 1}}, ?C:term_stats(C2, [<<"alice paul">>, <<"alice">>])),
    bitcask_sag_memory:close(C2).

memory_accent_alias_test() ->
    C = bitcask_sag_memory:new(#{name_mode => phrase}),
    ?C:put_units(C, <<"d">>, [#{id => <<"a">>, title => u("René Descartes"), body => u("René Descartes was born")}], <<"h">>),
    ?assertEqual(#{<<"rene descartes">> => u("rené descartes")}, ?C:name_aliases(C, [<<"rene descartes">>])),
    ?assertEqual(#{}, ?C:name_aliases(C, [u("rené descartes")])),            %% 自己有命中 ⇒ 不改
    bitcask_sag_memory:close(C).

u(S) -> unicode:characters_to_binary(S).

%% budget_ms = infinity（论文档缺省）：慢打分器也跑完全部轮次；显式给小预算 ⇒ 第一轮后截断。
budget_infinity_runs_all_rounds_test() ->
    {C, Seg} = chain(),
    Tab = ets:new(reqs, [public]),
    J0 = table_judge(chain_scores(), -3.0, Tab),
    Slow = J0#{score => fun(Req, Ts) -> timer:sleep(30), (maps:get(score, J0))(Req, Ts) end},
    R = run(C, <<"alpha">>, paper(Seg, Slow, #{hops => 2})),
    ?assertEqual(false, maps:get(cut, maps:get(trace, R))),
    ?assertNotEqual(budget, maps:get(stop, maps:get(trace, R))),
    ?assert(length(rounds(R)) >= 2),
    R2 = run(C, <<"alpha">>, paper(Seg, Slow, #{hops => 2, budget_ms => 10})),
    ?assertEqual(budget, maps:get(stop, maps:get(trace, R2))),
    ?assertEqual(1, length(rounds(R2))),
    ets:delete(Tab),
    bitcask_sag_memory:close(C).
