%% -------------------------------------------------------------------
%% bitcask_sag_cache — 判定缓存用的 LRU（按访问序淘汰），⛔ 不落盘（designs/sag-retrieval.md §3.5）。
%% 移植自 Keelson `im.ttalk.sag.cache`（那边是 LinkedHashMap + 锁）。
%%
%% 实现：两张 public ETS 表——条目表 {Key, Val, Tick} 与访问序表（ordered_set）{Tick, Key}；Tick 来自一个计数器。
%% 读命中刷新访问序；写入后超过容量就从访问序表最老的一头淘汰。并发下是近似 LRU（两个进程同时刷新同一个键
%% 会留下一条过期的访问序记录，淘汰时核对条目表里的 Tick、对不上的直接丢掉），容量最多短暂超出并发写者数。
%%
%% ⚠ ETS 表归调用 new/1 的进程所有：它退出，缓存跟着没了。要跨进程长期共用，就在一个长寿进程里 new/1。
%% -------------------------------------------------------------------
-module(bitcask_sag_cache).

-export([new/1, lookup/2, store/3, size/1, clear/1, delete/1]).

-record(lru, {items :: ets:tid(), order :: ets:tid(), cap :: pos_integer()}).
-opaque lru() :: #lru{}.
-export_type([lru/0]).

-define(TICK, '$tick').

%% ⇒ 容量 N 的 LRU。
-spec new(pos_integer()) -> lru().
new(N) when is_integer(N), N > 0 ->
    Items = ets:new(sag_cache_items, [set, public, {read_concurrency, true}, {write_concurrency, true}]),
    Order = ets:new(sag_cache_order, [ordered_set, public, {write_concurrency, true}]),
    true = ets:insert(Items, {?TICK, 0, 0}),
    #lru{items = Items, order = Order, cap = N}.

tick(Items) -> ets:update_counter(Items, ?TICK, {2, 1}).

%% 命中 ⇒ {ok, 值}（并刷新访问序）；没有 ⇒ error。
-spec lookup(lru(), term()) -> {ok, term()} | error.
lookup(#lru{items = I, order = O}, K) ->
    case ets:lookup(I, {k, K}) of
        [{_, V, T0}] ->
            T = tick(I),
            ets:delete(O, T0),
            ets:insert(O, {T, K}),
            ets:update_element(I, {k, K}, {3, T}),
            {ok, V};
        [] -> error
    end.

%% 存入（覆盖），回值本身。
-spec store(lru(), term(), term()) -> term().
store(#lru{items = I, order = O, cap = Cap}, K, V) ->
    T = tick(I),
    case ets:lookup(I, {k, K}) of
        [{_, _, T0}] -> ets:delete(O, T0);
        [] -> ok
    end,
    ets:insert(I, {{k, K}, V, T}),
    ets:insert(O, {T, K}),
    evict(I, O, Cap),
    V.

evict(I, O, Cap) ->
    case ets:info(O, size) > Cap of
        false -> ok;
        true ->
            case ets:first(O) of
                '$end_of_table' -> ok;
                T ->
                    case ets:take(O, T) of
                        [{T, K}] ->
                            case ets:lookup(I, {k, K}) of
                                [{_, _, T}] -> ets:delete(I, {k, K});
                                _ -> ok                         %% 过期的访问序记录
                            end;
                        [] -> ok
                    end,
                    evict(I, O, Cap)
            end
    end.

-spec size(lru()) -> non_neg_integer().
size(#lru{items = I}) -> ets:info(I, size) - 1.

-spec clear(lru()) -> ok.
clear(#lru{items = I, order = O}) ->
    ets:match_delete(I, {{k, '_'}, '_', '_'}),
    ets:delete_all_objects(O),
    ok.

%% 删掉两张表（之后这个 LRU 不能再用）。
-spec delete(lru()) -> ok.
delete(#lru{items = I, order = O}) ->
    ets:delete(I),
    ets:delete(O),
    ok.
