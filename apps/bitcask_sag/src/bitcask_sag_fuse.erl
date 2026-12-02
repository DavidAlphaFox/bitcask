%% -------------------------------------------------------------------
%% bitcask_sag_fuse — 名次融合与交织（designs/sag-retrieval.md §3.4）。纯函数。移植自 Keelson `im.ttalk.sag.fuse`。
%%
%%   rrf/1,2       多路名次 ⇒ 融合后的序（Σ 1/(k + 名次)，名次从 1 起，k 缺省 60；同分按首次出现；一路里重复只算第一次）
%%   round_robin/1 各列表按名次轮转（先各取第 1 名，再各取第 2 名 …）—— SAG-Wiki interleave；⛔ 不去重
%%   distinct_by/2 按键去重，留第一个、保序
%%   dedupe/1      去重保序
%% -------------------------------------------------------------------
-module(bitcask_sag_fuse).

-export([rrf_k/0, rrf/1, rrf/2, round_robin/1, distinct_by/2, dedupe/1]).

-define(RRF_K, 60).

rrf_k() -> ?RRF_K.

-spec rrf([[term()]]) -> [term()].
rrf(Lists) -> rrf(Lists, ?RRF_K).

-spec rrf([[term()]], number()) -> [term()].
rrf(Lists, K) ->
    Scores = lists:foldl(
               fun(Ids, M) ->
                       {_, M2} = lists:foldl(fun(Id, {I, Acc}) ->
                                                     {I + 1, maps:update_with(Id, fun(S) -> S + 1.0 / (K + I) end,
                                                                              1.0 / (K + I), Acc)}
                                             end, {1, M}, dedupe(Ids)),
                       M2
               end, #{}, Lists),
    Order = dedupe(lists:append(Lists)),
    Indexed = lists:zip(Order, lists:seq(1, length(Order))),
    [Id || {_, _, Id} <- lists:sort([{-maps:get(Id, Scores, 0.0), Pos, Id} || {Id, Pos} <- Indexed])].

-spec round_robin([[term()]]) -> [term()].
round_robin(Lists) -> rr([L || L <- Lists, L =/= []], []).

rr([], Acc) -> lists:reverse(Acc);
rr(Ls, Acc) ->
    Heads = [hd(L) || L <- Ls],
    rr([T || [_ | T] <- Ls, T =/= []], lists:reverse(Heads, Acc)).

-spec distinct_by(fun((term()) -> term()), [term()]) -> [term()].
distinct_by(F, Xs) ->
    {_, Acc} = lists:foldl(fun(X, {Seen, Acc}) ->
                                   K = F(X),
                                   case Seen of
                                       #{K := _} -> {Seen, Acc};
                                       _ -> {Seen#{K => true}, [X | Acc]}
                                   end
                           end, {#{}, []}, Xs),
    lists:reverse(Acc).

-spec dedupe([term()]) -> [term()].
dedupe(Xs) -> distinct_by(fun(X) -> X end, Xs).
