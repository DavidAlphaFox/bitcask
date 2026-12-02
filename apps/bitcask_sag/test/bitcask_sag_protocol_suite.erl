%% -------------------------------------------------------------------
%% bitcask_sag_protocol_suite：存储协议的共享判据（designs/sag-retrieval.md §6）：内存参考后端与 bitcask 后端跑同一套。
%% 模块名不以 _tests 结尾 ⇒ eunit 不单独跑它；各后端的测试调 all/1，把「造一个新后端」的函数交进来：
%%   Make = fun(Opts) -> 新的空后端 end，Opts 至少有 segmenter。后端由 Make 的提供方负责关掉 / 删目录。
%%
%% ⚠ 只断言**任何 BM25 实现都成立**的序（短文档分高、标题加权、must 定候选）；分值本身不比。同分按 id 升序是协议的一部分。
%% 移植自 Keelson `im.ttalk.sag.protocol-suite`。
%% -------------------------------------------------------------------
-module(bitcask_sag_protocol_suite).

-include_lib("eunit/include/eunit.hrl").

-export([all/1, writer_semantics/1, search_semantics/1, graph_semantics/1, pipeline_smoke/1]).

-define(C, bitcask_sag_corpus).

u(S) -> unicode:characters_to_binary(S).

ids(Hits) -> [maps:get(id, H) || H <- Hits].
sids(Hits) -> lists:sort(ids(Hits)).

