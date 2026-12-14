# bitcask_vector

bitcask 的**向量生成**部分：embedding provider（OpenAI 兼容 / Anthropic 兼容 HTTP 端点、本地 llama.cpp）、embedder 进程与池、
本地嵌入 NIF（`priv/bitcask_llama.so`）以及它 vendored 的 llama.cpp（子模块 `third_party/llama.cpp`，tag `v1.1.1`）。
与 bitcask 在同一仓库，是独立的 OTP 应用（依赖 `kernel`、`stdlib`、`bitcask`）；bitcask 核心不依赖它。

向量**存储与检索**（HNSW / IVF-RaBitQ / DiskANN 引擎、`search_vector` / `vector_rank` / `search_hybrid`、`{vector_dim, N}` 等打开选项、
Cypher 的 `embedding` 属性与 `<=>`）是 libbitcask 引擎的一部分，留在核心 `bitcask`；本应用只负责把文本变成向量。

- 本地嵌入后端（构建、GPU、多卡池、排错）：[`doc/local-embedding-zh.md`](doc/local-embedding-zh.md) / [`doc/local-embedding-en.md`](doc/local-embedding-en.md)
- 任务与更新日志：[`TASK.md`](TASK.md)、[`CHANGELOG.md`](CHANGELOG.md) / [`CHANGELOG_EN.md`](CHANGELOG_EN.md)

## 与核心的分界

核心只留 embedder **契约** `bitcask_embedder`（provider behaviour、上下文 map `#{module, config, dim, vector_dim}`、`embed` /
`embed_batch` 分派）。`bitcask:open/2` 的 `{embedder, _}` 三种写法不变：

| 写法 | 谁实现 | 需要 bitcask_vector？ |
|---|---|---|
| `{embedder, {openai \| anthropic, Cfg}}` | `bitcask_embedder_openai` / `_anthropic`（本应用） | 要 |
| `{embedder, ServerRef}`（pid / 注册名 / `{global,_}` / `{via,_,_}`） | `bitcask_embedder_proxy` → `bitcask_embedder_server` / `_pool`（本应用） | 要 |
| `{embedder, {{custom, Mod}, Cfg}}` | 你自己的 `Mod`（实现 `bitcask_embedder` 回调） | 不要（`Mod` 是 `bitcask_embedder_llama` 时要） |

核心按**模块名**在运行期解析 `openai` / `anthropic` / `ServerRef`，编译期不依赖本应用；没装本应用时 `bitcask:open/2` 返回
`{error, {provider_unavailable, Provider, Module}}`。模块名（`bitcask_embedder_*`、`bitcask_llama_nifs`）与拆分前完全相同，
调用这些模块的代码不用改，只要把本应用加进依赖：

```erlang
%% rebar.config（下游）
{deps, [
  {bitcask,        {git_subdir, "https://github.com/…/bitcask.git", {tag, "…"}, "apps/bitcask"}},
  {bitcask_vector, {git_subdir, "https://github.com/…/bitcask.git", {tag, "…"}, "apps/bitcask_vector"}}
]}.
```

## 用法

```erlang
%% HTTP 端点：不需要进程，open 时建上下文
H = bitcask:open("/tmp/v", [read_write, {analyzer, whitespace},
                            {embedder, {openai, #{url => "http://localhost:8080/v1/embeddings",
                                                  model => <<"qwen3-embedding">>, dim => 2560}}}]),
ok = bitcask:put(H, <<"d1">>, #{text => <<"hello world">>}),          %% 自动 embed
{ok, Hits} = bitcask:search_vector(H, {text, <<"hello">>}, 5).        %% 查询也自动 embed
```

本地模型走进程（权重只装一份、多个库共用）。在 `sys.config` 里配，由 `bitcask_vector_sup` 起：

```erlang
{bitcask_vector, [
  {embedder, #{name     => my_embedder,
               provider => {custom, bitcask_embedder_llama},
               config   => #{model_path => <<"/models/Qwen3-Embedding-0.6B-Q8_0.gguf">>,
                             pooling => last, n_ctx => 512}}}
]}.
```

```erlang
H = bitcask:open(Dir, [read_write, {analyzer, whitespace}, {embedder, my_embedder}]).
```

`bitcask:open/2` 收注册名时会先 `ensure_all_started(bitcask_vector)`，配置写错（起不来）返回
`{error, {bitcask_vector_app_start_failed, _}}`。

⚠ **兼容**：拆分前这个配置写在 `{bitcask, [{embedder, Spec}]}` 下。`bitcask_vector` 的 env 没配时仍读旧位置（打一条 deprecation
warning），已有的 `sys.config` 不用马上改。

## 构建与测试（仓库根目录）

```sh
rebar3 compile                                  # 纯 Erlang：HTTP provider、进程 / 池都可用；不碰 llama.cpp
BITCASK_WITH_LLAMA=1 rebar3 compile             # 再加本地嵌入 NIF：拉 apps/bitcask_vector/third_party/llama.cpp、
                                                # CMake 构建树 _build/cmake-vector、产物平铺进 apps/bitcask_vector/priv/
BITCASK_WITH_LLAMA=1 BITCASK_LLAMA_CUDA=ON rebar3 compile    # GPU 后端开关（AUTO 缺省 | ON | OFF；Vulkan 同理）
rebar3 eunit --app bitcask_vector               # 本应用的测试（mock provider，不需要模型）
BITCASK_WITH_LLAMA=1 BITCASK_TEST_GGUF=/models/Qwen3-Embedding-0.6B-Q8_0.gguf \
  rebar3 eunit --module=bitcask_llama_tests     # 带真模型的那一档
apps/bitcask_vector/scripts/detect-llama-backends.sh         # 构建机 / 部署机缺什么 GPU 依赖
```
