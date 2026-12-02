%% -------------------------------------------------------------------
%% bitcask_sag_lanes — 图通道（designs/sag-retrieval.md §3.2）：从种子出发找**作者的结构说它们相关**的单元。
%% 移植自 Keelson `im.ttalk.sag.lanes`。
%%
%% 通道：普通函数 fun(Ctx, Seeds) -> #{Id => #{score := float(), why := [binary()], via := binary()}}；
%%   Ctx = #{corpus, question, exclude => [id]}，Seeds = [#{id := ...}]（种子命中，名次序）。宿主可以自己写
%%   （例如按故事时间过滤关系）。这里提供三种建在 bitcask_sag_corpus 图回调上的：
%%   - edge_lane/1：一跳邻居，按边类型加权（显式结构，缺省 1.0）；
%%   - co_lane/1：共现 —— 种子 ←etype— 中介 —etype→ 别人，分 = 共同中介数 ÷ log2(2 + 别人的入度)，
%%     按最大值归一到 weight（隐式结构，缺省 0.3）；
%%   - shared_lane/1：共享属性点 —— 种子 —etype→ 标签 ←etype— 别人，每个标签的分 = 1 / log2(2 + 带它的单元数)，
%%     带它的超过 max_cover 的标签整个跳过（枢纽标签人人都有），按最大值归一到 weight（缺省 1.0）。
%% 合并：merge_scored/1 —— 各通道的分相加、why 拼接、via 取分最高的那一路。显式 / 隐式的权重比
%%   （1.0 / 0.5 / 0.3）是观澜 G2 实测。
%% 只读、可降级：任何一条通道挂了 ⇒ 当它空。
%% -------------------------------------------------------------------
-module(bitcask_sag_lanes).

-export([log2/1, damp/1, merge_scored/1, run_lanes/3, top/2, edge_lane/1, co_lane/1, shared_lane/1]).

-spec log2(number()) -> float().
log2(X) -> math:log(X) / math:log(2.0).

%% 枢纽压低：1 / log2(2 + n)。
-spec damp(number()) -> float().
damp(N) -> 1.0 / log2(2.0 + N).

