# bitcask_vector 任务

bitcask 的向量生成部分（embedding provider、embedder 进程 / 池、本地 llama.cpp NIF），从核心拆出来的同仓库独立应用。
拆分本身记在仓库根 [`TASK.md`](../../TASK.md) 的 **C3**；本文件记本应用之后的任务。拆分前的历史（M7 本地嵌入后端、M13 / M15 llama.cpp 升级、
M14 嵌入槽位等）仍在根 TASK.md。路径都相对本应用目录。

---

## L1 — llama.cpp 升级 v1.0.0 → v1.1.1（随 C3，16.0.0）

> 上游 tag `v1.1.1`（`1579b02`，2026-12-04）。v1.1.0 起旧批接口（`llama_batch` / `llama_batch_init` / `llama_batch_free` /
> `llama_decode` / `llama_encode`）标为 DEPRECATED，新接口 `llama_batch_ext_*` + `llama_process`。构建开关名与语义不变；
> `LLAMA_CURL` 已废弃，新增 `LLAMA_CONNECT`（缺省 OFF，开了会下载预编译二进制）。

| 编号 | 任务 | 状态 |
|---|---|---|
| **L1-1** | 影响面核对：`include/llama.h` / `ggml*.h` / 顶层与 ggml 的 CMakeLists 逐项比对 v1.0.0 → v1.1.1；NIF 用到的其余函数（model / context / vocab / memory / embeddings_seq）签名不变。 | ✅ |
| **L1-2** | `cpp/llama/nif_llama.cpp` 前向改新批接口：`BatchExt`（RAII）+ `batch_add_sequence`（`add_token` → `set_pos` → `set_output_embd`）+ `run_forward`（`llama_process`，ENCODE / DECODE 按 `llama_model_has_encoder`）；单条与批量两条路共用；批构造失败报 `{error, {batch_failed, Msg}}`。 | ✅ |
| **L1-3** | 构建开关：去掉 `LLAMA_CURL`、显式 `LLAMA_CONNECT=OFF`；本工程全局 C++17，不再需要拆分前「收窄到 17 再还回 23」那一手。 | ✅ |
| **L1-4** | 回归：`BITCASK_WITH_LLAMA=1` 构建（14 个 CPU 变体 + Vulkan，NIF 零告警）、`bitcask_llama_tests` 真模型档（Qwen3-Embedding-0.6B-Q8_0）25/25。CUDA 无机器，未编。 | ✅ |
