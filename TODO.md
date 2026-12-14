# TODO（16.0.0 / C3 向量拆分收尾）

C3（向量生成拆为 `apps/bitcask_vector` + llama.cpp v1.0.0 → v1.1.1）= 16.0.0，代码已写完、测过，**未提交**。

## 1. 挪 llama.cpp 子模块 ✅（2026-12-14 已做，已暂存）

已执行 `git mv third_party/llama.cpp apps/bitcask_vector/third_party/llama.cpp`，子模块切到 v1.1.1（`1579b02`），
`.gitmodules` 的 `path` 已改、`branch = v1.1.1`；`.gitmodules` 与两处 gitlink 已在索引里（`git diff --cached --stat` 三行），
其余改动仍未暂存——提交时 `git add -A` 一起进去即可。

submodule 的**名字**仍是 `third_party/llama.cpp`（`git mv` 不改名字，不影响使用）；想改成新路径要同时改 `.gitmodules` 的
`[submodule "…"]`、`.git/config` 与 `.git/modules/` 下的目录名。

## 2. 版本号

已定 **16.0.0**（2026-12-14）：四个应用的 `vsn`、根与各应用 CHANGELOG、README、ROADMAP、TASK C3-7 都已改。

## 3. 下游

- litegate 只用 KV / 检索，不受影响（已核对：不引用任何 embedder 模块）。
- 用到 `{embedder, {openai, _}}` / `{embedder, Name}` / `bitcask_embedder_llama` 的下游要加
  `{bitcask_vector, {git_subdir, Url, {tag, …}, "apps/bitcask_vector"}}`。

## 4. 没做的

- 没有 CUDA 机器：CUDA 后端只核对了 CMake 配置路径（`BITCASK_LLAMA_CUDA=AUTO` 在无 Toolkit 时安静跳过），没编没跑。
- `apps/bitcask/priv/` 下拆分前留下的 `libggml*` / `libllama*`（未跟踪的构建产物）已在 .13 上删掉；别的检出要 `rebar3 clean` 一次。
