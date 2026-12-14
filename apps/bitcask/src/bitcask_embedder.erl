%% -------------------------------------------------------------------
%% bitcask_embedder:
%%   Embedder 契约 + 门面 — provider behaviour、上下文类型、embed 分派。
%%
%%   ⚠️ 向量拆分后（bitcask_vector），**本模块是核心里唯一剩下的 embedder 代码**：
%%   它只定义 provider 要实现的回调、上下文的形状，以及按上下文分派 embed /
%%   embed_batch。核心（bitcask:open/2 的 {embedder, _}、put 自动 embed、
%%   search_vector({text,_}) / search_hybrid auto、bitcask_query 的
%%   vector => {text,_}）只经本模块调用 provider，**不认识任何具体实现**。
%%
%%   具体 provider 在 bitcask_vector 应用里：
%%     openai / anthropic          — HTTP 档（bitcask_embedder_openai / _anthropic）
%%     {custom, bitcask_embedder_llama} — 本地 llama.cpp（priv/bitcask_llama.so）
%%     {custom, bitcask_embedder_proxy} — 转给 bitcask_embedder_server / 池进程
%%   核心按**模块名**在运行期解析 openai / anthropic 这两个别名，不在编译期依赖
%%   bitcask_vector；没装 bitcask_vector 时 new/2 返回
%%   {error, {provider_unavailable, Provider, Module}}，而不是 undef 崩溃。
%%   {custom, Mod} 永远可用——自己实现回调的 provider 不需要 bitcask_vector。
%%
%%   用法（装了 bitcask_vector 时）：
%%       {ok, Ctx} = bitcask_embedder:new(openai, #{
%%           url   => "http://localhost:8080/v1/embeddings",
%%           model => <<"qwen3-embedding">>,
%%           dim        => 2560,           %% 模型原生维度
%%           vector_dim => 1024            %% 可选 MRL 截断维度（≤dim；缺省=dim）
%%       }),
%%       {ok, Vec} = bitcask_embedder:embed(Ctx, <<"hello">>),
%%       Dim       = bitcask_embedder:dim(Ctx),         %% 原生维度
%%       VDim      = bitcask_embedder:vector_dim(Ctx).  %% 落库维度
%%
%%   各 provider 的配置项见 bitcask_vector 的文档（apps/bitcask_vector/README.md）。
%%
%%   自定义 provider：实现 init/1 + embed/2（embed_batch/2 可选），通过
%%   {custom, Module} 注册。
%%
%%   Vec 格式 = f32 LE 二进制（Dim×4 字节），与 NIF 跨界 / DocValue
%%   存储格式一致。
%% -------------------------------------------------------------------
-module(bitcask_embedder).

%% Framework API (new — context-based, runtime dynamic)
-export([new/2, embed/2, embed_batch/2, dim/1, vector_dim/1]).

-export_type([ctx/0]).

%% -------------------------------------------------------------------
%% Context type — 普通 map，无需 hrl，跨模块安全。
%%
%% MRL（Matryoshka Representation Learning）：
%%   dim        = 模型**原生**输出维度（模型真实产出的向量长度）。
%%   vector_dim = MRL 截断目标 = 实际落库 / HNSW 维度（≤ dim；缺省 = dim）。
%% 二者不一致时，embed 请求会带 dimensions=>vector_dim，让服务端按 MRL
%% 截断+重归一。落库/检索维度一律以 vector_dim 为准。
%% -------------------------------------------------------------------
-type ctx() :: #{
    module     := module(),       %% provider 实现模块
    dim        := pos_integer(),  %% 模型原生维度
    vector_dim => pos_integer(),  %% MRL 落库维度（缺省 = dim）
    config     := map()           %% provider-specific 配置（url/model/api_key...）
}.

%% -------------------------------------------------------------------
%% Provider behaviour — 自定义 provider 实现这两个回调。
%%
%% init/1:  接收用户 Opts map，返回 {ok, ctx()}。
%%          必须在返回的 ctx 中填入 module/dim/config 三个字段。
%% embed/2: 接收 ctx 的 config map + Text binary，返回 {ok, Vec} | {error,_}。
%%          注意：框架调用时只传 config 子 map，不是完整 ctx。
%% -------------------------------------------------------------------
-callback init(Opts :: map()) -> {ok, ctx()} | {error, term()}.
-callback embed(Config :: map(), Text :: binary()) -> {ok, Vec :: binary()} | {error, term()}.

