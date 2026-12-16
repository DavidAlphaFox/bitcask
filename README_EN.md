# Bitcask — A Log-Structured Hash Table for Fast Key/Value Data with BM25 Full-Text Search & Vector Retrieval

[中文](README.md) | [![CI](https://github.com/basho/bitcask/workflows/CI/badge.svg)](https://github.com/basho/bitcask/actions)

📖 **API reference**: [English](doc/api-en.md) · [中文](doc/api-zh.md) · 📝 [Changelog](CHANGELOG_EN.md) · 🗺️ [Roadmap](ROADMAP_EN.md)

Bitcask is a log-structured hash table for fast key/value data, written in C++23
with an Erlang NIF interface. On-disk format uses typed records (`kDoc`/`kTombstone`)
with per-write ordinal numbers and optional DocValue encoding (text + vector + metadata).

Features include BM25 full-text search, approximate nearest-neighbor vector
retrieval (three selectable engines: `hnsw` in-memory graph / `ivfrq` disk tier /
`diskann` experimental), and RRF hybrid search that fuses both ranking signals.

The implementation is a single C++23 NIF (`apps/bitcask/cpp/`) with a thin Erlang facade (`apps/bitcask/src/bitcask.erl`).
All operations go through `bitcask_cpp_nifs` → `apps/bitcask/priv/bitcask_cpp.so`.

## Layout and use as a dependency

The repository is a rebar3 umbrella project:

| Directory | Contents |
|---|---|
| `apps/bitcask/` | the core: Erlang facade (`src/`, `include/`, `test/`), C++23 NIF (`cpp/`, `CMakeLists.txt`, `cmake/`), submodule (`third_party/libbitcask`), `priv/`, `scripts/`, `examples/` |
| `apps/bitcask_cypher/` | the graph query language (openCypher), using only the core's public API (see its `README.md`) |
| `apps/bitcask_sag/` | the SAG retrieval family (judge-driven multi-hop retrieval + graph expansion): capabilities only, no models; uses only the core's public API (see its `README.md`) |
| `apps/bitcask_vector/` | vector generation: embedding providers (OpenAI / Anthropic-compatible HTTP, local llama.cpp), embedder processes and pools, the local embedding NIF and its llama.cpp submodule (see its `README.md`) |
| `doc/`, `README*`, `CHANGELOG*`, `TASK.md`, `ROADMAP*` | project documentation |

Depending on the core from another rebar3 project (`git_subdir` needs rebar3 3.14+):

```erlang
{deps, [{bitcask, {git_subdir, "https://github.com/DavidAlphaFox/bitcask.git", {tag, "<version>"}, "apps/bitcask"}}]}.
```

For the embedding providers (openai / anthropic / local llama; split out of the core in 16.0.0) add the vector-generation application too:

```erlang
{bitcask_vector, {git_subdir, "https://github.com/DavidAlphaFox/bitcask.git", {tag, "<version>"}, "apps/bitcask_vector"}}
```

rebar3 clones the whole repository and runs the build hooks in `apps/bitcask` (submodule init, CMake for the NIF, with the build
tree in your project's `_build/cmake`). 12.1.0 and earlier are still depended on as `{git, Url, {tag, …}}`. ⚠️ The 13.1.0 tag's
submodule hook fails under git_subdir (wrong submodule path); fixed from 13.1.1.

## Build

### rebar3 (Erlang + C++ NIF)

```sh
rebar3 compile        # builds apps/bitcask/priv/bitcask_cpp.so
rebar3 eunit          # Erlang/NIF tests (eunit)
rebar3 do xref, dialyzer
```

Erlang ≥ 22.0 required. The C++ NIF build additionally needs the **ICU
development package** (since 6.3: Debian/Ubuntu `libicu-dev`, Fedora
`libicu-devel`, macOS `brew install icu4c`) — the system ICU is the default;
only when missing does the build fall back to the vendored `third_party/icu`
(380 MB, deliberately skipped by `--recursive`).

Vector generation (embedding providers, embedder processes / pools, local
llama.cpp) lives in the separate application `apps/bitcask_vector/`; the core does
not depend on it — add it as a dependency when you use `{embedder, {openai, _}}` and
friends. Its optional local embedding backend (llama.cpp) is **off by default**:

```sh
BITCASK_WITH_LLAMA=1 rebar3 compile   # + apps/bitcask_vector/priv/bitcask_llama.so and the vendored ggml/llama libs
```

Leaving it off means no submodule fetch, no CMake run, no extra target. The
llama.cpp submodule is `apps/bitcask_vector/third_party/llama.cpp` (tag `v1.1.1`). See
[apps/bitcask_vector/doc/local-embedding-en.md](apps/bitcask_vector/doc/local-embedding-en.md).

### CMake (C++ tests + benchmarks)

```sh
cmake -S apps/bitcask -B _build/cmake -DBUILD_TESTING=ON
cmake --build _build/cmake -j
ctest --test-dir _build/cmake --output-on-failure   # 400+ GoogleTests
```

Sanitizers (one at a time — ASan and TSan are mutually exclusive):

```sh
cmake -S apps/bitcask -B _build/asan -DCMAKE_BUILD_TYPE=Debug \
    -DBITCASK_SANITIZE=address,undefined -DBUILD_TESTING=ON
cmake -S apps/bitcask -B _build/tsan -DCMAKE_BUILD_TYPE=Debug \
    -DBITCASK_SANITIZE=thread -DBUILD_TESTING=ON
```

Benchmarks (release only):

```sh
cmake -S apps/bitcask -B _build/bench -DCMAKE_BUILD_TYPE=Release \
    -DBITCASK_BUILD_BENCHMARKS=ON -DBUILD_TESTING=OFF
cmake --build _build/bench -j
_build/bench/cpp/bench/bitcask_bench
```

## Quick start (`rebar3 shell`)

Build the NIF and drop into an Erlang shell with the app on the path:

```sh
rebar3 shell        # runs `rebar3 compile` first, then starts the REPL
```

**Key/value mode** — plain binary values:

```erlang
1> R = bitcask:open("/tmp/db", [read_write]).   % returns {CaskRef, EmbedderCtx}
{#Ref<0.1234.5678.90>,undefined}
2> bitcask:put(R, <<"k">>, <<"hello">>).
ok
3> bitcask:get(R, <<"k">>).
{ok,<<"hello">>}
4> bitcask:close(R).
ok
```

**Ordered range queries** (6.0.0) — walk `[Lo, Hi)` in key lexicographic order at
O(range) cost instead of filtering the whole table. Either bound may be
`undefined` for unbounded:

```erlang
1> R = bitcask:open("/tmp/db", [read_write]).
2> [bitcask:put(R, <<"user:", (integer_to_binary(N))/binary>>, <<"v">>)
    || N <- lists:seq(1, 3)].
3> bitcask:range(R, {<<"user:">>, <<"user;">>}).     % prefix scan: `;` is the byte after `:`
[{<<"user:1">>,<<"v">>},{<<"user:2">>,<<"v">>},{<<"user:3">>,<<"v">>}]
4> bitcask:range_fold(R, {<<"user:">>, undefined}, [{prefetch, 64}],
                      fun(K, _V, _T, _O, Acc) -> [K | Acc] end, []).
[<<"user:3">>,<<"user:2">>,<<"user:1">>]
```

> ⚠️ Ranges are **per-key weakly consistent** (writes concurrent with the
> iteration may be partially visible) — this is not `fold/3`'s snapshot
> semantics. Keep using `fold` when you need a snapshot.
> When the OKI is unavailable the cause is split across two codes: a read-only /
> `merge_only` open of a directory that never built one → `{error, no_index}`
> (reopen read-write and it builds); a writable open whose rebuild failed →
> `{error, index_rebuild_failed}` (IO/environment problem — **the data is there,
> only the index is missing**).

**Atomic batches and multi-key transactions** (6.0.0) — after a crash or power
loss, the batch either fully applies or does not apply at all:

```erlang
1> bitcask:put_batch_atomic(R, [{put, <<"a">>, <<"1">>},
                                {put, <<"b">>, <<"2">>},
                                {remove, <<"old">>}]).
ok
2> bitcask:txn_commit(R, [{put, <<"x">>, <<"1">>}, {put, <<"y">>, <<"2">>}]).
ok
3> bitcask:txn_commit(R, [{put, <<"d">>, <<"1">>}, {put, <<"d">>, <<"2">>}]).
{error,{invalid_option,<<"txn: duplicate key in ops">>}}      % zero side effects
```

> `txn_commit` adds validation on top of `put_batch_atomic` (non-empty, non-empty
> keys, no duplicates, no `_txn:` prefix); its optional third argument is
> `sync_on_commit` (default) or `no_sync`.
> Since libbitcask **12.0.1**, both publish whole batches atomically to
> concurrent readers: a reader sees either the entire batch or none of it.
> ⚠️ This is still not snapshot isolation: whole commits can interleave, and
> overlapping unconditional commits remain last-writer-wins.
> **Preconditions (optimistic concurrency, libbitcask 8.0.0)**: an op may carry
> `Cond :: absent | {ord, N}` — `{put, K, V, Cond}` / `{remove, K, Cond}` /
> `{check, K, Cond}` (validate only), with `N` from `bitcask:get_with_ord/2`.
> Conditions are checked under the engine write lock against the pre-batch state;
> any failure → `{error, {conflict, OpIndex}}` with zero side effects (re-read and
> retry); `put_batch_atomic(H, Ops, [return_ords])` returns each op's LSN. ⚠️ **The first call lazily upgrades the
> directory's meta to v6**, after which readers older than upstream 5.1.0 cannot
> open it.

**Transactions (isolation)** (`bitcask_txn`, 6.5.1) — adds isolation on top
of atomic batches: pessimistic 2PL + deadlock detection + automatic restart (the
single-node version of Mnesia's trio), zero engine changes, pure OTP:

```erlang
1> bitcask_txn:transaction(R, fun(Tx) ->
       {ok, A} = bitcask_txn:read(Tx, <<"a">>),          % read lock
       {ok, B} = bitcask_txn:read(Tx, <<"b">>),
       ok = bitcask_txn:write(Tx, <<"a">>, integer_to_binary(binary_to_integer(A) - 30)),
       ok = bitcask_txn:write(Tx, <<"b">>, integer_to_binary(binary_to_integer(B) + 30)),
       moved                                             % commit = one txn_commit batch
   end).
{atomic,moved}
2> [bitcask:get(R, K) || K <- [<<"a">>, <<"b">>]].
[{ok,<<"70">>},{ok,<<"30">>}]
3> bitcask_txn:transaction(R, fun(Tx) ->
       {ok, A} = bitcask_txn:read(Tx, <<"a">>),
       case binary_to_integer(A) < 1000 of
           true  -> bitcask_txn:abort(insufficient);    % nothing written, no restart
           false -> ok
       end
   end).
{aborted,insufficient}
4> bitcask_txn_locker:status().
#{waiting => 0,victims_other => 0,lock_wait_timeouts => 0,
  deadlocks_total => 0,locks => 0,prefix_locks => 0,shards => 8,txns => 0}
```

> Writes go into a per-process buffer and are expanded at commit, in key order,
> into a single `txn_commit/3`; a deadlock or lock-wait timeout discards the
> buffer and **re-runs Fun as is** (`{retries, N}`, default 10, exhausted →
> `{aborted, {retry_limit, N}}`); `{timeout, Ms}` is the total budget across
> restarts. ⚠️ **Fun must be side-effect free** (it may run more than once);
> ⚠️ the direct `bitcask:put/get` API bypasses the locks — mixing it with
> transactions that read via `read/2,3` is undefined; use
> `bitcask_txn:read_guarded/3` to mix safely (the version read becomes a commit
> condition, so a direct writer slipping in only makes the transaction re-run).
> Design: `doc/txn-layer-design-zh.md`. Same thing for the graph layer:
> `graphdb:transaction(R, fun(Tx) -> graphdb:put_edge_txn(Tx, 1, 7, 2) end)` — both
> endpoint adjacency heads are locked and committed in one batch; the graph's
> direct writes are conditional themselves, so the two can be mixed.

**Idempotency keys** (`{idem_key, K}`) — when the caller is killed mid-commit and
never sees the result, retrying with the same key is safe: a given K commits at
most once, and a repeat returns the first result without running Fun again:

```erlang
1> Pay = fun(Tx) -> {ok, A} = bitcask_txn:read(Tx, <<"a">>, write),
                    New = binary_to_integer(A) - 30,
                    ok = bitcask_txn:write(Tx, <<"a">>, integer_to_binary(New)),
                    {paid, New} end.
2> bitcask_txn:transaction(R, Pay, [{idem_key, <<"order-42">>}]).
{atomic,{paid,70}}
3> bitcask_txn:transaction(R, Pay, [{idem_key, <<"order-42">>}]).   % not charged again
{atomic,{paid,70}}
4> bitcask:get(R, <<"a">>).
{ok,<<"70">>}
5> bitcask_txn:idem_lookup(R, <<"order-42">>).
{ok,{paid,70}}
6> bitcask_txn:idem_purge(R, 7*86400).                               % drop markers older than 7 days
{ok,0}
```

> The marker commits atomically in the same batch as the data; keys starting
> with `<<0, "bitcask_txn:idem:">>` are reserved. The marker stores Fun's
> result — add `{idem_result, false}` for transactions with large results (a
> repeat then returns `{atomic, idem_replayed}`). Markers never expire on their
> own — run `idem_purge` periodically (streaming scan, chunked deletes,
> `{chunk, N}` sets the chunk size).

**BM25 full-text search** — open with `{analyzer, ...}` to enable. Each `put`
indexes the value; results are `{ok, [{Key, Ord, Score}, ...]}` sorted by score:

```erlang
%% analyzer: whitespace (English) | ngram (CJK n-gram) | jieba (Chinese segmentation)
1> R = bitcask:open("/tmp/idx", [read_write, {analyzer, whitespace}]).
{#Ref<0.9876.5432.10>,undefined}
2> bitcask:put(R, <<"d1">>, <<"the quick brown fox">>).
ok
3> bitcask:put(R, <<"d2">>, <<"a lazy brown dog">>).
ok
4> bitcask:search_text(R, <<"brown">>).               % both match
{ok,[{<<"d2">>,1,0.18232},{<<"d1">>,0,0.18232}]}
5> bitcask:search_phrase(R, <<"quick brown">>).       % only d1 has them adjacent
{ok,[{<<"d1">>,0,0.69315}]}
6> bitcask:search_fuzzy(R, <<"quikc">>, 2).           % typo, edit distance ≤ 2
{ok,[{<<"d1">>,0,0.69315}]}
7> bitcask:search_wildcard(R, <<"fox*">>).            % prefix wildcard
{ok,[{<<"d1">>,0,0.69315}]}
8> bitcask:close(R).
ok
```

> Calling any `search_*` on a cask opened **without** an analyzer returns
> `{error, no_index}`.

> **Synonyms** (v3.0.0): pass `{synonym_file, Path}` at open (one comma-separated
> synonym group per line); queries expand automatically. It is an open-time immutable
> config (replacing the removed runtime `set_synonym_map/2`) — swapping dictionaries
> at runtime requires reopening the database.

**Vector search** — requires index mode (`{analyzer, ...}`); the engine defaults to
`hnsw`, add `{vector_engine, ivfrq | diskann}` at open for a disk tier (fixed at
creation, not switchable at runtime). **Recommended
flow: pass the embedder as `{Provider, Cfg}` at open time; open builds the ctx
internally and auto-sets the collection dimension to the embedder's `vector_dim`
— no external `new`, no separate `{vector_dim, N}`.** Then `put #{text => ...}`
and queries auto-embed. `open` returns a `{CaskRef, EmbedderCtx}` tuple; pass it
as the handle:

```erlang
%% 1) Configure the embedder directly at open (Provider = openai|anthropic|{custom,Mod}).
%%    OpenAI-compatible endpoint, e.g. llama.cpp server / vLLM.
%%    ⚠️ anthropic is a placeholder: Anthropic has no public embedding endpoint
%%    today; the module follows the expected protocol but cannot be used
%%    against a real service (see the bitcask_embedder_anthropic module header).
1> H = bitcask:open("/tmp/vec", [read_write, {analyzer, whitespace},
1>     {embedder, {openai, #{
1>         url => "http://localhost:8080/v1/embeddings",
1>         model => <<"qwen3-embedding">>,
1>         dim => 2560,                    % model's native dimension
1>         vector_dim => 1024,             % optional MRL truncation (<=dim; default=dim)
1>         max_input_bytes => 32768,       % optional (default 32768)
1>         timeout_ms => 30000,            % optional (default 30000)
1>         connect_timeout_ms => 5000}}]). % optional (default 5000)
{#Ref<0.1.2.3>, #{module => bitcask_embedder_openai, dim => 2560,
                  vector_dim => 1024, config => #{...}}}
%% 2) put with just text → auto-embed on write
2> bitcask:put(H, <<"d1">>, #{text => <<"the quick brown fox">>}).
ok
%% 3) hybrid: omit the vector / pass auto → the handle's embedder embeds the query text
3> bitcask:search_hybrid(H, <<"fast brown animal">>).
{ok,[{<<"d1">>,0,0.0328}]}
%% 4) pure vector: pass {text, _} as the query → auto-embed (score is cosine sim, illustrative)
4> bitcask:search_vector(H, {text, <<"fast brown animal">>}).
{ok,[{<<"d1">>,0,0.83}]}
%% 5) use the embed/2 facade when you need the raw vector
5> {ok, Q} = bitcask:embed(H, <<"fast brown animal">>).
6> bitcask:close(H).
ok
```

> **MRL (Matryoshka)**: `dim` is always the model's native dimension; `vector_dim`
> is the MRL-truncated stored/query dimension (≤ dim, default = dim). When they
> differ, the embed request automatically carries `dimensions => vector_dim` so the
> server truncates + renormalizes per MRL (endpoint must support it).
>
> **Low-level path (no embedder)**: omit `embedder`, pass `{vector_dim, N}` instead;
> `put` with `#{text => T, vector => V}` carrying your own f32 little-endian vector
> (`V = << <<X:32/float-little>> || X <- Floats >>`), and pass a vector binary as the
> query. E.g. `vector_dim=4`, doc `[1,0,0,0]`, query `[0.9,0.1,0,0]` →
> `search_vector(H, V)` returns `{ok,[{<<"d1">>,0,0.99388}]}` (cosine = 0.9/√0.82).

> **Two tiers of embedder**: the HTTP tier (`openai` / `anthropic`) is stateless and
> wants concurrency — just write `{embedder, {openai, Cfg}}`, **no process to
> configure**. The built-in tier (the local model below) is stateful and must be
> serialized, so it runs in a `bitcask_embedder_server` process: configure
> `{embedder, #{name, provider, config}}` in the `bitcask_vector` application env, `bitcask_vector_sup`
> starts it, and casks refer to it as `{embedder, my_embedder}`. **All casks share
> one copy of the weights** and the lifecycle follows the process (`terminate/2`
> releases it — `bitcask:close/1` does **not**).
> ⚠️ If it is configured but fails to start (bad GGUF path, pooling resolving to
> NONE, …) the **whole bitcask_vector application fails to start**, on purpose: silently
> degrading to "no embeddings" is far more dangerous than dying, since you would
> only notice once the search results are wrong and the store is already dirty.
> `bitcask:open(Dir, [{embedder, my_embedder}])` surfaces this as
> `{error, {bitcask_vector_app_start_failed, _}}`.
> All provider / process modules live in `bitcask_vector`; without it in your deps,
> `{embedder, {openai, _}}` / `{embedder, Name}` fail at open with
> `{error, {provider_unavailable, Provider, Module}}`. `{custom, Mod}` needs nothing extra.
> Logic shared by both tiers (input truncation, dimension validation, MRL) lives in
> `bitcask_embedder_util`.

> **Local embedding (optional, not built by default)**: `{custom,
> bitcask_embedder_llama}` computes embeddings in-process via llama.cpp, with no
> HTTP endpoint. Enable with `BITCASK_WITH_LLAMA=1 rebar3 compile`; it produces a
> **second, independent NIF** (`apps/bitcask_vector/priv/bitcask_llama.so` plus a set of vendored
> ggml/llama shared libraries) and leaves the core `bitcask_cpp.so` untouched.
> ⚠️ This is **a different tier, not a replacement** for the HTTP endpoint: what
> runs on CPU is the 0.6B/1024-dim class, so switching tiers changes the stored
> dimension and means a full index rebuild — and ggml's `abort()` takes the whole
> node down with it. Trade-offs, measured numbers (35 ms per query; oversubscribing
> `n_threads` costs 20×) and troubleshooting are in
> [doc/local-embedding-en.md](apps/bitcask_vector/doc/local-embedding-en.md).

> **GPU (NVIDIA CUDA / Vulkan)**: **build time probes the SDK, run time probes the
> GPU** — different machines, so they are done separately. Both build switches
> default to `AUTO` (`BITCASK_LLAMA_CUDA` / `BITCASK_LLAMA_VULKAN`); at run time
> Erlang picks CUDA > Vulkan > CPU by itself (`backend => auto`), with **no
> per-machine configuration and no script**.
> ⚠️ On a multi-GPU box **only one card is used by default**: splitting an
> embedding model's layers across cards is a pessimization; what you want is data
> parallelism — N embedder processes each bound to a card (`gpu_index`).
> Previously: defaults to `AUTO` — compiled in whenever the build
> machine has a CUDA Toolkit (`BITCASK_LLAMA_CUDA=AUTO|ON|OFF`). Use `ON` for
> release builds; AUTO **silently** produces a CPU-only package on a machine
> without a toolkit. The CUDA runtime (cudart/cublas/cublasLt) is flattened into
> `apps/bitcask/priv/` by default — size is not a constraint, and it removes the whole "target
> is missing libcublas → ggml silently skips the backend → degrades to CPU" class
> of failure. Run `apps/bitcask_vector/scripts/detect-llama-backends.sh` first to probe the
> environment and verify what the runtime actually enumerates (`--build` asks about
> the SDK, `--runtime` about the GPU; the two halves can run on different machines).
> The build-time answer is baked into the .so, and `bitcask_llama_nifs:gpu_status()`
> reconciles it with the runtime — looking only at run time, "0 GPUs" cannot
> distinguish "no CUDA in the package" (rebuild) from "no driver" (install one).

> **Vector dual-engine** (v4.0.0): pass `{vector_engine, hnsw | ivfrq | diskann}` at
> open to select the engine (default `hnsw`, in-memory graph, up to a few M vectors;
> `ivfrq` IVF disk tier, recommended for 10M-100M; `diskann` Vamana graph,
> experimental). Picked once at creation and persisted in `bitcask.meta`; reopening
> with a different engine → `{error, mode_mismatch}`; no runtime switching (the
> offline `vec_engine_migrate` tool rewrites only the meta; the next open rebuilds
> via a full fold, and the switch is reversible). Per-engine tuning options
> (`hnsw_m` / `hnsw_ef_construction` / `hnsw_build_nav_int8` / `vector_ivf_nlist` /
> `vector_ivf_nprobe` / `vector_diskann_r` / `vector_diskann_l_build`) use `0` for
> auto defaults.

## API highlights

| Function | Description |
|----------|-------------|
| `open/1,2` | Open a cask (KV mode or search mode via `{analyzer, ...}`) |
| `get/2`, `get_doc/2`, `put/3`, `delete/2`, `sync/1` | Core KV operations; `get_doc` reads back a structured document's named fields |
| `fold/3,6`, `fold_keys/3,6`, `list_keys/1` | Iteration (**snapshot-consistent**, costs O(whole table)) |
| `range/2,3`, `range_fold/5` | Ordered range query over `[Lo, Hi)`, costs **O(range)**; per-key weak consistency (not a snapshot); `{prefetch, N}` fetches values concurrently |
| `put_batch_atomic/2,3`, `txn_commit/2,3` | Crash-atomic batch / multi-key transaction; `Ops :: [{put,K,V} \| {remove,K}]`, optionally with preconditions `{put,K,V,Cond}` / `{remove,K,Cond}` / `{check,K,Cond}` (`Cond :: absent \| {ord,N}`; failure → `{error,{conflict,I}}`); `/3` with `[return_ords]` returns each op's LSN; ⚠️ the first call lazily upgrades the directory's meta to v6 |
| `get_with_ord/2` | Reads the value plus the key's current LSN (`{ok, V, Ord}`), for `{ord, Ord}` preconditions |
| `bitcask_txn:transaction/2,3`, `read/2,3`, `read_guarded/3`, `write/3`, `delete/2`, `abort/1` | **Isolated transactions** (6.5.1): pessimistic 2PL point locks + deadlock detection + automatic restart, Mnesia-style; `{atomic,R} \| {aborted,Why}`; options `retries`/`timeout`/`lock_wait_timeout`/`sync`/`index_fun`/`read_locks`; `read/3` with `write` takes the write lock up front for read-modify-write; Fun must be side-effect free (may run more than once); `read_guarded/3` turns the version read into a commit condition (safe to mix with direct writes) |
| `bitcask:put_docs/2` | **Batch document write**: `[{Key, Doc}]`, texts needing embedding go through **one** `embed_batch` call; nothing is written if embedding fails, a failing put returns `{error, {Key, Reason}}` (not atomic) |
| `bitcask_txn:idem_lookup/2`, `idem_purge/2,3` | **Idempotency keys** (`transaction/3` option `{idem_key, K}`; `{idem_result, false}` skips storing the result): a key commits at most once, repeats return the first result; `idem_lookup` is a lock-free check, `idem_purge(H, MaxAgeSec [, [{chunk, N}]])` removes old markers in streamed chunks |
| `bitcask_txn:lock_key/3` | **Point lock**: takes the lock without reading or writing (like `mnesia:lock`), for callers that act on the engine directly under the lock |
| `bitcask_txn:lock_prefix/3`, `prefix_range/2,3` | **Prefix locks**: cover every key starting with Prefix (existing and future); `prefix_range` = prefix lock + range + merge with the txn's own buffer — phantom-free scans inside a transaction |
| `graphdb:put_edge/4,5`, `del_edge/4,5`, `put_edges/2,3`, `del_edges/2,3`, `out_edges/2,3`, `in_edges/2,3`, `degree/2,3`, `in_degree/2,3`, `del_vertex/2`, `check_invariants/1` | **Graph layer v2**: two KVs per vertex (vertex + packed adjacency list, hubs chunked); an edge write is a conditional write on both endpoint heads with conflict retry (`retries => N \| infinity`), so concurrent writers lose no edges; neighbors / degree are one point read; `consistent => true` gives chunked vertices an atomic snapshot; `graphdb_migrate:v1_to_v2/2,3` migrates v1 stores offline |
| `graphdb:transaction/2,3`, `put_edge_txn/4,5`, `del_edge_txn/4,5`, `edge_txn/4,5`, `degree_txn/2,3`, `put_vertex_txn/3`, `get_vertex_txn/2`, `out_edges_txn/2,3`, `in_edges_txn/2,3`, `del_vertex_txn/2` | Transactional graph reads/writes: both endpoint adjacency heads locked and committed in one batch; heads are read via `read_guarded`, so mixing with direct writes is safe; `del_vertex_txn` cascades in one batch |
| `stream/1`, `next/1`, `stop/1`, `with_stream/2` | Streaming iteration |
| `merge/1,2,3`, `needs_merge/1,2`, `status/1` | Merge management |
| `search_text/2,3,4`, `search_phrase/2,3,4`, `search_fields/2,3,4`, `search_fields_attributed/2,3,4` | BM25 search (full-text / phrase / `field:term^boost`; the attributed variant reports matched fields); the last arity takes a meta filter |
| `search_near/3,4,5`, `search_fuzzy/3,4,5`, `search_wildcard/2,3,4` | Proximity / fuzzy (edit-distance) / wildcard search; the last arity takes a meta filter |
| `search_vector/2,3,4,5`, `search_hybrid/2,3,4,5` | Vector NN (HNSW / IVF-RaBitQ / DiskANN — selected at `open` via `{vector_engine, ...}`) / RRF hybrid (BM25+vector); pass `{text,_}` (vector) or `auto` (hybrid) to auto-embed the query; `/5` takes a trailing meta filter |
| `bitcask_query:q/2` | Structured query DSL: key (eq/prefix/range) + full text (match/phrase/fields/near/fuzzy/wildcard) + meta `where`; the planner picks one index to drive; see `doc/api-en.md` |
| `bitcask_cypher:q/2,3,4` | Graph query language (openCypher): now a separate application in this repository, `apps/bitcask_cypher/` (uses only this library's public API); see its `README.md` |
| `bitcask_sag:run/3`, `bitcask_sag:related/3` | Judge-driven multi-hop retrieval (SAG2): separate application `apps/bitcask_sag/`; the host passes in its own judge; see `apps/bitcask_sag/doc/sag-en.md` |
| `search_bool/2,3,4`, `checkpoint/1` | Boolean search (leaves are not analysed) / manual checkpoint (also corrects N / df after deletes) |
| `embed/2` | Encode text to a vector via the handle's embedder (`{ok, Vec}`/`{error, no_embedder}`) |
| `is_empty_estimate/1`, `is_frozen/1`, `close_write_file/1` | Utilities |

## Documentation

| File | What it covers |
|------|----------------|
| `doc/api-en.md` / `doc/api-zh.md` | **API reference**: capabilities, parameter meaning & constraints, return values (EN/中) |
| `doc/USAGE.md` | Tutorial: opening, merging, configuring, searching |
| `apps/bitcask_vector/doc/local-embedding-en.md` / `-zh.md` | **Local embedding backend** (llama.cpp NIF): build, embedder process, the three silent-failure sources, measured numbers (EN/中) |
| `doc/format-zh.md` | 磁盘格式字节级规范（带类型记录、DocValue、提示文件、锁；字节序统一小端） |
| `doc/migrate-le.md` / `doc/migrate-le-en.md` | **Migration tool** `migrate_le`: offline-migrate an old big-endian (v1) dir to little-endian (v2) (中/EN) |
| `doc/cpp-arch.md` | C++ 模块布局、锁策略、构建入口 |
| `doc/migration.md` | 特性状态与 API 参考 |
| `doc/concurrency-zh.md` | 并发与共享语义 |
| `doc/put-flow-zh.md` | put(K,V) 完整调用链 |
| `doc/vector-db-design-zh.md` | 向量库设计方案（V1–V6 蓝图） |
| `doc/vector-search-extension-zh.md` | 向量搜索扩展：HNSW + RRF 混合检索 |
| `doc/graph-adjacency-pack-design-en.md` / `-zh.md` | **Graph layer v2**: two KVs per vertex (packed adjacency + hub chunks) + LSN-conditional writes; on-disk contract, write path, migration, benchmarks |
| `apps/bitcask_cypher/doc/cypher-en.md` / `cypher-zh.md` | **Graph query language guide** (separate application `bitcask_cypher`; design in `cypher-query-design-zh.md` next to it) |
| `apps/bitcask_cypher/doc/cypher-syntax-en.md` / `cypher-syntax-zh.md` | **Graph query syntax reference**: openCypher 2024.3 clauses, patterns (quantified paths and path search prefixes included), expressions and functions, plus the syntax specific to bitcask (`@@`, `<=>`, search functions, `text` / `embedding`, user procedures) |
| `apps/bitcask_sag/doc/sag-en.md` / `sag-zh.md` | **Multi-hop retrieval guide** (separate application `bitcask_sag`): pipeline and options, judge interface, bitcask backend (own directory / read-only attach), graph lanes, segmenter, differences from Keelson |
| `doc/graph-layer-design-en.md` / `-zh.md` | **Graph layer design v1** (KV per-key; on-disk layout superseded by v2, traversal / OLAP materialization / etype registry still apply) (EN/中) |
| `doc/txn-layer-design-zh.md` | **Transaction layer design** (2PL + deadlock detection + restart on top of atomic batches; §11 implementation deviations, §12 prefix locks, §13 sharded lock manager) (中) |
| `doc/hnsw-design-zh.md` | HNSW 向量索引设计（并发/持久化/RRF/实施表） |
| `doc/keydir-sharding-design-zh.md` | KeyDir 分片并发 + 屏障 v2 写者闸门 |
| `doc/unified-architecture-plan-zh.md` | 统一架构计划（已实施） |
| `doc/libcask-extraction-zh.md` | **libcask standalone extraction feasibility** (2.2.0 plan) |
| `ROADMAP_EN.md` / `ROADMAP.md` | **Roadmap**: 16.1.2 / 16.1.1 / 16.1.0 / 16.0.0 / 15.2.0 / 15.1.0 / 15.0.0 / 13.2.0 / 13.1.2 / 13.1.1 / 13.1.0 / 12.1.0 / 12.0.3 / 12.0.2 / 12.0.1 / 12.0.0 / 11.0.0 / 10.0.0 / 9.0.0 / 8.0.0 / 7.0.3 / 7.0.2 / 7.0.1 / 7.0.0 / 6.9.1 / 6.9.0 / 6.8.1 / 6.8.0 / 6.7.3 / 6.7.2 / 6.7.1 / 6.7.0 / 6.6.0 / 6.5.1 / 6.5.0 / 6.4.0 / 6.3.2 / 6.3.1 / 6.2.2 / 6.2.1 / 6.1.0 / 6.0.0 / 5.1.0 / 5.0.0 / 4.0.0 / 3.1.0 / 3.0.0 shipped + 2.1.1 shipped (P5–P15) + 2.2.0 plan (libcask extraction / V7+ vector optimization) (EN/中) |
| `TASK.md` | Detailed task breakdown & history |

## Project status

- **C++ NIF** covers all core KV operations (`get`/`put`/`delete`/`sync`/`fold`/`merge`)
- **BM25 full-text search** — text / phrase / fields / proximity / fuzzy / wildcard, plus synonyms and snippet highlighting
- **Vector retrieval (three engines)** — approximate nearest-neighbor search; the engine is chosen at open via `{vector_engine, hnsw | ivfrq | diskann}` and persisted into `bitcask.meta` (**fixed at creation**; reopening with a different engine → `{error, mode_mismatch}`): `hnsw` (default, in-memory graph, up to a few M vectors, cosine / L2 / dot, per-node locking for concurrent reads, BCVS snapshot persistence, merge rebuild for dead-node eviction), `ivfrq` (IVF-RaBitQ disk tier, recommended for 10M–100M), `diskann` (Vamana on-disk graph, **experimental**); disk-tier engines require cosine / dot
- **RRF hybrid search** — fuses the BM25 and vector legs via Reciprocal Rank Fusion (`score = Σ 1/(60+rank)`, each leg taking `K' = max(K×4, 64)`)
- **Embedder behaviour** — `bitcask_embedder` callback with OpenAI-compatible reference implementation
- **Jieba Chinese analyzer** integrated (whitespace / n-gram / jieba)
- **Typed record format** (`kDoc`/`kTombstone` with per-write ordinal) is the default
- **Unified architecture** — Cask and Collection are merged into a single engine; KV vs. index mode selected via `{analyzer, ...}` option
- **2.1.1 system optimizations** (2026-06) — HNSW int8-only memory mode (vector memory −80%), sealed-file mmap zero-copy reads, read-handle fd-budget LRU, unified `search.ckpt` recovery path, global little-endian unification + `migrate_le` tool ([docs](doc/migrate-le-en.md)), hybrid two-leg parallelism, merge I/O tuning, on-open background merge; see [`CHANGELOG_EN.md`](CHANGELOG_EN.md)
- **Concurrency hardening** (2026-06 audit) — search read path is safe against the async index worker: `meta_blob`/search-cache copy under lock without escaping pointers, inverted-index snapshot uses safe iteration, cross-thread scalars are atomic, IndexPool consumer is exception-safe; see [`doc/concurrency-zh.md` §6](doc/concurrency-zh.md)
- **3.0.0** (2026-06-25) — libbitcask v3.0.0 upgrade (ABI break, `SOVERSION` 1→3): synonym dictionary becomes the open-time immutable option `{synonym_file, Path}` (runtime `set_synonym_map/2` removed); ships with thread-safe `Cask` handle, `parallel_scan` full-table parallel scan, async-index MapReduce pipeline, batch retrieval
- **3.1.0** (2026-07-01) — libbitcask v3.1.0 upgrade (ABI unbroken): `{max_read_handles, unlimited}` / `{auto_compact_dead_ratio, R}` options, `closed` error atom; ships with default read-handle cap (auto-derived from `RLIMIT_NOFILE`), `bitcask.meta` v3 with CRC32, field.schema FSCH v1 header + CRC
- **4.0.0** (2026-07-13) — libbitcask v4.0.0 upgrade (ABI break, `SOVERSION` 3→4, source-compatible): `{vector_engine, hnsw|ivfrq|diskann}` vector dual-engine + tuning options, `{auto_checkpoint_min_docs, N}` bounded crash-recovery replay; ships with IVF-RaBitQ-lite engine, DiskANN engine (experimental), AVX2 int8 kernels, HNSW `.qc8` codeword mmap; `apps/bitcask/examples/` Wikipedia search-database example
- **4.1.0** (2026-07-15) — libbitcask v4.1.0 upgrade (ABI unbroken, `SOVERSION` stays 4, on-disk format unchanged): **no API change** for Erlang callers — just rebuild; ships with the Phase 5/6 deep audit — fixes a process-wide permanent hang on the `close/1` teardown path (`IndexPool` count leak + unbounded `flush` in `unregister_lib`), adds `fdatasync` before `rename` to hnsw's three atomic writes (previously a crash left a truncated file), closes `RowChunks`/`MmapSegment` resource leaks; `file_util` consolidation converges fsync discipline from 4 variants to 1
- **16.1.2** (2026-12-16, current) — libbitcask 15.1.1 → **15.1.2** upgrade (upstream PATCH; C ABI unchanged, C++ ABI compatible with `SOVERSION` still 15, on-disk format unchanged, just rebuild). Upstream makes brief library read opens atomically `CLOEXEC`: `bitcask.meta`, synonym files, jieba dictionary probing, whole-file reads, and search checkpoints. Repository API behavior is unchanged. No NIF or Erlang API source changes
- **16.1.1** (2026-12-16) — libbitcask 15.1.0 → **15.1.1** upgrade (upstream PATCH; C ABI unchanged, C++ ABI compatible with `SOVERSION` still 15, on-disk format unchanged, just rebuild). Upstream unifies search boundary behavior: `k = 0` returns no hits, extremely large `k` no longer errors, and `_ex` pagination saturates `k + offset`. This repository's Erlang facade already turns `k <= 0` into the default `10` and clamps oversized `k` to `1_000_000`, so repository API behavior is unchanged. No NIF or Erlang API source changes
- **16.1.0** (2026-12-15) — libbitcask 15.0.0 → **15.1.0** upgrade (upstream MINOR; C ABI unchanged, C++ ABI compatible with `SOVERSION` still 15, on-disk format unchanged, just rebuild). Upstream fixes concurrent writer / merge lock acquisition: lock files are published with their PID from the start, stale/empty locks get a grace period, and removal / release rechecks file identity. Highlight snippets are centered on a hit, include context and snap to UTF-8 / whitespace boundaries; ranking and hit sets are unchanged, snippet contents can change. No NIF or Erlang API source changes
- **16.0.0** (2026-12-14) — **vector generation split out** into the new application `bitcask_vector` (`apps/bitcask_vector/`): the embedding providers (openai / anthropic HTTP, local llama), embedder processes and pools, the local embedding NIF and the llama.cpp submodule move there (module names unchanged); the core keeps only the embedder contract `bitcask_embedder`, and the `{embedder, _}` option of `bitcask:open/2` is unchanged (`openai` / `anthropic` / process references are resolved by module name at run time; without `bitcask_vector` in your deps you get `{error, {provider_unavailable, Provider, Module}}`). The application env `{embedder, Spec}` moves under `bitcask_vector` (the old `{bitcask, [{embedder, _}]}` is still read). llama.cpp v1.0.0 → **v1.1.1** (the NIF uses `llama_batch_ext` + `llama_process`). Vector storage and search stay in the core. libbitcask stays at 15.0.0 (already the latest upstream); on-disk format unchanged
- **15.2.0** (2026-12-02) — `bitcask_sag` only: the paper preset's wall-clock budget `budget_ms` now defaults to no limit (the tool preset to 60 s, the compact preset unchanged at 20 s; still overridable per call), so a real judge — tens of seconds to minutes per question — no longer cuts the paper preset off after round 1. Adds an evaluation-only System One judge (`test/`, not shipped; requests match the paper's recorded Jev requests, works with local Laya or cloud decision models) and `--judge s1` in the MuSiQue script. libbitcask stays at 15.0.0; the core and `bitcask_cypher` are unchanged; on-disk format unchanged
- **15.1.0** (2026-12-02) — `bitcask_sag` only: its BM25 initial retrieval now matches the paper. The bitcask backend's `field_scoring` defaults to `bm25f` (BM25F field scoring via `bitcask:search_fields_bm25f`; pass `field_scoring => per_field` for the 15.0.0 ranking), and the segmenter gains an English profile (`stop_words => english`, `fold => true`, close to SQLite FTS5 unicode61) — on MuSiQue the BM25 R@10 goes from 52.83 to 55.20 (paper 54.50). libbitcask stays at 15.0.0; the core and `bitcask_cypher` are unchanged; on-disk format unchanged, existing directories open as is
- **15.0.0** (2026-12-02) — libbitcask 13.1.2 → **15.0.0** upgrade (across upstream 13.2.0 / 14.0.0 / 15.0.0; the 14.0.0 / 15.0.0 C++ ABI breaks, `SOVERSION` 14 / 15, do not matter here since libbitcask is built from source; the C API only gains symbols, the on-disk format is unchanged and existing directories open as is). Adds `bitcask:analyze/2,3` (tokenize with the store's own analyzer, with offsets; the `query` side adds synonym expansion), `bitcask:term_stats/2,3` (N / Σdl / df, bit-for-bit what BM25 uses), `bitcask:search_fields_bm25f/3,4,5` (BM25F multi-field search: field term frequencies are combined first and each term saturates once, so boosting a short field such as a title is no longer amplified), `bitcask:search_bool/2,3,4` (boolean search) and `bitcask:checkpoint/1` (manual checkpoint), and the new application **`bitcask_sag`** (judge-driven multi-hop retrieval SAG2 + graph lanes, capabilities only — the host passes in its own judge; the paper-aligned multi-round preset, paper-style terms and names, and R@k / AE@k evaluation scripts are included; see `apps/bitcask_sag/doc/sag-en.md`). Upstream fixes: boolean / phrase / near / fuzzy / wildcard search no longer rank wrongly after fresh writes (they used per-segment statistics before a seal; reported from here), and the query cache is invalidated when statistics are rebased. `range` batches use the new zero-allocation range batch view. The planned 13.3.0 and 14.0.0 were never shipped; their changes are in 15.0.0. The NIF gained entry points and must be rebuilt
- **13.2.0** (2026-11-25) — **Graph layout 2**: each edge group becomes a B+ tree over the KV store (entry-count chunk caps and an externalized directory in family `d`), so high-degree edge writes no longer rewrite a degree-sized directory: 22 KiB → 4.1 KiB per edge at 300k degree, 56 KiB → 4.3 KiB at 3M, about twice as fast to add an edge; first-N and degree reads are faster. Adds `{adj_layout, 1 | 2}`, layout-2 tuning options, `graphdb:upgrade_layout/2`, and deeper `check_invariants/1` checks. ⚠️ New stores default to layout 2 (`g` version 2); older releases cannot open them (`{error, {graph_layout, 2}}`) — create with `{adj_layout, 1}` when older programs must open the store. libbitcask, the KV on-disk format and the C / C++ ABI are unchanged. Also validates graph options before `bitcask:open` so invalid options no longer leak the handle or lock
- **13.1.2** (2026-11-25) — libbitcask 13.1.1 → **13.1.2** upgrade (PATCH; upstream only touched its own records and tests — library source, C API / ABI / on-disk format unchanged, just rebuild)
- **13.1.1** (2026-11-24) — libbitcask 13.1.0 → **13.1.1** upgrade (PATCH; upstream only touched tests and docs — library source, C API / ABI / on-disk format unchanged, just rebuild). Fixes the 13.1.0 tag, whose submodule failed to initialise and the build could not run when depended on through `git_subdir` (see "Depending on the core" above)
- **13.1.0** (2026-11-23) — Adds the graph query language `bitcask_cypher` (openCypher subset: MATCH / WHERE / WITH / UNWIND / RETURN, CREATE / SET / REMOVE / DELETE, one transaction per statement, variable length and shortest path, full-text `@@` and vector `<=>`; see `doc/cypher-en.md`) and a unified graph data model (`graphdb:create_vertex/2,3`, labels and a label index, one id space shared by the API and Cypher). libbitcask 12.1.0 → **13.1.0** upgrade (across 12.2.0 / 13.0.0; 13.0.0 breaks the C++ ABI, which does not matter here since libbitcask is built from source; C API and on-disk format unchanged): fixes data loss / failure to open after atomic-batch deletions (graph edge / vertex deletion and Cypher `DELETE` hit it); memdelta flushes moved to a background thread (worst single-write latency 153 ms → about 1.5 ms); faster full scans and ranges (about 950 → 250–440 ns per row; ranges after a reopen about 600–830 → 270–410 ns). ⚠️ `range` / `range_fold` are now snapshots (writes during the iteration are not visible); highlighting after a reopen takes the cold path more often (`cold => load` still produces snippets)
- **12.1.0** (2026-11-23) — libbitcask 12.0.3 → **12.1.0** upgrade (MINOR; existing C API / ABI / on-disk format unchanged, `SOVERSION` stays 12). Adds `bitcask:vector_rank/3,4`: exact ranking by vector similarity among a given set of keys (no vector index involved). Upstream fixes: corruption in the middle of a data file no longer makes open truncate the file (damaged regions are skipped; only a crashed writer's active file can be truncated); filtered `search_vector` fills K for HNSW graphs of up to 2^20 nodes; faster point reads once rows are on disk. ⚠️ For a cleanly closed store a damaged file tail is no longer truncated away; vector queries whose filter rejects (nearly) everything pay one extra filter evaluation per node
- **12.0.3** (2026-11-23) — libbitcask 12.0.2 → **12.0.3** upgrade (PATCH; C API / ABI / on-disk format unchanged, `SOVERSION` stays 12). Upstream S65 speeds up point-read hits (flat in-memory point-lookup index; hits in the active file served from a read-only mapping, Linux / FreeBSD only): one hit through the NIF 1.3–2.0 µs → 0.26–0.73 µs. This release also folds in internal optimizations of the graph layer and NIF scheduling (one-pass adjacency reads, binary-searched hub chunk directories, single edits that splice binaries, small atomic batches that skip the dirty scheduler): `out_edges` about 4 → 2 µs, single `put_edge` about 17 → 8 µs, `put_edge` on a 200k-degree hub 255 → 20 µs; API and on-disk format unchanged. ⚠️ Pages of the active file touched by point reads count toward RSS, and an I/O error on a mapped read is a SIGBUS (same as sealed files)
- **12.0.2** (2026-11-23) — libbitcask 12.0.1 → **12.0.2** upgrade (PATCH; C API / ABI / on-disk format unchanged, `SOVERSION` stays 12). Upstream S64: the first `range` / iteration after every write no longer re-sorts all unflushed rows (scanning one row with 400k unflushed rows: 80 ms → 13 µs). This release also fixes hub paths in the graph layer: `del_vertex` on a hub goes from O(degree²) to linear (200k neighbors: 450 s → 2.1 s), adjacency reads of chunked vertices use point reads from the chunk directory (`limit` reads only the chunks it needs), and the `put_edges` sort key now includes dst (hub load 15.3 s → 3.5 s); API and on-disk format unchanged
- **12.0.1** (2026-11-20) — libbitcask 12.0.0 → **12.0.1** upgrade (PATCH; C API / ABI / on-disk format unchanged, `SOVERSION` stays 12). Upstream S63 fixes atomic batches not being wholly visible to concurrent readers: graph write sessions could base a write-back on "new head + old chunk" and overwrite a chunk someone had just written, and missing-chunk self-heal could write a freshly created chunk as empty. The engine now arbitrates the whole batch first and publishes it in one index critical section, so a reader sees either the entire batch or none of it. This release also extends graph write-session conditions to the whole read set (heads, chunks read, vertices read but unmodified) and makes `out_edges` / `in_edges` with `#{consistent => true}` validate the read-set versions with a check-only atomic batch before returning.
- **12.0.0** (2026-11-20) — libbitcask 11.0.0 → **12.0.0** upgrade (spanning upstream 11.1.0 / 11.1.1 / 11.2.0; breaking C++ ABI, `SOVERSION` 11→12, C API purely additive). Adds **string-array meta** (`encode_meta` accepts `[binary()]`, `decode_meta` returns lists) and the filter operators **`contains` / `contains_any`**, usable in text search, vector search, `range` and `bitcask_query` `where`; adds **`update_doc/3`** (partial document updates as an atomic read-modify-write inside the engine) **`search_text_highlight`** (full-text search with highlights; cold documents are read back by default) and **`search_fields_highlight`** (per-field highlight snippets). Fixes: a full sidecar merge of a search store through `merge/2,3` hanging forever, an open writer failing to read moved keys after a cross-process sidecar merge, a jieba `merge` skipping the default dictionary directory and taking the node down, and a string `dict_path` being silently ignored. ⚠️ Once a directory stores meta containing an array, `bitcask.meta` is raised to v7 and this library ≤ 11.x refuses to open it; directories without arrays are unaffected. The NIF was updated for the new C++ headers and must be rebuilt
- **11.0.0** (2026-11-20) — libbitcask 10.0.0 → **11.0.0** upgrade (breaking C++ ABI, `SOVERSION` 10→11; the C API and on-disk format are unchanged, so existing data opens directly). Fixes `search_fields` scoring: field statistics aggregate across segments and the document length uses the queried field itself, making `search_fields` and `search_text` agree bit-for-bit and removing score changes after reopen. ⚠️ `search_fields` scores / ordering change on existing stores; there is no legacy-mode switch. No NIF / Erlang source changes — just rebuild
- **10.0.0** (2026-11-19) — libbitcask 9.0.0 → **10.0.0** upgrade (spanning upstream 9.1.0; breaking C++ ABI, `SOVERSION` 9→10; C API purely additive and the C ABI compatible; `bitcask.meta` gains an optional C2 analyzer record while the on-disk format stays v5/v6, so existing data opens directly). Fixes empty ngram highlight snippets, partial highlighting for multi-word / overlapping tokens, and segment fallbacks writing to the process CWD. No NIF / Erlang source changes — just rebuild
- **9.0.0** (2026-11-19) — libbitcask 8.1.0 → **9.0.0** upgrade (breaking C++ ABI, `SOVERSION` 8→9; C API / C ABI / on-disk format unchanged, existing data opens directly). Fixes graph breakage after merge that made HNSW silently return wrong hits, and moves vector live / meta filtering to traversal time so highly-dead or highly-selective workloads no longer return fewer than k hits; the cost is filter latency inversely related to pass rate and slower vector relinking at high dead ratios. No NIF / Erlang source changes — just rebuild
- **8.1.0** (2026-11-19) — libbitcask 8.0.0 → **8.1.0** upgrade (spanning 8.0.1 / 8.0.2; the default-field sentinel becomes `<<1,"_bitcask:default">>`, C API / ABI / on-disk container formats unchanged, `SOVERSION` stays 8). ⚠️ Search checkpoints / sealed indexes from 8.0.x or earlier must be rebuilt or read with the old version; KV-only data is unaffected. 8.1.0 also fixes repair commits for chunked adjacency groups whose chunk is listed but absent on disk (including read-only first scans in `del_vertex`). **8.0.0**: libbitcask 7.0.3 → **8.0.0** upgrade (MAJOR, S46 conditional atomic batches, `SOVERSION` 7→8), adding `get_with_ord/2`, conditional batch ops (`absent | {ord, N}`, `check`; conflicts return `{error, {conflict, I}}`) and `put_batch_atomic/3`; the transaction layer gains `read_guarded/3`. **Graph layer layout 1**: keys use the `<<1,"_g:">>` namespace and two KVs per vertex (packed adjacency, chunked hubs); edge writes conditionally update both endpoint heads with conflict retry, so concurrent writers lose no edges; 17×–145× fewer keys and 2–10× faster one-hop reads, at ~3× write amplification at high degree. ⚠️ On-disk breaking change: old graph stores make `graphdb:open/2` return `{error, graph_layout_v1}` / `{error, graph_layout_unprefixed_v2}` — export and reload; no automatic migration tool
- **7.0.3** (2026-11-17) — libbitcask 7.0.2 → **7.0.3** upgrade (PATCH: the index pipeline removes global ordering—key + LSN arbitration and sharded concurrent application—and fixes the large-`put_batch` deadlock, the `close()` escape hatch, overestimated checkpoint coverage watermarks, and BM25 score drift from legacy OKI indexes; C API signatures, on-disk format and `SOVERSION` 7 are unchanged, while C++ headers require a same-version NIF rebuild). Adds the `index_stale_dropped/1` Erlang diagnostic
- **7.0.2** (2026-11-16) — libbitcask 7.0.1 → **7.0.2** upgrade (PATCH, bug fixes only: Windows `atomic_rename` retries sharing conflicts with bounded backoff, and the MSVC big-endian read uses standard `std::byteswap`; C API signatures, on-disk format and `SOVERSION` 7 are unchanged). Linux / macOS behavior is unchanged; no NIF / Erlang code changes are required — just rebuild
- **7.0.1** (2026-11-16) — libbitcask 7.0.0 → **7.0.1** upgrade (PATCH, bug fixes only: writing once after using an iterator no longer makes `flush_index` hang forever; C API signatures, on-disk format and `SOVERSION` 7 are unchanged). No NIF / Erlang code changes are required — just rebuild; a store already stuck by the bug recovers on reopen
- **7.0.0** (2026-11-16) — libbitcask 6.9.1 → **7.0.0** upgrade (breaking C++ ABI, `SOVERSION` 6→7; existing C API signatures unchanged and the on-disk format is unchanged). OKI compaction now runs in the background with size-tiered suffix merges and immutable read views; point lookups use larger blooms. The core NIF does not touch the changed internal C++ interfaces, so no NIF / Erlang source changes are required — just rebuild. The local embedding backend moves to llama.cpp **`v1.0.0`** (ggml 1.0.0)
- **6.9.0** (2026-11-15) — libbitcask 6.8.1 → **6.9.0** upgrade (MINOR; existing C++ / C API signatures and ABI unchanged, `SOVERSION` 6 unchanged, new error code appended). The OKI-only architecture routes point reads, writes, range iteration and merge relocation through the OKI authority; new stores stop writing the in-memory KeyDir and `.hint`, while healthy Level B v4 uses data-only recovery. Adds `{error, index_corrupt}` when a located record reads back with a key/ordinal mismatch. The NIF registry switches to `IndexRegistry`; sharing one directory across Cask handles keeps its semantics
- **6.8.1** (2026-11-14) — libbitcask 6.8.0 → **6.8.1** upgrade (PATCH, purely internal memory-structure change; `SOVERSION` 6 unchanged, no checkpoint sidecar or on-disk format change). The global DocMap becomes live-only, so hot-key overwrite memory grows with live documents instead of historical writes (upstream measured 0.0625 MiB net RSS growth after 1M overwrites of one live key). C API / public header signatures are unchanged; there are no NIF / Erlang code changes — just rebuild
- **6.8.0** (2026-11-14) — libbitcask 6.7.1 → **6.8.0** upgrade (MINOR, purely additive; `SOVERSION` 6 unchanged, no on-disk format change). Adds **`get_doc/2`** to read back a structured document's `text`, `meta`, `vector` and named fields; adds **`search_fields_attributed/2,3,4`** so each `field:term` hit reports the fields that matched, with the same scores and ordering as `search_fields`
- **6.7.3** (2026-10-14) — libbitcask 6.7.0 → **6.7.1** upgrade (PATCH, bug fixes only: on Windows, retired data files were not deleted by `close` after a merge — the drain ran before the mmap read handles were released, and `DeleteFileW` necessarily fails for mapped files, so retired files lingered until the next open; the drain now runs after the handles are released, and stuck paths get an error log instead of a silent drop. C API unchanged, `SOVERSION` 6 unchanged, no on-disk format change). On Linux `unlink` on a mapped file succeeds anyway, so behaviour is unchanged; zero NIF / Erlang code changes — just rebuild
- **6.7.2** (2026-10-08) — libbitcask 6.6.2 → **6.7.0** upgrade (C API purely additive: new `bitcask_shutdown` lets `dlopen` hosts unload the library, new error code `BITCASK_ERR_BUSY`; internal helpers no longer leak into the dynamic symbol table). The NIF does not use the C API, so no API / behaviour change for Erlang callers; NIF `on_unload` now follows upstream's teardown of the search arena / TBB (limited effect: `finalize` fails once dirty threads have run TBB work); `SOVERSION` 6 unchanged, no on-disk format change
- **6.7.1** (2026-10-06) — **structured query DSL** `bitcask_query:q/2`: combines key conditions (`eq`/`prefix`/`range`), full-text conditions (`match`/`phrase`/`fields`/`near`/`fuzzy`/`wildcard`) and a `where` on meta (8 operators, nestable with `and`/`or`) in one query, plus `limit` / `select`. The planner drives from one index and pushes `where` down to the engine. Adds `bitcask:decode_meta/1`. Also adds paging (`page/2,1`), vector / hybrid search in the DSL, and **secondary indexes** (`create_index/2` and friends, with each write committed atomically together with the document). Ships the libbitcask 6.6.0 → **6.6.2** upgrade, which fixes issues we reported: filtered searches keep fetching until they have K hits (6.6.0 returned 6 for K=10), and equal-score hits are prefix-stable (⚠️ their relative order changes). `search_phrase/fields/near/fuzzy/wildcard` take a trailing meta filter; `range` gains `{want_meta, true}` / `{filter, F}`; atomic batches and transactions can write documents with meta. The meta-filter docs are rewritten to match the NIF, and examples using `field =>` now use `key =>`. C API purely additive, `SOVERSION` 6 unchanged, no on-disk format change. Local embedding backend llama.cpp `b10859` → **`b11434`** (no NIF source changes; CPU short-query embedding 33–35 → 22 ms)
- **6.7.0** (2026-09-29) — transaction layer plus a project-wide review (see the end of this entry): **fixes locks being released early when the caller is killed mid-commit** (`txn_commit` is a dirty NIF, DOWN arrives before the batch lands, and releasing on DOWN loses updates; commit now carries a token into the NIF and the locker releases only when the token's destructor notifies it; new `status()` key `orphan_timeouts`); **idempotency keys** `{idem_key, K}` + `idem_lookup/2` / `idem_purge/2` (a key commits at most once, repeats return the first result, so a kill mid-commit is safe to retry). libbitcask stays at 6.6.0; on-disk format and existing APIs unchanged. The **project-wide review** fixed 12 correctness issues (NIF `cask_close` use-after-free and exception barrier, `encode_meta` booleans, the merge scheduler, fold error shapes, graphdb counters, embedder pool dispatch, …), added a performance pass (+35% for multi-key transactions in the locker, O(N+M) PageRank, new `bitcask:put_docs/2`), sped up build / tests and removed leftovers. ⚠️ **Minimum OTP 27**; two NIF error shapes changed (`{error, error}` → `{error, invalid_option}`, `{error, unknown}` → `{error, io_error}`), and a few NIFs with no callers plus the legacy openai embedder API were removed — see CHANGELOG
- **6.6.0** (2026-09-23) — libbitcask 6.5.0 → **6.6.0** upgrade (C API purely additive, `SOVERSION` stays 6, only on-disk change is a backward-compatible optional `bitcask.meta` trailer): new open option **`{segment_verify_crc, B}`** (BM25 segment CRC at open in search mode; `false` skips the full segment read), new API **`bitcask:set_thread_limits/2` / `thread_limits/0`** + application env **`{thread_limits, {IW, SS}}`** (process-wide index-pool worker / search-slot caps, frozen by the first search-enabled open, a different value returns `{error, {thread_limits_frozen, _}}`). Inherited: lower resident memory opening search-mode stores (chunked segment verification, per-section ckpt reads, search keys held twice instead of four times, upstream −19.5%), `O_CLOEXEC` on core handles, analyzer-config fingerprint warning on reopen, `ord_to_ext` returns empty for deleted ords; `rebar3 eunit` 238/238
- **6.5.1** (2026-09-21) — **Transaction layer lands**: `bitcask_txn` (isolation on top of atomic batches: pessimistic 2PL point locks + wait-for graph deadlock detection + automatic restart; writes buffered in the pdict and committed as one `txn_commit` batch; `{retries,N}`/`{timeout,Ms}`/`index_fun`); **prefix locks** `lock_prefix/3` + `prefix_range/2,3` (phantom-free range scans inside a transaction); **sharded lock manager** (`txn_locker_shards`, default 8; prefix locks taken on every shard; cross-shard deadlock detection never misses a cycle; locker microbench flat 26k → 50k+ at P=16); **victim = youngest on the cycle** (age preserved across restarts, so long transactions are not starved by short ones). `graphdb` transactional API (`transaction` + `put_edge_txn`/`del_edge_txn`/`del_vertex_txn`/`out_edges_txn`/`degree_txn` …): an edge's five keys + counters commit in one locked batch, exact counts under concurrency. Zero engine changes, zero new dependencies, no ABI / on-disk format change; design `doc/txn-layer-design-zh.md`; `rebar3 eunit` 235/235
- **6.5.0** (2026-09-18) — **Graph layer lands**: `graphdb` (KV per-key: k = vertex, edges as fixed-width big-endian keys dual-written in one atomic batch, adjacency via OKI prefix ranges, BFS/k-hop/bidirectional shortest path, deg/et indexes, `neighbors_where` filtered traversal) + `graphdb_analytics` (in-memory CSR materialization + PageRank/connected components/SSSP); design doc `doc/graph-layer-design-en.md`. Ships the libbitcask 6.3.2 → **6.5.0** bump: OKI memdelta sorted view cache removes the "range slows down 4200× after bulk loads" cliff (graph bench measured one-hop 110ms → 0.078ms), `status()` gains `oki_delta_rows`/`oki_delta_bytes`; embedder pool dispatch test unified sampling kills the false red. C API purely additive, SOVERSION 6 unchanged, no on-disk format change
- **6.4.0** (2026-09-08) — two product decisions for the local embedding backend: **`slots => K` concurrency slots** (new configuration: K identically-configured workers = K genuinely concurrent forwards, config passed through untouched, transparent least-queue spreading via the proxy, fewer-than-K started is fatal, mutually exclusive with `instances`) and **device selection only accepting discrete GPUs** (via llama.cpp b10859's IGPU type: iGPUs never participate in GPU acceleration, no discrete GPU goes straight to CPU — a deliberate call: embedding workloads are small, iGPU drivers and shared-memory policies uneven). `backend_info`/`gpu_status` device-list `type` grew to five values `cpu/gpu/igpu/accel/meta`. Reuses the existing pool machinery; core KV/search untouched, no ABI / on-disk format change
- **6.3.2** (2026-09-08) — llama.cpp `b10257` → **`b10859`** upgrade (the local embedding backend, opt-in; **no libbitcask change**, the core `bitcask_cpp.so` is untouched): zero NIF source changes, with the **CPU and Vulkan build paths re-verified end to end** — 14 CPU variants, `libggml-vulkan.so` flattened into `apps/bitcask/priv/`, and the build-time/runtime diagnostics in `build_info` / `gpu_status` truthful across all three states (vulkan on/off, gpu_count, cpu_only_build). ⚠️ Upstream keeps the Discrete/Integrated-GPU-only Vulkan enumeration filter: CPU-software-rendered devices (llvmpipe) are skipped by default (`GGML_VK_VISIBLE_DEVICES` force-includes them, diagnostics only). ⚠️ An in-place upgrade from the old pin leaves stale `libggml-*.so.0.18.0` files behind (harmless; `rebar3 clean` removes them)
- **6.3.1** (2026-09-08) — libbitcask 6.2.2 → **6.3.1** upgrade (spanning upstream 6.3.0 + 6.3.1; zero changes to the existing C API and public C++ header signatures, enumerators and struct layouts — everything new is additive, `SOVERSION` stays 6, on-disk format untouched, no migration): **no API change** for Erlang callers, not one line of NIF code changed — just rebuild. ⚠️ **New build dependency: ICU** (≥ 60): the text substrate moves from utf8proc to ICU (NFKC_Casefold / character properties / GB18030 etc. encoding conversion); the system `libicu-dev` is the default and the vendored `third_party/icu` (380 MB, `update = none`, deliberately skipped by `--recursive`) is the fallback; the CI apt lists are updated accordingly. ⚠️ Index reproducibility: tokenization = the NFKC_Casefold table = the ICU version — when the system ICU drifts, new and old documents may be tokenized into different terms (recall quietly shrinks, no visible symptom); `bitcask.meta` now records the ICU/Unicode major version at index-build time and warns on reopen mismatch (warn-only, never refuses to open); pin the version with `-DBITCASK_ICU_PROVIDER=vendored`. Brings the S39 additive C API (multi-field `bitcask_put_doc_ex`, meta codec, search pagination `*_ex`, `bitcask_search_text_highlight`), not yet surfaced in the Erlang facade
- **6.2.2** (2026-09-01) — libbitcask 6.2.1 → **6.2.2** upgrade (PATCH, pure portability; zero changes to the signatures, enumerators and struct layouts of the C API and public C++ headers, `SOVERSION` stays 6, on-disk format untouched, no migration): **no API change** for Erlang callers, not one line of this repo's Erlang / NIF code changed — just rebuild. Upstream made the library compile against **libc++** (the default standard library on FreeBSD 15 and macOS): four `std::atomic<std::shared_ptr<T>>` sites moved to the new `AtomicSharedPtr<T>` shim (an alias for `std::atomic` under libstdc++, so **this build is literally unchanged**; libc++ lacks the P0718R2 specialization and falls back to a mutex-backed version), `hnsw`'s `atomic_ref` drops its `const`, and bundled oneTBB headers are marked SYSTEM. It also brings **a real UB fix**: a use-after-scope in the `IndexPool` timeout test that had always passed silently on Linux (libstdc++ tolerates unlocking a mutex it does not hold) and traps under libc++
- **6.2.1** (2026-08-14) — libbitcask 6.1.0 → **6.2.1** upgrade (spanning upstream 6.2.0 and 6.2.1; zero changes to the C API and public C++ headers, `SOVERSION` stays 6, on-disk format untouched, no migration): **no API change** for Erlang callers — just rebuild. Ships with upstream's Windows port (native MSVC x64) and its I/O robustness work — **torn-tail coverage** (the write offset is anchored to the last complete record, so a half-written record at the tail is no longer treated as valid data after a crash or power loss), every raw POSIX call moved behind the `bitcask::io` seam, and SIMD dispatch moved to runtime CPU detection (moving a binary between machines no longer SIGILLs). Build side: with upstream's paths switched to `PROJECT_SOURCE_DIR`, this repo's `third_party/*` symlink workaround is deleted. ⚠️ The one externally visible behaviour change is a second line in `bitcask.write.lock` (a process instance token, always `0` on POSIX); both parsers read only the first line, so old and new lock files stay compatible in both directions
- **6.1.0** (2026-08-06) — libbitcask 6.0.0 → **6.1.0** upgrade (MINOR, purely additive: the new enumerator is appended at the end, ABI intact, `SOVERSION` stays 6, no on-disk format change and no migration): `range`'s "index unavailable" is split into two error codes by cause — `{error, no_index}` (the index was never built for this handle: a read-only / `merge_only` open of a directory with no OKI; reopen read-write and it builds) and the new `{error, index_rebuild_failed}` (a writable open attempted a rebuild and it failed — an IO/environment problem). ⚠️ The latter means **the data is there and only the index is missing** — worth alerting on rather than treating as an empty database
- **6.0.0** (2026-08-06) — libbitcask v5.0.0 → **6.0.0** upgrade (spanning upstream 5.1.0 and 6.0.0; ABI break, `SOVERSION` 5→6, but this repo depends on it at source level so a rebuild suffices): three new API surfaces — `range/2,3` + `range_fold/5` ordered range queries (O(range); upstream measured 15×), `put_batch_atomic/2` crash-atomic batches, `txn_commit/2,3` multi-key transactions; new `{keydir_cache_entries, N}` option (disk-resident keydir Level B; upstream measured -90% resident memory at 100M keys); `open/2` errors now carry detail (`{error, {io_error \| invalid_option, Msg}}`). ⚠️ **Existing directories must be migrated offline first**: upstream 5.1.0's hint-ord flag day moves `bitcask.meta` v4 → v5, so directories written by the 5.x line are cleanly refused — migrate non-destructively with `bitcask_migrate hintord <src> <dst>` (zero changes to data bytes)
- **5.1.0** (2026-08-06) — Local embedding backend (llama.cpp / ggml, **not built by default**) plus a standalone embedder process. **No libbitcask upgrade**, no ABI or on-disk format change, and with the backend off the output is byte-for-byte 5.0.0's: a second independent NIF `apps/bitcask/priv/bitcask_llama.so` (enable with `BITCASK_WITH_LLAMA=1`), `bitcask_embedder_server` so all casks share one copy of the weights with the lifecycle tied to the process, CUDA support (`BITCASK_LLAMA_CUDA=AUTO|ON|OFF`) with build-time/run-time split diagnostics (`build_info/0` / `backend_info/0` / `gpu_status/0`) and the `apps/bitcask_vector/scripts/detect-llama-backends.sh` probe; ⚠️ `bitcask:open/2` no longer swallows an `application:start` failure (returns `{error, {bitcask_app_start_failed, _}}` — a deliberate behaviour change)
- **5.0.0** (2026-07-17) — libbitcask v5.0.0 upgrade (64-bit timestamp flag-day, breaking both ABI and **on-disk format**, `SOVERSION` 4→5): `tstamp`/`expiry_at` widen u32→u64 end to end (Y2038 readiness), fixing a u32 wraparound with huge `expiry_secs` that misjudged every key as expired; **no API change** for Erlang callers (`tstamp` was always an arbitrary-precision integer); the `bitcask.meta` v4 gate cleanly refuses old u32-era databases — migrate existing ones offline and non-destructively with upstream's `bitcask_migrate tstamp64`, no re-ingest needed

## License

Apache 2.0; see `LICENSE`.
