%% =========================================================================
%% bitcask_sup
%%
%%   bitcask 的顶层 supervisor。child：
%%
%%     bitcask_merge_worker    — 全局 merge 调度器（窗口 + 去重 + 限流）
%%     bitcask_txn_locker_sup  — 事务锁管理器分片（2PL + 死锁检测），常驻
%%
%%   旧的 bitcask_merge_delete 已经随 legacy 一并删除——cask_cpp 在
%%   merge 完成时直接 unlink 掉旧 data file，不需要单独的延迟删除 worker
%%   来跟 fold 迭代器协调。
%%
%%   可选的 embedder child（env {embedder, Spec}）随向量拆分挪到了 bitcask_vector
%%   应用的 bitcask_vector_sup；它仍认 {bitcask, [{embedder, Spec}]} 这个旧位置
%%   （带 deprecation warning）。
%%
%%   重启策略 one_for_one：一个挂掉只重启它自己。
%%   maxR=5, maxT=10：10 秒内重启 5 次以上就放弃，让上层 application 决定怎么办。
%%
%% Copyright (c) 2010 Basho Technologies, Inc. — Apache License 2.0.
%% =========================================================================
-module(bitcask_sup).

-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

%% supervisor child spec 缩写：永久子进程，shutdown 等 5s。
-define(CHILD(I, Type), {I, {I, start_link, []}, permanent, 5000, Type, [I]}).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    {ok, {{one_for_one, 5, 10},
          [?CHILD(bitcask_merge_worker, worker),
           ?CHILD(bitcask_txn_locker_sup, supervisor)]}}.
