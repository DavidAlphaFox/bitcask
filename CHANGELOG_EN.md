# Changelog (English)

中文版见 [`CHANGELOG.md`](CHANGELOG.md)。
Format loosely follows [Keep a Changelog](https://keepachangelog.com/).

## [16.1.2] — 2026-12-16

Upgrades libbitcask **15.1.1 → 15.1.2** (TASK M39). The submodule moves from `dd21486` to `99ef3d1` (tag `15.1.2`). Upstream makes all
brief library read opens atomically `CLOEXEC`: `bitcask.meta`, synonym files, jieba dictionary probing, whole-file reads, and search
checkpoints now use `open_read_cloexec`. Upstream PATCH: the C ABI is unchanged, the C++ ABI is compatible (`SOVERSION` stays 15), and
the on-disk format is unchanged. This repository's NIF and Erlang API need no source changes; rebuilding the NIF applies the fix. All
four applications have `vsn` 16.1.2.

### Fixed

- **(with libbitcask 15.1.2)** Briefly opened file descriptors in `read_meta`, `SynonymMap::load_from_file`, jieba dictionary probing,
  `read_file_bytes`, and `SearchCheckpoint::open` lacked `CLOEXEC`. If a multithreaded host forked + execed while one of those paths was
  opening a file, the child inherited the descriptor. Upstream now opens all of these with `O_RDONLY | O_CLOEXEC`. As a side change,
  synonym paths are interpreted as UTF-8 on Windows (consistent with the rest of the library). Repository API behavior is unchanged;
  rebuild the NIF to take the fix.

## [16.1.1] — 2026-12-16

Upgrades libbitcask **15.1.0 → 15.1.1** (TASK M38). The submodule moves from `a4bffbf` to `dd21486` (tag `15.1.1`). Upstream unifies the
boundary-`k` behavior across search entry points: `k = 0` returns no results, extremely large `k` no longer errors, and `_ex` pagination
saturates `k + offset`. Upstream PATCH: the C ABI is unchanged, the C++ ABI is compatible (`SOVERSION` stays 15), and the on-disk format
is unchanged. This repository's NIF `get_topk` has always turned `k <= 0` into the default `10` and clamped an oversized `k` to
`1_000_000`, so the Erlang API is not exposed to upstream's old `k = 0` boundary behavior; rebuilding the NIF applies the upstream fix.
All four applications have `vsn` 16.1.1.

### Fixed

- **(with libbitcask 15.1.1)** Multi-field / phrase / boolean / near / fuzzy / wildcard search segfaulted on `k = 0`, while the filtered
  variants returned all hits; `_ex` pagination wrapped `k + offset`; vector / hybrid search errored with an IO error for extremely large
  `k` / `ef`. This repository's Erlang facade already turns `k <= 0` into the default `10` and clamps oversized `k` to `1_000_000`, so it
  did not hit the old upstream boundary. Repository API behavior is unchanged; rebuild the NIF to take the upstream fix.

## [16.1.0] — 2026-12-15

Upgrades libbitcask **15.0.0 → 15.1.0** (TASK M37). The submodule moves from `810b9c2` to `a4bffbf` (tag `15.1.0`). Upstream fixes the
writer / merge lock race when a directory is opened concurrently (an empty lock file could be treated as stale, so both parties acquired
the lock) and highlight snippets that contained only the hit: snippets are now centered on the hit and `fragment_size` is documented in
bytes. Upstream MINOR: the C ABI is unchanged, the C++ ABI is compatible (`SOVERSION` stays 15), and the on-disk format is unchanged; this
repository's NIF needs no source changes. All four applications have `vsn` 16.1.0.

### Fixed

- Highlight snippets contained only the matched term, without context, and `fragment_size` had no effect: libbitcask 15.1.0 centers the
  fragment on the hit, adds surrounding context, and snaps to UTF-8 character and whitespace / punctuation boundaries; hit selection,
  fragment order and tagging are unchanged. ⚠ Ranking and hit sets stay the same; snippet contents change.
- Concurrent opens of the same directory could both acquire the writer / merge lock: libbitcask 15.1.0 writes a lock file containing the
  PID to a temporary file and renames it without replacing the destination; a lock with no readable PID is left alone for a 5-second grace
  period; stale-lock removal and release verify the file identity first, so another owner's lock is not removed. ⚠ This repository builds
  from source; rebuilding the NIF applies the fix.

## [16.0.0] — 2026-12-14

Vector generation is split out into its own application **`bitcask_vector`** (TASK C3); llama.cpp moves with it and is bumped
**v1.0.0 → v1.1.1**. libbitcask is already at the latest upstream 15.0.0 (`810b9c2`; upstream `main` and tag 15.0.0 are the same commit),
so no upgrade is needed. The on-disk format is unchanged. MAJOR: the core drops 8 modules and the application env key `embedder`; all four applications have
`vsn` 16.0.0. ⚠ Downstream: if you use `{embedder, {openai | anthropic, _}}`, `{embedder, ServerRef}` or
`bitcask_embedder_llama`, add `bitcask_vector` as a dependency (`git_subdir … "apps/bitcask_vector"`); KV / search / graph / manual
vectors (`{vector_dim, N}`) are unaffected.

### Added

- New application `apps/bitcask_vector/`: the embedding providers (openai / anthropic HTTP, local llama), embedder processes and pools,
  the local embedding NIF (`priv/bitcask_llama.so`) and the llama.cpp submodule, with its own CMake project (build tree
  `_build/cmake-vector`) and `bitcask_vector_sup`. Details in `apps/bitcask_vector/CHANGELOG_EN.md`.
- `bitcask_embedder:new/2` returns `{error, {provider_unavailable, Provider, Module}}` when the implementation module cannot be loaded and
  `{error, {bad_provider, Provider}}` for a malformed provider (previously an undef / function_clause crash).

### Changed

- The core keeps only the embedder **contract** `bitcask_embedder` (behaviour, context type, `embed` / `embed_batch` dispatch); the
  `openai` / `anthropic` aliases and `{embedder, ServerRef}` are resolved by module name at run time, so the core has no compile-time
  dependency on `bitcask_vector`. The `{embedder, _}` option of `bitcask:open/2`, auto-embed, `search_vector({text, _})` /
  `search_hybrid` auto and `bitcask_query`'s `vector => {text, _}` behave exactly as before.
- The application env `{embedder, Spec}` moves under `bitcask_vector` (started by `bitcask_vector_sup`); `{bitcask, [{embedder, Spec}]}`
  is still read (deprecation warning). A broken configuration is reported by `bitcask:open(Dir, [{embedder, Name}])` as
  `{error, {bitcask_vector_app_start_failed, _}}` (was `{bitcask_app_start_failed, _}`; an open without an embedder is no longer affected
  by the embedder configuration).
- llama.cpp v1.0.0 → v1.1.1 (submodule path `third_party/llama.cpp` → `apps/bitcask_vector/third_party/llama.cpp`); the NIF forward pass
  uses `llama_batch_ext` + `llama_process`.
- The core `rebar.config` / CMake drop the `BITCASK_WITH_LLAMA` section (the switch moved to `bitcask_vector`, same name); an old build
  tree whose cache says `BITCASK_WITH_LLAMA:BOOL=ON` is reconfigured once automatically.

### Removed

- From the core: `bitcask_embedder_openai` / `_anthropic` / `_llama` / `_server` / `_pool` / `_proxy` / `_util`, `bitcask_llama_nifs`,
  `cpp/llama/`, `scripts/detect-llama-backends.sh`, `doc/local-embedding-{zh,en}.md` (all moved to `apps/bitcask_vector/`, module names
  unchanged).

## [15.2.0] — 2026-12-02

Only `bitcask_sag` changes (TASK M36). libbitcask stays at 15.0.0 (`810b9c2`); the `bitcask` core and `bitcask_cypher` are unchanged; all
three applications have `vsn` 15.2.0. The on-disk format is unchanged. ⚠ Behaviour change: the `bitcask_sag` paper preset no longer has a
time limit by default (pass `budget_ms` to set one).

### Added

- An evaluation-only System One judge for `bitcask_sag` (under `test/`, not shipped) and `--judge s1` in the MuSiQue script: requests follow
  the Jev requests of the paper's reference implementation; works with local Laya or cloud decision models. Details in
  `apps/bitcask_sag/CHANGELOG_EN.md`.

### Changed

- `bitcask_sag`: the paper preset's wall-clock budget `budget_ms` now defaults to no limit (`infinity`), the tool preset to 60000, the
  compact preset unchanged (20000); still overridable per call. Details in `apps/bitcask_sag/CHANGELOG_EN.md`.

## [15.1.0] — 2026-12-02

Only `bitcask_sag` changes (TASK M34, M35): its BM25 initial retrieval now matches the paper — field search defaults to BM25F and the
segmenter gains an English profile. libbitcask stays at 15.0.0 (`810b9c2`); the `bitcask` core and `bitcask_cypher` are unchanged; all
three applications have `vsn` 15.1.0. The on-disk format is unchanged; existing `bitcask_sag` directories open as is (the fingerprint of
the default segmenter is unchanged). ⚠ Behaviour change: in `bitcask_sag`'s bitcask backend the ranking of any-term searches changes
(`field_scoring` now defaults to `bm25f`); pass `field_scoring => per_field` for the 15.0.0 ranking.

### Added

- `bitcask_sag` English segmenter profile (`stop_words => english`, `fold => true`, close to FTS5 unicode61): on MuSiQue the BM25 initial
  retrieval goes from R@10 52.83 to 55.20, level with the paper. Details in `apps/bitcask_sag/CHANGELOG_EN.md`.

### Changed

- `bitcask_sag`'s bitcask backend: the `field_scoring` default changes from `per_field` to `bm25f` (any-term field search uses BM25F by
  default; pass `field_scoring => per_field` for the old ranking). Details in `apps/bitcask_sag/CHANGELOG_EN.md`.

## [15.0.0] — 2026-12-02

Upgrades libbitcask **13.1.2 → 15.0.0** (across upstream 13.2.0 / 14.0.0 / 15.0.0: S80, S81, S82, S75-3, S83; TASK M31, M32, M33). The
submodule moves from `90fdc5f` to `810b9c2` (tag `15.0.0`). The upstream 14.0.0 / 15.0.0 C++ ABI breaks (`SOVERSION` 14 / 15) do not
affect this library (built from source, linked statically); the C API only gains symbols and the on-disk format is unchanged, so existing
directories open as is. Also adds the new application `bitcask_sag` (TASK C2, S2). The `vsn` of `bitcask`, `bitcask_cypher` and
`bitcask_sag` is 15.0.0; `bitcask_cypher` itself is unchanged. (The planned 13.3.0 and 14.0.0 were never shipped; their changes are part of
this release. The NIF gained entry points and must be rebuilt.)

### Added

- **New application `bitcask_sag`** (`apps/bitcask_sag`, TASK C2): the Erlang version of the SAG retrieval family — judge-driven
  multi-hop retrieval (SAG2: BM25 recall → judge → bridge-term and graph-lane expansion → second judging round with shared context →
  merge) plus graph expansion over author-written structure, ported from Keelson's `clj-sag` / `clj-sag-bitcask`. Capabilities only, no
  agent and no model: the host passes in its own judge as a map. Ships a bitcask storage backend (its own directory with the search
  store's real df, or read-only over a host's existing store), an in-memory reference backend and a jieba-dictionary segmenter with
  whole-name recognition. Details in the application's README, `doc/sag-en.md` and CHANGELOG.
- `bitcask:search_bool/2,3,4`: boolean search (libbitcask `bool_search`: `+` required, `-` excluded, bare terms optional, parentheses,
  quoted phrases), same return shape as `search_text`. Leaves are not analysed (compared byte for byte); there are no AND / OR / NOT
  keywords. Scored like `search_text` (global statistics; libbitcask 13.2.0 scored with each building segment's own statistics before a
  seal and got the ranking wrong — reported from here and fixed in 14.0.0, see Fixed below).
- `bitcask:checkpoint/1`: manual checkpoint (libbitcask `Cask::checkpoint`). Limits crash-recovery replay to what came after the call;
  the search store's building segment is sealed as well, so `term_stats` overestimates from deletes / overwrites in the building segment
  are corrected at that point.
- **`bitcask:analyze/2,3`**: tokenizes text with the analyzer the store was created with (`whitespace` / `ngram` / `jieba`, including
  stop words, stemming etc.) and returns `{ok, #{normalized => Bin, tokens => [{Term, Position, StartByte, EndByte, original | synonym}]}}`;
  offsets refer to `normalized` (the text after NFKC + lowercasing). `Side = index` (default) is how documents are tokenized on write;
  `query` additionally applies the synonym expansion `search_text` does to the query string, with expanded terms tagged `synonym`.
  Non-search stores return `{error, no_index}`.
- **`bitcask:term_stats/2,3`**: `{ok, #{doc_count => N, sum_doc_len => SumDl, df => [DF]}}` for a list of already tokenized terms on the
  default field (`undefined` / `<<>>`) or a named field — bit-for-bit the numbers BM25 scoring uses right now (read barrier first, then one
  segment view for all three). After deletes the numbers converge per segment and may overestimate until the seal / segment merge. For
  callers that pick terms and compute IDF themselves (e.g. bridge terms in multi-hop retrieval).
- **`bitcask:search_fields_bm25f/3,4,5`** (M33): BM25F multi-field search (libbitcask 15.0.0 `search_fields_bm25f`, reported from here). Field
  term frequencies are combined per document and each term saturates once; df = documents containing the term in any of the fields.
  Boosting a short field such as a title is no longer amplified, and there is no per-field top-K approximation as in `search_fields`.
  `Fields = [{Field, Weight} | {Field, Weight, B}]`. On MuSiQue, R@10: `search_fields` 53.22 → 54.82 (FTS5 55.12).
- `bitcask_sag`'s bitcask backend gains `field_scoring => per_field | bm25f` (default `per_field`, unchanged behaviour); `bm25f` uses the new
  function. On MuSiQue, bitcask_sag's BM25 initial retrieval goes from R@10 49.53 to 52.83 and AE@10 13.70 to 16.70 (the evaluation
  script's paper-style backend now uses `bm25f`).
- `bitcask_sag`: paper-aligned multi-round retrieval (paper preset `bitcask_sag:paper_defaults/0`: H = 2 rounds, rejudging with shared context
  every round, final round with tentative scores; checked round by round against the oracle fixture of the paper authors' reference
  implementation), plus paper-style terms and names (jieba search mode, connected Latin tokens, phrase-mode names, body-only df, name
  repair, concurrent per-term searches; the bitcask backend layout moves to `erl-2`, old directories are upgraded on open), a chunking helper and R@k / AE@k evaluation (with MuSiQue and scale benchmark scripts). The default
  (compact) behaviour is unchanged. Details in `apps/bitcask_sag/CHANGELOG.md` and
  `apps/bitcask_sag/doc/sag2-paper-design-zh.md` (TASK S2).

### Fixed

- **(via libbitcask 14.0.0) Boolean / phrase / near / fuzzy / wildcard search ranked wrongly after fresh writes** (upstream S82, reported from
  here: `feedbacks/2026-12-02-bool-and-per-segment-searches-score-with-local-stats-before-seal.md`): before a segment seal (checkpoint /
  automatic seal / reopen) these five searches scored with each building shard's own statistics, so identical text scored differently and
  `(+beta alpha)` could rank a document without alpha first. They are now scored like `search_text`. `search_bool/2,3,4`, `search_phrase`,
  `search_near`, `search_fuzzy`, `search_wildcard` and the bridge-term searches in `bitcask_sag` all benefit; result sets were already correct.
