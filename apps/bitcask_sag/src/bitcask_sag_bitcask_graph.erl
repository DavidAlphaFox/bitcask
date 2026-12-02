%% -------------------------------------------------------------------
%% bitcask_sag_bitcask_graph — 内部：SAG 的图回调落在 bitcask 图层（graphdb）上。移植自 Keelson `im.ttalk.sag.bitcask.graph`。
%%
%% 库：纯 KV 库（graphdb:open/2，不带分析器）。⛔ 检索库：邻接表头是二进制，放进检索库会被当正文进全文索引。
%% 顶点：vid = SHA-256(id) 的前 63 位（0 ⇒ 1），顶点内容 = 原 id（binary）。撞了（读回的 id 对不上）⇒ 当没有：
%%   读回空、写跳过这条边并记一条 warning，⛔ 写坏别人的顶点。vid 函数与「顶点 ⇒ 原 id」函数可换（只读接入宿主的图时用）。
%% 边：etype 串经 graphdb:register_etype/2 换成 u32；属性存成 term_to_binary（undefined ⇒ 不存，读回 undefined）。
%% 序：每个起点：出边按 (etype, 另一头 id) 升序，再入边同样排；limit 在排好之后截。
%% 批写：put_edges 用很大的 batch_vids（缺省 65536：缺省 256 会把热门顶点的头重写几百次）。
%% -------------------------------------------------------------------
-module(bitcask_sag_bitcask_graph).

-export([vid/1, store/2, neighbors/3, put_edges/2, remove_edges/2, remove_node_edges/2]).

-define(BATCH_VIDS, 65536).

%% 宿主的串 id ⇒ 63 位正整数 vid（SHA-256 前 8 字节去符号位；0 ⇒ 1）。
-spec vid(binary()) -> pos_integer().
vid(Id) ->
    <<V0:64, _/binary>> = crypto:hash(sha256, Id),
    case V0 band 16#7FFFFFFFFFFFFFFF of
        0 -> 1;
        V -> V
    end.

%% 图的读写上下文。Opts：vid_fn（缺省 vid/1）id_of（fun(Db, Vid) -> 原 id | undefined；缺省读顶点内容）
%% batch_vids（缺省 65536）。
-spec store(term(), map()) -> map().
store(Db, Opts) ->
    #{db => Db,
      vid_fn => maps:get(vid_fn, Opts, fun vid/1),
      id_of => maps:get(id_of, Opts, fun default_id_of/2),
      batch_vids => maps:get(batch_vids, Opts, ?BATCH_VIDS)}.

