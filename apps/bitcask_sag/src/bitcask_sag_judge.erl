%% -------------------------------------------------------------------
%% bitcask_sag_judge — 打分器接口与组合子（designs/sag-retrieval.md §3.3）。移植自 Keelson `im.ttalk.sag.judge`。
%% 本应用**只有接口**，不带任何模型适配器：精排 / 小模型 / 远程服务由宿主（将来的 Erlang Agent）实现成一个打分器交进来。
%%
%% 打分器：一个 map
%%   #{name => binary(),
%%     score => fun((Req, Texts) -> [Logit]),
%%     available => fun(() -> boolean())}            %% 可选，不给 = 装得上
%%   Req = #{question => binary(), context => [已接受证据的摘要], criterion => binary()}；Texts = 送判的候选文字（已截短）。
%% 分：**一律对数几率**（logit）：> 0 = 「像必要证据」。只回概率的打分器用 prob_to_logit/1 换算。
%% 降级：safe_score/3 —— 条数不对 / 有非有限值 / 抛错 ⇒ undefined（流水线退成这一轮不判分），⛔ 不抛给流水线。
%%
%% 组合子：
%%   with_cache/1,2      按 (打分器名, 判据, 问题, 上下文, 候选文字) 缓存 logit（LRU，缺省 4096）。键里是候选**文字本身**，
%%                       正文变了键就变 ⇒ 不用另管失效。LRU 的 ETS 表归调用 with_cache 的进程（见 bitcask_sag_cache）。
%%   with_batching/1,2   按条数 / 估算 token 分批；score 抛 batch_too_large（throw / error / exit，原因是
%%                       batch_too_large 或 {batch_too_large, _}）⇒ 对半拆开重发，拆到 1 条还不行原样抛（SAG-Wiki models.rs）。
%%   with_concurrency/2  with_batching 切出的批并发发出（Erlang 进程，结果按批序拼回）；任一批抛错 ⇒ 原样抛给调用方
%%                       （同一 class / reason）。论文的请求并发是 10。也可以直接给 with_batching 传 concurrency。
%%   first_available/1   按顺序取第一个装得上的。宿主的开关就是这条顺序表。
%% -------------------------------------------------------------------
-module(bitcask_sag_judge).

-export([prob_to_logit/1, sigmoid/1, is_available/1, safe_score/3,
         with_cache/1, with_cache/2, with_batching/1, with_batching/2, with_concurrency/2, first_available/1]).

-define(P_FLOOR, 1.0e-6).

%% 概率 ⇒ 对数几率（p 夹在 [1e-6, 1 − 1e-6]）。
-spec prob_to_logit(number()) -> float().
prob_to_logit(P0) ->
    P = min(1.0 - ?P_FLOOR, max(?P_FLOOR, float(P0))),
    math:log(P / (1.0 - P)).

-spec sigmoid(number()) -> float().
sigmoid(X) -> 1.0 / (1.0 + math:exp(-float(X))).