- **(via libbitcask 13.2.0) Query cache not invalidated when statistics are rebased** (upstream S81): sealing a building segment, sealing
  merged shard building segments, segment merges and deletes that kill a whole segment change the global N / Σdl / df, but the cache was
  only invalidated for the changed terms, so a cached query could return scores computed from stale statistics. All four now invalidate the
  whole query cache. Small N / avgdl drifts from adding / deleting documents are still invalidated per changed term only (upstream won't fix)
  and are cleared at the next seal / merge.

### Changed

- Batched fetching for `range/2,3` and `range_fold/5` (NIF `cask_range_next_batch`) now uses upstream S75-3 `CaskRangeIter::next_batch_view`:
  one call per batch, copied straight into Erlang binaries, without a per-row intermediate copy. Same semantics.

## [13.2.0] — 2026-11-25

### Added

- **Graph layout 2** (TASK G17, design `doc/graph-layout-2-en.md`): each edge group is a B+ tree over the KV store — chunks are capped by entry
  count (default 512, with a 64 KiB byte safety cap and a per-group chunk-count safety valve of 65536), and once a group has more than 16 chunks
  the chunk directory moves out of the head into a new `d` family (at most 256 entries per directory node); the head only records the chunk
  count and the tree height. Adding an edge rewrites one chunk and a small head, so write volume no longer grows with degree: 22 KiB → 4.1 KiB
  per edge for an account with 300k followers, 56 KiB → 4.3 KiB at 3M, and adding an edge is about twice as fast; lookups read one or two extra
  directory nodes (3.6 → 4.6 µs at 300k), first-N reads and degree are faster. New stores default to layout 2.
- New `graphdb:open/2` options: `adj_layout` (1 | 2), `adj_chunk_entries`, `adj_chunk_count_max`, `adj_dir_inline_max`, `adj_dir_node_max`;
  `graph_config/1` gains a `layout` key (plus the parameters above for layout 2).
- `graphdb:upgrade_layout/2`: one-way upgrade of a layout 1 store to layout 2 — only `g` is rewritten, groups are converted when next written;
  reads never depend on the conversion being complete.
- `graphdb:check_invariants/1` checks directory trees (missing / malformed / level / first entry / order / chunk count) and reports unreachable
  nodes in family `d`.

### Changed

- ⚠️ **New graph stores use layout 2** (`g` version 2): earlier releases cannot open them (`{error, {graph_layout, 2}}`). Pass `{adj_layout, 1}`
  at creation if older programs must open the store. Existing layout 1 stores keep being read and written as layout 1; nothing is upgraded
  automatically.
- In layout 2 `adj_chunk_max` is a per-chunk byte safety cap (default 65536); its meaning and default (4096) in layout 1 are unchanged.

### Fixed

- `graphdb:open/2` now raises `{badarg, _}` for invalid graph options before opening the store; previously it raised after `bitcask:open`,
  leaking the handle and its directory lock.

## [13.1.2] — 2026-11-25

Upgrades libbitcask **13.1.1 → 13.1.2** (an upstream PATCH: S79). The submodule moves from `8511c09` to `90fdc5f` (tag `13.1.2`).
Upstream library source is byte-for-byte identical to 13.1.1 (no diff under `src` / `include` / `c_api` / `tools` / `cmake`; `CMakeLists.txt`
only bumps the version); the C API, C++ ABI (`SOVERSION` 13), on-disk format and this library's existing API are unchanged, the NIFs need
no change — just rebuild.

### Changed

- libbitcask 13.1.2 only touches upstream's own records and tests, none of it visible here: the risk report and the leftovers table are
  reconciled with the code (`O_CLOEXEC` was fixed long ago, several redundancies are merged); upstream tests no longer leave files in the
  system temp directory. This library builds libbitcask without its tests (`BUILD_TESTING=OFF`), so nothing changes for it.

## [13.1.1] — 2026-11-24

Upgrades libbitcask **13.1.0 → 13.1.1** (an upstream PATCH: S77, S78). The submodule moves from `02aa247` to `8511c09` (tag `v13.1.1`).
Upstream library source is byte-for-byte identical to 13.1.0 (no diff under `src` / `include` / `c_api` / `tools` / `cmake`); the C API,
C++ ABI (`SOVERSION` 13), on-disk format and this library's existing API are unchanged, the NIFs need no change — just rebuild; the upgrade
only follows the upstream tag. This release also fixes the build failure of the 13.1.0 tag for downstream `git_subdir` dependencies
(see Fixed). The `vsn` of both `bitcask` and `bitcask_cypher` moves to 13.1.1; `bitcask_cypher` itself has no changes.

### Fixed

- **Submodule initialisation failed for downstream `git_subdir` dependencies** (introduced in 13.1.0): `apps/bitcask/third_party` was
  committed as a symlink to the root `third_party/`, while the hook initialised the submodule as `apps/bitcask/third_party/libbitcask`
  (git: pathspec did not match); on top of that rebar3 fetches git_subdir dependencies as a sparse checkout of `apps/bitcask` only,
  so the root `third_party/` isn't checked out and the symlink dangles. The hook now derives the submodule path from the physical
  location of `third_party/<submodule>` (`pwd -P`) and, when the symlink dangles, adds `/third_party/` to the sparse patterns before
  initialising; both the symlink layout and submodules really moved into `apps/bitcask` work. Verified by building from scratch with a
  scratch repository and litegate's dependency spec (submodule fetch, NIF build, application build).
  **Downstream `git_subdir` users need 13.1.1 or later.**

### Changed

- **(via libbitcask 13.1.1) Two timing-sensitive upstream tests went red under full load** (S77, upstream feedback
  `feedbacks/2026-11-23-two-timing-sensitive-tests-fail-under-full-load.md`):
  `AtomicBatchVisibilityTest.HeadThenTailNeverShowsHalfBatch` and `OkiCompactionModelTest.ConcurrentLoaderNeverFallsBackToUnloaded`
  failed intermittently when run with one job per core (`-j 14`). The tests assumed too much about scheduling order; library behaviour
  was not at fault. Read / write interleaving is now guaranteed by sync points and condition loops. This only affects upstream's own
  tests — this project configures CMake with `BUILD_TESTING=OFF`, so upstream tests are neither built nor run here.
- (via libbitcask 13.1.1) Upstream's `check` target runs with one job per core: the cap of 8 that 13.0.0 added to work around the two
  tests above is gone.
- (via libbitcask 13.1.1) **Upstream README split** (S78): the feature table, build, text-encoding and architecture overview moved under
  the submodule's `doc/` (`doc/features-zh.md`, `doc/build-zh.md`, …); the README keeps only the overview and quick start. Look in the
  new locations when consulting docs inside the submodule.
- Upstream's allocation-free range batch view (S75-3) **was not released**: measured gain 4%–12%, below the bar, and it changes the
  `CaskRangeIter` object layout. It has been moved off upstream main to the branch `s75-3-range-batch-view` and is deferred to the
  next MAJOR. Neither 13.1.0 nor 13.1.1 contains it; the C API export table is unchanged.

## [13.1.0] — 2026-11-24

### Added

- **Graph query syntax reference**: `apps/bitcask_cypher/doc/cypher-syntax-en.md` / `cypher-syntax-zh.md` (the openCypher 2024.3
  syntax and the graph query syntax specific to bitcask); details in `apps/bitcask_cypher/CHANGELOG_EN.md`.
- **Graph layer: extension value codec hook** `graphdb_model:register_value_codec/1`: values the engine meta can't hold
  (temporal / spatial values, NaN / Infinity) are encoded by a module the upper layer registers; the core stores only
  "text + a `_types` tag", and without a codec such properties read back as their stored text (data stays compatible).
  Homogeneous list properties (integers / floats / booleans) remain in the core.
- **Property indexes**: `graphdb:create_index/3` / `drop_index/3` / `indexes/1` declare a (label, property) index, built over existing
  data and maintained in the same batch by every later write (graph API and Cypher alike; writes concurrent with the build aren't
  missed); Cypher label-scan starts switch to a ready index at run time (equality, `IN`, range comparisons) with unchanged results.
  `MATCH (n:L) WHERE n.k = 7` over 20k vertices with 200 hits drops from 11.6–11.7 ms to 0.46–0.49 ms.
- **Relationship ids are not reused**: the id (`[src, etype, dst, rank]`) of a relationship deleted through Cypher is never given to a
  new relationship; deletes record a rank high-water mark under the new key `<<1,"_g:">> r <src> <etype> <dst>`
  (`graphdb:retire_rank_txn/5`, `rank_floor_txn/4`).

- `bitcask_txn:transaction/3` option `{read_locks, guard_only}`: guarded reads (`read_guarded/3`, `read_doc_guarded/3`) in `read`
  mode take no read lock; the commit-time guard check keeps the transaction serializable. Writes, `write`-mode reads and unguarded
  `read/2,3` still lock (isolation against pessimistic transactions is unchanged); a read-only transaction commits one check-only
  batch. Default `locked` (unchanged behaviour). Cypher write statements default to `guard_only` (overridable through `TxOpts` of
  `q/4`).

- **Graph query language `bitcask_cypher` (openCypher subset)**: reads — `MATCH` (multiple patterns, nodes with labels /
  properties, relationships in three directions with alternative types, variable length `*n..m`, `shortestPath`), `WHERE`, `WITH`,
  `UNWIND`, `RETURN` (`DISTINCT`, aliases, `*`, aggregates, `ORDER BY` / `SKIP` / `LIMIT`); writes — `CREATE` / `SET` / `REMOVE` /
  `DELETE` / `DETACH DELETE`, **one transaction per statement** (reads are locked and version-guarded, one atomic batch on commit,
  conflicts rerun automatically), or join a `graphdb:transaction/2` transaction and mix with the transactional graph API; search —
  `v.text @@ '…'` (full text, `score(v)`) and `v.embedding <=> $q` (vector distance), with `ORDER BY … <=> … LIMIT k` and the
  threshold form using the vector index. `q/2,3,4`, `prepare/2`, `explain/2`, `writes/1`; results `#{columns, rows, stats}`; errors
  carry stage and line / column. Guide: `doc/cypher-en.md` / `doc/cypher-zh.md`; example `examples/cypher_demo.escript`; benchmark
  `test/cypher_bench`.
- `bitcask_txn:read_doc_guarded/3`: read the whole document inside a transaction (`read/3` returns only the body in KV mode) and
  register a version guard.
- **One data model for the graph** (shared by the graph API and Cypher): `graphdb:create_vertex/2,3` (allocates the id),
  `vertex/2` (`#{id, labels, properties}`), `set_labels/3`, `remove_labels/3`, `vertices_by_label/2,3`; `put_vertex` accepts
  `#{labels, props, text, vector}`; edge properties may be a map. Vertex ids share one space: allocation starts at 1, writes with
  an explicit id raise the high-water mark, and the allocator never hands out an id that is already in use. Labels live in the
  vertex meta under `_labels`; the label index is maintained in the same batch as the vertex.

- `{batch, N}` option for `bitcask:range_fold/5` and `range/3` (1..1024, default 256): at most N entries per NIF round trip, for callers
  that only want the first few entries and then `throw`.

### Changed

- **The core moved to `apps/bitcask`**: the repository is now a rebar3 umbrella (`apps/bitcask` core + `apps/bitcask_cypher` query
  layer). The C++ NIF build chain and submodules moved with the core, the build hooks live in `apps/bitcask/rebar.config`, and the
  CMake build tree is still the project root's `_build/cmake`. **Downstream dependencies must change** to
  `{bitcask, {git_subdir, "https://github.com/DavidAlphaFox/bitcask.git", {tag, "<version>"}, "apps/bitcask"}}` (rebar3 3.14+).
- **The Cypher query layer is a separate application** `apps/bitcask_cypher/` (same repository; rebar3 builds both):
  modules `bitcask_exec` / `bitcask_expr` / `bitcask_plan` / `bitcask_temporal` / `bitcask_tz` / `bitcask_ieee` are
  renamed `bitcask_cypher_*`; the settings `cypher_import_dir` / `cypher_max_write_vertices` / `tz_dir` / `tz_backzone`
  move to the `bitcask_cypher` application; docs, tests and the TCK runner move with it. The core no longer depends on
  Cypher. In this repository, both `bitcask` and `bitcask_cypher` are released as 13.1.0. Changelog in `apps/bitcask_cypher/CHANGELOG.md`.
- **Transactions**: registration and unregistration no longer round-trip to the locker, and lock releases go only to the shards that
  were asked for locks — an empty transaction drops from 6.0–6.2 to 2.2–2.4 µs, `put_edge_txn` from 19.7 to 15.9 µs (compared in the
  same run with synchronous registration).

- **libbitcask 12.1.0 → 13.1.0** (across upstream 12.2.0 / 13.0.0; 13.0.0 breaks the C++ ABI, which does not matter here since this
  project builds libbitcask from source; C API and on-disk format unchanged):
  - ⚠️ `range` / `range_fold` are now **snapshots**: they read the versions as of the start, and writes (including deletes) during the
    iteration are not visible (previously deleted keys were skipped and updated keys returned their new value); a key whose snapshot
    version is dropped by a merge during the iteration yields its current value. Full scans and ranges now read values through the
    index locations via mmap: about 950 → 250–440 ns per row for scans, about 600–830 → 270–410 ns per row for ranges after a reopen.
  - memdelta flushes moved to a background thread: the worst single-write latency drops from 153 ms to about 1.5 ms. A read-write store
    starts one extra thread the first time it reaches the threshold; it stops on `close`.
  - Recovery replay on reopen no longer refills the document text cache for documents already indexed: highlighting after a reopen takes
    the cold path more often; `cold => load` (the default) still produces snippets.
- `graphdb:put_vertex` now reads the current version and writes a conditional atomic batch (maintaining the label index): about
  1.9 → 3.5 µs; concurrent writes to the same vertex serialize on its version. `put_edge` / `put_edges` do one extra point read of
  the id counter (about +0.3 µs). `put_vertex_txn` / `del_vertex_txn` / `del_vertex` also remove the index entries of the old
  labels. `check_invariants` also checks the label index and the id high-water mark.

- **Graph traversal no longer spawns workers for small frontiers**: BFS / k-hop / shortest path used to slice the frontier and expand it in
  parallel workers as soon as it had more than 4 vertices; spawning and copying neighbour lists back ate the gain even for frontiers of a few
  hundred. The threshold is now 256. On a power-law graph with 20k vertices / 100k edges: `shortest_path` 278 → 152 µs (328 → 196 µs after
  reopen), two-hop `bfs` 23 → 13 µs, two-hop `bfs` in both directions 95 → 54 µs, four-hop `bfs` 381 → 341 µs; a three-level BFS from a
  hub reaching 15k vertices is unchanged within noise (9.5–10.9 ms). Results and order are unchanged.
- **`graphdb:edges_by_type/3` with `limit` reads and decodes only what it needs**: it used to decode each vertex's whole out-edge group and
  then truncate, with range fetching a fixed 256 records per batch; it now decodes only the remaining count and uses small range batches.
  Limit 10 / 100 on the same graph after reopen: 221 / 225 → 30 / 69 µs. Results are a prefix of the full result, as before; no change
  for limit ≥ 1000 or without a limit.

### Fixed

- **Graph layer: one-character relationship type names** (`:X`, `:Y`) got a wrong id (0x6E0001xx) from the second one on and
  overwrote another one-character type's name index entry — `etype_id/2` / `etype_name/2` then failed and Cypher's `type(r)` returned
  garbage. Affected types in existing stores need to be registered again.
- **Transactions: a lock request that closed several deadlock cycles at once resolved only one of them**; the others waited for
  the 5 s fallback timer (highly contended updating statements stalled for seconds, and `lock_wait_timeouts` grew in `status()`).
  Every cycle through the requester is now resolved. See `doc/txn-layer-design-zh.md` §13.8.

- **Reopen after graph-layer edge / vertex deletion or Cypher `DELETE` lost data or failed to open** (via libbitcask 13.1.0, upstream S69):
  an atomic batch removing an existing key declared 4 bytes more than it wrote, so recovery treated the batch as incomplete — 12.0.3 and
  earlier truncated the data file (the deletion and later writes were lost silently), 12.1.0 skipped those deletions and refused to open
  (`bad_crc`) once a file held more than 64 of them. Stores written by 12.1.0 now open as-is, deletions take effect, files are not modified;
  data already truncated by 12.0.3 or earlier cannot be recovered.
- **Graphs in index mode could not register relationship types**: in index mode the engine returns `#{text, meta}`, and
  `graphdb:etype_id/2` / `etype_name/2` / `register_etype/2` matched on a binary, always giving `{error, invalid_etype_record}`. They now
  take the text segment.
- `graphdb:put_edge_txn` / `put_vertex_txn` raise the id high-water mark inside the transaction: they used to write the counter outside
  it, which invalidated the counter guard of a transaction that had already allocated an id and made it rerun up to `retry_limit`.

## [12.1.0] — 2026-11-23

Upgrades libbitcask **12.0.3 → 12.1.0** (upstream S66, S67) and adds `bitcask:vector_rank/3,4`. The submodule moves from
`d995557` to `1caee1a` (tag `12.1.0`). The existing C API, C++ ABI (`SOVERSION` 12), on-disk format and this library's
existing API are unchanged.

### Added

- **`bitcask:vector_rank(H, Query, Keys[, K])`**: exact ranking by vector similarity among a given set of keys, returning the
  top K (default 10). Use it when the candidates already come from somewhere else — a vertex's neighbours, full-text hits, a
  batch of keys from a range scan. It does not go through the vector index (results are unaffected by HNSW recall and do not
  wait for an index flush); scores use the same convention as `search_vector`; the result is `{ok, [{Key, Ord, Score}]}`.
  Missing / deleted keys and documents without a vector are skipped; duplicates count once. Cost is proportional to the number
  of candidates (one point read each). `Query` may be `{text, Bin}` (auto-embed). Upstream feedback:
  `feedbacks/2026-11-23-filtered-vector-search-incomplete-no-candidate-scoring.md`.

### Fixed

- **(via libbitcask 12.1.0) Corruption in the middle of a data file no longer makes open truncate the file**: when the index
  is rebuilt from data and a record cannot be read, the engine used to treat that point as an unfinished tail and truncate the
  file there, deleting every later, already-durable record while `open` still succeeded. Now only the file a crashed writer
  was writing can be truncated; every other file is left byte-for-byte intact, the damaged region is skipped and reading
  resumes at the next intact record (the engine logs a warning). An incomplete atomic batch still stays invisible as a whole.
  Upstream feedback: `feedbacks/2026-11-23-recovery-truncates-synced-data-on-bad-record-header.md`.
- (via libbitcask 12.1.0) Reading a record that is indexed but damaged on disk consistently returns `{error, bad_crc}`
  (damage in the length field used to surface as an I/O error).

### Changed

- **(via libbitcask 12.1.0) Filtered `search_vector` no longer silently returns fewer results** (HNSW engine): with a very
  selective filter the graph traversal used to return fewer than K hits once its budget ran out. It now falls back to an exact
  scan; for graphs of up to 2^20 nodes, fewer than K results means fewer than K documents pass the filter. Larger graphs and
  the IVF-RQ / DiskANN engines are unchanged. ⚠️ Queries whose filter rejects everything, or nearly everything, pay one extra
  filter evaluation per node.
- **(via libbitcask 12.1.0) Faster point reads once rows are on disk** (upstream S66): one hit after reopen / checkpoint in the
  upstream benchmark drops from 3.0 / 3.4 / 3.6 µs to 0.37 / 0.70 / 1.0 µs at 1k / 100k / 400k keys (not re-measured here).
  Upstream feedback: `feedbacks/2026-11-23-point-get-after-flush-scans-run-block-linearly.md`.
- ⚠️ **Behaviour change**: for a cleanly closed store, a damaged tail of a data file is no longer truncated away; it stays in
  place and is skipped when reading.

## [12.0.3] — 2026-11-23

Upgrades libbitcask **12.0.2 → 12.0.3** (upstream S65) and folds in internal optimizations of the graph layer's read / write
paths and of NIF scheduling. The submodule moves from `ab9b51f` to `d995557` (tag `12.0.3`). The C API, existing C++ ABI
(`SOVERSION` 12), on-disk format and this library's API are unchanged; rebuild to pick it up.

### Changed

- **(with libbitcask 12.0.3) Faster point-read hits**: the engine's in-memory point-lookup index is now a flat table, and hits
  in the active file are served from a read-only mapping instead of one system call per read (Linux / FreeBSD only). One hit
  on a 128-byte value (through the NIF) with 1k / 100k / 400k unflushed keys: 1.29 / 1.84 / 2.00 µs down to
  0.26 / 0.62 / 0.73 µs. This lifts `graphdb:out_edges` 3.9 → 2.0 µs, `degree` 2.6 → 1.1 µs, `put_edge` (degree 5)
  12.6 → 7.9 µs, and the benchmark's edge-by-edge / batch loads 78k / 130k → 131k / 176k edges/s. Upstream feedback:
  `feedbacks/2026-11-23-point-get-hit-cost-grows-with-unflushed-rows.md`.
  ⚠️ Pages of the active file touched by point reads now count toward process RSS (file pages, reclaimable), and a low-level
  I/O error on a mapped read is a SIGBUS rather than `{error, _}` — both the same as the existing mapped reads of sealed files.

- **Adjacency reads decode straight from the head / chunk binaries**: only the requested direction and type are decoded, other
  groups are skipped by byte count, and results are produced in one pass. `neighbors` emits peer ids directly, skips the
  dedupe pass when the result comes from a single group, and reads the head once for `both`: `neighbors` on a 200k-degree hub
  102 ms → 9.0 ms, low-degree `neighbors(both)` 7.5 → 4.2 µs; full `out_edges` on the hub 57 → 43 ms. `degree` reads only the
  group headers and `edge` binary-searches the entry area / chunk directory: 18 → 4.8 µs and 32 → 8.5 µs on the 200k-degree hub.
- **A hub's chunk directory is no longer decoded into a list on every access**: chunks are located by binary search, an
  unchanged directory is written back as is, and finalization only touches modified chunks. On a 200k-degree hub
  `put_edge` 255 → 64 µs, `del_edge` 240 → 52 µs.
- **Batch edge inserts resume from the previous position in an entry list** (batches are sorted by dst, so inserts ascend), and
  the old-value lookup and the write share one positioning: loading a 200k-degree hub with shuffled dsts 3.5 s → 0.95 s; loading
  50k edges that point at one vertex 11.4 → 5.9 µs/edge.
- `neighbors/3` returns the same deduplicated ids in the same order; BFS / shortest-path expansion no longer hands the visited
  table repeated ranks of one peer within a group, with identical results.
- **Single edge inserts / deletes edit the entry area's binary directly**: fixed-width (no-props) entry lists are not decoded
  when read; the position is found by binary search and the binary is spliced, then written back as is — previously changing
  one edge decoded the whole chunk (about 500 entries) into a list and re-encoded it. On a 200k-degree hub `put_edge`
  56 → 29 µs, inserting on the hub's in-edge side 68 → 38 µs, `del_edge` 40 → 33 µs; `put_edge` between degree-50 vertices
  29.6 → 20.5 µs. No change on degree-5 graphs. Bytes on disk are identical to before.
- `graphdb_analytics:materialize` decodes only out-edge groups and emits peer ids directly: 20k vertices / 200k edges
  214 → 168 ms.
- **Small atomic batches run directly on a normal scheduler** (`put_batch_atomic/2,3`): with at most 16 ops, at most 64 KiB of
  values in total, no doc maps, no sync policy on the handle, and once the handle has committed an atomic batch, the call no
  longer hops to a dirty IO scheduler; everything else is unchanged. A batch of two small writes 4.8 → 3.1 µs, a check-only
  batch 2.4 → 0.7 µs; `graphdb:put_edge` between degree-5 vertices 17.3 → 12.6 µs, edge-by-edge load 61k → 78k edges/s.
  Semantics are unchanged.

## [12.0.2] — 2026-11-23

Upgrades libbitcask **12.0.1 → 12.0.2** (upstream S64) and fixes hub-vertex performance in the graph layer. The submodule
moves from `c364cd3` to `ab9b51f` (tag `12.0.2`). The C API, existing C++ ABI (`SOVERSION` 12), on-disk format and this
library's API are unchanged; rebuild to pick it up.

### Fixed

- **(with libbitcask 12.0.2) The first `range` / `range_fold` / iteration after every write no longer re-sorts all unflushed
  rows**: the engine's sorted-view cache used to be invalidated by any write, so the next iterator copied and re-sorted every
  unflushed row — time grew linearly with the unflushed row count, and point reads and writes were blocked during the copy.
  The cache is now maintained incrementally. Measured "write one unrelated key + scan one row": at 10k / 100k / 400k unflushed
  rows, 1.4 / 14.9 / 80.1 ms down to 10 / 9 / 13 µs. This helps `bitcask:range*`, `bitcask_query` range queries,
  `bitcask_txn:prefix_range` and the graph layer's full scans (`materialize` / `edges_by_type` / `check_invariants`).
  Upstream feedback: `feedbacks/2026-11-23-range-iter-after-write-resorts-memdelta.md`.

### Changed

- **`graphdb:del_vertex` on a hub goes from O(degree²) to linear**: each round reads only the chunks needed for one batch of
  neighbors instead of re-reading every chunk. 200k neighbors: 450 s → 2.1 s; 20k neighbors: 1.11 s → 0.12 s.
- **Adjacency reads of chunked vertices use point reads driven by the head's chunk directory** instead of a prefix range
  (`out_edges` / `in_edges` / `neighbors` / traversals; transactional reads share the path). `limit` reads only the chunks it
  needs: `#{limit => 10}` on a 200k-degree hub 1133 µs → 30 µs (a range round trip moves chunks a batch at a time, even for
  limit 10). Non-`consistent` reads stay weakly consistent: chunks
  deleted or split after the head was read are returned as read; use `#{consistent => true}` for an atomic snapshot.
- **`put_edges` / `del_edges` now stably sort by (src, etype, dst, rank)** (was src only): a batch of one src's edges lands in
  adjacent chunks. Loading a 200k-degree hub with shuffled dsts: 15.3 s → 3.5 s. Repeated upserts of one edge still apply
  last-wins; `sort => false` still keeps input order.
- **Point operations on hubs no longer build a table of every chunk key**: on a 200k-degree hub `degree` 345 µs → 18 µs,
  `edge` 939 µs → 32 µs, `put_edge` 752 µs → 255 µs.
- Reading all out-edges of a chunked hub inside a transaction: 646 ms → 55 ms (no more per-chunk `++` copying).

## [12.0.1] — 2026-11-20

Upgrades libbitcask **12.0.0 → 12.0.1** (upstream S63). The submodule moves from `62dd725` to
`c364cd3` (tag `12.0.1`). The C API, existing C++ ABI (`SOVERSION` 12) and on-disk format are
unchanged; rebuild to pick it up.

### Fixed

- **(via libbitcask 12.0.1) Atomic batches are now wholly visible to concurrent readers**: 12.0.0 and
  earlier applied keys one by one in key byte order (a vertex head before its chunks), so a reader could
  see "new head + old / missing chunk". Graph write sessions conditioned only the heads they modified, so
  a write-back based on half a batch silently overwrote a chunk someone had just written; the self-heal
  for a chunk listed but absent could also write a freshly created chunk as empty. Upstream now arbitrates
  the whole batch first and publishes it in one index critical section — a reader sees either the entire
  batch or none of it. This is atomic visibility, not snapshot isolation. Upstream report:
  `feedbacks/2026-11-20-atomic-batch-no-read-isolation.md`.
- **Graph write sessions explicitly validate the whole read set**: in addition to modified heads, conditions
  cover every chunk read (`check` if unmodified, `absent` if missing) and vertices read but not modified —
  even a caller that bypasses the graph protocol and writes a chunk directly cannot be silently overwritten.
- **`out_edges` / `in_edges` with `#{consistent => true}` confirm the read-set version under the write lock**:
  the head and chunks are point-read with their versions, then validated with a check-only atomic batch and
  reread on conflict. Cost: a consistent read of a chunked vertex takes the write lock once (no disk write).

## [12.0.0] — 2026-11-20

Upgrades libbitcask **11.0.0 → 12.0.0** (spanning upstream 11.1.0 / 11.1.1 / 11.2.0 / 12.0.0). The submodule moves from
`862d735` to `62dd725` (`12.0.0`).
⚠️ Upstream 12.0.0 breaks the C++ ABI (`meta::MetaValue` gains a `StringArray` alternative, `SOVERSION` 11→12); the NIF has been
updated accordingly and must be rebuilt.
⚠️ Once a directory stores meta containing a string array, `bitcask.meta` is lazily raised to v7 and libbitcask ≤ 11.2 (this
library ≤ 11.x) refuses to open it (clean error). Directories that never store arrays stay at v5 / v6 and remain readable by older versions.

### Added

- **String-array meta** (via libbitcask 12.0.0): `encode_meta/1` accepts `[binary()]` (`[]` is an empty array; every element
  must be a binary, charlists are `badarg`), and `decode_meta/1` returns `[binary()]` in write order.
- **New filter operators `contains` / `contains_any`**: `#{key => K, op => contains, value => Bin}` and
  `#{key => K, op => contains_any, values => [Bin, ...]}`. A document passes when any array element matches; a stored single
  binary counts as a one-element set. Works in text search, vector search and `range` filters. Existing `eq` / `in` / ordering
  operators are false on arrays and `neq` is true (type mismatch).
- **`bitcask_query` where gains `{F, contains, Bin}` / `{F, contains_any, [Bin, ...]}`**, with pushdown and BEAM evaluation
  agreeing; these conditions never use a secondary index. On an indexed field, an array is indexed as a whole for `exists`.
- **`update_doc/3` partial document updates** (via libbitcask 11.2.0): `#{fields => #{F => Text | delete}, meta => #{K => V | delete}}`
  changes only the given fields and meta keys, keeping body text, vector and expiry; an atomic read-modify-write inside the
  engine returning `{ok, Lsn}`, or `{error, not_found}` / `{error, conflict}` (still conflicting after 16 retries).
  ⚠️ It does not save disk: the new version is a full record and the document is fully reindexed.
- **`search_text_highlight/2..4` full-text search with highlights** (upstream S13-D3 / S53): `{ok, [{Key, Ord, Score, [Snippet]}]}`;
  `HlOpts` also takes `cold => load | skip`, defaulting to `load`, so hits missing from the source-text cache (e.g. in a large
  store after reopen) are read back from storage for snippets (upstream defaults to skip).
- **`search_fields_highlight/2..5` per-field snippets** (via libbitcask 11.2.0): `search_fields_attributed` results plus
  `[{Field, [Snippet]}]`, each field highlighted only with its own query terms, source text read back from storage (cold or
  hot); `HlOpts` sets tags, fragment size and count.

### Fixed

- **`merge/2,3` with `{analyzer, jieba}` took the whole node down**: the temporary merge_only open used by merge skipped the
  default dictionary directory (`priv/dict`) that `open/2` adds, so `dict_path` was empty and cppjieba aborted in
  libbitcask ≤ 11.0.0. `open/2` and `merge/2,3` now share one option-normalisation step.
- **A string `dict_path` was silently ignored**: strings are now converted to UTF-8 binaries; any other type returns
  `{error, {invalid_option, Msg}}`.
- (via libbitcask 11.1.0) A wrong jieba dictionary directory makes `open` / `merge` return `{error, {invalid_option, Msg}}`
  naming the missing file instead of aborting; `needs_merge` now sees dead bytes produced since the handle was opened.
- (via libbitcask 11.1.1) **A full merge of a search-enabled store through `merge/2,3` (the merge_only sidecar) hung forever**:
  since 11.1.0 `needs_merge` no longer under-reports, so `merge/2` really merged search stores and blocked on the final read
  barrier. The sidecar now merges as pure KV and no longer overwrites the writer's search checkpoints; the writer reconciles on
  its next open.
- (via libbitcask 11.1.1) After a cross-process sidecar merge deleted its input files, a writer that stayed open got I/O errors
  reading moved keys and `fold location disappeared` while iterating; it now rebuilds once from data and retries (cost: one
  full rebuild after each cross-process merge). Same-node sidecars (`bitcask_merge_worker`) were never affected.

## [11.0.0] — 2026-11-20

Upgrades libbitcask **10.0.0 → 11.0.0** (upstream S56; a breaking C++ ABI change
because `FieldSegmentView` gains `live` and `SealedSegment` gains per-field scoring
state, with `SOVERSION` moving 10→11; the C API and on-disk format are unchanged and
existing data opens directly). The submodule moves from `46da576` (`10.0.0`) to
upstream `862d735` (`11.0.0`). NIF / Erlang code is unchanged; rebuild to pick up
the new library. ⚠️ `search_fields` scores and ordering are a behavior change with
no legacy-mode switch.

### Fixed (via libbitcask 11.0.0)

- **`search_fields` scores disagreed with `search_text`, and ordering changed after
  reopen**: segment-local N / df / sum_dl now aggregate per field across segments, so
  fresh and sealed results and field versus full-text queries agree.
- **Named-field scoring used the whole document's length**: BM25 `dl` now uses the
  queried field's own length; the default field is also corrected when
  `index_catch_all = false`. Short fields are no longer penalized by unrelated body
  length.

## [10.0.0] — 2026-11-19

Upgrades libbitcask **9.0.0 → 10.0.0** (spanning upstream 9.1.0 / 10.0.0; a breaking
C++ ABI change because `MetaConfig` / `MetaError` / `SearchLayerConfig` gain members,
`SOVERSION` moves 9→10; the C API is purely additive and the C ABI remains compatible;
`bitcask.meta` gains an optional C2 trailer while the on-disk format stays v5/v6, so
existing data opens directly). The submodule moves from `d164744` (`9.0.0`) to upstream
`46da576` (`10.0.0`). NIF / Erlang code is unchanged; rebuild to pick up the new library.

### Fixed (via libbitcask 10.0.0)

- **ngram stores returned empty highlight snippets**: `analyze_with_offsets` now
  reports real byte offsets, so hot and cold snippets work with the default analyzer.
- **Multi-word and overlapping tokens were partially unhighlighted**: snippets sort
  occurrences by position and merge overlapping / adjacent intervals before inserting
  tags; "quick … fox" marks both words, and an ngram "shader" becomes one tag.
- **Fallback segments for unreadable old sealed segments landed in the process CWD**
  (9.1.0): rebuild now anchors to the library's segment directory and queues old
  segments / sidecars for delayed deletion.

### Added (via libbitcask 10.0.0)

- **`bitcask.meta` records the analyzer configuration itself** (C2): written at
  creation / KV-to-search upgrade, backfilled on writable open when the fingerprint
  matches; `dict_path` is not stored. Upstream C / C++ readers can open using the
  stored analyzer; this repository's explicit `{analyzer, ...}` semantics are unchanged.
- **Cold documents can get highlight snippets** (9.1.0, upstream
  `BITCASK_HIGHLIGHT_LOAD_COLD`); the Erlang facade does not expose the flag yet.

## [9.0.0] — 2026-11-19

Upgrades libbitcask **8.1.0 → 9.0.0** (a breaking C++ ABI change: `bm25::DocTable`
gains the `fill_eval_meta()` virtual function and `SOVERSION` moves 8→9; C API
signatures, C ABI and on-disk format are unchanged, and data written by 8.1.0 opens
directly). The submodule moves from `13322bd` (`8.1.0`) to upstream `d164744`
(`9.0.0`). NIF / Erlang code is unchanged; rebuild to pick up the new library.

### Fixed (via libbitcask 9.0.0)

- **Vector search could silently return wrong results after merge**: HNSW
  `clone_live` previously only filtered dead neighbors, so high dead ratios collapsed
  layer-0 out-degree and could split the graph. `clone_live` now performs full path
  contraction at low dead ratios and full re-linking at high dead ratios, followed by
  a layer-0 strong-connectivity repair pass.
- **Filtered vector search could return fewer than k results**: live / meta filters
  move from result-side filtering to traversal-time filtering. Rejected nodes remain
  navigation landmarks but no longer enter the result set; HNSW and DiskANN keep
  searching until ef passing candidates are found. A distance-evaluation budget bounds
  extremely selective filters.

### Changed (via libbitcask 9.0.0)

- Filtered vector-search latency grows roughly inversely with the pass rate, and
  rebuilding vectors during high-dead-ratio merges takes per-live-node relinking time.
  This is the cost of the correctness / recall fixes above.

## [8.1.0] — 2026-11-19

Upgrades libbitcask **8.0.0 → 8.1.0** (spanning upstream 8.0.1 / 8.0.2 / 8.1.0; C API
signatures, C ABI and on-disk container formats are unchanged, and `SOVERSION` stays 8).
The submodule moves from `eade59e` (`8.0.0`) to upstream `13322bd` (`8.1.0`). NIF / Erlang
code is unchanged; rebuild to pick up the new library.

> ⚠️ **Search upgrade note**: upstream changes the default-field sentinel to
> `<<1, "_bitcask:default">>`. Search checkpoints / sealed indexes written by 8.0.x or
> earlier cannot be reused losslessly under 8.1.0; rebuild the search index or read them
> with the old version temporarily. KV-only data is unaffected.

### Changed (via libbitcask 8.1.0)

- **Default-field sentinel changed to `<<1, "_bitcask:default">>`**: an invisible first byte
  avoids user-field collisions while keeping the marker readable. KV-only paths and the C API
  are unchanged; persisted default-field identifiers in old search data are not migrated.
- Windows / MSVC fixes (8.0.1 / 8.0.2): TBB finalize uses the nothrow two-argument overload;
  MSVC explicitly enables `/EHsc` so RAII unwinds correctly across exceptions.

### Fixed — graph layer

- When a chunked adjacency group sees a chunk listed by the head but absent on disk, the
  repaired empty chunk is now committed in the same head-conditioned batch. Repairs triggered
  by the read-only first scan in `del_vertex` are no longer skipped. A randomized concurrent
  invariant test exposed the issue.

## [8.0.0] — 2026-11-18

Upgrades libbitcask **7.0.3 → 8.0.0** (an upstream MAJOR, S46 conditional atomic batches:
the C API is purely additive; the C++ headers append members and defaulted parameters —
source-compatible but the C++ ABI changes, `SOVERSION` 7→8; on-disk format unchanged). The
submodule moves from `ce7ce13` (`7.0.3`) to upstream `eade59e` (`8.0.0`). On top of it the
graph layer switches to **layout version 1** (an on-disk breaking change; old graph stores
are rejected, see below).

> ⚠️ **Upgrade note**: directories written by `graphdb` 6.5.0–7.0.3 make `graphdb:open/2`
> return `{error, graph_layout_v1}` in this release. A directory holding only the
> unprefixed `g` configuration from an interim build is rejected
> with `{error, graph_layout_unprefixed_v2}`. Plain KV / search directories are unaffected.

### Added (with libbitcask 8.0.0)

- **Atomic-batch preconditions (optimistic concurrency)**: ops in `put_batch_atomic` /
  `txn_commit` may carry `Cond :: absent | {ord, N}` — `{put, K, V, Cond}` (V may be a doc
  map), `{remove, K, Cond}`, `{check, K, Cond}` (validate only). Conditions are checked
  under the engine write lock, before anything is written, against the pre-batch state;
  any failure → `{error, {conflict, OpIndex}}` (1-based) with zero side effects.
  Unrecognized shapes raise `badarg`.
- **`bitcask:get_with_ord/2`**: `{ok, Value, Ord}`, where Ord is the LSN of the key's
  current record (changes only on write; preserved by merge / reopen / index rebuild), for
  `{ord, Ord}` conditions.
- **`bitcask:put_batch_atomic/3`**: with `[return_ords]` a success returns `{ok, [Ord]}`
  (each op's record LSN, 0 for checks).
- **`bitcask_txn:read_guarded/3`**: records the version it reads; at commit, written keys
  carry the condition on their op and read-only keys become checks. A direct writer
  slipping in makes the transaction conflict and re-run through the deadlock restart path,
  so keys read this way can be mixed with direct writes without lost updates.
- NIF: `cask_get_ord/2`, `cask_put_batch_atomic/3`; `CaskError::kConditionFailed` without
  an op index falls back to `{error, condition_failed}`.

### Changed — graph layout version 1 (`doc/graph-adjacency-pack-design-en.md`)

- **Two KVs per vertex**: all graph keys use the global `<<1,"_g:">>` namespace.
  `n<vid>` (vertex, unchanged) + `a<vid>` (adjacency head: out / in groups with per-group
  degree). Hubs whose adjacency exceeds `adj_inline_max` (default 4 KiB) split their largest
  group into chunks (`a<vid><dir><etype><o><r>`, each ≤ `adj_chunk_max`); edge properties
  over `props_inline_max` (default 128 B) go to the `p` family. `e` / `ei` / `et` / `deg` /
  `degi` are retired. The key count drops from
  "3 × edges + counter keys" to "2 × vertices + chunks" — 17× fewer in the low-degree
  benchmark, 145× fewer at average degree 50.
- **An edge write is a conditional write on both endpoint heads with conflict retry**
  (8 attempts with exponential jitter by default, `retries => N | infinity`, exhausted →
  `{error, conflict}`): concurrent direct writers lose no edges, degrees stay exact and both
  sides stay symmetric — **no more single-writer rule**. The cost is write amplification: at
  average degree 50 about 3× log bytes per edge and ~0.36× single-edge write throughput
  (on par with v1 at low degree).
- **Reads**: neighbors / degree are one point read (one hop 2–10× faster); `out_edges` /
  `in_edges` gain `consistent => true` (head LSN compared before and after reading chunks).
  `edges_by_type` now scans the `a` family (O(V + E)) and returns properties.
  `graphdb_analytics:materialize` reads the `a` family.
- **Transactional API**: locks are taken on the vertices' adjacency heads (no prefix locks)
  and heads are read via `read_guarded` — **direct and transactional writes can be mixed**.
- **Layout version**: `graphdb:open/2` writes a `g` key on creation (layout 1 + chunking
  parameters, authoritative afterwards); old graph stores return
  `{error, graph_layout_v1}` or `{error, graph_layout_unprefixed_v2}`.

### Added — graph layer

- `graphdb:put_edges/2,3`, `del_edges/2,3` (stably sorted by src, then aggregated per
  vertex into independently atomic batches of ≤ `batch_vids` vertices, default 256;
  `sort => false` keeps input order. Degree-50 bulk load runs at 88.6k edges/s, 1.05× v1;
  253k edges/s with the whole graph in one batch), `in_degree/2,3`, `del_vertex/3` (`retries`, `batch_neighbors => N | infinity`), `akey/1`, `pkey/4`, `graph_config/1`,
  `check_invariants/1` (scans the `a` / `p` families checking symmetry, degrees, chunk
  directories and external properties).
- `test/graphdb_bench` reworked for the current layout with an old per-edge reference
  (key count and bytes).

### Removed

- `graphdb:ekey/3,4`, `eikey/3,4` (old key codec). The old counter fallback path and the
  prefix-lock versions of `out_edges_txn` / `del_vertex_txn` are retired with the layout;
  no automatic migration tool is provided.

## [7.0.3] — 2026-11-17

Upgrades libbitcask **7.0.2 → 7.0.3** (an upstream PATCH: the index pipeline removes global
ordering and fixes the large-`put_batch` index-pool deadlock, the `close()` escape hatch,
overestimated checkpoint coverage watermarks, and BM25 score drift from legacy OKI indexes.
The C API signatures, on-disk format and ABI are unchanged, and `SOVERSION` stays 7; the C++
public headers changed structurally, so the NIF must be rebuilt with the same library version).
The submodule moves from `76aa98d` (`7.0.2`) to upstream `ce7ce13` (`7.0.3`).

### Changed (via libbitcask 7.0.3)

- **The index pipeline now arbitrates by key + LSN and applies work in shards**: writes to the
  same key stay serial while different keys run concurrently; the reducer, reorder ring and map
  worker pool are retired, and recovery replay uses the same sharded executor. Search read
  barriers wait for the contiguous completed-LSN prefix, and checkpoints capture coverage at
  execution time and save exclusively.
- **Built-in text/vector plugins and recovery contracts follow upstream**: BM25 scores from
  legacy OKI indexes no longer absorb stale statistics from fully dead segments; vector plugins
  use key + LSN location tables for idempotency, old HNSW checkpoints remain readable, and
  out-of-order graphs written by 7.0.3 fall back to a full rebuild without data loss.

### Added

- **`bitcask:index_stale_dropped/1`** exposes the stale index-task counter newly added to
  upstream `StatusInfo`. A nonzero value is expected under normal concurrent overwrites; it
  only warrants attention when it accompanies growth in `index_errors/1`.

## [7.0.2] — 2026-11-16

Upgrades libbitcask **7.0.1 → 7.0.2** (an upstream PATCH: fixes Windows
`atomic_rename` sharing conflicts and moves the MSVC big-endian read to standard
`std::byteswap`; the C API signatures, on-disk format and ABI are unchanged, and
`SOVERSION` stays 7). The submodule moves from `c7117df` (`7.0.1`) to upstream
`76aa98d` (`7.0.2`).

### Fixed (via libbitcask 7.0.2)

- **Windows `atomic_rename` no longer breaks on sharing conflicts**: when the target is
  still briefly open by one of this library's read handles or is delete-pending,
  `MoveFileExW(REPLACE_EXISTING)` can return `ERROR_ACCESS_DENIED` /
  `ERROR_SHARING_VIOLATION`. Those two transient conflicts now retry with bounded
  backoff capped at about 0.5 s; other errors still fail immediately. POSIX `rename(2)`
  semantics on Linux / macOS are unchanged. The NIF and Erlang facade are unchanged —
  just rebuild.

## [7.0.1] — 2026-11-16

Upgrades libbitcask **7.0.0 → 7.0.1** (an upstream PATCH: after using an iterator and
writing again, `flush_index` no longer hangs forever; the C API signatures, on-disk format
and ABI are unchanged, and `SOVERSION` stays 7). The submodule moves from `677cfca`
(`7.0.0`) to upstream `c7117df` (`7.0.1`).

### Fixed (via libbitcask 7.0.1)

- **Writing after iteration no longer stalls `flush_index`**: opening an iterator no longer
  creates a missing write ordinal; the next write cannot push the commit watermark past a
  hole that can never be filled, so `flush_index` returns normally. A store already stuck by
  the bug recovers on reopen. The NIF and Erlang facade are unchanged — just rebuild.

## [7.0.0] — 2026-11-16

Upgrades libbitcask **6.9.1 → 7.0.0** (breaking C++ ABI, `SOVERSION` 6→7; existing C API
signatures are unchanged and the on-disk format is unchanged). The local embedding backend also
moves from llama.cpp `b11434` to `v1.0.0` (ggml `0.26` → `1.0.0`).

### Changed (via libbitcask 7.0.0)

- **Size-tiered background OKI compaction and immutable read views**: commit points only schedule
  compaction; two compaction lanes, back-pressure and bounded close cancellation are supported.
  Runs and frozen memory segments are published as one immutable snapshot. Run blooms grow from
  10 bits/7 hashes to 16 bits/11 hashes, and `StatusInfo` gains compaction diagnostics.
- **No NIF / Erlang facade changes**: the core NIF is statically linked from source and does not
  use those internal C++ interfaces directly; rebuild to pick up the new behaviour.

### Changed (via llama.cpp v1.0.0)

- **Local embedding backend upgrade** (opt-in): the public embedding, tokenization, backend-device
  and logging APIs used by `cpp/llama/nif_llama.cpp` remain available; the NIF source and build
  switches are unchanged.

## [6.9.1] — 2026-11-16

Upgrades libbitcask **6.9.0 → 6.9.1** (an upstream PATCH: the C++ / C API, on-disk
format and ABI are unchanged, and `SOVERSION` stays 6). Upstream formally adopts the
`merge_only` readiness fix that this repo carried after 6.9.0 (`8de3319`); the submodule
moves from the local follow-up `50417f4` back to upstream `66609a7`.

### Fixed (via libbitcask 6.9.1)

- **The `merge_only` sidecar readiness rebuild is now upstream**: `merge_only` can still
  rebuild through `IndexAuthority::rebuild_memory_from_data()` when OKI is not yet
  write-probe ready. `bitcask:merge/N` behaves as in the 6.9.0 local follow-up; the NIF
  and Erlang code need no changes.

## [6.9.0] — 2026-11-15

Upgrades libbitcask **6.8.1 → 6.9.0** (an upstream MINOR: existing C++ / C API
signatures and ABI are unchanged, `SOVERSION` stays 6, and the new error code is
appended to the enum). The OKI becomes the lookup / commit authority; new stores retire the
in-memory KeyDir and `.hint` write paths, and healthy Level B v4 directories recover by
streaming data records. This repo adapts to `IndexRegistry` and exposes the new hard
index-corruption error as **`{error, index_corrupt}`**.

### Added

- **`index_corrupt` error atom**: if an OKI lookup locates a record but the key / ordinal read
  back does not match, the engine refuses the result instead of collapsing it to `not_found`
  or returning another key's value.

### Changed

- **OKI-only authority and data-only recovery**: `get`, write paths, range iteration and merge
  relocation all use `OkiState` / `IndexAuthority`. The NIF's per-directory shared registry now
  holds an `IndexRegistry` instead of `KeyDirRegistry`; sharing one directory across multiple
  Cask handles keeps its previous semantics.
- **Tighter derived on-disk layout**: new stores stop writing `.hint` and `kv.keydir.ckpt`;
  BCOK v3 adds sparse block CRCs and BCOM v4 records metadata commit points. Upstream validates
  opening / migrating older stores, with recovery relying on `data` as the only durable truth.
  The existing `keydir_cache_entries` field remains as the recovery-tier switch.

### Fixed

- **A `merge_only` sidecar can now complete its first OKI readiness rebuild**: upstream 6.9.0
  unconditionally rejected `merge_only` in `ensure_oki_for_write()`, so `bitcask:merge/N`
  failed to open the sidecar with `{error, index_corrupt}`. The submodule follow-up `50417f4`
  allows that readiness check and rebuilds through the in-memory recovery tier for
  `merge_only`.

## [6.8.1] — 2026-11-14

Upgrades libbitcask **6.8.0 → 6.8.1** (an upstream PATCH). The global DocMap becomes a
live-only store, so hot-key overwrite memory grows with live documents instead of historical
writes. There are no changes to the C API, public header signatures, checkpoint sidecar
format or on-disk format, and no NIF / Erlang code changes — rebuild to pick it up.

### Changed

- **DocMap live-only store**: overwrites and deletes retire the old ordinal's live row, meta
  and delta journal on the write path instead of waiting for `compact_chunks()`. Upstream's
  hot-key benchmark reports a net RSS increase of **0.0625 MiB** after 1M overwrites of one
  live key; low-churn live sets remain about **169.5–172.5 bytes per live doc**. BM25's main
  scoring path still uses segment-local dense IDs, so query behaviour is unchanged.

## [6.8.0] — 2026-11-14

Upgrades libbitcask **6.7.1 → 6.8.0** (an upstream MINOR: purely additive). The C API adds
`get_doc` and a field-attributed variant of `search_fields`; existing `get` /
`search_fields` layouts and semantics are unchanged, `SOVERSION` stays 6, and the on-disk
format is unchanged. This repo exposes both capabilities through the Erlang facade:

### Added

- **`bitcask:get_doc/2`** explicitly reads a structured document and returns its named
  fields as `#{text, meta, vector, fields}`, where `fields` is
  `#{binary() => binary()}` and missing `meta` / `vector` are `undefined`. `get/2`
  still uses the original hot path and does not decode fields.
- **`bitcask:search_fields_attributed/2,3,4`** is the attributed variant of
  `search_fields`, returning `[{Key, Ord, Score, [Field]}]`. Scores and ordering match
  `search_fields`; the default field is reported as `<<>>`; the final argument still
  accepts a meta filter.
- New `bitcask_libbitcask_680_tests` covers field read-back, hit attribution, filters,
  and `no_index` in KV mode.

## [6.7.3] — 2026-10-14

Upgrades libbitcask **6.7.0 → 6.7.1** (an upstream PATCH: bug fixes only). The C API is unchanged,
`SOVERSION` stays 6 and the on-disk format is unchanged; there is **no API or behaviour change** for
Erlang callers — not one line of this repo's Erlang / NIF code changed, just rebuild.

### Fixed (via libbitcask 6.7.1)

- **On Windows, retired data files were not deleted by `close` after a merge, so disk usage never
  dropped** (reported by the downstream Jinshu project via Keelson.Bitcask 1.0.6 on Windows x64;
  upstream `feedbacks/2026-10-10-windows-merge-retired-files-not-deleted-on-close.md`).
  Root cause: `Cask::close()` ran the drain (`drain_retired_files()`) before releasing the read-handle
  cache — the files to delete were still mmap'd, and `DeleteFileW` necessarily fails for mapped files
  on Windows; the failure path put the files back on the retired queue, where the destructor silently
  dropped them. Fix: the drain now runs after the read handles are released, and paths still stuck on
  the queue afterwards get an error log (count + reason) instead of a silent drop. On Linux/glibc
  `unlink` on a mapped file succeeds anyway, so behaviour there is unchanged. Upstream adds the
  regression test `MergeThenCloseAfterSearchRemovesRetiredFiles`.

## [6.7.2] — 2026-10-08

Upgrades libbitcask **6.6.2 → 6.7.0**. Upstream only touched the C API (additive), `SOVERSION` stays 6 and the
on-disk format is unchanged. The NIF does not go through the C API, so there is **no API or behaviour change** for
Erlang callers — just rebuild. The NIF's `on_unload` now runs upstream's new teardown steps.

### Changed (via libbitcask 6.7.0)

- Upstream adds the C API `bitcask_shutdown` (tears down the index pool, the search arena and the TBB workers so
  FFM / P/Invoke / `dlopen` hosts can unload the library) and the error code `BITCASK_ERR_BUSY = 15`. The BEAM
  side does not use the C API.
- **NIF `on_unload` follows the `bitcask_shutdown` steps**: after deleting PrivData (which already joined the
  index pool) it calls `release_search_arena` + `tbb::finalize` (nothrow, failure ignored). It does not call
  `bitcask_shutdown` itself, which only looks at the C API's own registry. ⚠️ Measured effect is limited: dirty
  scheduler threads that ran a TBB parallel region stay alive (e.g. phrase search with ≥ 2048 candidates, recovery
  on reopen), so `finalize` fails and the TBB workers stay, idling inside `libtbb.so`; and on Linux/glibc
  `bitcask_cpp.so` is never really unloaded anyway (a libstdc++ GNU_UNIQUE symbol makes glibc mark it NODELETE).
  New `bitcask_nif_unload_tests`: purge → reload in a peer node, checking that index pool threads exit and the
  reloaded NIF works.
- Upstream fix: four internal C API helpers (`put_doc_common` and friends) no longer leak into the dynamic symbol
  table of `libbitcask.so`. This repo links the core statically and is unaffected.

## [6.7.1] — 2026-10-06

Adds a structured query DSL (with paging, vector / hybrid search and secondary indexes), upgrades libbitcask **6.6.0 → 6.6.2**, and moves the local embedding backend to llama.cpp `b11434`. The C API / ABI change is additive only, `SOVERSION` is
unchanged, and so is the on-disk format. libbitcask 6.6.1 fixes the five items we reported in
`feedbacks/2026-10-06-meta-filter-query-gaps.md`; 6.6.2 takes `feedbacks/2026-10-06-atomic-batch-doc-meta.md`,
so atomic batches can write documents with meta.

### Fixed (via libbitcask 6.6.1)

- **Filtered searches no longer silently return too few hits.** Previously the engine fetched
  `max(K×4,64)` candidates once and then post-filtered: with 100 matching documents out of 1000,
  `search_text/4` with K=10 returned 6. Now it keeps fetching until it has `K` hits, so fewer than
  `K` means that is all there is.
- **Equal-score hits are ordered stably.** Previously top-K selection was by key ascending but
  output was by ord descending, so K=5 and K=1000 disagreed. Hits are now ordered by (segment order,
  write order within a segment), and a smaller K's result is a prefix of a larger K's.
  ⚠️ Visible change: the relative order of equal-score hits differs, with earlier writes now
  roughly first.

### Changed

- **Local embedding backend upgraded to llama.cpp `b11434`** from `b10859` (opt-in,
  `BITCASK_WITH_LLAMA=1`; ggml 0.23 → 0.26). No NIF source changes: all 51 llama/ggml calls the
  NIF uses still exist, none are deprecated, and the injected build options are still valid. The
  build still produces 14 CPU variants; Vulkan is enabled automatically, and CUDA is disabled
  automatically when no CUDA Toolkit is installed.
  Measured with Qwen3-Embedding-0.6B-Q8_0 on 8 vCPUs:
  - short query 33–35 → **22 ms**;
  - ~280-token document 890 → **720 ms**;
  - semantic self-check margin 0.590, the same as before the upgrade.

### Added

- **`search_phrase/4`, `search_fields/4`, `search_near/5`, `search_fuzzy/5`, `search_wildcard/4`**:
  a trailing meta `Filter` (`undefined` = none), with the same semantics and refill behaviour as
  `search_text/4`.
- **New `range/3` / `range_fold/5` options**:
  - `{want_meta, true}`: `V` becomes `#{text, meta}`, the same shape as `get`, with text and meta
    taken from the same read;
  - `{filter, F}`: filters on meta per entry in C++; entries that fail are not even copied.
- **`bitcask_query:q/2` structured query DSL**: combines three kinds of condition in one query —
  key (`eq` / `prefix` / `range`), full text (`match` / `phrase` / `fields` / `near` / `fuzzy` /
  `wildcard`) and a `where` on meta (`eq/neq/gt/gte/lt/lte/in/exists`, nestable with `and`/`or`) —
  plus `limit` and `select`. The planner drives from one index: the inverted index when there is a
  text condition, `range` for key-only queries, and a full-table `range` otherwise. Both paths push
  `where` down to the engine. Not match specs, because values are tokenized and text conditions can
  only be answered by the index.
- **`bitcask_query:page/2,1` paging**: returns `{ok, Rows, Cont}`, with `Cont = done` when there
  is no next page. The cursor is an opaque term that holds no server-side resources.
  - The key-driven cursor is the next start key.
  - The full-text cursor is the number of engine hits consumed; thanks to prefix-stable ties,
    paging has no duplicates and no gaps.
  - Vector / hybrid / `search_fields` cursors deduplicate by the keys already returned, so there
    are no duplicates, but hits can be missed.
- **Vector and hybrid search in `bitcask_query`**:
  - `vector => VecBin | {text, Bin}` (`{text, Bin}` is embedded once per query);
  - `vector` alone runs `search_vector` and accepts `ef`;
  - `vector` together with `text => {match, Q}` runs `search_hybrid`;
  - `where` is still pushed down and `key` still post-filters.
- **Secondary indexes**: `bitcask_query:create_index/2`, `drop_index/2` and `indexes/1`, plus the
  index-maintaining writes `bitcask_query:put/3` and `delete/2`, and `explain/2` to show the chosen plan.
  - A `where`-only query picks one eq / in / comparison / exists condition on an indexed field and runs it as a
    range over index keys.
  - Values are encoded order-preserving and self-delimiting, with the engine MetaFilter's type semantics.
  - Each write is one `bitcask_txn` transaction: lock the key, read the old meta, and commit the document, the
    new entries and the removal of the old ones in a single commit batch (requires libbitcask 6.6.2). Reads still
    check candidates against the document, which catches stale entries left by writes that bypass
    `bitcask_query:put/delete`. Writes to indexed fields must go through `bitcask_query:put/delete`.
- **Structured documents in atomic batches and transactions** (via libbitcask 6.6.2 `kPutDoc`): values in
  `put_batch_atomic/2`, `txn_commit/2,3,4` and `bitcask_txn:write/3` may be doc maps (same shape as `put/3`). With
  an embedder configured, batched documents are embedded automatically (one `embed_batch` call; on failure nothing
  in the batch is written), sharing the code with `put_docs/2`. Vectors are paired by position, so a key that appears
  more than once in a batch gets the vector for each of its texts; this also fixes `put_docs/2`, which used to give
  every copy of a repeated key the same vector even when the texts differed.
- **`bitcask_txn:lock_key/3`**: takes a point lock without reading or writing (like `mnesia:lock`); the
  secondary-index writes use it to lock the key. The `read/2,3` spec is corrected: an unbuffered key returns
  whatever `bitcask:get` returns, which is a map in index mode.
- **`bitcask:decode_meta/1`**: inverse of `encode_meta/1` (new NIF `cask_decode_meta`).

### Docs

- Rewrote the meta-filter section to match what the NIF actually accepts: 8 operators, `Key` must
  be a binary, `children` takes only maps, and the evaluation semantics are now documented. Several
  examples used `field =>`, but the NIF only accepts `key =>` and returns `badarg` otherwise; they
  are fixed.

## [6.7.0] — 2026-09-29

A concurrency fix in the transaction layer, plus idempotency
keys, followed by a project-wide review that fixed 12 correctness issues (NIF
lifetimes / exception barrier, merge scheduler, fold error shapes, graphdb
counters, embedder pool dispatch, CI), plus a performance and cleanup pass.
libbitcask stays at 6.6.0; the on-disk format is unchanged.

**Why a minor rather than a patch release** — three kinds of change can affect
callers:
- ⚠️ minimum OTP is now **27** (stdlib `json`);
- ⚠️ two NIF error shapes changed (`{error, error}` → `{error, invalid_option}`,
  `{error, unknown}` → `{error, io_error}`), see Removed / behaviour changes;
- ⚠️ a few NIFs with no callers and the legacy `bitcask_embedder_openai` API
  were removed.

### Fixed

- **`bitcask_txn`: locks released early when the caller is killed mid-commit.**
  `txn_commit` is a dirty NIF; a kill delivers DOWN immediately while the batch
  only lands once the NIF returns (measured: DOWN at ~100–177µs, a 4MB batch
  ~10ms later). The locker released locks on DOWN, so another transaction could
  take those keys before the batch landed, read the old value and overwrite it
  — a lost update. Commit now carries a **commit token** (a NIF resource) into
  the NIF. The token can only be destroyed after the NIF returns, or after the
  caller is killed while still queued for a dirty scheduler (the NIF then never
  runs); its destructor notifies the locker. If the caller dies mid-commit the
  locker marks the transaction orphaned and keeps its locks until that
  notification arrives. Safety net: if it never comes the locks are released
  anyway and counted in the new `status()` key `orphan_timeouts` (expected to
  stay 0); the wait is the new app env `{txn_orphan_timeout, Ms}` (default
  300000 — firing it reopens the lost-update window, it only guards against a
  permanently leaked lock, don't lower it). Cost: two lightweight NIF calls and
  one ETS write per write transaction; single-key `no_sync` throughput is
  within noise of the pre-fix numbers (8 vCPU: P=1 47–59k, P=8 100–120k
  txn/s).

- **NIF: `cask_close` vs in-flight calls and live iterators.** close used to
  delete the Cask object outright — a `get` on a normal scheduler could run
  concurrently with the dirty close (UB per the cask.hpp contract), and a fold
  iterator still alive after close hit a use-after-free on its next `next`.
  `CaskHandle` now carries a `shared_mutex`: every cask-using entry point holds
  it shared, close holds it exclusive; close only calls `Cask::close()` and
  leaves the object to the resource destructor; fold iterator handles keep the
  parent resource alive (as range iterators already did) and `next` after close
  returns `{error, closed}`. Ordinary calls on a closed handle are still badarg.
- **NIF: C++ exception barrier.** `cpp/nif/` had no `try/catch` at all, so a
  `bad_alloc` or `std::system_error` crossing the NIF boundary meant
  `std::terminate` for the whole node. Every function-table entry is now wrapped
  in `guarded<>`: `bad_alloc` → `{error, allocation_error}`, anything else →
  `{error, {exception, What}}`. Caller parameters are also capped: search k / ef
  ≤ 10⁶, range `prefetch` ≤ 65536 and `prefetch_threads` ≤ 256 (clamped, so an
  INT_MAX k no longer allocates itself to death).
- **NIF: `encode_meta` encoded `true` / `false` as null** — the "other atoms are
  null" branch came before the boolean branches, which were unreachable, so an
  `eq true` filter never matched. Now shares the correctly ordered
  `parse_meta_value` with the filter parser; the duplicate is gone.
- **`bitcask_merge_worker` crashed on first use**: `do_merge` did
  `[_,_,Args3] = Args` after the merge, a badmatch for the 2-arg `merge/1,2`
  form; on worker exit `handle_info` returned `{stop, State}`, which is not a
  valid gen_server return, so the scheduler died too and dropped its queue. It
  now logs and moves on to the next queued item; 2-arg Opts are usort'ed as
  `merge_items`' `umerge` requires; the third argument accepts `{Files, Expired}`,
  a plain Files list, or `all`.
- **fold family `case_clause` on bare NIF atoms**: `fold/6`, `fold_keys/3,6`,
  `list_keys`, `stream_fold` and `cask_merge_dir` matched only `{ok,_}`/`{error,_}`;
  a bare `out_of_date` / `closed` / `mode_mismatch` crashed — and the app default
  `max_fold_puts = 0` is exactly the setting that produces `out_of_date`. All go
  through `normalize_error/1` now and return `{error, out_of_date}` etc.; the five
  collectors share one `with_fold_iter/5` skeleton.
- **`bitcask_stream` kept the iterator after `done`**, pinning the keydir
  snapshot until `stop/1` (many consumers never call it); `next` after `stop`
  hung forever (stop had flushed the monitor). It now releases on `done`/error;
  `next` takes a temporary monitor per call and returns `done` once the producer
  is gone.
- **`graphdb:del_vertex` chunked blindly by 500 ops**, so for high-degree
  vertices edge removals and neighbour counter updates landed in different
  batches; a failure in between left counters permanently too high and a retry
  did not converge. It now chunks **by edge**: each batch holds its edges' three
  keys plus exactly those edges' counter deltas (base values read right before
  that batch), and the last batch prefix-scans away all of the vertex's own
  counter keys plus the vertex key — every batch is self-consistent, retries
  converge.
- **`graphdb` counters treated read errors as "missing"**: `bump/3` fell back to
  0 on `{error,_}` and on malformed records and committed anyway, turning a
  transient I/O error into a permanently zeroed counter. Read errors now
  propagate and nothing is committed; malformed records →
  `{error, {invalid_counter, Key}}`; the transactional path aborts likewise.
- **`graphdb:register_etype` had no lock**: two concurrent registrations of
  different names computed the same next id and silently merged two edge types.
  It now runs inside a `bitcask_txn` transaction under a write prefix lock on
  `"t"` (covering both `t<id>` and `tn<name>`).
- **A bad `bitcask_txn` option could take down the whole locker group**:
  `lock_wait_timeout` was passed to the shard unchecked, `start_timer` raised
  badarg, the shard crashed, one_for_all restarted everything and every live
  transaction got `locker_restarted`; a few such calls in 10 s exceeded the
  restart intensity. The facade now validates (bad values → badarg) and the
  shard's `register` falls back to defaults; `{timeout, 0}` is legal (immediate
  timeout). Also: `try_wake` dropped an expired waiter without re-waking the
  waiters it had been blocking (they waited for the 5 s backstop) — fixed.
- **Embedder pool picked workers by `message_queue_len` only**: a gen_server
  dequeues the request before `handle_call`, so a worker mid-forward-pass reads
  0 like an idle one, and ties sorted by name so `_0` always won — a 2-slot pool
  ran one request at a time. Load is now busy(0/1, from `current_function`) +
  queue length, ties random. **`slots => K` thread oversubscription**: each
  worker took `available_cpus - 2` threads, i.e. 4 slots on 8 vCPUs = 24 ggml
  threads; the pool now injects `n_threads` split evenly across workers. The
  default-threads fallback moves from `logical_processors` (reports the host's
  count in containers) to `schedulers_online`.
- **CI could not pass**: `erlang.yml` invoked the deleted `./rebar3`, its matrix
  was OTP 22–25 while `bitcask_embedder_util` uses the stdlib `json` module
  (27+), and those images' gcc cannot build C++23. Now setup-beam with OTP 27 /
  28; `minimum_otp_vsn` raised to 27.

### Changed (performance)

- **range / fold**: `range_loop` treats a batch shorter than 256 as end-of-range
  instead of making one more dirty NIF call for `done` (about a third fewer
  dirty calls per graphdb hop); `fold/3` and `list_keys/1` use the batched NIF
  (128 per batch) instead of one round trip per entry; `fold_keys/3,6` and
  `list_keys` use the new `cask_fold_next_keys_batch/2` and no longer copy every
  value into a binary just to discard it (⚠️ the engine's `CaskIter::next()`
  still reads the value — what is saved is the cross-boundary copy and BEAM
  garbage; a true key-only iterator needs an upstream API).
- **NIF scheduling**: `cask_fold_start`, `cask_fold_next_batch` and the new keys
  batch run on dirty IO (the first opens every sealed file, the others do up to
  1024 preads). `cask_put` / `cask_delete` move to dirty IO on demand: when the
  cask has `o_sync` / `{puts, N}`, the value is a map (`put_doc`), or the value
  is over 64 KiB; small plain writes still run inline on a normal scheduler.
- **NIF odds and ends**: fold steps no longer copy the whole `Entry` (value
  included); `make_ok` / `make_error` use cached atoms; binaries are built with
  `enif_make_new_binary` (≤ 64 bytes become heap binaries directly, one
  malloc/free less); `make_search_hits` returns `{error, allocation_error}`
  instead of silently dropping hits when allocation fails.
- **`bitcask_txn_locker`**: no wake scan on release when nobody waits on the
  shard; DOWN looks up a `mons` map instead of a full-table `match_object`;
  `overlapping` skips `tab2list` when there are no prefix locks; the `held`
  table is a `duplicate_bag` keyed by `{TxnId, Shard}` and released with one
  `ets:take` (a bag keyed by TxnId scans the chain on every insert /
  delete_object — O(L²) for large transactions); the grant decision uses a
  short-circuit `blocked/4`; enqueue appends instead of re-sorting.
  `bitcask_txn` restart backoff is capped exponential jitter
  (`min(10 bsl Attempt, 200)` ms) and no longer sleeps past the deadline.
  Measured (8 vCPU, `no_sync`, same-session comparison): 50 keys per
  transaction P=1 2.5k → 3.4k txn/s, P=8 5.7k → 7.6k (about +35%); single-key
  transactions are level within noise (P=8 around 110k).
- **`graphdb`**: `dedupe` and `bfs_layers` lose their quadratic `++`; `expand`
  slices the frontier by dirty-IO scheduler count (no more one process per
  vertex), uses a single overall deadline, and kills + demonitors every worker
  on failure (DOWN messages used to leak into the caller's mailbox);
  `do_range_take` carries a counter; `count_out` / `degree_txn` fold with an
  integer accumulator and apply the strict parse (vids whose first byte is `$i`
  used to count `ei`-family keys).
- **`graphdb_analytics`**: PageRank pulls along the reverse CSR, O(N+M) per
  iteration (it used to `setelement`-copy an N-tuple per edge); `sssp` uses one
  map instead of a tuple plus a Seen map; `materialize` does one `usort`
  instead of a `gb_sets` insert per edge.
- **Embedder HTTP**: batch chunks are sent concurrently (`max_inflight`,
  default 4, one overall deadline); `inets` / httpc start once at init under a
  dedicated `bitcask_embedder` profile; the `max_batch` option now takes effect
  (documented but ignored before — always 64); the duplicated openai /
  anthropic code moved into `bitcask_embedder_util:http_init/4`, with headers
  built once at init.

### Removed / behaviour changes

- **Unified NIF error shapes** (`fault_to_term_detailed` merged into
  `fault_to_term`): a given fault now has the same shape from every NIF.
  ⚠️ Changes: `invalid_option` without a message goes from `{error, error}` to
  `{error, invalid_option}`; I/O faults without an errno go from
  `{error, unknown}` to `{error, io_error}`; analyzer mismatch gets
  `{error, analyzer_mismatch}`. Bare atoms (`not_found`, `closed`, …) and
  `{error, write_locked}` are unchanged.
- **Removed NIFs with no callers**: `bitcask_cpp_nifs:cask_iterator/3`,
  `cask_iterator_next/1`, `cask_iterator_release/1` (superseded long ago by
  `stream/1` and the fold family), `cask_bool_search/3`, `cask_range_next/1`
  (use `cask_range_next_batch/2`).
- **Removed the legacy `bitcask_embedder_openai` API** `embed/1,3`, `dim/0` and
  the `embedder_url` / `embedder_model` / `embedder_dim` app env it read; the
  `bitcask_embedder` behaviour drops the legacy `embed/1`, `dim/0` callbacks.
  Use `bitcask_embedder:new/2` and a ctx.
- Removed rebar2 / Basho-era leftovers: `package/`, `.travis.yml`, PULSE / EQC
  helpers and Makefile targets, `test/bcfold_*`.

### Added

- **`bitcask:put_docs/2`**: writes a list of documents with **one**
  `embed_batch` call for auto-embedding (`put/3` embeds one document at a time
  and `embed_batch` had no caller in `src/` — batching is the main indexing
  throughput lever per the design doc). Embedding failure →
  `{error, {embed_failed, _}}` with nothing written; a failing put →
  `{error, {Key, Reason}}` with earlier puts kept (**not atomic**).
- **Idempotency keys**: `bitcask_txn:transaction/3` option `{idem_key, K}`. A
  given K commits at most once; a repeat skips Fun and returns
  `{atomic, FirstResult}`. The marker (holding the result) commits atomically
  in the same batch as the data; the marker's write lock is taken before Fun
  runs, so concurrent calls with the same key serialize. `idem_lookup/2`
  (lock-free check), `idem_purge/2,3` (age-based cleanup: a lock-free
  streaming scan collects only the expired keys, then chunks of `{chunk, N}`
  are re-checked and deleted under the prefix lock — nothing is loaded whole,
  keyed transactions are only blocked per chunk). `{idem_result, false}`
  skips storing Fun's result; a repeat then returns `{atomic, idem_replayed}`
  (for transactions with large results). Marker value has a fixed header
  `<<Ver:8, At:64, Result/binary>>`. The `<<0, "bitcask_txn:idem:">>` prefix
  is reserved; writing it inside a transaction →
  `error({bitcask_txn, reserved_key, K})`. Design:
  `doc/txn-layer-design-zh.md` §4.5 / §4.5.1.
- NIF: `bitcask_cpp_nifs:cask_txn_commit/4`, `txn_commit_token/2` (the token
  holds only `{Pid, TxnId}` and sends `{txn_committed, TxnId}` on destruction),
  `txn_commit_token_disarm/1`; facade `bitcask:txn_commit/4` (for
  `bitcask_txn`; applications normally don't need it).
- Tests: `bitcask_txn_tests` +8 (incl. `{idem_result, false}` and chunked purge). Covers idempotency semantics, aborts leaving no
  marker, the reserved prefix, 8 processes on one key committing exactly once,
  and purge; the commit token's five paths (disarmed → silent, owner exit →
  fires, bad argument, killed while the NIF runs, killed while queued with the
  batch never landing); and a retry after a kill during the running NIF,
  asserting exactly one execution per round (fails reliably when DOWN releases
  locks directly). `commit_failed_test_` now uses a real engine rejection (the
  `_txn:` reserved prefix) instead of a mock.

## [6.6.0] — 2026-09-23

**Follow-up upgrade libbitcask 6.5.0 → 6.6.0** (`f618e82` → `1a6d698`). Upstream C
API is purely additive, `SOVERSION` stays 6; the only on-disk change is a
backward-compatible optional trailer in `bitcask.meta` (analyzer fingerprint).
The C++ headers this NIF uses (`cask.hpp` etc.) are signature-unchanged; the
adaptation just exposes the two new knobs through the Erlang facade.

### Added

- **`{segment_verify_crc, B}` open option** (search mode only): passes through
  `SearchLayerConfig::mmap_verify_crc`. Default `true` (per-section CRC at open;
  since 6.6.0 done via chunked positioned reads, no longer pulling all of
  `bm25_segments/` into the working set); `false` = verify footer / directory
  only and trust section contents, skipping the full segment read at open. Same
  knob as the C API's `bitcask_open_tuning_t::segment_verify_crc`.
- **`bitcask:set_thread_limits/2` / `bitcask:thread_limits/0`**: process-wide
  thread caps (`IndexWorkers` = index-pool map workers; `SearchSlots` = search
  arena slots, non-zero also caps TBB workers at `SearchSlots - 1`; 0 = default
  `hardware_concurrency`). Frozen by the first search-enabled open: a different
  value afterwards → `{error, {thread_limits_frozen, {IW, SS}}}` (effective
  values), the same value → `ok`. NIF entries `bitcask_cpp_nifs:set_thread_limits/2`
  / `thread_limits/0`. ⚠️ In containers / affinity-restricted hosts
  `hardware_concurrency` may report the host's core count — set this explicitly.
- **application env `{thread_limits, {IW, SS}}`** (default `undefined` = unset):
  applied when `bitcask_app` starts (before the first open); frozen-with-different
  value or malformed → the application fails to start (`open/2` returns
  `{error, {bitcask_app_start_failed, _}}`) rather than silently not applying.
- Tests: `test/bitcask_libbitcask_660_tests.erl` (`segment_verify_crc` round-trip,
  thread-limit freeze semantics, badarg).

### Changed (inherited from upstream; no Erlang API change)

- Lower resident memory when opening search-mode stores: chunked BM25 segment CRC
  verification, checkpoints read section-by-section (peak 2× → 1× file size),
  streamed docmap / keydir snapshot loading; search keys held twice instead of four
  times (upstream: 1M × 20B keys, open heap −110.5 MB / −19.5%).
- Core-path file handles are all `O_CLOEXEC`: child processes spawned by the host
  (`os:cmd`, `open_port`) no longer inherit library fds.
- Analyzer config fingerprint recorded in an optional `bitcask.meta` trailer;
  reopening with a different tokenizer config logs a `kWarn` (still opens). Older
  directories are unrecorded and don't warn.
- `Index::ord_to_ext` returns empty for deleted / overwritten ords: hits whose doc
  is concurrently deleted / overwritten between liveness check and key
  materialization (highlight, vector search) are now dropped instead of returning a
  stale key.

---

## [6.5.1] — 2026-09-21

**Transaction layer lands**: isolation on top of the engine's atomic batches
(A+D) — pure-OTP 2PL + deadlock detection + transaction restart, with prefix
locks (phantom-free range scans), a sharded lock manager and youngest-first
victim selection; `graphdb` gains an exact-count transactional API on top of
it. **Zero engine changes, zero new dependencies, no ABI / on-disk format
change** (libbitcask stays at 6.5.0). Design:
[`doc/txn-layer-design-zh.md`](doc/txn-layer-design-zh.md). `rebar3 eunit` 235/235.

### Added

- **`bitcask_txn` transaction layer (isolation)**: adds the I on top of the
  engine's atomic batches — pessimistic 2PL point locks + wait-for graph
  deadlock detection + automatic victim restart (`{retries, N}` budget with
  1–10 ms jittered backoff), the single-node version of Mnesia's trio. Writes
  go into the calling process's pdict buffer and are expanded at commit, in key
  order, into **one** `txn_commit/3` batch (A+D belong to the engine);
  `index_fun` folds secondary-index ops into the same batch and write-locks
  their keys; `{timeout, Ms}` is a total budget across restarts; process death
  is monitored and releases locks. **Zero engine changes, zero new
  dependencies.** Design [`doc/txn-layer-design-zh.md`](doc/txn-layer-design-zh.md)
  (§11 records where the implementation deviates from the draft);
  `test/bitcask_txn_tests.erl` (lock matrix, FIFO / writer anti-starvation,
  two- and three-way deadlocks, retry budget, death cleanup, buffer semantics,
  commit failure, timeout, index_fun, cross-cask isolation, 8-process
  concurrent transfers with sum conservation).
- **`graphdb` transactional API**: `transaction/2,3` +
  `put_edge_txn`/`del_edge_txn`/`edge_txn`/`degree_txn`/`put_vertex_txn`/
  `get_vertex_txn`. An edge's key + reverse key + et + deg/degi counters are
  all held under locks and committed in one batch, so concurrent edge inserts
  on the same endpoint keep **exact counts** — removing 6.5.0's "deg/degi are
  only exact under single-writer discipline" caveat. Do not mix direct
  `put_edge` with `put_edge_txn` on the same graph (direct bypasses the locks).
  `test/graphdb_txn_tests.erl` (incl. 16 processes hammering one hub).
- `bitcask_txn:read/3`: `Lock = write` takes the write lock before reading
  (Mnesia's `wlock_read`); read-modify-write patterns use it to avoid
  read-lock-upgrade deadlocks.
- **Prefix locks** (txn design P2): `bitcask_txn:lock_prefix/3` covers every
  key starting with Prefix (including future ones); `prefix_range/2,3` = prefix
  lock + `range` + merge with the transaction's own buffer — **phantom-free**
  range scans inside a transaction. The lock table became an ordered_set and a
  request is checked against its overlapping record set (cross-record FIFO:
  a waiting prefix writer is not starved by point requests; holding a covering
  lock makes sub-locks free); the point-lock path costs nothing extra while no
  prefix locks exist. graphdb gained `out_edges_txn`/`in_edges_txn`/
  `degree_txn/2`/`del_vertex_txn` (cascade in one batch) on top of it, plus a
  full-graph invariant test with edge inserts randomly interleaved with vertex
  deletes.
- **Sharded lock manager** (txn design P3): N shards under
  `bitcask_txn_locker_sup` (env `{txn_locker_shards, N}`, default 8); point
  locks hash on `{CaskRef, Key}`, prefix locks are taken on every shard;
  cross-shard deadlock detection (edge written before checking, so cycles are
  never missed); lock release became an asynchronous cast (as in
  `mnesia_locker`) and the pre-commit check reads ETS directly. Locker-only
  microbench: flat 26k txn/s → 50k+ at P=16; `status()` gained `shards` /
  `lock_wait_timeouts`. A shard crash restarts the whole group and in-flight
  transactions get `{aborted, locker_restarted}`.
- **Deadlock victim = the youngest transaction on the cycle** (no longer always
  the requester); age is assigned per `transaction/3` call and preserved across
  restarts (as Mnesia keeps the Tid on restart), so the oldest transaction is
  never sacrificed and a long transaction cannot be starved by a stream of
  short ones. A victim waiting on another shard is aborted via a cast.
  `status()` gained `victims_other`.

### Fixed

- `graphdb:degree/3`'s fallback when the per-etype counter key is missing
  (pre-P3 data) counted out-edges of **all** etypes; it now counts only the
  requested one.

---

## [6.5.0] — 2026-09-18

**Graph layer lands**: a KV-per-key graph store + in-memory analytics layer with
libbitcask as the single storage (design:
[`doc/graph-layer-design-en.md`](doc/graph-layer-design-en.md) / Chinese,
P1–P5 all implemented). Ships the libbitcask submodule bump `598d080` →
`f618e82` (6.3.2 → **6.5.0**) with all three downstream-feedback fixes. No
ABI / on-disk format change (libbitcask C API purely additive, SOVERSION stays
6; the graph layer is pure Erlang).

### Added

- **`graphdb` graph store (KV per-key)**: k = vertex (`n<vid>` DocValue — BM25 /
  vector search works on vertex content for free), edges as fixed-width
  big-endian keys (`e`/`ei` both directions, dual-written via
  `put_batch_atomic` so the reverse key never dangles); adjacency = one OKI
  prefix range (O(out-degree)); `bfs`/`k_hop`/`shortest_path` (bidirectional,
  frontier expanded one process per vertex); `deg`/`degi` counters and the
  per-type `et` index maintained in the same batch; `neighbors_where/4`
  property-filtered traversal; etype intern registry (open-time schema).
- **`graphdb_analytics` graph OLAP (design §7 materialization layer)**:
  `materialize/2` turns the `e`/`et` families into an in-memory binary CSR
  (out-edges + transpose, multi-edges deduplicated); `pagerank/2` (damping +
  dangling correction), `connected_components/1` (min-label propagation),
  `sssp/3` (unweighted BFS distance).
- Consistency-semantics tests (visibility invariants for inserts/deletes during
  a scan) and the `test/graphdb_bench` benchmark: steady-state one-hop
  **~0.02 ms/op** @10k vertices / 50k edges (load ~76k edges/s).

### Changed

- **libbitcask submodule `598d080` → `f618e82` (6.3.2 → 6.5.0)**: OKI memdelta
  **sorted view cache** — removes the "range silently slows down 4200× after a
  bulk load" performance cliff (downstream graph bench: one-hop after loading
  50k edges 110 ms → **0.078 ms**, on par with post-flush); `status()` gains
  `oki_delta_rows`/`oki_delta_bytes` (memdelta size observable); doc erratum on
  ord overflow horizon (`5.8×10¹³ years` is really ~5.85 million years). C API
  purely additive, SOVERSION stays 6, zero on-disk format change.
- Embedder pool dispatch test `pool_dispatch_avoids_busy_worker` **unified
  sampling** — the pick decision and the mailbox snapshot it is judged against
  are taken at the same instant, eliminating the occasional false red under the
  full suite's parallel load (upstream
  `feedbacks/2026-09-18-embedder-pool-dispatch-flaky-under-parallel-suite.md`).

## [6.4.0] — 2026-09-08

Two product decisions for the local embedding backend: **`slots => K`
concurrency slots** (new configuration) and **device selection accepting only
discrete GPUs** (via llama.cpp b10859's IGPU type). No libbitcask change, no
ABI / on-disk format change. This repo's version is aligned to **6.4.0**.

### Added

- **`slots => K`** (embedder application env, 6.4.0): K identically-configured
  concurrency slots. Unlike `instances` (device topology, injects
  `gpu_index`), `slots` expresses concurrency — `config` is passed through
  untouched; K workers = K weight copies + K contexts = K genuinely concurrent
  forwards, spread transparently by the proxy's least-queue pick behind the
  `{embedder, Name}` reference. Failure policy follows the explicit
  `instances` intent-declaration semantics: starting fewer than K is fatal.
  Passing both `slots` and `instances` is rejected at startup — no guessed
  priority. `slots => 1` is legal but pointless (extra indirection around a
  single server). The implementation reuses the existing pool machinery
  (`bitcask_embedder_pool` + the proxy's qlen pick); core KV/search untouched.
  ⚠️ Weights grow with the copy count (0.6B Q8 ≈ 0.7 GB/copy) — a
  llama_context cannot be shared across threads, and one-weights-many-contexts
  would need a different NIF API that does not exist today; the price of
  concurrency is documented, not hidden.
- The `type` field of the `backend_info()` / `gpu_status()` device lists grew
  from three to five values: `cpu / gpu / **igpu** / accel / **meta**`
  (following the upstream enum extension; an iGPU previously fell into
  `unknown`, which made the situation undiagnosable).

### Changed

- **Device selection only accepts discrete GPUs; iGPUs never participate in
  GPU acceleration** (via llama.cpp b10859). Since b10859, ggml splits
  integrated GPUs out of `GPU` into the separate `IGPU` device type, and this
  repo's `select_devices` accepts only the `GPU` type — an iGPU is no longer
  treated as an accelerator; with no discrete GPU the path goes straight to
  CPU. A deliberate trade-off: embedding workloads are small, iGPU driver
  quality and shared-memory policies are uneven, and negative-payoff scenarios
  far outnumber positive ones. In diagnostics the iGPU appears as
  `type => igpu` in the device list while `gpu_count` does not count it —
  that is not a bug, it is the product semantics of this section.

### Verification

- `rebar3 eunit` **161/161** (3 new cases: slots pool end-to-end, conflict
  rejection, bad-option rejection); `rebar3 eunit
  --module=bitcask_llama_tests` **25/25**; xref / dialyzer clean.
- The iGPU exclusion can only be asserted end-to-end on a machine with a real
  iGPU; this machine (none) verifies the enumeration and `gpu_count`
  semantics. The `== GGML_BACKEND_DEVICE_TYPE_GPU` filter point is pinned by a
  source comment so a future "simplification" into `!= CPU` cannot silently
  regress it.

---

## [6.3.2] — 2026-09-08

**Upgrade llama.cpp `b10257` → `b10859`** (the local embedding backend,
opt-in) and re-verify both the **CPU and Vulkan build paths** end to end. No
libbitcask change — the core KV/search NIF (`bitcask_cpp.so`) is untouched, no
ABI / on-disk format change. This repo's version is aligned to **6.3.2**.

### Changed

- Submodule `third_party/llama.cpp` `22dc605` (tag `b10257`) → `ca86fb2`
  (tag `b10859`); the `.gitmodules` `branch` follows. ~600 upstream commits
  (inference kernels, backends, the vulkan-shaders-gen pipeline, routine
  evolution).
- **Zero NIF source changes**: every llama.h / ggml-backend.h symbol the NIF
  uses (including the newer `llama_model_n_embd_out` / `llama_get_memory` /
  `llama_memory_clear` / `llama_n_ctx_seq`) still exists in b10859; all
  `GGML_*` / `LLAMA_*` options injected by the root CMakeLists
  (`GGML_BACKEND_DL` / `GGML_CPU_ALL_VARIANTS` / `LLAMA_BUILD_APP` etc.)
  still exist upstream (`LLAMA_CURL` got deprecated upstream — still
  accepted, warning only); the backend subdirectory layout
  (`ggml/src/ggml-vulkan` etc.) and the `ggml_add_backend*` function family
  are unchanged — the recursive target collection in cpp/llama is unaffected.
- ggml version 0.18 → 0.23: **an in-place upgrade from the old pin leaves
  stale `libggml-*.so.0.18.0` files behind in `priv/`** (the SONAME chain
  `libggml-*.so → .so.0 → .so.0.<new>` points at the new files, so the stale
  ones are harmless but take space); `rebar3 clean` removes them.

### Build re-verification (b10859, all three modes green)

- **CPU** (`BITCASK_LLAMA_VULKAN=OFF`): 14 CPU variants + `bitcask_llama.so`;
  `build_info` truthfully reports `vulkan_built => false`, runtime
  `gpu_status` reports `status => cpu_only_build`.
- **CPU + Vulkan** (default `BITCASK_LLAMA_VULKAN=AUTO`, turns on by itself
  when the machine has the full toolchain): `libggml-vulkan.so` (~55 MB,
  including build-time-generated SPIR-V shaders) is produced and flattened
  into `priv/`; runtime enumeration works when `vulkaninfo` sees a device.
  ⚠️ b10859 keeps the **Discrete/Integrated-GPU-only enumeration filter** —
  Vulkan devices backed by CPU software rendering (llvmpipe) are skipped by
  default (`GGML_VK_VISIBLE_DEVICES` force-includes them, diagnostics only).
  Real GPUs (discrete/integrated) are unaffected.
- **Vulkan runtime**: with `GGML_VK_VISIBLE_DEVICES=0` forced, `gpu_status`
  reports `gpu_count=1` (`Vulkan0` / llvmpipe / backend => Vulkan) —
  enumeration, reporting and the device-selection path all work.
- `rebar3 eunit --module=bitcask_llama_tests` **25/25** (including tier-B
  backend discovery, truthful GPU reporting, batch/pool end-to-end).

### Verification

- `BITCASK_WITH_LLAMA=1 rebar3 compile` passes in full (Vulkan AUTO on +
  CUDA AUTO off, no toolkit on this machine); with `BITCASK_WITH_LLAMA`
  unset the core `bitcask_cpp.so` is equivalent to the 6.3.1 artifact.
- ⚠️ Re-verification workflow note: running `rebar3 eunit` **without**
  `BITCASK_WITH_LLAMA=1` triggers the compile pre-hook, which by design
  reconfigures the cache back to llama-off (the env var is the source of
  truth); a later bare `cmake --build --target bitcask_llama` then fails
  with `No rule to make target`. Always keep the env var set while testing
  the llama path.

---

## [6.3.1] — 2026-09-08

**Upgrade libbitcask 6.2.2 → 6.3.1** (spanning upstream 6.3.0 + 6.3.1): the text
processing substrate moves from utf8proc to **ICU**, plus a batch of additive C
API. Submodule `f002e58` → `d3d7ac8` (tag `6.3.1`). This repo's version is
aligned to **6.3.1**.

> **No API change for Erlang callers — just rebuild.** The existing signatures,
> enumerators and struct layouts of the C API and public C++ headers are all
> unchanged (everything new is additive; `SOVERSION` stays `6`); the on-disk
> format is untouched and there is no migration. Not one line of this repo's
> Erlang / NIF code changed.
> ⚠️ However there is a **new build dependency: ICU** — fresh environments /
> CI now need `libicu-dev` (see below).

### New build dependency: ICU (≥ 60)

- Upstream moved NFKC_Casefold normalization, Unicode character properties and
  text encoding conversion (GB18030 / Big5 / Shift_JIS etc. → UTF-8) from
  utf8proc to ICU (S38). **The system ICU development package is the default**
  (Debian/Ubuntu `libicu-dev`, Fedora `libicu-devel`, macOS
  `brew install icu4c`); only when it is missing does the build fall back to
  the vendored `third_party/icu` submodule. That submodule is ~380 MB and is
  marked `update = none`, so `git submodule update --init --recursive`
  **deliberately skips it** — using vendored ICU requires the explicit
  `git -c submodule.third_party/icu.update=checkout` fetch from the upstream
  README.
- Two follow-ons in this repo: the apt lists of all five CI jobs gain
  `libicu-dev`, and the nested-submodule note in the `rebar.config` header
  comment is updated (the utf8proc example had gone stale).
- ⚠️ **Index reproducibility**: tokenization = the NFKC_Casefold table = the
  ICU version. When the system ICU drifts with the distro, newly indexed
  documents may be tokenized into different terms than existing ones — recall
  quietly shrinks with **no visible symptom at all**. To pin the version, use
  `-DBITCASK_ICU_PROVIDER=vendored` (the most practical use of vendored mode).

### Brought in with the library (upstream 6.3.0 / 6.3.1)

- **Index ↔ Unicode version binding**: reserved bytes `[12]/[13]` of
  `bitcask.meta` now record the ICU / Unicode major version at index-build
  time (`0` = unrecorded; follows the existing "all-zero reserved bytes mean
  default" zero-upgrade pattern — meta version unchanged, no migration). On
  reopen with a mismatched version the library logs one `kWarn` through
  `CaskOptions::log_fn` — **a warning, not a refusal to open**. KV-mode
  directories (no text analysis) and directories built before S38 stay 0 and
  are skipped automatically.
- **Additive C API (S39)**, not yet surfaced in the Erlang facade (no Erlang
  API change):
  - `bitcask_put_doc_ex`: multi-field document writes
    (`bitcask_doc_field_t` / `bitcask_doc_input_ex_t`) — pure C callers
    previously could not write named fields retrievable via `field:term`;
  - meta codec: `bitcask_meta_encode` / `bitcask_meta_blob_free` /
    `bitcask_meta_lookup` / `bitcask_meta_iter_*` — callers no longer
    hand-roll varints from `meta_codec.hpp` (the encoder sorts internally and
    rejects duplicate keys on the spot, sealing the "wrong order silently
    mismatches under NDEBUG" trap inside the library);
  - pagination: `bitcask_search_text_ex` (a full superset with filter +
    offset) / `bitcask_search_phrase_ex` / `bitcask_bool_search_ex` — the
    offset that existed C++-side since S13-D10, previously absent from all
    three C entry points; deep pagination costs grow linearly (overfetch
    k+offset) and no total-hit count is provided;
  - highlighting: `bitcask_search_text_highlight`
    (`bitcask_search_result_ex_t`) — snippets come from a document-text LRU
    (default 1024 entries); cold documents that miss degrade to hits with
    `highlights_count == 0`, so **the result set never shrinks with cache
    capacity**.
- 6.3.1 itself changes only one CMake output-path setting; 6.3.0 brings ICU
  78.3 and "vendored data trimming now defaults to OFF" (ICU 78 already warns
  "category does not exist" for some internal categories in the trim list —
  the failure point is at runtime, and saving 25 MB is not worth it; the full
  trade-off lives in the upstream README).

### Verification

- Fresh configure (deleted `_build/cmake`, system ICU 76.1, ICU submodule not
  fetched) + `rebar3 compile` passes with zero NIF source changes.
- `rebar3 eunit` **158/158**; `ctest` (BUILD_TESTING=ON) **769/769** (upstream
  added 19 cases, including `meta_unicode_version_test`); xref / dialyzer
  clean.

---

## [6.2.2] — 2026-09-01

**Upgrade libbitcask 6.2.1 → 6.2.2**: a pure portability PATCH — it makes
upstream compile against libc++ (the default standard library on FreeBSD 15 and
macOS). Submodule `6e94f77` → `f002e58` (tag `6.2.2`). This repo's version is
aligned to **6.2.2**.

> **For this repo it is a rebuild with zero behaviour change.** The C API and
> public C++ headers keep every function signature, enumerator and struct layout
> unchanged (`SOVERSION` stays `6`); the on-disk format is untouched and there is
> no migration. Not one line of this repo's Erlang / NIF code changed — all four
> upstream edits are literally equivalent under GCC/libstdc++ (see below).

### Inherited from upstream 6.2.2

- **`std::atomic<std::shared_ptr<T>>` now goes through a portable shim.** The
  new header `bitcask/detail/atomic_shared_ptr.hpp` provides
  `AtomicSharedPtr<T>`: where the standard library has the P0718R2
  specialization (libstdc++) it is a `using` alias for `std::atomic` — **zero
  overhead, and this repo's build output is equivalent to 6.2.1's**; where it
  does not (libc++ still lacks it) it falls back to a mutex-backed equivalent.
  Four sites switched to the alias: `vector_plugin`'s `hnsw_`, `text_plugin`'s
  building slots, `oki_state`'s `runs_snap_`, and
  `sealed_segment_vector_plugin`'s `sealed_`/`window_`.
  ⚠️ The fallback deliberately avoids the free `std::atomic_load/store(shared_ptr*)`
  functions — deprecated since C++20 and removed in C++26, i.e. writing a
  known-expiring dependency into the portability layer.
- **`adj_load` in `hnsw.cpp` drops the `const` on `atomic_ref`**: libstdc++
  accepts `std::atomic_ref<const T>`, libc++ does not. The referenced object is
  never actually const (`adj` is mutable heap memory owned by `NodeChunk`, and
  the writer `adj_store` mutates it), so the `const_cast` introduces no new UB
  and the semantics are literally what they were.
- **Bundled oneTBB's public headers are now marked SYSTEM**: `find_package(TBB)`
  already carried SYSTEM semantics, but the `tbb` target built from source via
  `add_subdirectory` only has ordinary `INTERFACE_INCLUDE_DIRECTORIES`, so the
  old-style casts inside `oneapi/tbb/*.h` counted against `-Wold-style-cast` /
  `-Wsign-conversion` — a hard build failure with `BITCASK_WERROR` on. **This
  repo uses the system TBB and is unaffected**; the platforms that were affected
  are the ones with no system TBB to use (FreeBSD / macOS / Windows) plus TSan
  builds.
- Two test-side fixes: `count_os_threads` in `thread_pool_test` gains a FreeBSD
  implementation (`sysctl(KERN_PROC_PID)` — FreeBSD's `/proc` is not linprocfs
  and has no `task/`), and `IndexPool.TimeoutReturnsFalseAndDoesNotHang` had a
  genuine use-after-scope — `ReducerGate` was declared after `pool`, so it was
  destroyed before the reducer was joined; it is now captured by value as a
  `shared_ptr`. ⚠️ That one had always been green on Linux: libstdc++ silently
  tolerates unlocking a mutex it does not hold, libc++ checks the return value
  and traps.

### Verification

- A from-scratch configure (after deleting `_build/cmake`) plus
  `cmake --build --target bitcask_cpp` passes.
- `rebar3 eunit` **158/158**, xref / dialyzer clean.

---

## [6.2.1] — 2026-08-14

**Upgrade libbitcask 6.1.0 → 6.2.1** (spanning upstream 6.2.0 and 6.2.1): the
Windows port, I/O robustness fixes, and a PATCH that touches nothing but the
build system. Submodule `056127b` → `6e94f77` (tag `6.2.1`). This repo's version
is aligned to **6.2.1**.

> **No API change for Erlang callers — just rebuild.** Upstream's C API and
> public C++ headers keep every function signature, enumerator and struct layout
> unchanged (`SOVERSION` stays `6`); the on-disk format is untouched and there is
> no migration.

### Changed

- **The `third_party/*` symlink workaround is gone** (`CMakeLists.txt`).
  Upstream used to reference its own `third_party/` dependencies through
  `CMAKE_SOURCE_DIR`, which points at the **downstream repo root** once the
  library is pulled in with `add_subdirectory` — so this repo had to symlink
  every `third_party/libbitcask/third_party/*` entry into `third_party/*` just
  to make configure succeed. Upstream 6.2.1 switched all of those paths to
  `PROJECT_SOURCE_DIR` / `PROJECT_BINARY_DIR`, so they resolve on their own and
  the `file(CREATE_LINK)` block is deleted.
  ⚠️ This could **only** be fixed upstream: CMake resets `CMAKE_SOURCE_DIR` when
  entering a subdirectory scope, so a downstream override has no effect, and the
  one injection point that could change it (`CMAKE_PROJECT_<name>_INCLUDE`) also
  flips upstream's `PROJECT_IS_TOP_LEVEL` to true and clobbers the consumer's
  build directory.
  Leftover `third_party/{utf8proc,cppjieba,...}` symlinks in older checkouts are
  harmless — just delete them (the `.gitignore` entries stay so the leftovers
  don't show up as untracked noise).
- **`bitcask.write.lock` / `bitcask.merge.lock` gained a second line**
  (upstream 6.2.0, S37-5): a process instance token, guarding against "a new
  process reused the crashed process's PID → a genuinely stale lock is never
  reclaimed". The format becomes `"<pid> <activefile>\n<token>\n"`; on POSIX the
  token is always `0` (none available) and is written purely to keep the format
  identical across platforms.
  ⚠️ It is deliberately a second line rather than an extension of the first:
  both parsers read only the first line, so **old and new lock files are
  compatible in both directions**. In this repo only
  `bitcask_cpp_cask_gap_tests` asserted on the line count; it has been updated.
- New nested submodule `third_party/zlib` (upstream moved Windows' zlib source
  from vcpkg to a submodule). **Linux / BSD / macOS still use the system
  `find_package(ZLIB)` and are unaffected**; `rebar.config`'s pre-hook is
  already `--recursive`, so it comes along automatically.

### Inherited from upstream 6.2.0 (pure upside here)

- **Torn-tail coverage**: the write offset is anchored to the last complete
  record, so a half-written record at the tail is no longer treated as valid
  data after a crash or power loss; "a dropped write shifts field ids" is fixed
  along with it.
- **Every raw POSIX call is now behind the `bitcask::io` seam**, with Linux
  behaviour unchanged; the last long-held `FILE*` is retired and the library
  boundary only exchanges kernel handles.
- **SIMD dispatch moved to runtime CPU detection** (CPUID/XGETBV plus a
  `BITCASK_SIMD_MAX` clamp) with per-ISA translation units — no longer tied to
  the build machine's instruction set, so moving the binary won't SIGILL.
- **Windows' 2 GiB per-file ceiling lifted**, Win32 error codes no longer leak
  into the C API's `errno` field, and narrow paths are UTF-8 on both sides of
  `std::filesystem` (all Windows-side fixes; invisible on Linux).
- Upstream CI toolchain moved GCC 13 → 14, with the new warnings cleaned up.

### Verification

- A from-scratch configure (after deleting `_build/cmake`) plus
  `cmake --build --target bitcask_cpp`: every dependency resolves **without the
  symlinks**; a `-DBUILD_TESTING=ON` configure was checked too (upstream 6.2.1's
  second commit fixes the tests/bench subdirectory paths).
- `rebar3 eunit` **158/158**. Before the test update it was 1 failed — the lock
  file line-count assertion above, which is a deliberate upstream format
  evolution, not a regression.

---

## [6.1.0] — 2026-08-06

**Upgrade libbitcask 6.0.0 → 6.1.0**: "OKI unavailable" is now split into two
error codes by cause. Submodule `3480d0f` → `056127b` (tag `6.1.0`). This repo's
version is aligned to **6.1.0**.

> **Purely additive, no migration.** Upstream **appended** the new enumerator to
> the end of `CaskError`, leaving existing values untouched — so the C API's
> numeric mapping does not shift and the ABI is intact (`SOVERSION` stays `6`).
> No on-disk format change.

### Changed

- **"Index unavailable" from `range/2,3` and `range_fold/5` is now two distinct
  errors**, because the remedies are entirely different:

  | Return | Cause | What to do |
  |--------|-------|-----------|
  | `{error, no_index}` | The index **was never built for this handle**: a read-only / `merge_only` open of a directory with no OKI | Reopen `read_write` and it builds automatically; or fall back to `fold` + prefix filtering |
  | `{error, index_rebuild_failed}` (**new**) | A writable open **attempted a rebuild and it failed** (IO / environment problem; details in the log) | Fix the environment, then reopen to retry |

  ⚠️ The crucial difference is that `index_rebuild_failed` means **the data is
  there and only the index is missing**. Under 6.0.0 both collapsed into
  `no_index`; treating that as "no index, fall back to a full scan" was correct,
  but gave callers no way to know the environment was actually broken and worth
  alerting on.
- The new code is emitted as a proper `{error, index_rebuild_failed}` tuple from
  the NIF, **not** following `no_index`'s bare-atom legacy shape — a brand-new
  code carries no historical baggage, so there is no reason to propagate that
  wart. After facade normalization both are `{error, Reason}`, so callers can
  branch on them in a single `case`.

### Verified

- `rebar3 eunit` **158/158** (adds `range_rebuild_failed_test_`), xref and
  dialyzer clean.
- The new code was **actually triggered**, not just mapped from the enum by
  inspection: build a directory with its OKI deleted and a **directory** placed
  at the `kv.oki.manifest` path (the manifest is the OKI's only commit point, so
  the atomic-write rename onto a directory always fails) → the writable open's rebuild
  fails → `range` returns `{error, index_rebuild_failed}` while `get` keeps
  working (the OKI is only a derived cache).

---

## [6.0.0] — 2026-08-06

**Upgrade libbitcask v5.0.0 → 6.0.0** (spanning two upstream releases: 5.1.0 and
6.0.0), and expose all three capabilities they added to the Erlang side:
**ordered range queries**, **crash-atomic batches**, and **multi-key
transactions**. The `third_party/libbitcask` submodule advances from `aaac44c`
to `3480d0f` (tag `6.0.0`). This repo's version is aligned to **6.0.0**.

> ### ⚠️ Read this first: existing directories need one offline migration
>
> Upstream 5.1.0 introduced the **hint-embedded-ord flag day**: `bitcask.meta`
> v4 → **v5**. **Every directory written by this repo's 5.x line is cleanly
> refused when opened with 6.0.0** — old bytes are never silently reinterpreted
> under the new semantics. The migration is **non-destructive**: data files are
> hard-linked (zero byte changes), only hints + meta are regenerated, and it is
> idempotent and re-runnable:
>
> ```sh
> _build/cmake/libbitcask-build/bitcask_migrate hintord <old-dir> <new-dir>
> _build/cmake/libbitcask-build/bitcask_migrate detect  <dir>   # confirm the era first
> ```
>
> On refusal `bitcask:open/2` now **hands the migration command straight back**
> (see the error-detail passthrough under Changed) — you no longer need to read
> the docs first to get unstuck.
>
> The reverse does not hold: **directories written by 6.0.0 cannot be opened by
> older versions**. Upgrade in one direction only.

> ### Version semantics
>
> Upstream 6.0.0 is an **ABI break** (`CaskOptions` / `bitcask_options_t` gain a
> `keydir_cache_entries` field → struct layout change, `SOVERSION` 5 → **6**).
> This repo depends on it at the **source level** (submodule +
> `add_subdirectory`), so a rebuild is all it takes — there is no stale `.so.5`
> to link against. On-disk: the meta epoch does not move (v5; directories that
> use atomic batches lazily upgrade to v6), and the new BCOK v2 / BCOM v2-v3 /
> BCKS v4 formats are all **derived-cache evolutions** — older versions discard
> and rebuild them, so no migration is involved.

### Added

- **Ordered range queries** (upstream S33-5, the OKI ordered-key index):
  - `bitcask:range/2,3` — returns the `{Key, Value}` pairs in `[Lo, Hi)` in key
    lexicographic order. `Lo` is inclusive, `Hi` exclusive; either bound may be
    `undefined` for unbounded.
  - `bitcask:range_fold/5` — streaming variant; the callback is
    `fun(Key, Value, Tstamp, Ord, Acc) -> Acc'`.
  - Costs **O(range)** rather than filtering over the whole table (upstream
    measured 100k keys at 1/256 selectivity: 8.0 ms → **0.53 ms**).
  - Options `{prefetch, N}` (N>1 fetches values concurrently in batches; this
    changes *when* values are read, **never the output order or contents**) and
    `{prefetch_threads, N}` (0 = `min(online cores, 4)`). It pays off for large
    windows over cold values and loses to thread-creation cost on small ones,
    hence off by default.
  - ⚠️ Consistency is **per-key weak** (same tier as `parallel_scan`) — writes
    concurrent with the iteration may be partially visible. This is **not**
    `fold/3`'s snapshot semantics; keep using `fold` when you need a snapshot.
  - No OKI for the directory (read-only open of a never-written database, or a
    failed rebuild) → `{error, no_index}`; callers should fall back to `fold`
    plus prefix filtering.
- **Crash-atomic batches**, `bitcask:put_batch_atomic/2` (upstream S35):
  `Ops :: [{put, Key, Value} | {remove, Key}]`. After a crash or power loss the
  batch is **either entirely visible or entirely invisible** (the on-disk batch
  header declares the extent; an incomplete extent truncates the whole batch at
  recovery). The same key may appear multiple times (applied in order =
  intra-batch LWW); an empty batch is a no-op.
  ⚠️ Atomicity and durability are **orthogonal**: without an fsync, power loss
  can still lose the entire batch — but never half of one.
- **Multi-key transactions**, `bitcask:txn_commit/2,3` (upstream S34): a
  validation layer over the atomic batch — non-empty batch, non-empty keys, no
  duplicate keys, and no use of the reserved `"_txn:"` prefix. Violating any of
  these returns `{error, {invalid_option, Msg}}` with **zero side effects**.
  The third argument is the commit-point fsync policy: `sync_on_commit`
  (default) or `no_sync`.
  ⚠️ **No isolation (I) and no CAS**: intermediate transaction state is visible
  to concurrent readers, and concurrent commits with overlapping key sets have
  no ordering guarantee — serialize those in your application. Disjoint key sets
  are safe to commit concurrently.
  ⚠️ The first call to either entry point **lazily upgrades the directory's
  `bitcask.meta` to v6**, after which readers older than upstream 5.1.0 cannot
  open it. Directories that never call them stay at v5.
- **`{keydir_cache_entries, N}` open option** (upstream S36-4, disk-resident
  keydir Level B): `0` (default) = unlimited = today's fully in-memory
  behaviour; `>0` opts in to a hot-cache entry budget. The keydir degrades to a
  cache, and point lookups resolve through cache → memdelta → BCOK v2 run
  (embedded bloom + block LRU, cold get ≤2 preads). Upstream measured 100M
  `doc:` keys: 11 GB resident → **1.14 GB peak while loading / 0.80 GB on
  reopen (-90%)**, with no regression on hot get/put/merge.
  ⚠️ Enabling it for the first time on a directory without the Level B stamp
  triggers a **full OKI rebuild** (one slow open); `merge_only` sidecars and
  Level B directories are **mutually exclusive** (open is refused outright).
- `test/bitcask_range_txn_tests.erl` (19 cases) covering the boundary semantics,
  error translation, and resource lifetimes of all three.

### Changed

- **`bitcask:open/2` errors now carry their reason.** libbitcask has two classes
  of failure that are message-only, with no errno and no dedicated enum —
  `kIo(errnum == 0)` and `kInvalidOption`. They used to collapse to
  `{error, unknown}` and `{error, error}`, losing everything. They are now
  `{error, {io_error | invalid_option, DetailBinary}}`.
  This is what makes the migration path above self-serving: opening a v4-era
  directory now yields ``{error, {io_error, <<"read meta failed: ord-less-hint
  era format (meta v4); run `bitcask_migrate hintord <src> <dst>` to migrate
  ...">>}}``.
  **Every other failure shape is unchanged** — in particular
  `{error, write_locked}` stays a bare atom, which `merge/3`'s `merge_locked`
  mapping matches exactly.
- Inherited from upstream B4: **merge input files are now retired and deleted
  lazily** instead of being unlinked on the spot. The visible change is that
  **disk space freed by a merge is released one beat later** (at the next merge
  start / `checkpoint()` entry / `close()`). In exchange, in-flight readers
  holding an older keydir snapshot no longer hit a spurious-ENOENT window.
  Retired files left behind by a crash are ordinary data files; recovery and
  subsequent merges absorb them.
- Inherited upstream fix: once group commit became the primary put path, the
  **memdelta threshold flush lost its trigger** — a pure-KV write-heavy workload
  (no checkpoint to piggyback on) grew memdelta without bound (upstream measured
  790 MB at 10M puts). Also fixes the pre-existing exposure where `close()`
  performed no fsync at all under `sync_every_n=0`.
- Inherited upstream B1 closure: **checkpoints could outrun un-fsynced data** —
  keydir snapshots, ckpt-chain watermarks, and OKI runs are now all filtered by
  "reference ≤ durable". The dangling entries that survived a power loss while
  their data evaporated (get reporting IO/CRC) are gone.
- Inherited upstream S33-6: the automatic tier of `{max_read_handles, 0}` is now
  **clamped to [64, 1024]**. It previously took half of `RLIMIT_NOFILE`, and
  under containers/systemd that limit is routinely 5×10^5+, where "half" is no
  limit at all.

### Removed

- Nothing. Upstream removed TxnCask's plan-B intent replay
  (`recover` / `pending_txns`), which this repo never exposed — the Erlang side
  is unaffected.

### Verified

- `rebar3 compile` (linked against 6.0.0) + `rebar3 eunit` **157/157**
  (19 new cases).
- **The migration path was exercised end to end** (against a synthetic but valid
  meta v4 directory — version byte changed *and* the meta CRC recomputed):
  `open/2` refuses cleanly and hands back the verbatim `bitcask_migrate hintord`
  command → `bitcask_migrate detect` identifies the era and names the next step →
  `hintord` migrates successfully (112 records) → the migrated directory opens
  normally with `get` / `range` data intact.
- Lifetime smoke test: using a range iterator after `cask_close` yields
  `{error, closed}` (the NIF keeps the parent resource alive and checks it on
  every call) rather than a segfault.

---

## [5.1.0] — 2026-08-06

**Local embedding backend (llama.cpp / ggml) + a standalone embedder process.**

> Unlike every release before it, this one involves **no libbitcask upgrade**: the
> submodule stays at v5.0.0, no ABI change, no on-disk format change. With the
> backend switched off the build output is **byte-for-byte** what 5.0.0 produced —
> no submodule fetch, no CMake flag, no extra target.

### Added

- **Local embedding backend** (`bitcask_embedder_llama` + `bitcask_llama_nifs`):
  computes embeddings in-process via llama.cpp, with no HTTP endpoint. The
  artifact is a **second, independent NIF**, `priv/bitcask_llama.so`, plus a set
  of vendored ggml/llama shared libraries (including 14 variants `dlopen`ed at
  runtime by CPU microarchitecture); the core `bitcask_cpp.so` links no ggml
  symbols. **Not built by default** — enable with `BITCASK_WITH_LLAMA=1 rebar3
  compile`. Adds the `third_party/llama.cpp` submodule (tag `b10257`).
- **Standalone embedder process**: `bitcask_embedder_server` (gen_server) +
  `bitcask_embedder_proxy` (provider). `{embedder, _}` at `open/2` now also
  accepts a process reference (`pid()` / registered name / `{global,_}` /
  `{via,M,N}`): **all casks share one copy of the weights** and the lifecycle
  follows the process (released in `terminate/2`). It can be started by
  `bitcask_sup` from the new application env `{embedder, #{name, provider,
  config}}`; no config, no process.
- **GPU backends: CUDA (NVIDIA) and Vulkan (AMD / Intel, and NVIDIA too)**, one
  switch each with identical semantics: `BITCASK_LLAMA_CUDA` /
  `BITCASK_LLAMA_VULKAN` = `AUTO` (default — compiled in whenever the SDK is
  detected) | `ON` (hard requirement) | `OFF`. Both can be on at once.
  ⚠️ Vulkan's AUTO has to confirm **all three** of loader / `glslc` /
  SPIRV-Headers before enabling anything — ggml-vulkan declares both of its
  `find_package` calls `REQUIRED`, so enabling on a partial match **fails the
  build outright**, and the whole point of AUTO is "quietly don't compile it".
  The CUDA runtime (cudart/cublas/cublasLt) is flattened into `priv/` by default
  (`BITCASK_LLAMA_CUDA_BUNDLE_RUNTIME`) — this is a server-side product, size is
  not a constraint, and it removes the silent "target is missing libcublas →
  ggml skips the backend → degrades to CPU" class of failure. CUDA architecture
  coverage spans Maxwell..Blackwell rather than narrowing to native.
- **Run time picks the backend in Erlang itself**, with no per-machine
  configuration and no script: `model_load` gains `backend => auto` (default)
  `| cuda | vulkan | cpu`, where `auto` walks **CUDA > Vulkan > CPU** and takes
  the first family that actually has a GPU; `n_gpu_layers` also defaults to
  `auto` (offload everything if there is a GPU, else 0). An unknown value returns
  `{error, {bad_backend, _}}` rather than silently falling back to the default.
  ⚠️ **Picking exactly one family is a correctness requirement, not a policy**:
  with CUDA and Vulkan both compiled in, each backend **enumerates the same
  physical card** (one 4090 = `CUDA0` + `Vulkan0`). With
  `llama_model_params.devices` left NULL ("use all available devices") llama
  splits the model's layers across what it thinks are two cards — no error, just
  double-booked VRAM and mysterious slowness or OOM.
- **Multiple GPUs: one card by default, data parallelism**. Adds `gpu_index`
  (default `0`) and `split_mode` (default `none`).
  ⚠️ llama's `split_mode` defaults to `LAYER` (split layers across every card).
  For an embedding model that is a pessimization: 0.6B of weights fits on one
  card, so splitting only adds cross-GPU transfers, and it spends N cards' worth
  of parallelism on **one serial** request path. Embedding wants data
  parallelism — size a pool of embedder processes from `backend_info/0`'s device
  list, one bound per card. An out-of-range `gpu_index` returns
  `{error, {bad_gpu_index, _}}` instead of silently falling back to CPU (which
  would pile the whole pool onto the CPU with nobody noticing).
- **Batch embedding entry point** `bitcask_embedder:embed_batch/2` (an
  **optional** `bitcask_embedder` callback `embed_batch/2`; when a provider does
  not implement it the framework falls back to sequential `embed/2` with an
  identical result shape, so callers never need to know). The llama backend
  implements it natively: one decode feeds several sequences and pooling produces
  one vector each; `model_load` gains `batch_size` (default 1).
  ⚠️ Results are **per item**, `[{ok,Vec} | {error,Reason}]`, in input order — one
  bad document should not waste the other 63, and failing the whole batch forces
  the caller to drop it or fall back to one-at-a-time retries.
  ⚠️ **`n_ctx` must be multiplied by `batch_size`**: llama's `n_ctx` is a budget
  shared across sequences (`n_ctx_seq = n_ctx / n_seq_max`), so without that,
  enabling batching would **silently shrink each text's usable length by a factor
  of batch_size** and texts that used to fit would start returning
  `too_many_tokens` while the configured `n_ctx` never changed. The cost is that
  memory/VRAM grows linearly with `batch_size`.
  ⚠️ Any number of texts may be passed; the C++ side **chunks automatically**
  against the sequence-count and total-token limits — without chunking
  `llama_decode` rejects the whole block with a negative value that does not say
  the count was the problem.
  With a pool, a batch is **split and dispatched concurrently** across the workers
  (K cards each running one batched decode) and reassembled in the original order.
  **`batch_size` defaults to 1 (off)**: the measured gain grows as texts get
  shorter (7.0x short, 2.9x medium), but other fully-loaded processes were running
  on the measurement box, and oversubscription inflates exactly the overhead
  batching amortizes — expect noticeably less on a quiet machine, and there is no
  trustworthy data for the long-text case. Measure on your own hardware first.
- **Native batching for the HTTP tier**: `embed_batch/2` on `openai` /
  `anthropic` sends one request carrying an array, with a new `max_batch`
  (default 64) to chunk on (endpoints cap both array length and total tokens, and
  exceeding either fails the **whole request**).
  ⚠️ **Responses are placed by the `index` field, not zipped in return order** —
  every object carries `index`, and "data is in input order" is only how common
  implementations behave, not a protocol guarantee. Zipping by order **attaches
  vectors to the wrong documents**: no error, correct dimensions, and retrieval
  quietly wrong from then on with no way to notice. If the indices are not a
  permutation of `0..N-1` the whole batch errors rather than guessing.
  ⚠️ Empty strings are filtered client-side and never sent — an OpenAI-compatible
  endpoint 400s the entire request on an empty array element, wasting the other
  63 texts in the batch.
- **The HTTP tier's request/parse moved into `bitcask_embedder_util`**: openai and
  anthropic previously had **identical** request bodies, timeout handling and
  response parsing (only the auth header differed); there is now one copy. The
  parsing is a **pure exported function**, and the new
  `test/bitcask_embedder_util_tests.erl` adds 14 network-free unit tests — that
  path previously had only a manual, skipped-by-default case needing a live
  endpoint, i.e. it was effectively untested.
- **`instances => auto`**: the provider probes which cards to use — those **ggml
  enumerates and that can fit the model** (the latter reuses the pre-load coarse
  check, which incidentally skips cards someone else is already filling).
  If none qualify → it degenerates to **one instance with no card bound** (pure
  CPU) rather than erroring: `auto` means "use whatever is there", so it must
  still work on a GPU-less machine.
  ⚠️ It does **not** try to guess which cards it should take: which GPUs a process
  can see is already an operator-side standard (`GGML_CUDA_DEVICES` /
  `CUDA_VISIBLE_DEVICES` / `GGML_VK_VISIBLE_DEVICES` / container device
  passthrough), and we do not invent a second mechanism.
  ⚠️ **The failure policy is deliberately asymmetric**: an explicit card list means
  **all must start** (writing a card number is a statement of intent, so failing
  to start means the config disagrees with reality); `auto` is **best effort** —
  a failing instance is skipped with a warning, and only zero started is a
  failure.
  ⚠️ Best effort has to come with saying so — the new
  `bitcask_embedder_pool:status/1` reports `requested` / `started` / `missing`.
  With 1 of 8 cards up the workload gets one eighth of the throughput while
  everything looks fine; this function is the only clue in that situation.
  When a provider does not implement `auto_instances/1` (the HTTP tier has no
  notion of cards) `auto` is **rejected outright** rather than quietly degrading
  to a single instance.
- **`per_gpu => K`** (default 1): K contexts on the same card. ⚠️ A context serves
  one forward at a time, so several do add concurrency, but they contend for the
  same SMs — the gain is **not necessarily linear** — while VRAM grows with the
  copy count. **No measured data, so it is an explicit option and never a
  default.**
- **Multi-GPU data-parallel pool** `bitcask_embedder_pool`: N embedder processes,
  **all layers on one card, one instance per card**, N requests genuinely
  concurrent. The application env gains `instances => [0,1,2,3]` (or card groups
  `[[0,1],[2,3]]` when a model does not fit on one card).
  ⚠️ **This is not splitting layers across cards**: llama's `split_mode` defaults
  to `LAYER`, which is a pessimization for embedding models — 0.6B fits on one
  card, splitting only adds cross-GPU transfers, and **a single `llama_context`
  serves one forward at a time**, so N cards would still be working on 1 request.
  ⚠️ **No coordinator on the hot path**: the pool is a **supervisor** and forwards
  no `embed`. Workers register under stable names and the caller (the proxy)
  **talks to a worker directly**, zero hops; routing through a process that
  `gen_server:call`s the workers would make that process the new serialization
  point. Dispatch picks the shortest message queue (workers are serial, so queue
  length is the work owed).
  ⚠️ The same card in two instances is rejected (a config error; `per_gpu` is the
  explicit way to ask for replication).
  ⚠️ **Startup is sequential** (N model loads; 542 ms measured for 0.6B).
  Deliberately not parallel or lazy — that would let a worker's startup failure
  bypass the supervisor's start-time check, and the "a configured embedder that
  fails to start kills the application" policy depends on synchronous start-time
  failure.
- **`split_mode` promoted to an explicit config option** (`none` | `layer` |
  `row`) and `gpu_index` now accepts a **card group** (`[0,1]`). A group larger
  than one card switches `split_mode` to `layer` by default; ⚠️ `split_mode =>
  none` with several cards is self-contradictory and is rejected outright rather
  than quietly using only the first card.
- **Coarse pre-check for "does not fit"**: before loading, the GGUF file size is
  compared against the group's total free VRAM, and an obvious mismatch returns
  `{error, {model_too_large, _}}` listing the three ways out (partial offload via
  `n_gpu_layers => N`, across cards via `instances => [[0,1]]`, or a smaller
  quantization).
  ⚠️ Coarse only — **never used to pick `n_gpu_layers` automatically**, since
  llama's real footprint also includes the compute buffer and KV cache and
  guessing low means silently offloading too few layers. Without this check,
  "does not fit" shows up as llama OOM → fallback retries `ngl=0` → **the whole
  model goes back to CPU**, throwing away the 90% of layers that would have fitted.
- **Build-time / run-time split diagnostics**: the build-time facts (was CUDA /
  Vulkan compiled in, toolkit version, architecture list) are baked into the
  `.so` and reported by `build_info/0`; the run-time facts come from
  `backend_info/0` (device list carrying `type` / `backend` / VRAM); and
  `gpu_status/0` reconciles the two into `ok` / `cpu_only_build` /
  `no_gpu_device` / `backend_not_initialized`. Looking only at run time, "0 GPUs"
  cannot distinguish "no GPU backend in the package" (rebuild) from "no driver on
  this machine" (install one). The fallback reason is also judged **against the
  family you asked for** — with Vulkan but not CUDA in the package, answering a
  `cuda` request with "has a GPU backend but no device" would be wrong.
- **Build-time SDK probe** `scripts/detect-llama-backends.sh`: CMake only says
  "not found"; the script says **which package is missing** and prints the build
  command to use (pre-filled with whichever of
  `-DBITCASK_LLAMA_CUDA=ON` / `-DBITCASK_LLAMA_VULKAN=ON` it detected).
  ⚠️ A build-time tool only — the run-time decision happens in Erlang, and a
  deployment box has neither this repository nor cmake.
- **`bitcask_embedder_util`**: collects `truncate_utf8` / `strip_partial` /
  `validate_dims` / `validate_limits` / `l2_normalize` / `mrl_truncate` into one
  place. openai and anthropic previously carried **verbatim duplicate** copies.
- Documentation: `doc/local-embedding-en.md` / `doc/local-embedding-zh.md`.

### Changed

- ⚠️ **`bitcask:open/2` no longer swallows an `application:start(bitcask)`
  failure**; it returns `{error, {bitcask_app_start_failed, Reason}}` instead.
  The old `catch application:start(bitcask)` discarded the return value outright:
  with an embedder configured but a bad model path, the application would fail to
  start while `open` still handed back a handle, after which every
  `put #{text=>...}` carried no vector — a symptom that only surfaces once the
  search results are wrong, by which point the store is dirty. **This behaviour
  change is deliberate**: configuring an embedding model means the workload needs
  it, and silently degrading is far more dangerous than dying. (Deployments whose
  application starts normally are unaffected.)
- `rebar.config`'s submodule init is now **path-scoped** to
  `third_party/libbitcask`. A bare `--init --recursive` would drag the new
  `third_party/llama.cpp` (~200 MB) onto every user of this library, including
  the vast majority who never enable the backend.
- `backend_info/0` devices gain a `type` (`cpu`/`gpu`/`accel`); the top level
  gains `gpu_count`.
- Application env gains `{embedder, undefined}` (no embedder process by default).
- `rebar.config` gains `{dialyzer, [{plt_extra_apps, [inets]}]}`, silencing the
  "Unknown function `httpc:request/4`" warnings.
  ⚠️ `plt_extra_apps` rather than adding `inets` to `applications`: inets is only
  used by the HTTP-tier embedder, and since the vast majority of deployments
  configure no embedder at all it should not become a start-up dependency of
  bitcask (it is pulled in by `application:ensure_all_started/1` when needed).
  This entry only makes dialyzer aware of it; **the runtime dependencies are
  unchanged**.

### Fixed

- `.gitignore`'s `priv/*.so` does not match SONAME-suffixed artifacts
  (`libggml-base.so.0.18.0` and friends); added `priv/*.so.*` so build output is
  not accidentally committed.

### Measured (8 vCPU container, `Qwen3-Embedding-0.6B-Q8_0`, `n_ctx=512`)

Query (5 tokens) **33–35 ms**, document (276 tokens) ≈ 890 ms, model load 542 ms,
self-check margin (near-synonym − unrelated) 0.59.

> ⚠️ The `n_threads` default must come from
> `erlang:system_info(logical_processors_available)`, not `logical_processors`:
> the latter reports the **host's** core count and ignores the CPU affinity mask.
> On the measurement box the two read 8 and 128 — deriving 126 threads from the
> latter is **20× slower** than optimal, with no error anywhere.

### Regression

- `rebar3 eunit` **138/138** (25 local-embedding cases + 39 embedder
  process/pool/batch cases + 14 network-free HTTP parsing unit tests; the
  model-dependent ones skip gracefully when the NIF is not built), `rebar3 xref`
  clean, `rebar3 dialyzer` **zero warnings**.
- **The Vulkan build path was exercised for real**: the development box has a
  Vulkan SDK (1.4.309), AUTO detected it and compiled it in,
  `priv/libggml-vulkan.so` was produced, and `build_info` reports
  `vulkan_built => true` at run time. Since that machine has no GPU,
  `gpu_status/0` returns `no_gpu_device` rather than `cpu_only_build` — **exactly
  the distinction the build/run-time split exists to make, demonstrated with real
  data rather than reasoning**.
- ⚠️ **The CUDA compile and any real GPU runtime path were not exercised** (the
  development box has no NVIDIA driver and no toolkit, and the Vulkan backend was
  only compiled, never run against a card). What was verified: both AUTO
  detection branches, build-time macro injection and self-report, honest
  diagnostics when no GPU is present, and the validation/error paths for
  `backend` / `gpu_index` / `split_mode`.

---

## [5.0.0] — 2026-07-17

**Upgrade to libbitcask v5.0.0**: the submodule advances from v4.1.0 to **v5.0.0**
(64-bit timestamp flag-day: `tstamp` / `expiry_at` widen from `uint32_t` to
`uint64_t` end to end, for Y2038 readiness; `SOVERSION` 4 → **5**, breaking both
the ABI and the **on-disk format**). This repo's version is aligned to **5.0.0**
in lockstep. The NIF has been recompiled and relinked; eunit 64/64 passes, plus a
byte-level on-disk format verification and an old-database gate smoke test.

> This upgrade carries **no API change for Erlang callers**: the `tstamp` returned
> by `fold_keys` and friends was always an arbitrary-precision integer — it can now
> simply carry second values > 2^32 (past year 2106). The `{expiry_secs, N}` /
> `{expiry_grace_time, N}` options remain u32 upstream (durations, not instants)
> and are unaffected.

> ⚠️ **The on-disk format is not backward compatible**: `bitcask.meta` v3 → **v4**
> gate — v5.0.0 **cleanly refuses** to open old u32-era databases (meta v1/v2/v3);
> the NIF currently surfaces this as `{error, unknown}` (upstream wraps the gate
> error as `kIo`/errnum 0, dropping the detail string). Old databases need **no
> re-ingest**: upstream's unified migration tool `bitcask_migrate tstamp64 <src>
> <dst>` performs a non-destructive offline migration (reads src only, writes dst
> only; the `detect` subcommand probes the era first).

> Upstream has retro-tagged v4.1.0, so the previous pin-by-commit (`66924e3`) note
> is obsolete; from this release on the submodule is referenced by tag again
> (v5.0.0 = `aaac44c`).

### Changed (inherited from libbitcask v5.0.0)

- **64-bit timestamps end to end**: C/C++ API + on-disk data record header (23B →
  **27B**) + DocValue (v3 → **v4**, ExpiryAt segment u32 → u64) + hint (`BCH3` →
  **`BCH4`**) + keydir snapshot (BCKS v2 → **v3**) + docmap sidecar — every tstamp
  carrier widened in lockstep.
- **u32 wraparound fix**: with a huge `expiry_secs` (e.g. `0xFFFFFFFF`),
  `tstamp + expiry_secs` wrapped in the u32 domain, **misjudging every key in the
  database as expired**; all expiry arithmetic now runs in the u64 domain.
- **`now_sec_default()` returns u64**: `tv_sec` is no longer truncated to u32.

### NIF adaptation (this repo)

- `nif_cask_iter.cpp` ×2: iterator `tstamp` returns switch from `enif_make_uint`
  (32-bit — a u64 argument would truncate silently) to `enif_make_uint64`, so
  `#bitcask_entry.tstamp` from `fold_keys` / `iterator_next` stays correct past
  2106. No other touch points: all write paths use the default tstamp
  (source-level no-op), and Erlang integers have no fixed width.

### Regression

- `rebar3 compile` (linked against v5.0.0) + `rebar3 eunit` **64/64**.
- Byte-level on-disk spot check: data header 27B / tstamp u64 / DocValue Ver=4 /
  meta `BCME 04` / hint `BCH4` — all in the new era format.
- Gate smoke test: a database written by v4.1.0 is cleanly rejected when opened
  with v5.0.0 — old bytes are never silently misread at the new offsets.

---

## [4.1.0] — 2026-07-15

**Upgrade to libbitcask v4.1.0**: the submodule advances from v4.0.0 to **v4.1.0**
(Phase 5/6 deep audit: 8 fixes + 4 refactors). `SOVERSION` stays **4**, the ABI is
unbroken, and the on-disk format is unchanged; this repo's version is aligned to
**4.1.0** in lockstep. The NIF has been recompiled and relinked; eunit 64/64 passes.

> This upgrade carries **no API change whatsoever for Erlang callers**: no added or
> deprecated `open/2` options, no behavioral change. The entire benefit comes from
> stability fixes in the C++ core — callers need no code changes, just a rebuild.

> ⚠️ Upstream v4.1.0 exists only as a release commit and is **not tagged**, so the
> submodule is pinned by commit `66924e3` (`git describe` = `v4.0.0-32-g66924e3`).
> This can revert to a tag reference once upstream pushes one.

### Fixed (inherited from libbitcask v4.1.0)

All of the following are internal C++ core fixes; the symptoms they map to on the
Erlang side:

- **Process-wide permanent hang** (P6-MEM-1 + P6-DL-1): `IndexPool::submit`
  incremented `in_flight` before enqueuing, so a `bad_alloc` from the queue's
  internal allocation leaked the count and left `flush()`'s predicate forever false.
  Combined with the untimed `flush()` in `unregister_lib`, the `close/1` teardown
  path could **hang a VM scheduler forever**. Closed from both ends: `submit` now
  compensates with `dec_in_flight` before rethrowing (root cause), and the teardown
  `flush` is bounded at 30s (backstop).
- **Durability — hnsw atomic writes had no fsync** (P6-DUR-1): `save`,
  `save_vec_payload`, and `write_bcq8` performed no sync before `rename`, so **a
  crash left the previously-good file already overwritten by a truncated one**
  (corrupt vector index → full rebuild on reopen). Now `fflush` + `fdatasync`, with
  both return values checked.
- **Resource leaks**: slot leak in `RowChunks::ensure_slot` (P6-MEM-2), fd leak in
  `MmapSegment::open` (P6-MEM-3), and `std::terminate` when `OrdSkipGuard`'s
  destructor threw (P5-MEM-1).
- **Inconsistent checkpoint watermark**: three missing `last_ckpt_ord_` updates
  (P5-MEM-2).

### Internal (no Erlang-visible impact)

- `file_util.hpp` consolidates 6 whole-file-read and 9 atomic-write sites; fsync
  discipline converges from 4 variants to 1 (T21).
- Analyzer dual-exit consolidation plus 3 differential tests (T22); dead-code
  removal (T25, P5-DL-3).
- Upstream acceptance: ASan 644/644, TSan clean across the full suite.

---

## [4.0.0] — 2026-07-13

**Upgrade to libbitcask v4.0.0**: the submodule advances from v3.1.0 to **v4.0.0**
(S32 vector dual-engine + S29-11-②④ AVX2 int8 kernels + disk-segment UB audit;
`SOVERSION` 3 → **4** — two `bitcask_options_t` layout changes make this an ABI
break, while staying **fully source-compatible**: recompiling the NIF is all it
takes). The NIF has been recompiled and relinked, and this repo's version is
aligned to **4.0.0** in lockstep.

> ⚠️ The upgrade itself carries **no breaking API change for Erlang callers**:
> every existing `open/2` option and search API works as before, and behavior is
> unchanged when the new options are not passed (the vector engine still
> defaults to HNSW).

### Added

- **`open/2` option `{vector_engine, hnsw | ivfrq | diskann}` (vector mode)**:
  passes through libbitcask v4.0.0's vector dual-engine (S32). `hnsw` (default,
  in-memory graph, up to a few M vectors), `ivfrq` (IVF-RaBitQ disk tier,
  recommended for 10M-100M, requires cosine/dot metric), `diskann` (Vamana
  graph, **experimental** — not recommended for production until validated on
  real corpora). Picked once at creation and persisted in `bitcask.meta`;
  reopening with a different engine → `{error, mode_mismatch}`; no runtime
  switching (the offline `vec_engine_migrate` tool rewrites only the meta; the
  next open rebuilds via a full fold, and the switch is reversible).
- **`open/2` vector-engine tuning options** (`0` = engine-specific auto
  default, normally not needed): `{hnsw_m, N}` / `{hnsw_ef_construction, N}`
  (HNSW graph degree / build ef), `{hnsw_build_nav_int8, B}` (S29-11-②: HNSW
  int8 mixed-precision build navigation, default `true` — insert +29%~75% with
  zero recall@10 loss; `false` = full-f32 fallback gate),
  `{vector_rebase_min_docs, N}` (S32-M1: vector checkpoint crash-recovery
  replay bound, all engines, default 262144), `{vector_ivf_nlist, N}` /
  `{vector_ivf_nprobe, N}` (ivfrq cluster count / query probe count),
  `{vector_diskann_r, N}` / `{vector_diskann_l_build, N}` (diskann adjacency
  capacity / build beam width).
- **`open/2` option `{auto_checkpoint_min_docs, N}` (index mode)**: passes
  through `CaskOptions::auto_checkpoint_min_docs` (S14-1/S31.5). Once the doc
  delta since the last checkpoint reaches N, a keydir snapshot + search ckpt
  are persisted asynchronously, bounding the crash-recovery replay window to
  ≤ N. Default 65536; `0` = off.
- **`search_vector`'s `Ef` parameter is interpreted per engine**: HNSW =
  candidate list size; ivfrq = query probe count (nprobe); diskann = query
  beam width.
- **`examples/` Wikipedia search-database examples**: build a "BM25 + vector +
  hybrid RRF" search database from a real Wikipedia dump.
  `wiki_hnsw.escript` / `wiki_diskann.escript` demonstrate the two vector
  engines (they differ only in the `vector_engine` option; all logic is shared
  in `wiki_common.erl`). The data-extraction scheme is ported from wiser-cpp:
  streaming SAX parsing (a dump of tens of GB never enters memory), two-pass
  wiki-markup stripping, and the key=title / body→text / title→field
  convention; with an embedder configured at open, `put` auto-embeds the
  article lead. The embedding endpoint is configured via environment
  variables — `WIKI_EMBED_URL` (required) / `WIKI_EMBED_MODEL` /
  `WIKI_EMBED_DIM` — never hard-coded. See `examples/README.md`.

### Fixed

- **`put` doc-map `fields` documentation corrected (×3 places)**: the NIF
  actually requires a **map** (`#{FieldName => Text}`; a non-map → `badarg`),
  but the `bitcask.erl` comment and both API docs described it as a
  `[{Field, Text}]` proplist. The path had no test or example coverage, so the
  first real caller (the examples) hit it immediately. All three places now
  match the implementation.

### Changed

- **`third_party/libbitcask` submodule**: v3.1.0 → **v4.0.0** (soname
  `libbitcask.so.3` → `libbitcask.so.4`; upstream later re-tagged v4.0.0 with
  one extra docs-sync commit — the pointer now tracks `e814e4d`, no code/ABI
  change). Ships with the library: the
  IVF-RaBitQ-lite engine (100k/384d queries at 36.5µs, recall loss ≤0.08pt),
  the DiskANN engine (experimental), AVX2 int8 dot-product kernels
  (VNNI512→VNNI256→AVX2 dispatch; full int8 path now active on non-VNNI
  machines), bounded vector-checkpoint crash recovery (worst case ~4.2M →
  ≤320K entries), HNSW `.qc8` codeword mmap + `clone_live` payload spill
  (merge rebuilds no longer double peak heap), disk-segment bounds-check fixes
  (OOB-read UB in trusted-disk mode), EINTR retry in IO loops, and
  exception-safe `parallel_for`. Engine details in the
  [libbitcask CHANGELOG](third_party/libbitcask/CHANGELOG.md).
- **NIF internals**: followed the `search_layer.hpp` split —
  `nif_options.cpp` / `nif_helpers.cpp` now include `search_config.hpp`
  (libbitcask v4.0.0 removed the old header).
- **Build**: root `CMakeLists.txt` version notes aligned to v4.0.0;
  `bitcask.app.src` `vsn` 3.1.0 → 4.0.0.

## [3.1.0] — 2026-07-01

**Upgrade to libbitcask v3.1.0**: the submodule advances from v3.0.0 to **v3.1.0**
(the S12 whole-library audit batch; `SOVERSION` stays **3**, ABI unbroken—a
backward-compatible feature addition). The NIF has been recompiled and relinked, and
this repo's version is aligned to **3.1.0** in lockstep.

> ⚠️ **On-disk format is forward-incompatible**: libbitcask v3.1.0 bumps `bitcask.meta`
> to **v3** (adds CRC32). Databases written by this version **cannot be opened by the old
> 3.0.0** (old readers only accept v2 → "unsupported meta version"). It **is**
> backward-compatible—this version reads old databases (v2 meta compat-read, legacy
> field.schema auto-upgraded to FSCH v1 in place). Upgrade one-way only.

### Added

- **`open/2` option `{max_read_handles, unlimited}`**: passes through libbitcask
  v3.1.0's `kUnlimitedReadHandles` sentinel (explicit no-limit, the old default).
- **`open/2` option `{auto_compact_dead_ratio, R}` (index mode)**: passes through
  `SearchLayerConfig::auto_compact_dead_ratio`. `0.0` (default) = off; `R ∈ (0.0, 1.0]`
  = on—automatic compaction inside the reducer thread by per-list dead ratio, bounding
  posting-list memory under churn without waiting for merge (libbitcask S12-2). Effective
  in index mode only (with `{analyzer, _}`).
- **Error atom `closed`**: the NIF maps libbitcask's new `CaskError::kClosed` (a call on
  an already-closed handle, S12-5) to `{error, closed}`, distinct from generic
  `{error, error}`.

### Changed

- **`third_party/libbitcask` submodule**: v3.0.0 → **v3.1.0** (`SOVERSION` stays 3,
  soname `libbitcask.so.3` unchanged; ABI-additive—new symbols + enum values appended).
  Brings: default read-handle cap (bounds fd/mmap), reducer-thread auto compaction,
  FSCH v1 header + CRC on field.schema, `bitcask.meta` v2 → v3 with CRC, C API batch
  search ×3 + `parallel_scan` + `BITCASK_ERR_CLOSED`, `-Werror` library-build guard. See
  the [libbitcask CHANGELOG](third_party/libbitcask/CHANGELOG.md) for engine details.
- **`{max_read_handles, N}` semantics change (with libbitcask v3.1.0)**: the default `0`
  changes from "unlimited" to **auto-derived from the `RLIMIT_NOFILE` soft limit** (about
  half, floor 64). Small/medium databases are unaffected; large databases move from
  fd-exhaustion crashes to graceful handle eviction. Pass `unlimited` for the old
  unbounded behavior.
- **Build**: root `CMakeLists.txt` version/format comments aligned to v3.1.0;
  `bitcask.app.src` `vsn` 3.0.0 → 3.1.0.

## [3.0.0] — 2026-06-25

**Upgrade to libbitcask v3.0.0**: the submodule advances from v1.1.0 to **v3.0.0**
(libbitcask now **unifies its three version numbers**—CHANGELOG = library `VERSION` =
C API = `3.0.0`, `SOVERSION` 1 → 3). This is an ABI-breaking change; the NIF has been
recompiled and relinked, and this repo's version is aligned to **3.0.0** in lockstep.

> ⚠️ **Breaking API change**: the runtime `bitcask:set_synonym_map/2` is removed; the
> synonym dictionary becomes an open-time immutable `open/2` option,
> `{synonym_file, Path}`. Callers must migrate (see below).

### Changed (breaking)

- **Synonym dictionary: runtime setter → open-time immutable config** (mirrors
  libbitcask v3.0.0, which removed `Cask::set_synonym_map` /
  `bitcask_set_synonym_map` in favor of `CaskOptions::synonym_map`).
  - **Removed** `bitcask:set_synonym_map/2` (plus the `cask_set_synonym_map/2` NIF
    and the `load_failed` atom).
  - **Added** the `open/2` option `{synonym_file, Path}`: loaded once at open time,
    **immutable** thereafter → naturally concurrency-safe for queries. `Path` accepts
    a string or binary (the facade binarizes it); only effective in index mode (with
    `{analyzer, _}`); if the file can't be opened, expansion is silently skipped (per
    the existing "invalid option value silently skipped" semantics, open still
    succeeds).
  - **Migration**: replace the runtime `set_synonym_map(H, Path)` call with
    `open(Dir, [{analyzer, _}, {synonym_file, Path}, ...])`; changing dictionaries at
    runtime now requires reopening the database.

### Changed

- **`third_party/libbitcask` submodule**: v1.1.0 → **v3.0.0** (`SOVERSION` 1 → 3,
  soname `libbitcask.so.1` → `libbitcask.so.3`; the linker errors clearly on an
  incompatible ABI). Brings the v1.2.0 engine capabilities along: thread-safe `Cask`
  handle (internally serialized writes + concurrent reads/search + fail-fast
  `close()`), batch retrieval, the async-index MapReduce pipeline, and
  `parallel_scan` full-table parallel scan; on-disk meta format bumped to v2 (new
  `VecInmemInt8` byte). Engine details in
  [the libbitcask CHANGELOG](third_party/libbitcask/CHANGELOG.md).
- **Build**: root `CMakeLists.txt` version/ABI comments aligned to v3.0.0;
  `bitcask.app.src` `vsn` 2.2.0 → 3.0.0.

### Docs

- README (zh/en): drop the `set_synonym_map/2` function-table row; `open/2` docs gain
  the `{synonym_file, Path}` option; ROADMAP gains the libbitcask v3.0.0 upgrade entry.

## [2.2.0] — 2026-06-22

**libcask extraction** (per [ROADMAP §2.2.0](ROADMAP_EN.md)): the C++ core (24 source
files + 45 headers) is extracted into a standalone `libbitcask` (`libbitcask.a` static
/ `libbitcask.so` shared); the NIF layer retains only the glue. This repo's `cpp/`
shrinks to 9 NIF binding translation units; the single `priv/bitcask_cpp.so` links
statically against libbitcask (preserving LTO). Third-party deps (cppjieba /
googletest / benchmark / oneTBB / utf8proc / limonp / unordered_dense) are vendored
via the libbitcask submodule, with symlinks delegating to
`third_party/libbitcask/third_party/*`.

Milestones L1–L9 are all complete (see [`TASK.md` §L](TASK.md)); libbitcask has
advanced to **v1.1.0** in lockstep (stable C ABI + BCSC `search.ckpt` container +
HNSW V7 `search.vec` off-heap + InvVersion=6 FOR/VByte + three-tier performance
micro-opts + production-correctness fixes C1–C5).

### Added

- **`third_party/libbitcask` submodule** (v1.0.0 → v1.1.0): the complete C++ engine
  with a stable C ABI (38 `extern "C"` functions, `SOVERSION=1`). Standalone build
  via `cmake -S third_party/libbitcask -B build`; `find_package(Bitcask)` install
  support.
- **C++ core → standalone library** (L1–L9): 11 STATICs aggregated into
  `bitcask_static` (`ar`-merged `.a`) + `bitcask_shared` (`.so` + C wrapper);
  symbol-export policy (`-fvisibility=hidden` +
  `__attribute__((visibility("default")))`).
- **libbitcask v1.1.0 features synced**:
  - **Unified segmented search checkpoint `search.ckpt` (BCSC container)**: docmap
    / bm25.default / bm25.fields / hnsw each as one segment with **per-segment CRC**
    + footer directory + `.prev` generational fallback (replaces
    `search.docmap.ckpt` / `search.vec.ckpt` / `search.bm25.*` multi-file scheme).
  - **HNSW V7 / BVH2 v2 off-heap**: full-precision f32 vectors live in a dedicated
    `search.vec` file (`BCVP`, read-only mmap + 4 KB-page CRC32); the HNSW segment
    of `search.ckpt` (magic `BVH2`, version 2) embeds int8 quantized codes,
    eliminating the open-time requantization pass.
  - **Inverted-index on-disk format v6 (`InvVersion=6`)**: ords use FOR
    (Frame-of-Reference) block compression (128/block); tf/dl use VByte varint;
    formats v1–v5 are no longer readable.
  - **Three-tier performance micro-optimizations** (each measured-safe):
    HNSW rerank, WAND result sort, qcodes conditional allocation, FStats cache-line
    alignment (tier 1); KeyDir → `ankerl::unordered_dense` dense flat hash, HNSW
    adjacency bump-slab arena (tier 2); `thread_local` scratch/encode buffer reuse,
    serialize buffer reuse, hint `pread_into`, vector software prefetch,
    `-march=native` switch (tier 3).
  - **CI**: GitHub Actions matrix (Release + ASan/UBSan/TSan); crash-recovery
    regression tests (`fork + SIGKILL` mid-write +
    `MergeFailurePreservesKeyDirVisibility`).
  - **Production correctness fixes C1–C5** (see Changed section).
- **NIF adaptations (v1.1.0 API)**:
  - New atom `load_failed`; `set_synonym_map/2` returns `{error, load_failed}` on a
    failed file open (in v1.1.0 `load_from_file` is `[[nodiscard]] bool`; the prior
    implementation would silently install an empty dictionary).
  - New facade `bitcask:index_errors/1` (surfaces the v1.1.0 IndexPool exception
    counter from [`src/bitcask.erl`](src/bitcask.erl)).
- **Build system**: root `CMakeLists.txt` does
  `add_subdirectory(third_party/libbitcask)` to pull in all C++ targets;
  `cpp/CMakeLists.txt` now defines only the NIF binding (linking `bitcask_cask`).
  The third-party symlink loop covers 7 vendored libraries.
- **Index observability**: the async index worker's exception counter (`IndexErrors`)
  is surfaced in the `bitcask:status/1` NIF tuple (the facade does not expose it;
  read it via the new `bitcask:index_errors/1`). Non-zero ⇒ index may be drifting
  and search results may be stale.

### Changed

- **`cpp/` directory layout**: all C++ core sources and headers removed; only
  `cpp/nif/` remains (9 NIF TUs: `nif_main.cpp` / `nif_cask.cpp` /
  `nif_cask_iter.cpp` / `nif_cask_admin.cpp` / `nif_cask_meta.cpp` /
  `nif_helpers.cpp` / `nif_options.cpp` / `atoms.cpp` / `resources.cpp`).
- **`cpp/include/` → `third_party/libbitcask/include/`**: all C++ public headers
  move into the libbitcask library; the NIF accesses them via `bitcask/...`
  include paths (added by CMake automatically).
- **`cpp/c_api/` → `third_party/libbitcask/c_api/`**: the 38 `extern "C"` C API
  functions and their header move wholesale; `nm -D libbitcask.so` exposes only C
  ABI symbols.
- **Third-party vendoring**: utf8proc / cppjieba / limonp / googletest / benchmark
  / oneTBB / unordered_dense are all vendored as the libbitcask submodule; this
  repo's `third_party/` keeps only symlinks pointing to
  `third_party/libbitcask/third_party/*`.
- **KeyDir shard lock**: `shared_mutex` → `std::mutex` (kills writer-favor
  starvation); fstats switches to a lock-free publish path. Shard count advances
  to 256 (same as 2.1.1; implementation now lives in libbitcask).
- **`set_synonym_map/2` error behavior**: changes from "silently install empty
  dictionary" to "return `{error, load_failed}`" (knock-on adaptation to v1.1.0's
  tightened `load_from_file` API).
- **`status/1` NIF return tuple**: 4-tuple `{KeyCount, KeyBytes, Epoch, Files}`
  expands to 5-tuple with a new `IndexErrors` field (facade does not expose it;
  read it via the new `bitcask:index_errors/1`).

### Fixed (synced from libbitcask v1.1.0)

- **C1 — merge failure leaves keydir completely untouched** (delayed apply):
  failed merges don't require a restart-and-recover — data is immediately visible.
- **C2 — all 9 merge error paths now clean up**: no partially-written output files
  left behind.
- **C3 — IndexPool worker wrapped in a single try/catch** (best-effort discard +
  `index_errors` counter): exceptions no longer kill the worker; `pending_` always
  decrements → `flush()` no longer hangs; the index no longer silently drifts.
- **C4 — IndexPool destructor UB fix**: when `start()` was never called the
  `joinable()` guard skips the join; `stop()` is idempotent (CAS short-circuit).
- **C5 — `Cask::close()` (noexcept) wrapped in a top-level try/catch**: every
  throwing op (`save_search_ckpt` / `write_keydir_snapshot` / allocation / lock
  acquisition) is covered; even the registry-release inside the catch (itself the
  only remaining throw site) is wrapped separately — eliminates the `std::terminate`
  risk from a `noexcept` function throwing.
- Merge output is unconditionally fsync'd (success-return ⇒ new files are durable).

### Breaking changes

**None.** 2.2.0 is a pure structural extraction + performance/correctness
increment; the on-disk format (meta v2 / little-endian) is compatible with 2.1.1
and old directories open directly. The only externally-visible API behavior
changes:

- `set_synonym_map/2` now returns `{error, load_failed}` on a failed synonym file
  open (the prior version would silently install an empty dictionary) — code that
  relied on the silent behavior must adapt.
- `bitcask_cpp_nifs:cask_status/1` returns a 5-tuple instead of a 4-tuple (new
  `IndexErrors` field). Pure-facade users that don't call the NIF directly are not
  affected.

---

## [2.1.1] — 2026-06-17

The first round of **system-level optimizations** after the 2.1.0 C++23 engine —
focused on the vector-DB memory/disk walls, zero-copy read path, unified recovery
persistence, and a global endianness normalization. 428 GoogleTests green.

### Added

- **P5 — HNSW int8-only memory mode** (opt-in `{vector_inmem_int8, true}`): drops the
  resident f32 `vecs`; graph traversal, rerank, and query all operate at int8 (query
  quantized, VNNI int8×int8). Vector memory **−80% (~5×)** — 1M vectors at dim=2560
  drops from 12.81 GB to 2.57 GB; cost is ~−3% recall@10 (synthetic 1.0→0.965).
  Composes orthogonally with P3 on-disk int8. Default stays f32+int8 (recall first).
- **P6 — sealed-file mmap read path**: sealed (immutable) data files are mmap'd for
  zero-copy reads — no pread syscall, backed by OS page cache, no double-caching. The
  active file always uses pread. Merge unlink defers munmap via `shared_ptr<DataFile>`
  refcount (in-flight readers keep the mapping alive). Disabled on 32-bit.
  `GetResultView` holds a mapping ref to anchor lifetime.
- **P8 — HNSW merge-rebuild threshold gating**: gates full graph rebuild on the
  dead-node ratio (same pattern as P2) — skip rebuild below a threshold (`is_live`
  filter covers correctness), full rebuild at/above — saves the main merge CPU for
  vector mode.
- **P9 — read-handle fd-budget LRU** (`{max_read_handles, N}`): evicts read-only file
  handles by LRU / count cap, solving the fd-vs-ulimit problem at scale (complements
  P6's "close fd after mmap"). 0 = unlimited.
- **P10 — search_hybrid two-leg parallelism**: BM25 and HNSW legs run in parallel on
  a thread pool, roughly halving hybrid query latency.
- **P11 — merge I/O sequential tuning**: adds `posix_fadvise(SEQUENTIAL/WILLNEED)` +
  larger buffers to sequential merge reads/writes, cutting IO stalls.
- **P13 — on-open on-demand background merge** (`{merge_on_open, off|background}`):
  after open (read_write), gates on `needs_merge` and triggers merge **in the
  background** (never blocks open), consolidating small files.
- **P14 — recovery persistence unification**:
  - **P14a** checkpoint naming refactor (`.snap→.ckpt`, bm25 `.inv→.seg`/
    `.inv.wal→.wal`); contract `{kv|search}.{component}.{ckpt|seg|wal|manifest}`
    documented.
  - **P14b/P14e** single-file segmented `search.ckpt` (per-segment CRC + footer
    directory + segment-level dirty-flag reuse + generational `.prev` fallback) +
    single-pass tail replay (data files are the sole WAL; eliminates the 4-way
    pairwise-gate cliff, lifts replay reuse from ~0). Write amplification 2→1,
    search files 5→1, no more full fold after crash.
- **P15 — global endianness unification (little-endian) + migration tool**:
  - Unified all on-disk formats to little-endian (mmap reads with zero bswap;
    `static_assert` guarded).
  - `bitcask.meta` version 1→2; legacy v1 (big-endian) dirs are cleanly rejected
    (fail-loud).
  - `migrate_le` offline migration tool (data re-encode + hint regenerate + meta +
    field.schema + shadow flip); bilingual docs
    [`doc/migrate-le-en.md`](doc/migrate-le-en.md) / [`doc/migrate-le.md`](doc/migrate-le.md).
- **libcask extraction feasibility assessment**: see
  [`doc/libcask-extraction-zh.md`](doc/libcask-extraction-zh.md).

### Changed

- Checkpoint file suffixes globally renamed: keydir `.snap→.ckpt`, bm25
  `.inv→.seg`/`.inv.wal→.wal`, search multi-file → single `search.ckpt`.
- On-disk endianness changed from mixed (record/hint big-endian, vectors/snapshots
  little-endian) to **uniform little-endian**. `bitcask.meta` version bumped 1→2.

### Breaking changes

1. **On-disk endianness**: unified little-endian (meta v2). Legacy v1 (big-endian)
   dirs are **not read** — use the [`migrate_le`](doc/migrate-le-en.md) tool or start
   from a fresh directory.
2. **Checkpoint file naming**: `.snap`/`.inv`/`.inv.wal` suffixes are retired,
   replaced by `.ckpt`/`.seg`/`.wal` + `search.ckpt`. Old names are no longer read
   (rebuildable; first open after upgrade does one full fold, close writes new names).

### Candidate gate results

- **P7 (derived-value compute cache) ❌ rejected**: dequant derive is only 1-1.3×
  mmap access — negligible cache benefit; highlight is not a hot path (only triggered
  by `search_text_highlight`), too narrow a win.
- **P12 (meta_blobs_ bounded) ❌ rejected**: at 1M ords, access is 200-300 ns
  (`shared_lock` + vector copy), memory ~280 MB — acceptable at current scale; on-demand
  disk reads would introduce millisecond-level I/O on the search hot path (10000× slower).
  Revisit at >10M ords.

---

## [2.1.0] — 2026-06-15

A ground-up **C++23 rewrite** of the engine (single NIF, `priv/bitcask_cpp.so`)
that turns bitcask from a pure key/value store into a **KV + BM25 full-text +
HNSW vector search** engine, with heavy SIMD/AVX acceleration. The core Erlang
KV API (`get`/`put`/`delete`/`fold`/`merge`/…) is preserved; see
**Breaking changes** for what differs from the legacy 2.0.x line.

API reference: [`doc/api-en.md`](doc/api-en.md).

### Highlights
- C++23 NIF engine; typed-record on-disk format (`kDoc`/`kTombstone` + per-write
  ordinal + optional DocValue: text / fields / vector / meta).
- BM25 full-text search; HNSW approximate-nearest-neighbor vector search; RRF
  hybrid search fusing both.
- Pluggable embedder framework with auto-embed on write and on query.
- Extensive AVX/AVX-512/VNNI SIMD acceleration with runtime CPU dispatch and
  scalar fallback (see the dedicated section below).

### Added
- **BM25 full-text search**: `search_text` / `search_phrase` / `search_fields`
  (`field:term^boost`) / `search_near` (slop) / `search_fuzzy` (Levenshtein) /
  `search_wildcard` (`*` `?`). Synonyms (`set_synonym_map/2`), Porter stemming,
  snippet highlighting.
- **Analyzers**: whitespace, CJK n-gram, and jieba (CutForSearch + CJK fallback);
  NFKC normalization, optional stop-words, configurable n-gram bounds / min token
  length / stemming.
- **Search engine internals**: Block-Max WAND early termination, k-way leapfrog
  intersection, flat-array scoring, selective query cache (`SearchCache`),
  document-text LRU, inverted-index WAL + snapshot recovery.
- **HNSW vector search** (`search_vector`): multi-layer graph with heuristic edge
  selection, `cosine` / `l2` / `dot` metrics, int8 quantization (coarse filter +
  f32 rerank), BCVS snapshot persistence, dead-node eviction on merge.
- **RRF hybrid search** (`search_hybrid`): fuses BM25 and HNSW via
  `Σ 1/(60+rank)`; single-leg degeneration supported.
- **Embedder framework** (`bitcask_embedder`): `new/2` context API with
  `openai` / `anthropic` / `{custom, Mod}` providers; `put #{text => ...}`
  auto-embeds; `search_hybrid(H, Text)` / `search_hybrid(H, Text, auto, …)` and
  `search_vector(H, {text, _}, …)` auto-embed the query; `bitcask:embed/2`
  facade. Configurable `max_input_bytes` / `timeout_ms` / `connect_timeout_ms`.
  **MRL (Matryoshka)** support: `dim` (native) vs `vector_dim` (truncated, stored)
  — when they differ the request carries `dimensions` and the response length is
  validated.
- **Structured metadata + filters**: `encode_meta/1`; `eq`/`gte`/`lte`/`in`
  conditions with `and`/`or` and nesting on `search_text/4`, `search_vector/5`,
  `search_hybrid/5`.
- **P3 — on-disk int8 vector quantization** (opt-in `{vector_quantized, true}`):
  stores vectors as per-vector symmetric int8 codewords (`~4×` smaller on disk),
  persisted in `bitcask.meta` and validated on reopen; `get`/recovery dequantize
  transparently. Default stays f32 — measured recall@10 = 0.987 / @100 = 0.995 on
  synthetic dim=2560 (~1.3% @10 drop), so int8 is opt-in for disk-constrained
  deployments. Design + measurement: `doc/vector-ondisk-quant-design-zh.md`.
- **P4 — single-writer group commit** (`{sync_strategy, {puts, N}}`): fsync the
  active data file once every N writes (close/roll/sync force-flush), a middle
  ground between `none` and per-record `o_sync`. No cross-thread lock.
- **Streaming iteration**: `stream/1` + `next/1` + `stop/1` + `with_stream/2`,
  and `stream_fold/3,4`.
- **Bilingual docs**: API reference (`doc/api-en.md` / `doc/api-zh.md`),
  concurrency/lock-order, format, HNSW design, SIMD internals, and more.
- **Build/test**: CMake + rebar3 dual entry; ASan/UBSan/TSan presets; 400+ GoogleTests.

### Performance — AVX / SIMD instruction-set optimization
All kernels use **runtime CPU feature dispatch** (`AVX-512F → AVX2 → scalar`,
plus NEON paths where applicable), so a single binary runs everywhere and uses
the widest available instruction set; a scalar fallback always exists.

- **HNSW distance kernels**: AVX-512 (4× `__m512` accumulators) and AVX2+FMA
  implementations of dot / L2; `pick_kernel` selects the ISA once at construction.
- **int8 quantization (VNNI)**: `dpbusd`-based int8 distance kernel for the coarse
  filter, then f32 rerank — large recall-preserving speedups on AVX-512-VNNI CPUs.
- **Posting-list intersection**: u64 SIMD intersection on AVX-512 / AVX2 with the
  Inoue block-filter, plus galloping / scalar adaptive dispatch (u32 narrowing
  where ords fit); an AVX2 prototype measured ~3.46× over scalar.
- **BM25 scoring**: SIMD `tf_norm` (AVX2 8-wide / AVX-512 16-wide) and a unified
  `score_bow_topk` kernel; query-vector normalization in SIMD (double-precision
  dot + float scale).
- **Liveness gather**: `fill_is_live` / `fill_doc_lens` AVX2 gather with a
  sorted-ords fast path (dominant for recency queries).
- **CRC32**: PCLMULQDQ hardware acceleration (SSE4.2 + CLMUL) with a zlib fallback.
- **Fuzzy matching**: Myers bit-parallel edit distance (~11× faster than the DP
  baseline).

### Performance — persistence & write path
- **P1 — hint write buffering**: hint records accumulate in a 64 KiB in-memory
  buffer and flush on threshold / file roll / close, instead of one `write(2)`
  per put — roughly halves write-path syscalls. Hint is rebuildable, so a crash
  that loses the buffered tail just falls back to `fold(data)` (unchanged safety).
- **P2 — merge without re-tokenization**: post-merge the BM25 index is no longer
  fully rebuilt (which re-read and re-analyzed every live document). Postings key
  on the stable `ord`; `merge` already remaps storage locations via `on_relocate`
  and dead docs are filtered by `is_live`, so merge now only runs a
  threshold-gated `compact` (drop dead postings, no disk read, no NLP).

### Changed
- `bitcask:open/2` now configures the embedder via `{embedder, {Provider, Cfg}}`
  and auto-derives the collection dimension from the embedder's `vector_dim`
  (no separate `{vector_dim, N}` needed).
- KeyDir sharded to 256 shards with a writer-gate barrier (replaces the
  stop-the-world full barrier); at most one shard lock held at a time.
- Index updates run on an async single-writer `IndexPool` worker; reads/searches
  are lock-free and concurrent with it.
- Unified architecture: `Cask` and the former `Collection` merged into one engine
  selected by `{analyzer, ...}`; per-directory `bitcask.meta` records the mode.

### Fixed
- **Crash**: jieba analyzer was dropped by the static linker (self-registration in
  a separate TU) → `create(Jieba)` returned null → first text `put` segfaulted.
  Registration moved into the factory TU; `open` now fails cleanly if the analyzer
  can't be built.
- **Concurrency / memory** (read-path-vs-async-worker hardening): `meta_blob`
  returns a copy instead of an escaping span (use-after-free); search-cache
  `last_used` accessed uniformly via `atomic_ref`; `InvertedIndex::save` iterates
  the concurrent map safely; `max_indexed_ord_` made atomic; `IndexPool` consumer
  wrapped in try/catch (no `flush` hang / `std::terminate`); HNSW `load` releases
  pre-existing chunks; `ord_field_lens_` cleared on rebuild/snapshot load.
- **`{sync_strategy, {seconds, N}}`** was documented but never implemented in the
  C++ NIF (silently behaved as `none`); replaced by the implemented
  `{sync_strategy, {puts, N}}` (P4).
- **`bitcask:open/2` `case_clause` crash** on mode-mismatch: the NIF returns some
  faults (e.g. `mode_mismatch`) as a bare atom, which `open/2` didn't handle —
  now normalized to `{error, Reason}`.

### Breaking changes
1. **On-disk format**: new typed-record format (`kDoc`/`kTombstone` + per-write
   ordinal, optional DocValue). Legacy 2.0.x data files are **not** read by this
   engine — start from a fresh directory.
2. **`open/2` return value**: now `{CaskRef, EmbedderCtx}` (a 2-tuple), not a bare
   `reference()`. Pass it opaquely to all `bitcask:*` calls (those still work);
   code that pattern-matched a bare reference must adapt.
3. **Legacy iteration API removed**: `iterator/3` + `iterator_next/1` +
   `iterator_release/1` → use `stream/1`+`next/1`+`stop/1` / `with_stream/2`, or
   `fold/3,6` / `fold_keys/3,6`.
4. **`collection_*` API removed**: folded into the single engine; enable index
   mode with `{analyzer, _}`. `keydir_copy` / `deep_copy` are no longer exported.
5. **Build / runtime**: requires a C++23 toolchain and oneTBB to build the NIF;
   Erlang/OTP ≥ 22 (the OpenAI-compatible embedder uses the OTP 27+ `json`
   module). The engine ships as a single `priv/bitcask_cpp.so`.

---

## [2.0.3] and earlier
Legacy Erlang/C bitcask. See the git history before tag `2.0.3`.