default_id_of(Db, V) ->
    case graphdb:get_vertex(Db, V) of
        {ok, B} when is_binary(B) -> B;
        {ok, #{text := B}} when is_binary(B) -> B;
        _ -> undefined
    end.

id_of(#{db := Db, id_of := F}, V) -> F(Db, V).

etype_id(Db, Name) ->
    case graphdb:etype_id(Db, Name) of
        {ok, Id} -> Id;
        _ -> undefined
    end.

etype_name(Db, Id, Cache) ->
    case Cache of
        #{Id := N} -> {N, Cache};
        _ ->
            N = case graphdb:etype_name(Db, Id) of {ok, Nm} -> Nm; _ -> undefined end,
            {N, Cache#{Id => N}}
    end.

encode_props(undefined) -> <<>>;
encode_props(P) -> term_to_binary(P).

decode_props(<<>>) -> undefined;
decode_props(<<131, _/binary>> = B) ->
    try binary_to_term(B, [safe]) catch _:_ -> B end;
decode_props(B) when is_binary(B) -> B;
decode_props(_) -> undefined.

%% 回调 neighbors/3。
neighbors(#{db := Db, vid_fn := VidFn} = G, Ids, Opts) ->
    Etypes = maps:get(etypes, Opts, undefined),
    Dir = maps:get(direction, Opts, both),
    Limit = maps:get(limit, Opts, infinity),
    Ok = fun(Et) -> Etypes =:= undefined orelse lists:member(Et, Etypes) end,
    {Rows, _, _} =
        lists:foldl(
          fun(Id, {Acc, IdCache, EtCache}) ->
                  V = VidFn(Id),
                  {Own, IdC1} = cached_id(G, V, IdCache),
                  case Own =:= Id of
                      false -> {Acc, IdC1, EtCache};          %% 没有这个点，或者 vid 撞了别人
                      true ->
                          {Outs, IdC2, EtC2} = side(G, out, V, Dir, Ok, IdC1, EtCache),
                          {Ins, IdC3, EtC3} = side(G, in, V, Dir, Ok, IdC2, EtC2),
                          Picked = take(Limit, Outs ++ Ins),
                          New = [#{from => Id, id => O, etype => Et, dir => D, props => props_of(Db, D, E, V)}
                                 || {Et, O, D, E} <- Picked],
                          {[New | Acc], IdC3, EtC3}
                  end
          end, {[], #{}, #{}}, Ids),
    lists:append(lists:reverse(Rows)).

cached_id(G, V, Cache) ->
    case Cache of
        #{V := X} -> {X, Cache};
        _ -> X = id_of(G, V), {X, Cache#{V => X}}
    end.

side(_G, out, _V, in, _Ok, IdC, EtC) -> {[], IdC, EtC};
side(_G, in, _V, out, _Ok, IdC, EtC) -> {[], IdC, EtC};
side(#{db := Db} = G, D, V, _Dir, Ok, IdC, EtC) ->
    Es = case D of
             out -> graphdb:out_edges(Db, V);
             in -> graphdb:in_edges(Db, V)
         end,
    case Es of
        {ok, L} ->
            {Rows, IdC2, EtC2} =
                lists:foldl(fun(E, {Acc, IC, EC}) ->
                                    {Et, EC2} = etype_name(Db, maps:get(etype, E), EC),
                                    Far = case D of out -> maps:get(dst, E); in -> maps:get(src, E) end,
                                    {O, IC2} = cached_id(G, Far, IC),
                                    case Et =/= undefined andalso O =/= undefined andalso Ok(Et) of
                                        true -> {[{Et, O, D, E} | Acc], IC2, EC2};
                                        false -> {Acc, IC2, EC2}
                                    end
                            end, {[], IdC, EtC}, L),
            {lists:sort(fun({Ea, Oa, _, _}, {Eb, Ob, _, _}) -> {Ea, Oa} =< {Eb, Ob} end, Rows), IdC2, EtC2};
        _ ->
            {[], IdC, EtC}
    end.

%% 入边条目可能不带属性（属性在出边一侧）⇒ 点查这条边。
props_of(_Db, out, E, _V) -> decode_props(maps:get(props, E, <<>>));
props_of(Db, in, #{src := S, etype := T, rank := R}, V) ->
    case graphdb:edge(Db, S, T, V, R) of
        {ok, #{props := P}} -> decode_props(P);
        _ -> undefined
    end.

take(infinity, L) -> L;
take(N, L) -> lists:sublist(L, N).

%% 端点 id ⇒ #{id => own | new | collide}（同一批里两个新 id 撞同一个 vid ⇒ 先到的算数）。
resolve_owners(#{vid_fn := VidFn} = G, Ids) ->
    {Acc, _} = lists:foldl(
                 fun(Id, {Acc, Claimed}) ->
                         case maps:is_key(Id, Acc) of
                             true -> {Acc, Claimed};
                             false ->
                                 V = VidFn(Id),
                                 case id_of(G, V) of
                                     Id -> {Acc#{Id => own}, Claimed};
                                     undefined ->
                                         case maps:is_key(V, Claimed) of
                                             true -> {Acc#{Id => collide}, Claimed};
                                             false -> {Acc#{Id => new}, Claimed#{V => Id}}
                                         end;
                                     _Other -> {Acc#{Id => collide}, Claimed}
                                 end
                         end
                 end, {#{}, #{}}, Ids),
    Acc.

%% Edges = [{Src, Etype, Dst, Props}] ⇒ 实际写了几条（撞了的跳过）。同 (Src, Etype, Dst) 后写赢。
put_edges(#{db := Db, vid_fn := VidFn, batch_vids := BV} = G, Edges0) ->
    Edges = last_wins(Edges0),
    Owners = resolve_owners(G, lists:append([[S, D] || {S, _, D, _} <- Edges])),
    [logger:warning("bitcask_sag: vertex id collision, skipping its edges: id=~0p vid=~p", [Id, VidFn(Id)])
     || {Id, collide} <- maps:to_list(Owners)],
    Ok = [E || {S, _, D, _} = E <- Edges, maps:get(S, Owners) =/= collide, maps:get(D, Owners) =/= collide],
    case Ok of
        [] -> 0;
        _ ->
            [ok = check(graphdb:put_vertex(Db, VidFn(Id), Id)) || {Id, new} <- maps:to_list(Owners)],
            Rows = [{VidFn(S), etype_id_reg(Db, Et), VidFn(D), #{props => encode_props(P)}} || {S, Et, D, P} <- Ok],
            ok = check(graphdb:put_edges(Db, Rows, #{batch_vids => BV})),
            length(Ok)
    end.

etype_id_reg(Db, Name) ->
    case graphdb:register_etype(Db, Name) of
        {ok, Id} -> Id;
        {error, R} -> erlang:error({register_etype, Name, R})
    end.

check(ok) -> ok;
check({error, R}) -> erlang:error({graph_write, R}).

last_wins(Edges) ->
    {Order, Last} = lists:foldl(fun({S, Et, D, _} = E, {O, M}) ->
                                        K = {S, Et, D},
                                        case maps:is_key(K, M) of
                                            true -> {O, M#{K := E}};
                                            false -> {[K | O], M#{K => E}}
                                        end
                                end, {[], #{}}, Edges),
    [maps:get(K, Last) || K <- lists:reverse(Order)].

%% Edges = [{Src, Etype, Dst}] ⇒ 实际删了几条（不在的、撞了的忽略）。
remove_edges(#{db := Db, vid_fn := VidFn, batch_vids := BV} = G, Edges) ->
    Hit = [{SV, Eid, DV}
           || {S, Et, D} <- bitcask_sag_fuse:dedupe(Edges),
              Eid <- [etype_id(Db, Et)], Eid =/= undefined,
              SV <- [VidFn(S)], DV <- [VidFn(D)],
              id_of(G, SV) =:= S, id_of(G, DV) =:= D,
              element(1, graphdb:edge(Db, SV, Eid, DV)) =:= ok],
    case Hit of
        [] -> 0;
        _ -> ok = check(graphdb:del_edges(Db, Hit, #{batch_vids => BV})), length(Hit)
    end.

%% 删掉以 Id 为一头的全部边（连同它的顶点）⇒ 有没有删。
remove_node_edges(#{db := Db, vid_fn := VidFn} = G, Id) ->
    V = VidFn(Id),
    case id_of(G, V) =:= Id of
        false -> false;
        true ->
            {ok, Out} = graphdb:degree(Db, V),
            {ok, In} = graphdb:in_degree(Db, V),
            case Out + In > 0 of
                true -> ok = check(graphdb:del_vertex(Db, V)), true;
                false -> false
            end
    end.