%% embed_batch/2（**可选**）：一次编码多条。provider 没实现时框架自动退化成
%% 逐条调 embed/2，结果形状完全一致，所以调用方不必关心 provider 支不支持。
-callback embed_batch(Config :: map(), [binary()]) ->
    {ok, [{ok, binary()} | {error, term()}]} | {error, term()}.

%% 旧式 embed/1 + dim/0 回调已删除（6.7.0）：框架从不调用它们，维度走 ctx
%% 的 dim / vector_dim。provider 只需实现 init/1 + embed/2，embed_batch/2 可选。
-optional_callbacks([embed_batch/2]).

%% -------------------------------------------------------------------
%% Framework: 构建 provider 上下文
%% -------------------------------------------------------------------
%%
%% Provider → 实现模块：openai / anthropic 是 bitcask_vector 里两个 HTTP 模块的别名，
%% {custom, Mod} 就是 Mod 本身。模块在运行期按名字加载（code:ensure_loaded/1），
%% 加载不到 → {error, {provider_unavailable, Provider, Module}}：没把 bitcask_vector
%% 加进依赖时给一个说得清的错，而不是 undef 崩溃。
%% -------------------------------------------------------------------
-spec new(Provider, Opts) -> {ok, ctx()} | {error, term()}
    when Provider :: openai | anthropic | {custom, module()},
         Opts    :: map().
new(Provider, Opts) ->
    case provider_module(Provider) of
        {ok, Module} ->
            case code:ensure_loaded(Module) of
                {module, Module} -> Module:init(Opts);
                {error, _}       -> {error, {provider_unavailable, Provider, Module}}
            end;
        error ->
            {error, {bad_provider, Provider}}
    end.

%% 别名表。⚠️ 只放 bitcask_vector 里**稳定的公开模块名**——它们是核心与 bitcask_vector
%% 之间唯一的「按名字」约定（见 doc/api-zh.md 的 embedder 一节）。
provider_module(openai)                              -> {ok, bitcask_embedder_openai};
provider_module(anthropic)                           -> {ok, bitcask_embedder_anthropic};
provider_module({custom, Module}) when is_atom(Module) -> {ok, Module};
provider_module(_)                                   -> error.

%% -------------------------------------------------------------------
%% Framework: 使用上下文 embed
%% -------------------------------------------------------------------
-spec embed(ctx(), binary()) -> {ok, binary()} | {error, term()}.
embed(#{module := M, config := Cfg}, Text) when is_binary(Text) ->
    M:embed(Cfg, Text).

%% -------------------------------------------------------------------
%% Framework: 批量 embed
%%
%% 返回 {ok, [{ok,Vec} | {error,Reason}]} —— **逐条**结果，顺序与输入一一对应。
%% 一条失败不影响其它条：索引场景下整批失败会逼调用方丢掉整批或退化成逐条
%% 重试，两个都更差。
%%
%% provider 实现了 embed_batch/2 就用它（llama 后端一次 decode 喂多条，是索引
%% 侧的主要吞吐杠杆）；没实现就在这里退化成逐条 embed/2 —— 结果形状一致，
%% 调用方不必知道 provider 支不支持。
%% -------------------------------------------------------------------
-spec embed_batch(ctx(), [binary()]) ->
          {ok, [{ok, binary()} | {error, term()}]} | {error, term()}.
embed_batch(#{module := M, config := Cfg}, Texts) when is_list(Texts) ->
    _ = code:ensure_loaded(M),
    case erlang:function_exported(M, embed_batch, 2) of
        true  -> M:embed_batch(Cfg, Texts);
        false -> {ok, [M:embed(Cfg, T) || T <- Texts]}
    end.

%% -------------------------------------------------------------------
%% Framework: 取维度
%%   dim/1        — 模型原生维度。
%%   vector_dim/1 — 落库 / 检索维度（MRL 目标；缺省 = dim）。open 用它推出
%%                  集合的 {vector_dim, N}，put/查询的向量长度也以它为准。
%% -------------------------------------------------------------------
-spec dim(ctx()) -> pos_integer().
dim(#{dim := D}) -> D.

-spec vector_dim(ctx()) -> pos_integer().
vector_dim(#{vector_dim := V}) -> V;
vector_dim(#{dim := D})        -> D.
