# bitcask_vector changelog (English)

中文版见 [`CHANGELOG.md`](CHANGELOG.md). Version numbers follow bitcask at the repository root.

## [16.1.2] — 2026-12-16

No changes in this application; the version follows `bitcask` 16.1.2 (libbitcask bumped to 15.1.2). Details in the root `CHANGELOG_EN.md`.

## [16.1.1] — 2026-12-16

No changes in this application; the version follows `bitcask` 16.1.1 (libbitcask bumped to 15.1.1). Details in the root `CHANGELOG_EN.md`.

## [16.1.0] — 2026-12-15

No changes in this application; the version follows `bitcask` 16.1.0 (libbitcask bumped to 15.1.0). Details in the root `CHANGELOG_EN.md`.

## [16.0.0] — 2026-12-14

New application, first released with `bitcask` 16.0.0: the vector-generation part split out of the core (root TASK C3).

### Added

- The `bitcask_vector` application (`bitcask_vector_app` / `bitcask_vector_sup`): an embedder process / pool configured through the
  application env `{embedder, Spec}` now hangs under `bitcask_vector_sup` (it used to be under `bitcask_sup`). When this env is unset, the
  pre-split location `{bitcask, [{embedder, Spec}]}` is still read, with a deprecation warning.
- A separate CMake project (`CMakeLists.txt`, `cmake/FindErlang.cmake`) with its own build tree `_build/cmake-vector`, apart from the core's
  `_build/cmake`. The rebar hook now passes the environment variables `BITCASK_LLAMA_CUDA` / `BITCASK_LLAMA_VULKAN` to CMake (before the split
  they could only be set by running cmake by hand).

### Changed

- Moved from the core (module names unchanged): `bitcask_embedder_openai`, `bitcask_embedder_anthropic`, `bitcask_embedder_llama`,
  `bitcask_embedder_server`, `bitcask_embedder_pool`, `bitcask_embedder_proxy`, `bitcask_embedder_util`, `bitcask_llama_nifs`; the NIF sources
  `cpp/llama/`, `scripts/detect-llama-backends.sh`, the docs `doc/local-embedding-{zh,en}.md`, the tests `bitcask_embedder_server_tests` /
  `bitcask_embedder_util_tests` / `bitcask_llama_tests`, and the manual live-endpoint test (`bitcask_vector_live_tests`).
- The llama.cpp submodule moves with the application: repository-root `third_party/llama.cpp` → `apps/bitcask_vector/third_party/llama.cpp`,
  bumped **v1.0.0 → v1.1.1**. The NIF forward pass uses the v1.1 batch API: `llama_batch_ext_init` / `llama_batch_ext_add_token` /
  `llama_batch_ext_set_pos` / `llama_batch_ext_set_output_embd` + `llama_process(ctx, ENCODE | DECODE, batch)` (upstream deprecated
  `llama_batch_init` / `llama_decode` / `llama_encode`). Chunking limits are unchanged (batch capacity = `n_batch`, sequence-id limit =
  `n_seq_max`); a failure while building the batch is the new error `{error, {batch_failed, Msg}}`. The build no longer sets the deprecated
  `LLAMA_CURL`, and explicitly turns off `LLAMA_CONNECT` (new in v1.1; it downloads a prebuilt binary).
- `bitcask_llama_nifs` loads the NIF from, and points ggml's backend discovery at, `code:priv_dir(bitcask_vector)` (it used to be bitcask's priv).
- `bitcask_embedder_proxy:init/1` (the path behind `bitcask:open(Dir, [{embedder, ServerRef}])`) first calls
  `application:ensure_all_started(bitcask_vector)` and returns `{error, {bitcask_vector_app_start_failed, Reason}}` when it cannot start, so an
  embedder process configured in the env is always up before it is referenced by name (before the split, `bitcask:open/2` starting the bitcask
  application took care of that).