add(undefined, B) -> B;
add(#{score := Sa, why := Wa, via := Va}, #{score := Sb, why := Wb, via := Vb}) ->
    #{score => Sa + Sb, why => Wa ++ Wb, via => case Sb > Sa of true -> Vb; false -> Va end}.

%% 多个 #{id => #{score, why, via}} ⇒ 一个（分相加）。
-spec merge_scored([map()]) -> map().
merge_scored(Ms) ->
    lists:foldl(fun(M, Acc) ->
                        maps:fold(fun(Id, V, A) -> A#{Id => add(maps:get(Id, A, undefined), V)} end, Acc, M)
                end, #{}, Ms).

safe_lane(Lane, Ctx, Seeds) ->
    try Lane(Ctx, Seeds) of
        M when is_map(M) -> M;
        _ -> #{}
    catch _:_ -> #{}
    end.

%% 全部通道 ⇒ 合并后的 #{id => ...}（剔除种子与 Ctx 的 exclude）。
-spec run_lanes([fun()], map(), [map()]) -> map().
run_lanes(Lanes, Ctx, Seeds) ->
    Skip = maps:from_list([{Id, true} || Id <- maps:get(exclude, Ctx, []) ++ [maps:get(id, S) || S <- Seeds]]),
    maps:filter(fun(Id, _) -> not maps:is_key(Id, Skip) end,
                merge_scored([safe_lane(L, Ctx, Seeds) || L <- Lanes])).

%% 合并结果 ⇒ [#{id, score, why, via}]（分降序、同分按 id），至多 N 条。
-spec top(map(), non_neg_integer()) -> [map()].
top(M, N) ->
    Rows = lists:sort(fun(A, B) -> {-maps:get(score, A), maps:get(id, A)} =< {-maps:get(score, B), maps:get(id, B)} end,
                      [V#{id => Id} || {Id, V} <- maps:to_list(M)]),
    lists:sublist(Rows, N).

normalize_to(Weight, Raw) ->
    Mx = lists:foldl(fun max/2, 1.0e-12, maps:values(Raw)),
    maps:map(fun(_, V) -> Weight * (V / Mx) end, Raw).

default_why(#{from := F, etype := Et, id := Id, dir := out}) -> unicode:characters_to_binary([F, " —", Et, "→ ", Id]);
default_why(#{from := F, etype := Et, id := Id, dir := in}) -> unicode:characters_to_binary([F, " ←", Et, "— ", Id]).

%% Opts：graph（必给，bitcask_sag_corpus 句柄）etypes direction（缺省 both）weight（缺省 1.0，或 fun(边) -> 分）
%% why（fun(边) -> 句子）via（缺省 <<"lane:edge">>）limit（每个种子至多几条边，缺省 64）keep（fun(边) -> 布尔，过滤）。
-spec edge_lane(map()) -> fun().
edge_lane(#{graph := G} = O) ->
    Etypes = maps:get(etypes, O, undefined),
    Dir = maps:get(direction, O, both),
    W = case maps:get(weight, O, 1.0) of
            F when is_function(F, 1) -> F;
            X -> fun(_) -> X end
        end,
    Why = maps:get(why, O, fun default_why/1),
    Via = maps:get(via, O, <<"lane:edge">>),
    Limit = maps:get(limit, O, 64),
    Keep = maps:get(keep, O, undefined),
    fun(_Ctx, Seeds) ->
            Es = bitcask_sag_corpus:neighbors(G, [maps:get(id, S) || S <- Seeds],
                                              #{etypes => Etypes, direction => Dir, limit => Limit}),
            lists:foldl(fun(#{id := Id} = E, Acc) ->
                                case Keep =:= undefined orelse Keep(E) of
                                    true ->
                                        Acc#{Id => add(maps:get(Id, Acc, undefined),
                                                       #{score => float(W(E)), why => [Why(E)], via => Via})};
                                    false -> Acc
                                end
                        end, #{}, Es)
    end.

%% Opts：graph etype（中介 —etype→ 单元，如 MENTIONS）weight（缺省 0.3）via（缺省 <<"lane:co">>）
%% why（fun(Seeds) -> 句子）limit（每个点至多几条边，缺省 256）max（算入度的候选上限，缺省 24）。
-spec co_lane(map()) -> fun().
co_lane(#{graph := G, etype := Et} = O) ->
    Weight = maps:get(weight, O, 0.3),
    Via = maps:get(via, O, <<"lane:co">>),
    Why = maps:get(why, O, undefined),
    Limit = maps:get(limit, O, 256),
    Max = maps:get(max, O, 24),
    fun(_Ctx, Seeds) ->
            SeedIds = bitcask_sag_fuse:dedupe([maps:get(id, S) || S <- Seeds]),
            SeedSet = maps:from_list([{I, true} || I <- SeedIds]),
            Mediators = bitcask_sag_fuse:dedupe(
                          [maps:get(id, E) || E <- bitcask_sag_corpus:neighbors(G, SeedIds, #{etypes => [Et], direction => in, limit => Limit})]),
            Shared = count([maps:get(id, E) || E <- bitcask_sag_corpus:neighbors(G, Mediators, #{etypes => [Et], direction => out, limit => Limit}),
                                               not maps:is_key(maps:get(id, E), SeedSet)]),
            Cands = lists:sublist(lists:sort(fun({Ia, Ka}, {Ib, Kb}) -> {-Ka, Ia} =< {-Kb, Ib} end, maps:to_list(Shared)), Max),
            Indeg = count([maps:get(from, E) || E <- bitcask_sag_corpus:neighbors(G, [I || {I, _} <- Cands], #{etypes => [Et], direction => in, limit => Limit})]),
            Raw = maps:from_list([{I, K / log2(2 + maps:get(I, Indeg, 0))} || {I, K} <- Cands]),
            Sentence = case Why of
                           undefined -> iolist_to_binary(["co:", lists:join(",", [maps:get(id, S) || S <- Seeds])]);
                           F -> F(Seeds)
                       end,
            maps:map(fun(_, S) -> #{score => S, why => [Sentence], via => Via} end, normalize_to(Weight, Raw))
    end.

%% Opts：graph etype（单元 —etype→ 属性点，如 TAGGED）weight（缺省 1.0）max_cover（缺省 200）
%% via（缺省 <<"lane:shared">>）why（fun([属性点 id]) -> 句子）limit（缺省 1024）。
-spec shared_lane(map()) -> fun().
shared_lane(#{graph := G, etype := Et} = O) ->
    Weight = maps:get(weight, O, 1.0),
    MaxCover = maps:get(max_cover, O, 200),
    Via = maps:get(via, O, <<"lane:shared">>),
    Why = maps:get(why, O, undefined),
    Limit = maps:get(limit, O, 1024),
    fun(_Ctx, Seeds) ->
            SeedIds = bitcask_sag_fuse:dedupe([maps:get(id, S) || S <- Seeds]),
            SeedSet = maps:from_list([{I, true} || I <- SeedIds]),
            Tags = bitcask_sag_fuse:dedupe(
                     [maps:get(id, E) || E <- bitcask_sag_corpus:neighbors(G, SeedIds, #{etypes => [Et], direction => out, limit => Limit})]),
            Members = lists:foldl(fun(#{from := F, id := I}, M) -> maps:update_with(F, fun(L) -> [I | L] end, [I], M) end, #{},
                                  bitcask_sag_corpus:neighbors(G, Tags, #{etypes => [Et], direction => in, limit => MaxCover + 1})),
            Raw = lists:foldl(
                    fun(T, Acc) ->
                            Ms = lists:reverse(maps:get(T, Members, [])),
                            case length(Ms) > MaxCover of
                                true -> Acc;
                                false ->
                                    Wt = damp(length(Ms)),
                                    lists:foldl(fun(M, A) ->
                                                        case maps:is_key(M, SeedSet) of
                                                            true -> A;
                                                            false -> maps:update_with(M, fun({S, Tl}) -> {S + Wt, Tl ++ [T]} end, {Wt, [T]}, A)
                                                        end
                                                end, Acc, Ms)
                            end
                    end, #{}, Tags),
            Norm = normalize_to(Weight, maps:map(fun(_, {S, _}) -> S end, Raw)),
            maps:map(fun(Id, S) ->
                             {_, Tl} = maps:get(Id, Raw),
                             W = case Why of
                                     undefined -> iolist_to_binary(["shared:", lists:join(",", Tl)]);
                                     F -> F(Tl)
                                 end,
                             #{score => S, why => [W], via => Via}
                     end, Norm)
    end.

count(L) -> lists:foldl(fun(X, M) -> maps:update_with(X, fun(C) -> C + 1 end, 1, M) end, #{}, L).
