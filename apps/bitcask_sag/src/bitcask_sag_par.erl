%% -------------------------------------------------------------------
%% bitcask_sag_par — 内部：按序并发 map（打分器的批并发、流水线的每词检索并发共用）。
%%
%% pmap(F, Xs, N)：同时至多 N 个进程跑 F(X)，结果按 Xs 的顺序；N ≤ 1 或只有一个元素 ⇒ 在调用方进程里顺序跑。
%% 任一个抛错 ⇒ 杀掉在途的，在调用方以同一 class / reason / 栈重新抛；工作进程异常退出 ⇒ error({par_worker_down, Why})。
%% -------------------------------------------------------------------
-module(bitcask_sag_par).

-export([pmap/3]).

-spec pmap(fun((A) -> B), [A], non_neg_integer()) -> [B].
pmap(F, Xs, N) when N =< 1; length(Xs) =< 1 -> [F(X) || X <- Xs];
pmap(F, Xs, N) -> chunks(F, Xs, N, []).

chunks(_F, [], _N, Acc) -> lists:append(lists:reverse(Acc));
chunks(F, Xs, N, Acc) ->
    {Now, Later} = lists:split(min(N, length(Xs)), Xs),
    Parent = self(),
    Jobs = [begin
                Tag = make_ref(),
                {Pid, Mon} = spawn_monitor(fun() ->
                                                   Res = try {ok, F(X)} catch C:R:St -> {raise, C, R, St} end,
                                                   Parent ! {Tag, Res}
                                           end),
                {Tag, Pid, Mon}
            end || X <- Now],
    chunks(F, Later, N, [collect(Jobs, []) | Acc]).

collect([], Acc) -> lists:reverse(Acc);
collect([{Tag, _Pid, Mon} | Rest], Acc) ->
    receive
        {Tag, {ok, V}} ->
            erlang:demonitor(Mon, [flush]),
            collect(Rest, [V | Acc]);
        {Tag, {raise, C, R, St}} ->
            erlang:demonitor(Mon, [flush]),
            kill(Rest),
            erlang:raise(C, R, St);
        {'DOWN', Mon, process, _, Why} ->
            kill(Rest),
            erlang:error({par_worker_down, Why})
    end.

kill(Jobs) -> [begin exit(P, kill), erlang:demonitor(M, [flush]) end || {_, P, M} <- Jobs], ok.