-spec is_available(map() | undefined) -> boolean().
is_available(#{score := S} = J) when is_function(S, 2) ->
    case maps:get(available, J, undefined) of
        undefined -> true;
        F -> try F() =:= true catch _:_ -> false end
    end;
is_available(_) -> false.

%% ⇒ [logit]（与 Texts 等长、全有限）或 undefined。Texts 空 ⇒ []。
-spec safe_score(map() | undefined, map(), [binary()]) -> [float()] | undefined.
safe_score(_J, _Req, []) -> [];
safe_score(undefined, _Req, _Texts) -> undefined;
safe_score(#{score := F}, Req, Texts) ->
    try F(Req, Texts) of
        S when is_list(S), length(S) =:= length(Texts) ->
            case lists:all(fun is_number/1, S) of
                true -> [float(X) || X <- S];
                false -> undefined
            end;
        _ -> undefined
    catch
        _:_ -> undefined
    end;
safe_score(_, _, _) -> undefined.

%% 打分器 ⇒ 带 LRU 的打分器。Opts：capacity（缺省 4096）、lru（自带的 bitcask_sag_cache:new/1，可跨打分器共用）。
%% 结果 map 多一个 cache 键（那张 LRU）。
-spec with_cache(map()) -> map().
with_cache(J) -> with_cache(J, #{}).

-spec with_cache(map(), map()) -> map().
with_cache(#{score := Score} = J, Opts) ->
    C = case maps:get(lru, Opts, undefined) of
            undefined -> bitcask_sag_cache:new(maps:get(capacity, Opts, 4096));
            L -> L
        end,
    Name = maps:get(name, J, undefined),
    J#{cache => C,
       score => fun(Req, Texts) ->
                        Base = {Name, maps:get(criterion, Req, undefined), maps:get(question, Req, undefined),
                                maps:get(context, Req, [])},
                        Ks = [{Base, T} || T <- Texts],
                        Hit = [bitcask_sag_cache:lookup(C, K) || K <- Ks],
                        Miss = [I || {I, error} <- lists:zip(lists:seq(1, length(Hit)), Hit)],
                        Fresh = case Miss of
                                    [] -> [];
                                    _ -> Score(Req, [lists:nth(I, Texts) || I <- Miss])
                                end,
                        length(Fresh) =:= length(Miss) orelse
                            erlang:error({wrong_score_count, length(Miss), length(Fresh)}),
                        By = maps:from_list(lists:zip(Miss, [float(V) || V <- Fresh])),
                        [bitcask_sag_cache:store(C, lists:nth(I, Ks), V) || {I, V} <- maps:to_list(By)],
                        [case H of {ok, V} -> V; error -> maps:get(I, By) end
                         || {I, H} <- lists:zip(lists:seq(1, length(Hit)), Hit)]
                end}.

too_large(batch_too_large) -> true;
too_large({batch_too_large, _}) -> true;
too_large(_) -> false.

score_halving(Score, Req, Texts) ->
    try Score(Req, Texts)
    catch
        C:R:St ->
            case too_large(R) andalso length(Texts) > 1 of
                true ->
                    {A, B} = lists:split(length(Texts) div 2, Texts),
                    score_halving(Score, Req, A) ++ score_halving(Score, Req, B);
                false -> erlang:raise(C, R, St)
            end
    end.

batches([], _MaxB, _MaxT, _Est, _Base, Cur, _Tok, Acc) ->
    lists:reverse(case Cur of [] -> Acc; _ -> [lists:reverse(Cur) | Acc] end);
batches([T | Rest] = Ts, MaxB, MaxT, Est, Base, Cur, Tok, Acc) ->
    N = Est(T),
    Full = Cur =/= [] andalso (length(Cur) >= MaxB orelse Tok + N > MaxT),
    case Full of
        true -> batches(Ts, MaxB, MaxT, Est, Base, [], Base, [lists:reverse(Cur) | Acc]);
        false -> batches(Rest, MaxB, MaxT, Est, Base, [T | Cur], Tok + N, Acc)
    end.

%% 打分器 ⇒ 分批的打分器。Opts：max_batch（缺省 64）max_tokens（缺省 32000，SAG-Wiki jev_context_tokens）
%% estimate（文字 ⇒ token 估算，缺省 码点数 / 2 + 64）base（每批固定开销，缺省 问题 + 上下文的估算 + 1024）
%% concurrency（同时在途的批数，缺省 1 = 顺序）。
-spec with_batching(map()) -> map().
with_batching(J) -> with_batching(J, #{}).

-spec with_batching(map(), map()) -> map().
with_batching(#{score := Score} = J, Opts) ->
    MaxB = maps:get(max_batch, Opts, 64),
    MaxT = maps:get(max_tokens, Opts, 32000),
    Est = maps:get(estimate, Opts, fun(T) -> 64 + length(unicode:characters_to_list(T)) div 2 end),
    Conc = maps:get(concurrency, Opts, 1),
    J#{score => fun(Req, Texts) ->
                        Base = case maps:get(base, Opts, undefined) of
                                   undefined ->
                                       1024 + Est(iolist_to_binary([maps:get(question, Req, <<>>) | maps:get(context, Req, [])]));
                                   B -> B
                               end,
                        Bts = batches(Texts, MaxB, MaxT, Est, Base, [], Base, []),
                        lists:append(bitcask_sag_par:pmap(fun(Bt) -> score_halving(Score, Req, Bt) end, Bts, Conc))
                end}.

%% 打分器 ⇒ 批并发的打分器（缺省分批口径同 with_batching/1）。
-spec with_concurrency(map(), pos_integer()) -> map().
with_concurrency(J, N) when is_integer(N), N >= 1 -> with_batching(J, #{concurrency => N}).

%% 打分器列表 ⇒ 第一个装得上的；都不行 ⇒ undefined。
-spec first_available([map()]) -> map() | undefined.
first_available([]) -> undefined;
first_available([J | Rest]) ->
    case is_available(J) of
        true -> J;
        false -> first_available(Rest)
    end.
