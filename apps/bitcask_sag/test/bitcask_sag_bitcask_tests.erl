%% -------------------------------------------------------------------
%% bitcask_sag_bitcask_tests：bitcask 后端（bitcask_sag_bitcask）—— 共享的协议判据 + 本后端自己的判据（编码、重开、版本号、
%% 真实 df、崩溃收尾、布局版本、正文不入库、vid 撞车、只读接入、关闭），外加核心新接口 bitcask:search_bool / checkpoint。
%% 移植自 Keelson clj-sag-bitcask 的 bitcask_test。每个用例一个新临时目录，用完关库、删目录。
%% -------------------------------------------------------------------
-module(bitcask_sag_bitcask_tests).

-include_lib("eunit/include/eunit.hrl").

-define(C, bitcask_sag_corpus).
-define(B, bitcask_sag_bitcask).

u(S) -> unicode:characters_to_binary(S).
ids(Hits) -> [maps:get(id, H) || H <- Hits].
sids(Hits) -> lists:sort(ids(Hits)).

tmp_root() ->
    case os:getenv("TMPDIR") of
        false -> "/tmp";
        "" -> "/tmp";
        T -> T
    end.

new_dir() ->
    D = filename:join(tmp_root(), "bitcask_sag_" ++ os:getpid() ++ "_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(D),
    D.

%% 每个用例：起 bitcask 应用；Fun(Track) 里用 Track(句柄 | {dir, D}) 登记要收拾的东西。
with(Fun) ->
    {ok, _} = application:ensure_all_started(bitcask),
    Tab = ets:new(track, [public, duplicate_bag]),
    Track = fun(X) -> ets:insert(Tab, {erlang:unique_integer([monotonic]), X}), X end,
    try Fun(Track)
    after
        lists:foreach(fun({_, {dir, D}}) -> file:del_dir_r(D);
                         ({_, {raw, H}}) -> catch bitcask:close(H);
                         ({_, C}) -> catch ?B:close(C)
                      end, lists:reverse(lists:sort(ets:tab2list(Tab)))),
        ets:delete(Tab)
    end.

make(Track, Opts) -> make(Track, Track({dir, new_dir()}), Opts).
make(Track, {dir, D}, Opts) ->
    {ok, C} = ?B:open(D, Opts),
    Track(C).

t(Fun) -> {timeout, 120, fun() -> with(Fun) end}.

%% ===================================================================
%% 共享判据
%% ===================================================================

protocol_suite_test_() ->
    t(fun(Track) -> bitcask_sag_protocol_suite:all(fun(Opts) -> make(Track, Opts) end) end).

capabilities_test_() ->
    t(fun(Track) -> ?assertEqual([df, fields, titles], ?C:capabilities(make(Track, #{}))) end).

%% ===================================================================
%% 核心新接口：search_bool / checkpoint
%% ===================================================================

core_bool_and_checkpoint_test_() ->
    t(fun(Track) ->
              D = Track({dir, new_dir()}),
              H = bitcask:open(element(2, D), [read_write, {analyzer, whitespace}]),
              Track({raw, H}),
              ok = bitcask:put(H, <<"a">>, <<"alpha beta">>),
              ok = bitcask:put(H, <<"b">>, <<"alpha">>),
              ok = bitcask:put(H, <<"c">>, <<"beta gamma">>),
              {ok, Hs} = bitcask:search_bool(H, <<"(+beta alpha)">>),
              ?assertEqual([<<"a">>, <<"c">>], [K || {K, _, _} <- Hs]),       %% +beta 定候选，alpha 加分 ⇒ a 在前
              %% libbitcask 14.0.0（S82）起封口前也用全局统计：分与 search_text 相同（13.2.0 时这三篇 c 排在 a 前）
              {ok, Ht} = bitcask:search_text(H, <<"beta alpha">>),
              [?assert(abs(S - element(3, lists:keyfind(K, 1, Ht))) < 1.0e-5) || {K, _, S} <- Hs],
              {ok, Hs2} = bitcask:search_bool(H, <<"alpha -beta">>, 10, undefined),
              ?assertEqual([<<"b">>], [K || {K, _, _} <- Hs2]),
              ok = bitcask:delete(H, <<"b">>),
              ok = bitcask:checkpoint(H),                                      %% building 段封口 ⇒ N / df 归正
              ?assertEqual({ok, #{doc_count => 2, sum_doc_len => 4, df => [1, 2]}},
                           bitcask:term_stats(H, [<<"alpha">>, <<"beta">>])),
              {ok, Hs1} = bitcask:search_bool(H, <<"(+beta alpha)">>),          %% 封口后统计是全局的 ⇒ 排序正确
              ?assertEqual(<<"a">>, element(1, hd(Hs1))),                     %% alpha 加分
              K = bitcask:open(element(2, Track({dir, new_dir()})), [read_write]),
              Track({raw, K}),
              ?assertEqual(ok, bitcask:checkpoint(K)),                         %% 纯 KV 库只落 keydir 快照
              ?assertEqual({error, no_index}, bitcask:search_bool(K, <<"x">>))
      end).

%% libbitcask 14.0.0（S82）：正文相同的文档，五种逐段检索在封口前给出相同的分（13.2.0 时按所在分片段的统计打分，分不同）。
per_segment_searches_score_globally_test_() ->
    t(fun(Track) ->
              D = Track({dir, new_dir()}),
              H = bitcask:open(element(2, D), [read_write, {analyzer, whitespace}]),
              Track({raw, H}),
              [ok = bitcask:put(H, <<"same", (integer_to_binary(I))/binary>>, <<"zeta eta">>) || I <- lists:seq(1, 8)],
              ok = bitcask:put(H, <<"w">>, <<"gamma delta">>),
              lists:foreach(
                fun({Name, Res}) ->
                        {ok, Hits} = Res,
                        Ss = lists:usort([round(S * 1.0e6) || {<<"same", _/binary>>, _, S} <- Hits]),
                        ?assertEqual({Name, 8, 1}, {Name, length([x || {<<"same", _/binary>>, _, _} <- Hits]), length(Ss)})
                end,
                [{bool, bitcask:search_bool(H, <<"eta">>)}, {phrase, bitcask:search_phrase(H, <<"zeta eta">>)},
                 {near, bitcask:search_near(H, <<"zeta eta">>, 1)}, {fuzzy, bitcask:search_fuzzy(H, <<"etx">>, 1)},
                 {wildcard, bitcask:search_wildcard(H, <<"et*">>)}])
      end).

%% ===================================================================
%% 编码
%% ===================================================================

token_encoding_test_() ->
    t(fun(Track) ->
              E = fun bitcask_sag_bitcask_text:encode_token/1,
              ?assertEqual(<<"alpha">>, E(<<"alpha">>)),
              ?assertEqual(u("谢无咎"), E(u("谢无咎"))),
              ?assertEqual(<<"alice_0020paul">>, E(<<"alice paul">>)),
              ?assertEqual(<<"a_005f0020b">>, E(<<"a_0020b">>)),
              ?assertNotEqual(E(<<"a b">>), E(<<"a_0020b">>)),
              ?assertEqual(<<"stra_00dfe">>, E(u("straße"))),
              ?assertEqual(<<"_d840_dc0b">>, E(u([16#2000B]))),                %% 补充平面按 UTF-16 码元（同 Keelson）
              ?assertMatch({match, _}, re:run(E(<<"c++:^(\"x\")">>), <<"^[a-z0-9_]+$">>)),
              %% 带空格的整名、标点、ß 都按切词器的词检得到
              Seg = bitcask_sag_segment:segmenter(#{names => [<<"alice paul">>, <<"c++">>]}),
              C = make(Track, #{segmenter => Seg}),
              ?C:put_units(C, <<"d">>, [#{id => <<"x">>, body => <<"Alice Paul met Bob">>},
                                        #{id => <<"y">>, body => u("alice wrote c++ and straße")},
                                        #{id => <<"z">>, body => <<"paul alone">>}], <<"h">>),
              ?assertEqual([<<"x">>], ids(?C:search(C, #{any => [<<"alice paul">>]}, #{}))),
              ?assertEqual([<<"x">>], ids(?C:search(C, #{must => <<"alice paul">>}, #{}))),
              ?assertEqual([<<"y">>], ids(?C:search(C, #{must => <<"c++">>}, #{}))),
              ?assertEqual([<<"y">>], ids(?C:search(C, #{must => u("straße")}, #{}))),   %% 布尔叶子不过分析器：靠编码一致
              ?assertEqual([<<"y">>], ids(?C:search(C, #{any => [u("straße")]}, #{}))),
              ?assertEqual([<<"y">>], ids(?C:search(C, #{any => [<<"alice">>]}, #{}))),  %% 整名不拆成 alice
              ?assertEqual(#{n => 3, df => #{<<"alice paul">> => 1, <<"paul">> => 1, <<"c++">> => 1, u("straße") => 1}},
                           ?C:term_stats(C, [<<"alice paul">>, <<"paul">>, <<"c++">>, u("straße")]))
      end).

%% term_stats 查的词 == 入库的词：用库自己的分析器（bitcask:analyze/3）核编码过的词原样一个词。
encoded_terms_survive_whitespace_analyzer_test_() ->
    t(fun(Track) ->
              Seg = bitcask_sag_segment:segmenter(#{names => [<<"alice paul">>, u("Ångström Café"), u("谢 无咎"), <<"c++">>]}),
              C = make(Track, #{segmenter => Seg}),
              {?B, #{idx := Idx}} = C,
              Body = u("Alice Paul 和 Ångström Café 在「谢 无咎」家写 c++，ＦＵＬＬ width、straße、İstanbul、ﬁx、①、한국어、カタカナ"),
              ?C:put_units(C, <<"d">>, [#{id => <<"u">>, body => Body}], <<"h">>),
              Toks = bitcask_sag_bitcask_text:tokens(Seg, Body),
              Enc = [bitcask_sag_bitcask_text:encode_token(T) || T <- Toks],
              ?assert(lists:member(<<"alice paul">>, Toks)),
              ?assert(lists:member(u("谢 无咎"), Toks)),
              Terms = fun(Text, Side) -> {ok, #{tokens := Ts}} = bitcask:analyze(Idx, Text, Side), [T || {T, _, _, _, _} <- Ts] end,
              [begin ?assertEqual([X], Terms(X, index)), ?assertEqual([X], Terms(X, query)) end || X <- Enc],
              ?assertEqual(Enc, Terms(bitcask_sag_bitcask_text:field_text(Toks), index)),
              ?assertEqual(Enc, Terms(string:uppercase(bitcask_sag_bitcask_text:field_text(Toks)), index)),
              #{n := 1, df := Df} = ?C:term_stats(C, Toks),
              ?assert(lists:all(fun(T) -> maps:get(T, Df) =:= 1 end, Toks)),
              [?assertEqual([<<"u">>], ids(?C:search(C, #{must => T}, #{}))) || T <- Toks],
              %% 未编码的原词查不到（证明查的是编码后的词）
              ?assertMatch({ok, #{df := [0, 0]}}, bitcask:term_stats(Idx, undefined, [<<"alice paul">>, u("ångström café")]))
      end).

%% ===================================================================
%% 重开
%% ===================================================================

reopen_persists_test_() ->
    t(fun(Track) ->
              D = Track({dir, new_dir()}),
              {ok, C} = ?B:open(element(2, D), #{}),
              ?C:put_units(C, <<"d1">>, [#{id => <<"u1">>, title => <<"T">>, body => <<"alpha beta">>,
                                           meta => #{k => [1, 2], s => {x}}, hash => <<"x1">>}], <<"h1">>),
              ?C:put_units(C, <<"d2">>, [#{id => <<"u2">>, body => <<"beta gamma">>}], <<"h2">>),
              ?C:put_edges(C, [{<<"u1">>, <<"REL">>, <<"u2">>, #{label => u("师徒"), w => 0.5}}]),
              V = ?C:version(C),
              ?assertEqual(3, V),
              ok = ?B:close(C),
              ok = ?B:close(C),                                                  %% 幂等
              C2 = make(Track, D, #{}),
              ?assertEqual(V, ?C:version(C2)),                                   %% 版本号重开不丢
              ?assertEqual(<<"h1">>, ?C:doc_hash(C2, <<"d1">>)),
              ?assertNot(?C:put_units(C2, <<"d1">>, [#{id => <<"u1">>, body => <<"zzz">>}], <<"h1">>)),
              ?assertEqual(V, ?C:version(C2)),
              ?assertEqual(#{id => <<"u1">>, doc => <<"d1">>, title => <<"T">>, body => <<"alpha beta">>,
                             meta => #{k => [1, 2], s => {x}}, hash => <<"x1">>},
                           maps:get(<<"u1">>, ?C:fetch(C2, [<<"u1">>]))),
              ?assertEqual([<<"u1">>, <<"u2">>], sids(?C:search(C2, #{any => [<<"beta">>]}, #{}))),
              ?assertEqual([<<"u2">>], ids(?C:search(C2, #{must => <<"beta">>, any => [<<"gamma">>]}, #{k => 1}))),
              ?assertEqual(#{n => 2, df => #{<<"beta">> => 2, <<"alpha">> => 1}}, ?C:term_stats(C2, [<<"beta">>, <<"alpha">>])),
              ?assertEqual([#{from => <<"u1">>, id => <<"u2">>, etype => <<"REL">>, dir => out, props => #{label => u("师徒"), w => 0.5}}],
                           ?C:neighbors(C2, [<<"u1">>], #{direction => out})),
              ?assertEqual([#{from => <<"u2">>, id => <<"u1">>, etype => <<"REL">>, dir => in, props => #{label => u("师徒"), w => 0.5}}],
                           ?C:neighbors(C2, [<<"u2">>], #{})),                   %% 入边的属性回出边那一侧取
              ?C:put_units(C2, <<"d3">>, [#{id => <<"u3">>, body => <<"delta">>}], <<"h3">>),
              ?assertEqual(V + 1, ?C:version(C2))
      end).

%% ===================================================================
%% 真实 df 与删除
%% ===================================================================

stats_exact_for_building_and_dead_segments_test_() ->
    t(fun(Track) ->
              C = make(Track, #{}),
              St = fun() -> ?C:term_stats(C, [<<"alpha">>, <<"beta">>, <<"gamma">>]) end,
              ?C:put_units(C, <<"d1">>, [#{id => <<"u1">>, body => <<"alpha beta">>}, #{id => <<"u2">>, body => <<"gamma">>}], <<"1">>),
              ?C:put_units(C, <<"d2">>, [#{id => <<"v1">>, body => <<"alpha">>}], <<"1">>),
              ?assertEqual(#{n => 3, df => #{<<"alpha">> => 2, <<"beta">> => 1, <<"gamma">> => 1}}, St()),
              ?C:put_units(C, <<"d1">>, [#{id => <<"u1">>, body => <<"beta">>}], <<"2">>),   %% 盖 u1、删 u2：都在 building 段
              ?assertEqual(#{n => 2, df => #{<<"alpha">> => 1, <<"beta">> => 1, <<"gamma">> => 0}}, St()),
              ?C:put_units(C, <<"d3">>, [#{id => <<"w1">>, body => <<"gamma">>}], <<"1">>),
              ?C:remove_doc(C, <<"d3">>),                                      %% w1 独占 building 段 ⇒ 封口后无活文档
              ?assertEqual(#{n => 2, df => #{<<"alpha">> => 1, <<"beta">> => 1, <<"gamma">> => 0}}, St()),
              %% 已知的高估：删的单元在较老的封口段里、该段死不到一半 ⇒ 到段合并前一直算着
              ?C:remove_doc(C, <<"d2">>),
              ?assertEqual([<<"u1">>], ids(?C:search(C, #{any => [<<"alpha">>, <<"beta">>]}, #{}))),   %% 检索不受影响
              #{n := N, df := Df} = St(),
              ?assert(N >= 1 andalso N =< 2),
              ?assertEqual(N - 1, maps:get(<<"alpha">>, Df))
      end).

%% 检索结果逐步与内存参考后端相同；df / N 只可能高估。
search_matches_memory_test_() ->
    t(fun(Track) ->
              Seg = bitcask_sag_segment:segmenter(#{names => [u("林舟")]}),
              C = make(Track, #{segmenter => Seg}),
              M = bitcask_sag_memory:new(#{segmenter => Seg}),
              Vocab = [u("林舟"), u("拜师"), <<"alpha">>, <<"beta">>, <<"gamma">>, <<"delta">>, <<"epsilon">>, <<"only">>, <<"nothere">>],
              Ops = [{put, <<"a">>, [#{id => <<"a1">>, title => u("林舟 拜师"), body => <<"alpha beta beta">>},
                                     #{id => <<"a2">>, heading => <<"gamma">>, body => <<"alpha">>}], <<"1">>},
                     {put, <<"b">>, [#{id => <<"b1">>, body => u("beta delta 林舟")}], <<"1">>},
                     {put, <<"a">>, [#{id => <<"a1">>, body => <<"alpha only">>}, #{id => <<"a3">>, body => <<"epsilon beta">>}], <<"2">>},
                     {put, <<"c">>, [#{id => <<"c1">>, title => <<"gamma gamma">>, body => <<"delta">>}], <<"1">>},
                     {remove, <<"b">>},
                     {put, <<"a">>, [#{id => <<"a1">>, body => <<"alpha only">>}, #{id => <<"a3">>, body => <<"epsilon beta">>}], <<"2">>},
                     {put, <<"b">>, [#{id => <<"b9">>, body => u("林舟 epsilon")}], <<"x">>},
                     {remove, <<"zz">>},
                     {put, <<"c">>, [], <<"2">>}],
              lists:foreach(
                fun(Op) ->
                        case Op of
                            {put, D, Us, H} -> ?assertEqual(?C:put_units(M, D, Us, H), ?C:put_units(C, D, Us, H));
                            {remove, D} -> ?assertEqual(?C:remove_doc(M, D), ?C:remove_doc(C, D))
                        end,
                        #{n := Nm, df := Dm} = ?C:term_stats(M, Vocab),
                        #{n := Nc, df := Dc} = ?C:term_stats(C, Vocab),
                        ?assert(Nm =< Nc),
                        [?assert(maps:get(T, Dm) =< maps:get(T, Dc)) || T <- Vocab],
                        [begin
                             ?assertEqual(sids(?C:search(M, #{any => [T]}, #{k => 100})), sids(?C:search(C, #{any => [T]}, #{k => 100}))),
                             ?assertEqual(sids(?C:search(M, #{must => T, any => [<<"alpha">>]}, #{k => 100})),
                                          sids(?C:search(C, #{must => T, any => [<<"alpha">>]}, #{k => 100})))
                         end || T <- Vocab]
                end, Ops),
              ?assertEqual(7, ?C:version(C)),                                   %% 每次真改动 +1
              bitcask_sag_memory:close(M)
      end).

%% ===================================================================
%% 崩溃收尾
%% ===================================================================

crash_between_phases_leaves_no_orphans_test_() ->
    t(fun(Track) ->
              lists:foreach(
                fun(Phase) ->
                        D = Track({dir, new_dir()}),
                        Armed = atomics:new(1, []),
                        Hook = fun(P) -> case P =:= Phase andalso atomics:get(Armed, 1) =:= 1 of
                                             true -> error({boom, P});
                                             false -> ok
                                         end end,
                        {ok, C} = ?B:open(element(2, D), #{crash_hook => Hook}),
                        ?C:put_units(C, <<"d">>, [#{id => <<"old">>, body => <<"alpha">>}], <<"h1">>),
                        atomics:put(Armed, 1, 1),
                        ?assertError({boom, Phase}, ?C:put_units(C, <<"d">>, [#{id => <<"mid">>, body => <<"alpha beta">>}], <<"h2">>)),
                        ok = ?B:close(C),
                        C2 = make(Track, D, #{}),
                        ?assertEqual(<<"h1">>, ?C:doc_hash(C2, <<"d">>)),         %% 登记表还是旧 hash ⇒ 宿主会重写
                        Want = case Phase of
                                   staged -> #{n => 1, df => #{<<"alpha">> => 1, <<"beta">> => 0}};
                                   indexed -> #{n => 1, df => #{<<"alpha">> => 1, <<"beta">> => 1}}
                               end,
                        ?assertEqual(Want, ?C:term_stats(C2, [<<"alpha">>, <<"beta">>])),
                        ?assert(?C:put_units(C2, <<"d">>, [#{id => <<"new">>, body => <<"alpha gamma">>}], <<"h3">>)),
                        ?assertEqual([<<"new">>], ids(?C:search(C2, #{any => [<<"alpha">>, <<"beta">>]}, #{k => 10}))),
                        ?assertEqual(#{}, ?C:fetch(C2, [<<"mid">>, <<"old">>])),
                        ?assertEqual(#{n => 1, df => #{<<"alpha">> => 1, <<"beta">> => 0, <<"gamma">> => 1}},
                                     ?C:term_stats(C2, [<<"alpha">>, <<"beta">>, <<"gamma">>]))
                end, [staged, indexed])
      end).

crash_then_remove_doc_test_() ->
    t(fun(Track) ->
              Hook = fun(indexed) -> error(boom); (_) -> ok end,
              C0 = make(Track, #{}),
              ?C:put_units(C0, <<"d">>, [#{id => <<"old">>, body => <<"alpha">>}], <<"h1">>),
              D = ?B:directory(C0),
              ok = ?B:close(C0),
              {ok, C} = ?B:open(D, #{crash_hook => Hook}),
              Track(C),
              ?assertError(boom, ?C:put_units(C, <<"d">>, [#{id => <<"mid">>, body => <<"alpha">>}], <<"h2">>)),
              ok = ?B:close(C),
              C2 = make(Track, {dir, D}, #{}),
              ?assert(?C:remove_doc(C2, <<"d">>)),
              ?assertEqual([], ?C:search(C2, #{any => [<<"alpha">>]}, #{})),
              ?assertEqual(#{n => 0, df => #{<<"alpha">> => 0}}, ?C:term_stats(C2, [<<"alpha">>]))
      end).

%% ===================================================================
%% 布局版本 / 正文不入库
%% ===================================================================

schema_mismatch_test_() ->
    t(fun(Track) ->
              {dir, D} = Track({dir, new_dir()}),
              ok = filelib:ensure_path(filename:join(D, "sag.graph")),
              K = bitcask:open(filename:join(D, "sag.graph"), [read_write]),
              ok = bitcask:put(K, <<"sag/schema">>, <<"2">>),                     %% Keelson 的布局
              ok = bitcask:close(K),
              ?assertMatch({error, {schema_mismatch, <<"2">>}}, ?B:open(D, #{})),
              C = make(Track, #{}),
              ?C:put_units(C, <<"d">>, [#{id => <<"u">>, body => <<"alpha">>}], <<"h">>),
              {?B, #{kv := Kv}} = C,
              ?assertEqual({ok, ?B:schema()}, bitcask:get(Kv, <<"sag/schema">>))
      end).

body_not_stored_test_() ->
    t(fun(Track) ->
              Store = #{<<"u1">> => <<"alpha beta">>},
              C = make(Track, #{store_body => false, text_fn => fun(#{id := Id}) -> maps:get(Id, Store, undefined) end}),
              ?C:put_units(C, <<"d">>, [#{id => <<"u1">>, body => <<"alpha beta">>, hash => <<"1">>},
                                        #{id => <<"u2">>, body => <<"alpha">>}], <<"h">>),
              ?assertEqual([<<"u1">>, <<"u2">>], sids(?C:search(C, #{any => [<<"alpha">>]}, #{}))),   %% 正文照样进索引
              ?assertEqual(#{<<"u1">> => #{id => <<"u1">>, doc => <<"d">>, body => <<"alpha beta">>, hash => <<"1">>}},
                           ?C:fetch(C, [<<"u1">>, <<"u2">>]))                    %% text_fn 回 undefined ⇒ 当没有
      end).

%% ===================================================================
%% 图
%% ===================================================================

graph_collision_is_absent_test_() ->
    t(fun(Track) ->
              %% a 与 b 撞同一个 vid
              C = make(Track, #{vid_fn => fun(<<"a">>) -> 42; (<<"b">>) -> 42;
                                             (<<"p">>) -> 77; (<<"q">>) -> 77; (Id) -> ?B:vid(Id) end}),
              ?assert(?C:put_edges(C, [{<<"a">>, <<"R">>, <<"x">>, undefined}])),
              V = ?C:version(C),
              ?assertNot(?C:put_edges(C, [{<<"b">>, <<"R">>, <<"y">>, undefined}])),   %% b 撞了 a ⇒ 整条跳过
              ?assertEqual(V, ?C:version(C)),                                          %% 什么都没写 ⇒ 版本号不变
              ?assertEqual([], ?C:neighbors(C, [<<"b">>], #{})),
              ?assertEqual([], ?C:neighbors(C, [<<"y">>], #{})),
              ?assertEqual([{<<"x">>, out}], [{maps:get(id, E), maps:get(dir, E)} || E <- ?C:neighbors(C, [<<"a">>], #{})]),
              %% 同一批里两个新 id 撞同一个 vid：先到的算数
              ?C:put_edges(C, [{<<"p">>, <<"R">>, <<"z">>, undefined}, {<<"q">>, <<"R">>, <<"z">>, undefined}]),
              ?assertEqual([{<<"p">>, in}], [{maps:get(id, E), maps:get(dir, E)} || E <- ?C:neighbors(C, [<<"z">>], #{})]),
              %% remove 也不碰撞了的点
              ?assertNot(?C:remove_node_edges(C, <<"b">>)),
              ?assertNot(?C:remove_edges(C, [{<<"b">>, <<"R">>, <<"x">>}]))
      end).

graph_misc_test_() ->
    t(fun(Track) ->
              C = make(Track, #{}),
              ?C:put_edges(C, [{<<"s">>, <<"B">>, <<"t2">>, undefined}, {<<"s">>, <<"A">>, <<"t9">>, undefined},
                               {<<"s">>, <<"A">>, <<"t1">>, #{}}, {<<"s">>, <<"A">>, <<"t1">>, #{last => true}},
                               {<<"k">>, <<"A">>, <<"s">>, undefined}]),
              ?assertEqual([{<<"A">>, <<"t1">>, out, #{last => true}}, {<<"A">>, <<"t9">>, out, undefined},
                            {<<"B">>, <<"t2">>, out, undefined}, {<<"A">>, <<"k">>, in, undefined}],
                           [{maps:get(etype, E), maps:get(id, E), maps:get(dir, E), maps:get(props, E)}
                            || E <- ?C:neighbors(C, [<<"s">>], #{})]),          %% 同批同边后写赢；序 = 出 (etype,id) 再入
              ?assertEqual([<<"t1">>, <<"t9">>], ids(?C:neighbors(C, [<<"s">>], #{etypes => [<<"A">>], direction => out}))),
              ?assertEqual([], ?C:neighbors(C, [<<"s">>], #{etypes => [<<"NOPE">>]})),
              ?assertEqual(2, length(?C:neighbors(C, [<<"s">>], #{limit => 2}))),
              ?assertEqual([], ?C:neighbors(C, [<<"nobody">>], #{})),
              %% 大批写（很多点、一个热门点）
              ?C:put_edges(C, [{<<"hub">>, <<"M">>, <<"n", (integer_to_binary(I))/binary>>, #{i => I}} || I <- lists:seq(0, 1999)]),
              ?assertEqual(2000, length(?C:neighbors(C, [<<"hub">>], #{direction => out}))),
              ?assertEqual(#{i => 7}, maps:get(props, hd(?C:neighbors(C, [<<"n7">>], #{}))))
      end).

%% ===================================================================
%% 只读接入
%% ===================================================================

host_put(Idx, Key, Text, Fields, Meta) ->
    ok = bitcask:put(Idx, Key, #{text => Text, fields => Fields, meta => bitcask:encode_meta(Meta)}).

attach_read_only_test_() ->
    t(fun(Track) ->
              {dir, D} = Track({dir, new_dir()}),
              Idx = bitcask:open(filename:join(D, "host.idx"), [read_write, {analyzer, ngram}]),
              Track({raw, Idx}),
              G = graphdb:open(filename:join(D, "host.graph"), [read_write]),
              Track({raw, G}),
              host_put(Idx, <<"chk:c1">>, u("林舟拜陈伯为师，学剑三年"), #{<<"title">> => u("拜师")}, #{<<"doc">> => <<"f1">>, <<"hash">> => <<"aa">>}),
              host_put(Idx, <<"chk:c2">>, u("陈伯下山"), #{<<"title">> => u("下山")}, #{<<"doc">> => <<"f2">>}),
              host_put(Idx, <<"chk:c3">>, u("林舟独自练剑"), #{<<"title">> => u("练剑")}, #{<<"doc">> => <<"f2">>}),
              ok = bitcask:put(Idx, <<"other:1">>, u("林舟 林舟 林舟 陈伯")),            %% 宿主库里别的键
              %% 宿主的图：自己的 vid 方案（借后端的图写法造数据）
              HVid = fun(Id) -> ?B:vid(<<"f:", Id/binary>>) end,
              HG = bitcask_sag_bitcask_graph:store(G, #{vid_fn => HVid}),
              1 = bitcask_sag_bitcask_graph:put_edges(HG, [{<<"c1">>, <<"LINKS">>, <<"c2">>, #{relation => u("师徒")}}]),
              Ver = atomics:new(1, []),
              atomics:put(Ver, 1, 5),
              C = ?B:attach(#{index => Idx, prefix => <<"chk:">>, fields => #{title => <<"title">>, body => <<>>},
                              version_fn => fun() -> atomics:get(Ver, 1) end, graph => G, vid_fn => HVid}),
              ?assertEqual([fields], ?C:capabilities(C)),
              ?assertEqual(undefined, ?C:term_stats(C, [u("林舟")])),
              ?assertError(read_only, ?C:put_units(C, <<"d">>, [], <<"h">>)),
              ?assertEqual(5, ?C:version(C)),
              atomics:put(Ver, 1, 6),
              ?assertEqual(6, ?C:version(C)),                                       %% 版本号是宿主给的
              %% any ⇒ 字段检索；别的前缀的键不出现
              Hs = ?C:search(C, #{any => [u("林舟")]}, #{}),
              ?assertEqual([<<"c1">>, <<"c3">>], sids(Hs)),
              ?assertEqual(#{<<"c1">> => <<"f1">>, <<"c3">> => <<"f2">>}, maps:from_list([{maps:get(id, H), maps:get(doc, H)} || H <- Hs])),
              ?assertEqual(<<"c2">>, maps:get(id, hd(?C:search(C, #{any => [u("下山"), u("陈伯")]}, #{})))),   %% 标题加权
              %% must 定候选（短语叶子，宿主库的分析器切）
              ?assertEqual([<<"c1">>, <<"c2">>], sids(?C:search(C, #{must => u("陈伯"), any => [u("林舟")]}, #{}))),
              ?assertEqual(<<"c1">>, maps:get(id, hd(?C:search(C, #{must => u("陈伯"), any => [u("林舟")]}, #{})))),
              ?assertEqual([<<"c3">>], ids(?C:search(C, #{must => u("练剑")}, #{}))),
              ?assertEqual([<<"c3">>], ids(?C:search(C, #{any => [u("林舟")]}, #{exclude => [<<"c1">>]}))),
              ?assertEqual(1, length(?C:search(C, #{any => [u("林舟")]}, #{k => 1}))),
              ?assertEqual([], ?C:search(C, #{any => []}, #{})),
              ?assertEqual(#{<<"c1">> => #{id => <<"c1">>, doc => <<"f1">>, title => u("拜师"), body => u("林舟拜陈伯为师，学剑三年"), hash => <<"aa">>}},
                           ?C:fetch(C, [<<"c1">>, <<"nope">>])),
              %% 图：宿主的 vid 方案
              ?assertEqual([#{from => <<"c1">>, id => <<"c2">>, etype => <<"LINKS">>, dir => out, props => #{relation => u("师徒")}}],
                           ?C:neighbors(C, [<<"c1">>], #{})),
              ?assertEqual([{<<"c1">>, in}], [{maps:get(id, E), maps:get(dir, E)} || E <- ?C:neighbors(C, [<<"c2">>], #{})]),
              %% 流水线能跑在只读接入上（没有 df ⇒ 词典近似）
              {ok, R} = bitcask_sag:run(C, u("林舟"), #{segmenter => bitcask_sag_segment:segmenter(#{names => [u("林舟"), u("陈伯")]})}),
              ?assertEqual([<<"c1">>, <<"c3">>], lists:sort([I || I <- ids(maps:get(hits, R)), lists:member(I, [<<"c1">>, <<"c3">>])])),
              %% 没给图 ⇒ 邻居恒空
              ?assertEqual([], ?C:neighbors(?B:attach(#{index => Idx}), [<<"c1">>], #{}))
      end).

attach_df_ngram_host_test_() ->
    t(fun(Track) ->
              {dir, D} = Track({dir, new_dir()}),
              Idx = bitcask:open(filename:join(D, "host.idx"), [read_write, {analyzer, ngram}]),
              Track({raw, Idx}),
              host_put(Idx, <<"chk:c1">>, u("林舟拜陈伯为师，学剑三年"), #{<<"title">> => u("拜师")}, #{}),
              host_put(Idx, <<"chk:c2">>, u("陈伯下山 Alpha"), #{<<"title">> => u("下山")}, #{}),
              host_put(Idx, <<"chk:c3">>, u("林舟独自练剑 alpha beta"), #{}, #{}),
              ok = bitcask:put(Idx, <<"other:1">>, u("谢无咎")),
              C = ?B:attach(#{index => Idx, prefix => <<"chk:">>, fields => #{title => <<"title">>, body => <<>>}, df => true}),
              ?assertEqual([fields, df], ?C:capabilities(C)),
              #{n := N, df := Df} = ?C:term_stats(C, [u("林舟"), u("陈伯"), u("下山"), <<"alpha">>, <<"ALPHA">>, u("谢无咎"),
                                                      u("林舟拜陈伯"), <<"nothere">>]),
              ?assertEqual(4, N),                                                    %% 含别的前缀的文档
              %% 两字词与拉丁词是一个 ngram 词（大写过宿主分析器折成小写）；三字以上切成多个 gram ⇒ 不给
              ?assertEqual(#{u("林舟") => 2, u("陈伯") => 2, u("下山") => 1, <<"alpha">> => 2, <<"ALPHA">> => 2, <<"nothere">> => 0}, Df),
              {ok, R} = bitcask_sag:run(C, u("林舟"), #{segmenter => bitcask_sag_segment:segmenter(#{names => [u("林舟"), u("陈伯")]})}),
              ?assertEqual([<<"c1">>, <<"c3">>], lists:sort([I || I <- ids(maps:get(hits, R)), lists:member(I, [<<"c1">>, <<"c3">>])])),
              %% 缺省不开 df
              ?assertEqual([], ?C:capabilities(?B:attach(#{index => Idx}))),
              ?assertEqual(undefined, ?C:term_stats(?B:attach(#{index => Idx}), [u("林舟")]))
      end).

%% ===================================================================
%% 关闭 / 进程
%% ===================================================================

closing_test_() ->
    t(fun(Track) ->
              {dir, D} = Track({dir, new_dir()}),
              {ok, C} = ?B:open(D, #{}),
              ?C:put_units(C, <<"d">>, [#{id => <<"u">>, body => <<"alpha">>}], <<"h">>),
              ?assertEqual(D, ?B:directory(C)),
              ok = ?B:close(C),
              ?assertError(badarg, ?C:search(C, #{any => [<<"alpha">>]}, #{})),     %% 关了再用 ⇒ 抛
              %% 关了能重开
              C2 = make(Track, {dir, D}, #{}),
              ?assertEqual([<<"u">>], ids(?C:search(C2, #{any => [<<"alpha">>]}, #{})))
      end).

owner_exit_closes_test_() ->
    t(fun(Track) ->
              {dir, D} = Track({dir, new_dir()}),
              Self = self(),
              {Pid, Ref} = spawn_monitor(fun() -> {ok, C} = ?B:open(D, #{}), Self ! {opened, C}, receive stop -> ok end end),
              C = receive {opened, X} -> X end,
              {?B, #{pid := Owner}} = C,
              ORef = monitor(process, Owner),
              Pid ! stop,
              receive {'DOWN', Ref, _, _, _} -> ok end,
              receive {'DOWN', ORef, _, _, _} -> ok after 5000 -> error(owner_still_alive) end,
              C2 = make(Track, {dir, D}, #{}),                                       %% 文件锁已释放
              ?assertEqual(0, ?C:version(C2))
      end).

%% ===================================================================
%% S2-5～S2-8：切词对拍、df_field、短语口径、标题表与名字修复、布局 erl-2
%% ===================================================================

%% 搜索模式的中文部分与 bitcask 自己的 jieba（同一份词典，两侧都是搜索模式）逐词一致。
search_mode_matches_bitcask_jieba_test_() ->
    t(fun(Track) ->
              case filelib:is_file(filename:join(bitcask_sag_segment:default_dict_dir(), "jieba.dict.utf8")) of
                  false -> ok;
                  true ->
                      {dir, D} = Track({dir, new_dir()}),
                      J = bitcask:open(filename:join(D, "j"), [read_write, {analyzer, jieba}]),
                      Track({raw, J}),
                      S = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:dict(), mode => search}),
                      lists:foreach(
                        fun(Text) ->
                                {ok, #{tokens := Ts}} = bitcask:analyze(J, u(Text), query),
                                ?assertEqual({Text, [T || {T, _, _, _, _} <- Ts]}, {Text, bitcask_sag_segment:segment(S, u(Text))})
                        end, ["中华人民共和国图书馆", "我们在图书馆学习数据库", "上海交通大学的学生"])
              end
      end).

df_field_body_test_() ->
    t(fun(Track) ->
              C = make(Track, #{df_field => body}),
              ?C:put_units(C, <<"d">>, [#{id => <<"a">>, title => <<"alpha">>, body => <<"beta">>},
                                        #{id => <<"b">>, body => <<"alpha beta">>}], <<"h">>),
              ?assertEqual(#{n => 2, df => #{<<"alpha">> => 1, <<"beta">> => 2}}, ?C:term_stats(C, [<<"alpha">>, <<"beta">>])),
              C2 = make(Track, #{}),
              ?C:put_units(C2, <<"d">>, [#{id => <<"a">>, title => <<"alpha">>, body => <<"beta">>},
                                         #{id => <<"b">>, body => <<"alpha beta">>}], <<"h">>),
              ?assertEqual(#{n => 2, df => #{<<"alpha">> => 2, <<"beta">> => 2}}, ?C:term_stats(C2, [<<"alpha">>, <<"beta">>]))
      end).

phrase_mode_test_() ->
    t(fun(Track) ->
              Seg = bitcask_sag_segment:segmenter(#{names => [<<"alice paul">>, u("林舟")]}),
              C = make(Track, #{segmenter => Seg, name_mode => phrase}),
              ?assert(?C:has_capability(C, phrase_names)),
              ?C:put_units(C, <<"d">>, [#{id => <<"x">>, body => <<"Alice Paul met Bob">>},
                                        #{id => <<"y">>, body => <<"paul and alice">>},
                                        #{id => <<"z">>, body => u("林舟拜陈伯为师")}], <<"h">>),
              %% 名字的词单独入索引：单词能查到两篇；整名按短语只命中连续出现的那篇
              ?assertEqual([<<"x">>, <<"y">>], sids(?C:search(C, #{any => [<<"alice">>]}, #{}))),
              ?assertEqual([<<"x">>], ids(?C:search(C, #{must => <<"alice paul">>}, #{}))),
              ?assertEqual([<<"x">>], ids(?C:search(C, #{any => [<<"alice paul">>]}, #{}))),
              ?assertEqual([<<"x">>], ids(?C:search(C, #{must => <<"alice paul">>, any => [<<"bob">>]}, #{}))),
              ?assertEqual([<<"z">>], ids(?C:search(C, #{must => u("林舟")}, #{}))),
              ?assertEqual(#{n => 3, df => #{<<"alice paul">> => 1, <<"alice">> => 2, u("林舟") => 1}},
                           ?C:term_stats(C, [<<"alice paul">>, <<"alice">>, u("林舟")])),
              %% 两种口径的目录不能互开
              D = ?B:directory(C),
              ok = ?B:close(C),
              ?assertMatch({error, {segmenter_mismatch, #{name_mode := phrase}, #{name_mode := token}}}, ?B:open(D, #{segmenter => Seg}))
      end).

layout_and_fingerprint_test_() ->
    t(fun(Track) ->
              {dir, D} = Track({dir, new_dir()}),
              {ok, C} = ?B:open(D, #{segmenter => bitcask_sag_segment:segmenter(#{names => [<<"a b">>]})}),
              {?B, #{kv := Kv}} = C,
              ?assertEqual({ok, <<"erl-2">>}, bitcask:get(Kv, <<"sag/schema">>)),
              ok = ?B:close(C),
              %% 名字表变了不算（宿主管理）；切词模式变了 ⇒ 拒开；allow_segmenter_change ⇒ 覆盖
              C2 = make(Track, {dir, D}, #{segmenter => bitcask_sag_segment:segmenter(#{names => [<<"c d">>]})}),
              ok = ?B:close(C2),
              Search = bitcask_sag_segment:segmenter(#{mode => search, latin => keep_connected}),
              ?assertMatch({error, {segmenter_mismatch, _, _}}, ?B:open(D, #{segmenter => Search})),
              C3 = make(Track, {dir, D}, #{segmenter => Search, allow_segmenter_change => true}),
              ok = ?B:close(C3),
              _ = make(Track, {dir, D}, #{segmenter => Search})
      end).

titles_maintenance_test_() ->
    t(fun(Track) ->
              C = make(Track, #{name_mode => phrase}),
              ?C:put_units(C, <<"d1">>, [#{id => <<"a">>, title => u("René Descartes"), body => u("René Descartes was born in La Haye")},
                                         #{id => <<"b">>, title => <<"La Haye">>, body => <<"La Haye is a town">>}], <<"1">>),
              ?C:put_units(C, <<"d2">>, [#{id => <<"c">>, title => <<"La Haye">>, body => <<"Another La Haye page">>}], <<"1">>),
              %% 回的是传进来的写法（流水线拿它与自己的子短语比）
              ?assertEqual([u("René  Descartes"), <<"La Haye">>], ?C:title_phrases(C, [u("René  Descartes"), <<"La Haye">>, <<"Paris">>])),
              %% 去重音别名：rene descartes 没有词面命中，标题 René Descartes 有
              ?assertEqual(#{<<"rene descartes">> => u("rené descartes")}, ?C:name_aliases(C, [<<"rene descartes">>, <<"la haye">>])),
              %% 换标题 / 删 doc 后计数跟着变（La Haye 还剩 d2 的一篇）
              ?C:put_units(C, <<"d1">>, [#{id => <<"a">>, title => <<"Descartes">>, body => <<"Descartes">>}], <<"2">>),
              ?assertEqual([<<"la haye">>], ?C:title_phrases(C, [u("rené descartes"), <<"la haye">>])),
              ?C:remove_doc(C, <<"d2">>),
              ?assertEqual([], ?C:title_phrases(C, [<<"la haye">>])),
              ?assertEqual([<<"Descartes">>], ?C:title_phrases(C, [<<"Descartes">>])),
              %% 重开不丢
              D = ?B:directory(C),
              ok = ?B:close(C),
              C2 = make(Track, {dir, D}, #{name_mode => phrase}),
              ?assertEqual([<<"descartes">>], ?C:title_phrases(C2, [<<"descartes">>]))
      end).

upgrade_from_erl1_test_() ->
    t(fun(Track) ->
              {dir, D} = Track({dir, new_dir()}),
              {ok, C} = ?B:open(D, #{}),
              ?C:put_units(C, <<"d1">>, [#{id => <<"a">>, title => <<"Alpha Title">>, body => <<"alpha">>}], <<"1">>),
              ok = ?B:close(C),
              %% 退回 erl-1 的样子：没有 sag/seg、没有标题表、登记表里没有 titles
              K = bitcask:open(filename:join(D, "sag.graph"), [read_write]),
              {ok, RegB} = bitcask:get(K, <<"d/d1">>),
              Reg = binary_to_term(RegB),
              ok = bitcask:put_batch_atomic(K, [{put, <<"sag/schema">>, <<"erl-1">>}, {remove, <<"sag/seg">>},
                                                {remove, <<"tt/alpha title">>}, {remove, <<"ta/alpha title">>},
                                                {put, <<"d/d1">>, term_to_binary(maps:remove(titles, Reg))}]),
              ok = bitcask:close(K),
              C2 = make(Track, {dir, D}, #{}),
              {?B, #{kv := Kv}} = C2,
              ?assertEqual({ok, <<"erl-2">>}, bitcask:get(Kv, <<"sag/schema">>)),
              ?assertEqual([<<"Alpha Title">>], ?C:title_phrases(C2, [<<"Alpha Title">>])),
              ?assertMatch(#{titles := [<<"alpha title">>]}, binary_to_term(element(2, bitcask:get(Kv, <<"d/d1">>))))
      end).

%% 论文档跑在短语口径的 bitcask 后端上：问题里的 Rene Descartes 经去重音别名并进初召，种子里的大写名字 La Haye 当桥接词把第二跳拉进来。
paper_preset_on_phrase_backend_test_() ->
    t(fun(Track) ->
              Seg = bitcask_sag_segment:segmenter(#{latin => keep_connected}),
              C = make(Track, #{segmenter => Seg, name_mode => phrase, df_field => body}),
              Docs = [{<<"a">>, u("René Descartes"), u("René Descartes was born in La Haye en Touraine.")},
                      {<<"b">>, <<"La Haye">>, <<"La Haye en Touraine is a commune in Indre-et-Loire.">>},
                      {<<"c">>, <<"Paris">>, <<"Paris is a city.">>},
                      {<<"e">>, <<"Ernest Hemingway">>, <<"Ernest Hemingway wrote novels.">>},
                      {<<"f">>, <<"Foundation">>, <<"The Ernest Hemingway Foundation of Oak Park was born in Illinois.">>}],
              [?C:put_units(C, Id, [#{id => Id, title => T, body => B}], Id) || {Id, T, B} <- Docs],
              Probs = #{<<"a">> => 0.9, <<"b">> => 0.8, <<"e">> => 0.7, <<"f">> => 0.6},
              J = #{name => <<"t">>,
                    score => fun(_, Texts) ->
                                     [begin
                                          [Title | _] = binary:split(X, <<"\n">>),
                                          Id = hd([I || {I, T, _} <- Docs, T =:= Title]),
                                          bitcask_sag_judge:prob_to_logit(maps:get(Id, Probs, 0.01))
                                      end || X <- Texts]
                             end},
              O = maps:merge(bitcask_sag:paper_defaults(), #{segmenter => Seg, judge => J, pool => 3, judge1 => 3, judge2 => 3,
                                                             seeds => 1, terms => 4, k => 10}),
              {ok, R} = bitcask_sag:run(C, <<"Where was Rene Descartes born?">>, O),
              Got = ids(maps:get(hits, R)),
              ?assertEqual(<<"a">>, hd(Got)),                               %% 别名词 rené 进了初召
              ?assert(lists:member(<<"b">>, Got)),                          %% 桥接词 la haye 拉进第二跳
              AllTerms = lists:append([maps:get(terms, Rd) || Rd <- maps:get(rounds, maps:get(trace, R))]),
              ?assert(lists:member(<<"la haye">>, AllTerms)),
              %% 并发检索与顺序检索结果相同
              {ok, R1} = bitcask_sag:run(C, <<"Where was Rene Descartes born?">>, O#{search_concurrency => 1}),
              ?assertEqual(Got, ids(maps:get(hits, R1))),
              %% 规则 2：种子 f 里的 Ernest Hemingway Foundation 在没访问过的单元里没有命中 ⇒ 退到标题短语 ernest hemingway，拉进 e
              {ok, R2} = bitcask_sag:run(C, <<"Oak Park foundation Illinois">>,
                                         O#{pool_fn => fun(_, _) -> [#{id => <<"f">>}] end}),
              E = [H || H <- maps:get(hits, R2), maps:get(id, H) =:= <<"e">>],
              ?assertMatch([#{why := <<"ernest hemingway">>}], E)
      end).

%% ===================================================================
%% M33：field_scoring => bm25f（libbitcask 15.0.0 search_fields_bm25f）
%% ===================================================================

field_scoring_test_() ->
    t(fun(Track) ->
              Units = [#{id => <<"a">>, title => <<"paris">>, body => <<"w1 w2 w3 w4 w5 w6">>},
                       #{id => <<"b">>, title => <<"other">>, body => <<"paris paris">>},
                       #{id => <<"c">>, title => <<"x">>, body => <<"y">>}],
              Per = make(Track, #{field_scoring => per_field}),
              [?C:put_units(Per, maps:get(id, U), [U], maps:get(id, U)) || U <- Units],
              F = make(Track, #{}),                                %% 缺省 = bm25f
              [?C:put_units(F, maps:get(id, U), [U], maps:get(id, U)) || U <- Units],
              %% 标题 ×2：逐字段相加让「标题偶然一次」的 a 排前；BM25F 让「正文两次」的 b 排前
              ?assertEqual([<<"a">>, <<"b">>], ids(?C:search(Per, #{any => [<<"paris">>]}, #{}))),
              ?assertEqual([<<"b">>, <<"a">>], ids(?C:search(F, #{any => [<<"paris">>]}, #{}))),
              %% 有 must 的那一路（布尔）不受影响
              ?assertEqual(ids(?C:search(Per, #{must => <<"paris">>}, #{})), ids(?C:search(F, #{must => <<"paris">>}, #{}))),
              %% 短语口径的后端也走 BM25F
              P = make(Track, #{field_scoring => bm25f, name_mode => phrase}),
              [?C:put_units(P, maps:get(id, U), [U], maps:get(id, U)) || U <- Units],
              ?assertEqual([<<"b">>, <<"a">>], ids(?C:search(P, #{any => [<<"paris">>]}, #{}))),
              %% 不认得的取值
              ?assertError({badarg, {field_scoring, nope}}, bitcask_sag_bitcask:open(new_dir(), #{field_scoring => nope}))
      end).

%% 标题查找不分重音（fold 切词器的桥接词不带重音，标题表里带着）；fold 切词器的库上去重音的查询词照样命中。
titles_accent_insensitive_test_() ->
    t(fun(Track) ->
              Seg = bitcask_sag_segment:segmenter(#{fold => true, stop_words => english}),
              C = make(Track, #{segmenter => Seg, name_mode => phrase}),
              ?C:put_units(C, <<"d">>, [#{id => <<"a">>, title => u("René Descartes"), body => u("René Descartes was born in La Haye")}], <<"1">>),
              ?assertEqual([<<"rene descartes">>, u("René Descartes")], ?C:title_phrases(C, [<<"rene descartes">>, u("René Descartes"), <<"paris">>])),
              ?assertEqual([<<"a">>], ids(?C:search(C, #{any => [<<"rene descartes">>]}, #{}))),
              ?assertEqual([<<"a">>], ids(?C:search(C, #{must => u("rené")}, #{})))
      end).
