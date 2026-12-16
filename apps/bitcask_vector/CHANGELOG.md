# bitcask_vector 更新日志（中文）

English version: [`CHANGELOG_EN.md`](CHANGELOG_EN.md)。版本号与仓库根目录的 bitcask 同步。

## [16.1.2] — 2026-12-16

本应用没有变化，版本号跟随 `bitcask` 16.1.2（libbitcask 升 15.1.2）。明细见根目录 `CHANGELOG.md`。

## [16.1.1] — 2026-12-16

本应用没有变化，版本号跟随 `bitcask` 16.1.1（libbitcask 升 15.1.1）。明细见根目录 `CHANGELOG.md`。

## [16.1.0] — 2026-12-15

本应用没有变化，版本号跟随 `bitcask` 16.1.0（libbitcask 升 15.1.0）。明细见根目录 `CHANGELOG.md`。

## [16.0.0] — 2026-12-14

新应用，随 `bitcask` 16.0.0 首发：从核心拆出来的向量生成部分（根 TASK C3）。

### Added

- 应用 `bitcask_vector`（`bitcask_vector_app` / `bitcask_vector_sup`）：application env `{embedder, Spec}` 配的 embedder 进程 / 池挂在
  `bitcask_vector_sup` 下（拆分前在 `bitcask_sup`）；env 没配时退回读拆分前的位置 `{bitcask, [{embedder, Spec}]}`，打 deprecation warning。
- 独立的 CMake 工程（`CMakeLists.txt`、`cmake/FindErlang.cmake`）：构建树 `_build/cmake-vector`，与核心的 `_build/cmake` 分开。
  rebar hook 新增把环境变量 `BITCASK_LLAMA_CUDA` / `BITCASK_LLAMA_VULKAN` 传给 CMake（拆分前只能手跑 cmake 才设得了）。

### Changed

- 从核心搬来（模块名不变）：`bitcask_embedder_openai`、`bitcask_embedder_anthropic`、`bitcask_embedder_llama`、`bitcask_embedder_server`、
  `bitcask_embedder_pool`、`bitcask_embedder_proxy`、`bitcask_embedder_util`、`bitcask_llama_nifs`；NIF 源码 `cpp/llama/`、
  `scripts/detect-llama-backends.sh`、文档 `doc/local-embedding-{zh,en}.md`、测试 `bitcask_embedder_server_tests` /
  `bitcask_embedder_util_tests` / `bitcask_llama_tests`、真实端点手动用例（`bitcask_vector_live_tests`）。
- llama.cpp 子模块跟着应用走：仓库根 `third_party/llama.cpp` → `apps/bitcask_vector/third_party/llama.cpp`，并 **v1.0.0 → v1.1.1**。
  NIF 前向改用 v1.1 的批接口：`llama_batch_ext_init` / `llama_batch_ext_add_token` / `llama_batch_ext_set_pos` /
  `llama_batch_ext_set_output_embd` + `llama_process(ctx, ENCODE | DECODE, batch)`（旧的 `llama_batch_init` / `llama_decode` /
  `llama_encode` 已被上游标为 DEPRECATED）。切块上限不变（批容量 = `n_batch`、序列号上限 = `n_seq_max`）；批构造失败新增错误
  `{error, {batch_failed, Msg}}`。构建开关不再设已废弃的 `LLAMA_CURL`，显式关掉 v1.1 新增的 `LLAMA_CONNECT`（会下载预编译二进制）。
- `bitcask_llama_nifs` 从 `code:priv_dir(bitcask_vector)` 加载 NIF 并交给 ggml 做后端发现（拆分前是 `bitcask` 的 priv）。
- `bitcask_embedder_proxy:init/1`（`bitcask:open(Dir, [{embedder, ServerRef}])` 走的路）先 `application:ensure_all_started(bitcask_vector)`，
  起不来返回 `{error, {bitcask_vector_app_start_failed, Reason}}`——env 里配的 embedder 进程按名字引用前一定已经起来
  （拆分前由 `bitcask:open/2` 启动 bitcask 应用顺带完成）。
