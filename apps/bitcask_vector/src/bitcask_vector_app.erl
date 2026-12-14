%% =========================================================================
%% bitcask_vector_app
%%
%%   OTP application 行为模块。bitcask_vector 是从 bitcask 核心剥离出来的「向量生成」
%%   部分（embedding provider、embedder 进程 / 池、本地 llama.cpp NIF）。它注册成
%%   application 只为一件事：application env 里配了 {embedder, Spec} 时，由
%%   bitcask_vector_sup 把那个 embedder 进程挂在监督树下。没配就是一棵空树。
%%
%%   不配 env 的用法（HTTP provider、{custom, Mod}、自己 start_link 的 server）不需要
%%   本 application 启动——那些模块是纯库代码。bitcask_embedder_proxy:init/1（即
%%   bitcask:open(Dir, [{embedder, ServerRef}])）会先 ensure_all_started 本应用，保证
%%   env 里配的进程在按名字引用之前已经起来。
%% =========================================================================
-module(bitcask_vector_app).

-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    bitcask_vector_sup:start_link().

stop(_State) ->
    ok.
