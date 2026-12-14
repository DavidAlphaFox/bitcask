%% =========================================================================
%% bitcask_vector_sup
%%
%%   bitcask_vector 的顶层 supervisor。唯一可能的 child：
%%
%%     bitcask_embedder — embedder 进程（bitcask_embedder_server）或池
%%                        （bitcask_embedder_pool），**只在** application env 里配了
%%                        {embedder, Spec} 时才有。没配就是一棵空树。
%%
%%   （拆分前这个 child 挂在 bitcask_sup 下，env 在 bitcask 应用里；见下面的兼容。）
%%
%%   === env ===
%%
%%     {bitcask_vector, [{embedder,
%%         #{name     => my_embedder,     %% 可选注册名；缺省只有 pid
%%           provider => {custom, bitcask_embedder_llama},
%%           config   => #{model_path => <<"/models/qwen3-emb.gguf">>,
%%                         pooling => last, n_ctx => 512}}}]}
%%
%%   多卡（数据并行，一卡一个 instance）加 instances，此时 name 必填：
%%
%%     {bitcask_vector, [{embedder,
%%         #{name      => my_embedder,
%%           provider  => {custom, bitcask_embedder_llama},
%%           instances => [0, 1, 2, 3],   %% 或 [[0,1],[2,3]]（单卡装不下时）/ auto
%%           config    => #{model_path => ..., pooling => last}}}]}
%%
%%   同配置的 K 个并发槽位用 slots => K（与 instances 互斥）。
%%
%%   === 兼容拆分前的配置位置 ===
%%
%%   bitcask_vector 的 env 没配（undefined）时，退回读 {bitcask, [{embedder, Spec}]}
%%   ——拆分前的位置——并打一条 warning 提示挪过来。两处都配时以本应用为准。
%%
%%   ⚠️ **配了却起不来（路径写错、pooling 解析成 NONE …）会让 bitcask_vector
%%      application 起不来，这是有意的。** 配置了嵌入模型就说明业务要用它，
%%      此时"静静地降级成没有嵌入能力"比当场死掉危险得多：前者要等到检索
%%      结果不对才发现，而那时候库已经写脏了（向量维度/语义都不对）。
%%      bitcask:open(Dir, [{embedder, Name}]) 经 bitcask_embedder_proxy 先启动本
%%      应用，失败时返回 {error, {bitcask_vector_app_start_failed, _}}，而不是一个
%%      装作正常的句柄。
%% =========================================================================
-module(bitcask_vector_sup).

-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).
-export([embedder_spec/0]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    {ok, {{one_for_one, 5, 10}, embedder_children(embedder_spec())}}.

%% 生效的 embedder 配置：本应用的 env 优先，undefined 时退回 bitcask 应用的旧位置。
-spec embedder_spec() -> term().
embedder_spec() ->
    case application:get_env(bitcask_vector, embedder) of
        {ok, Spec} when Spec =/= undefined ->
            Spec;
        _ ->
            case application:get_env(bitcask, embedder) of
                {ok, Old} when Old =/= undefined ->
                    logger:warning("bitcask_vector: {bitcask, [{embedder, _}]} is deprecated since the "
                                   "vector split; move it to {bitcask_vector, [{embedder, _}]}"),
                    Old;
                _ ->
                    undefined
            end
    end.

%% Spec 里 name 可选：给了就注册（`{embedder, my_embedder}` 那样按名字引用），
%% 不给就只能拿 pid（supervisor:which_children/1 里找）。
embedder_children(undefined) ->
    [];
embedder_children(Spec) when is_map(Spec) ->
    Opts = maps:without([name], Spec),
    Name = maps:get(name, Spec, undefined),
    case maps:is_key(instances, Spec) orelse maps:is_key(slots, Spec) of
        true ->
            %% 池：instances = N 个各绑一张（组）卡的 worker（设备拓扑，
            %% 每组注入 gpu_index）；slots = K 个同配置的并发槽位（配置
            %% 原样透传，绑卡与否由 config 自己决定）。
            %% ⚠️ 必须有注册名——worker 的稳定名字由池名派生。
            case Name of
                N when is_atom(N), N =/= undefined ->
                    [bitcask_embedder_pool:child_spec(bitcask_embedder, {local, N}, Opts)];
                _ ->
                    erlang:error({bad_embedder_env, {pool_requires_name, Name}})
            end;
        false ->
            case Name of
                undefined ->
                    [bitcask_embedder_server:child_spec(bitcask_embedder, Opts)];
                N when is_atom(N) ->
                    [bitcask_embedder_server:child_spec(bitcask_embedder, {local, N}, Opts)];
                N ->
                    %% {global,_} / {via,_,_} 原样透给 gen_server:start_link/4
                    [bitcask_embedder_server:child_spec(bitcask_embedder, N, Opts)]
            end
    end;
embedder_children(Bad) ->
    %% 配错了就当场死，别静静地不起——这条与"配了模型却起不来要死掉"
    %% 是同一个判断：embedder 的配置错误必须在启动期可见。
    erlang:error({bad_embedder_env, Bad}).