fresh(Make) -> Make(#{segmenter => bitcask_sag_segment:segmenter(#{})}).

has_df(C) -> ?C:has_capability(C, df).

all(Make) ->
    writer_semantics(Make),
    search_semantics(Make),
    graph_semantics(Make),
    pipeline_smoke(Make).

writer_semantics(Make) ->
    C = fresh(Make),
    V0 = ?C:version(C),
    ?assert(?C:put_units(C, <<"d1">>, [#{id => <<"u1">>, title => <<"T">>, heading => <<"H">>, body => <<"alpha beta">>,
                                         meta => #{k => <<"v">>, n => 1}, hash => <<"x1">>},
                                       #{id => <<"u2">>, body => <<"gamma">>}], <<"h1">>)),
    ?assert(V0 < ?C:version(C)),                                         %% 写入 ⇒ 版本号变大
    %% 单元往返：title / heading / body / meta / hash 原样，doc 由写入补上
    #{<<"u1">> := U1} = ?C:fetch(C, [<<"u1">>]),
    ?assertEqual({<<"u1">>, <<"d1">>, <<"T">>, <<"H">>, <<"alpha beta">>, #{k => <<"v">>, n => 1}, <<"x1">>},
                 list_to_tuple([maps:get(K, U1) || K <- [id, doc, title, heading, body, meta, hash]])),
    V1 = ?C:version(C),
    ?assertNot(?C:put_units(C, <<"d1">>, [#{id => <<"u1">>, body => <<"changed">>}], <<"h1">>)),  %% hash 没变 ⇒ 不动
    ?assertEqual(V1, ?C:version(C)),
    ?assertEqual(<<"h1">>, ?C:doc_hash(C, <<"d1">>)),
    %% 整个 doc 原子替换：旧单元消失、倒排与 df 跟着清
    ?assert(?C:put_units(C, <<"d1">>, [#{id => <<"u3">>, body => <<"delta">>}], <<"h2">>)),
    ?assertEqual(#{}, ?C:fetch(C, [<<"u1">>, <<"u2">>])),
    ?assertEqual([], ?C:search(C, #{any => [<<"alpha">>]}, #{})),
    has_df(C) andalso
        ?assertEqual(#{n => 1, df => #{<<"alpha">> => 0, <<"delta">> => 1}}, ?C:term_stats(C, [<<"alpha">>, <<"delta">>])),
    %% 两个 doc 互不影响
    ?C:put_units(C, <<"d2">>, [#{id => <<"v1">>, body => <<"delta epsilon">>}], <<"g1">>),
    ?assertEqual([<<"u3">>, <<"v1">>], sids(?C:search(C, #{any => [<<"delta">>]}, #{}))),
    has_df(C) andalso
        ?assertEqual(#{n => 2, df => #{<<"delta">> => 2, <<"epsilon">> => 1}}, ?C:term_stats(C, [<<"delta">>, <<"epsilon">>])),
    %% 删 doc
    ?assert(?C:remove_doc(C, <<"d1">>)),
    ?assertNot(?C:remove_doc(C, <<"d1">>)),
    ?assertEqual(undefined, ?C:doc_hash(C, <<"d1">>)),
    ?assertEqual([<<"v1">>], ids(?C:search(C, #{any => [<<"delta">>]}, #{}))),
    has_df(C) andalso ?assertEqual(1, maps:get(n, ?C:term_stats(C, [<<"delta">>]))),
    ok.

search_semantics(Make) ->
    C = fresh(Make),
    ?C:put_units(C, <<"d">>, [#{id => <<"a">>, body => <<"alpha beta">>}, #{id => <<"b">>, body => <<"alpha">>},
                              #{id => <<"c">>, body => <<"beta gamma">>}, #{id => <<"d">>, body => <<"beta kappa kappa">>}], <<"h">>),
    ?assertEqual([<<"b">>, <<"a">>], ids(?C:search(C, #{any => [<<"alpha">>]}, #{}))),     %% 短文档分高
    Hs = ?C:search(C, #{any => [<<"beta">>]}, #{}),
    ?assert(lists:all(fun(H) -> maps:get(doc, H) =:= <<"d">> end, Hs)),
    ?assert(lists:all(fun(H) -> is_float(maps:get(score, H)) end, Hs)),
    Ss = [maps:get(score, H) || H <- Hs],
    ?assertEqual(lists:reverse(lists:sort(Ss)), Ss),
    %% must 定候选，any 只影响排序
    ?assertEqual([<<"a">>, <<"c">>, <<"d">>], sids(?C:search(C, #{must => <<"beta">>, any => [<<"alpha">>]}, #{}))),
    ?assertEqual(<<"a">>, maps:get(id, hd(?C:search(C, #{must => <<"beta">>, any => [<<"alpha">>]}, #{})))),
    ?assertEqual([<<"d">>], ids(?C:search(C, #{must => <<"kappa">>}, #{}))),
    %% exclude 与 k
    ?assertEqual([<<"a">>], ids(?C:search(C, #{any => [<<"alpha">>]}, #{exclude => [<<"b">>]}))),
    ?assertEqual(1, length(?C:search(C, #{any => [<<"beta">>]}, #{k => 1}))),
    ?assertEqual([], ?C:search(C, #{any => [<<"beta">>]}, #{k => 0})),
    %% 没有词 ⇒ 空
    ?assertEqual([], ?C:search(C, #{any => []}, #{})),
    ?assertEqual([], ?C:search(C, #{any => [<<"nothere">>]}, #{})),
    %% 批量与逐条一致
    ?assertEqual([ids(?C:search(C, #{any => [<<"alpha">>]}, #{})), ids(?C:search(C, #{must => <<"kappa">>}, #{}))],
                 [ids(L) || L <- ?C:search_batch(C, [#{any => [<<"alpha">>]}, #{must => <<"kappa">>}], #{})]),
    case ?C:has_capability(C, fields) of
        true ->
            %% 标题权重 2 > 正文 1（字段长相同）
            C2 = fresh(Make),
            ?C:put_units(C2, <<"d">>, [#{id => <<"e1">>, title => <<"beta x">>, body => <<"y z">>},
                                       #{id => <<"e2">>, title => <<"x y">>, body => <<"beta z">>}], <<"h">>),
            ?assertEqual([<<"e1">>, <<"e2">>], ids(?C:search(C2, #{any => [<<"beta">>]}, #{})));
        false -> ok
    end,
    %% 同分按 id 升序
    C3 = fresh(Make),
    ?C:put_units(C3, <<"d">>, [#{id => <<"z">>, body => <<"omega">>}, #{id => <<"m">>, body => <<"omega">>},
                               #{id => <<"a">>, body => <<"omega">>}], <<"h">>),
    ?assertEqual([<<"a">>, <<"m">>, <<"z">>], ids(?C:search(C3, #{any => [<<"omega">>]}, #{}))),
    %% 中文：整词（名字表里的整名）可检
    S = bitcask_sag_segment:segmenter(#{names => [u("谢无咎"), u("林舟")]}),
    C4 = Make(#{segmenter => S}),
    ?C:put_units(C4, <<"d">>, [#{id => <<"x">>, body => u("谢无咎拜林舟为师")}, #{id => <<"y">>, body => u("林舟下山")}], <<"h">>),
    ?assertEqual([<<"x">>, <<"y">>], sids(?C:search(C4, #{any => [u("林舟")]}, #{}))),
    ?assertEqual([<<"x">>], ids(?C:search(C4, #{any => [u("谢无咎")]}, #{}))),
    has_df(C4) andalso
        ?assertEqual(#{n => 2, df => #{u("林舟") => 2, u("谢无咎") => 1}}, ?C:term_stats(C4, [u("林舟"), u("谢无咎")])),
    ok.

graph_semantics(Make) ->
    C = fresh(Make),
    V0 = ?C:version(C),
    ?C:put_edges(C, [{<<"x">>, <<"REL">>, <<"y">>, #{label => u("师徒")}}, {<<"z">>, <<"REL">>, <<"x">>, undefined},
                     {<<"x">>, <<"TAG">>, <<"t">>, undefined}]),
    ?assert(V0 < ?C:version(C)),
    ?assertEqual([#{from => <<"x">>, id => <<"y">>, etype => <<"REL">>, dir => out, props => #{label => u("师徒")}}],
                 ?C:neighbors(C, [<<"x">>], #{etypes => [<<"REL">>], direction => out})),
    ?assertEqual([#{from => <<"x">>, id => <<"z">>, etype => <<"REL">>, dir => in, props => undefined}],
                 ?C:neighbors(C, [<<"x">>], #{direction => in})),
    %% 序：先出边后入边，各自按 (etype, 另一头) 升序
    ?assertEqual([{<<"REL">>, <<"y">>, out}, {<<"TAG">>, <<"t">>, out}, {<<"REL">>, <<"z">>, in}],
                 [{maps:get(etype, E), maps:get(id, E), maps:get(dir, E)} || E <- ?C:neighbors(C, [<<"x">>], #{})]),
    ?assertEqual(1, length(?C:neighbors(C, [<<"x">>], #{limit => 1}))),
    %% 多个起点：按起点顺序拼接
    ?assertEqual([{<<"x">>, <<"y">>, out}, {<<"x">>, <<"z">>, in}, {<<"y">>, <<"x">>, in}],
                 [{maps:get(from, E), maps:get(id, E), maps:get(dir, E)} || E <- ?C:neighbors(C, [<<"x">>, <<"y">>], #{etypes => [<<"REL">>]})]),
    %% 覆盖属性
    ?C:put_edges(C, [{<<"x">>, <<"REL">>, <<"y">>, #{label => u("父子")}}]),
    ?assertEqual(#{label => u("父子")}, maps:get(props, hd(?C:neighbors(C, [<<"x">>], #{etypes => [<<"REL">>], direction => out})))),
    %% 删边 / 删点的全部边
    ?assert(?C:remove_edges(C, [{<<"x">>, <<"REL">>, <<"y">>}])),
    ?assertNot(?C:remove_edges(C, [{<<"x">>, <<"REL">>, <<"y">>}])),
    ?assertEqual([], ?C:neighbors(C, [<<"x">>], #{etypes => [<<"REL">>], direction => out})),
    ?assert(?C:remove_node_edges(C, <<"x">>)),
    ?assertEqual([], ?C:neighbors(C, [<<"x">>, <<"z">>, <<"t">>], #{})),
    ok.

pipeline_smoke(Make) ->
    Seg = bitcask_sag_segment:segmenter(#{}),
    C = Make(#{segmenter => Seg}),
    [?C:put_units(C, Id, [#{id => Id, body => B}], Id)
     || {Id, B} <- [{<<"u1">>, <<"alpha beta">>}, {<<"u2">>, <<"alpha gamma">>}, {<<"u3">>, <<"alpha delta">>},
                    {<<"u4">>, <<"zeta omega">>}, {<<"u5">>, <<"alpha">>}, {<<"u6">>, <<"beta kappa">>}]],
    ?C:put_edges(C, [{<<"u1">>, <<"REL">>, <<"u4">>, undefined}, {<<"u5">>, <<"REL">>, <<"u4">>, undefined}]),
    Lane = bitcask_sag_lanes:edge_lane(#{graph => C, etypes => [<<"REL">>], direction => out, via => <<"lane:relation">>}),
    {ok, R} = bitcask_sag:run(C, <<"alpha">>, #{segmenter => Seg, lanes => [Lane], protect => 2}),
    Got = ids(maps:get(hits, R)),
    Pool = [<<"u1">>, <<"u2">>, <<"u3">>, <<"u5">>],
    ?assertEqual(Pool, lists:sort([I || I <- Got, lists:member(I, Pool)])),   %% 池 = 含 alpha 的单元
    ?assertEqual(<<"u4">>, lists:nth(3, Got)),                                %% 图通道的邻居排在保护块之后
    ?assert(lists:member(<<"u6">>, Got)),                                     %% 桥接词 beta 找到池外的 u6
    ?assertEqual(<<"alpha">>, maps:get(body, maps:get(unit, hd(maps:get(hits, R))))),
    ok.
