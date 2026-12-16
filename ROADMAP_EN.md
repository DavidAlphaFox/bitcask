# Bitcask Roadmap

中文：[`ROADMAP.md`](ROADMAP.md)。Detailed sub-task breakdown & history in [`TASK.md`](TASK.md).

Legend: ✅ committed (will do) · ⚠️ candidate (gated by measurement).

---

## 16.1.2 shipped

### libbitcask upgrade 15.1.1 → 15.1.2 ✅

The submodule moves to upstream `99ef3d1` (tag `15.1.2`). Upstream normalizes brief library read opens: `bitcask.meta`, synonym files,
jieba dictionary probing, whole-file reads, and search checkpoints now set `CLOEXEC` atomically. Upstream PATCH: the C / C++ ABI and
on-disk format are unchanged (`SOVERSION` stays 15); this repository's NIF / Erlang API need no source changes. Details in TASK.md M39.

## 16.1.1 shipped

### libbitcask upgrade 15.1.0 → 15.1.1 ✅

The submodule moves to upstream `dd21486` (tag `15.1.1`). Upstream unifies the boundary-`k` behavior of search entry points: `k = 0`
returns no results, extremely large `k` no longer errors, and `_ex` pagination saturates `k + offset`. Upstream PATCH: the C / C++ ABI
and on-disk format are unchanged (`SOVERSION` stays 15); this repository's NIF needs no source changes. The Erlang facade has always
turned `k <= 0` into the default `10` and clamped oversized `k` to `1_000_000`, so it did not hit the old upstream boundary. Details in
TASK.md M38.

## 16.1.0 shipped

### libbitcask upgrade 15.0.0 → 15.1.0 ✅

The submodule moves to upstream `a4bffbf` (tag `15.1.0`). Upstream fixes concurrent opens of the same directory where an empty writer /
merge lock file could be treated as stale, so both parties acquired the lock: a lock file is published atomically with its PID, stale-lock
removal renames and rechecks it first, and `release_quiet` no longer removes someone else's lock. Highlight snippets are now centered on a
hit, include surrounding context, and snap to UTF-8 / whitespace boundaries; `fragment_size` is documented in bytes. Upstream MINOR: the
C / C++ ABI and on-disk format are unchanged (`SOVERSION` stays 15); this repository's NIF needs no source changes. Details in TASK.md M37.

## 16.0.0 shipped

### Vector generation split into the bitcask_vector application + llama.cpp v1.1.1 ✅

The embedding providers (openai / anthropic HTTP, local llama), embedder processes / pools, the local embedding NIF and the llama.cpp
submodule move from the core to `apps/bitcask_vector/` (a separate OTP application with its own CMake project); the core keeps only the
embedder contract `bitcask_embedder`, the `{embedder, _}` option is unchanged, and openai / anthropic / process references are resolved by
module name at run time. Vector storage and search (HNSW / IVF-RaBitQ / DiskANN, `search_vector` / `search_hybrid`, Cypher's `embedding`)
are engine capabilities and stay in the core. llama.cpp moves with the application and is bumped v1.0.0 → v1.1.1 (the NIF uses
`llama_batch_ext` + `llama_process`). libbitcask is already at the latest upstream 15.0.0; no upgrade needed. Details in TASK.md C3.

## 15.2.0 shipped

### bitcask_sag: paper preset with a real judge ✅

The paper preset's wall-clock budget `budget_ms` now defaults to no limit (tool preset 60 s, compact preset still 20 s, overridable per
call) — a real judge takes tens of seconds to minutes per question, and the old 20 s cut the paper preset off after round 1. Adds an
evaluation-only System One judge (under `test/`, not shipped; requests match the paper's recorded Jev requests, works with local Laya or
cloud decision models) and `--judge s1` in the MuSiQue script. Local Laya (about 350M parameters, 1024 tokens per question) proved
unsuitable as the paper's judge in practice; a cloud decision model is still to be connected. Details in TASK.md M36.

## 15.1.0 shipped

### bitcask_sag: BM25 initial retrieval matches the paper ✅

The bitcask backend's field search defaults to BM25F (`field_scoring => bm25f`; pass `per_field` for the old ranking); the segmenter gains
an English profile (`stop_words => english` replaces the jieba stop list, whose English part includes content words such as first / name /
major; `fold => true` strips diacritics), close to the SQLite FTS5 unicode61 setup of the paper's BM25 baseline. On MuSiQue the BM25
initial retrieval reaches R@1 / R@2 / R@5 / R@10 = 28.25 / 37.91 / 47.72 / 55.20 (paper 28.71 / 37.50 / 47.66 / 54.50), up from
49.53 → 52.83 → 55.20 along the way. libbitcask stays at 15.0.0; the core and `bitcask_cypher` are unchanged. Details in TASK.md M34, M35.

## 15.0.0 shipped

(The planned 13.3.0 and 14.0.0 were never shipped; their changes are part of this release.)

### libbitcask upgrade 13.1.2 → 15.0.0 + tokenization / term statistics + BM25F ✅

libbitcask moves through upstream `13.2.0` (`5d69cf2`), the MAJOR `14.0.0` (`f1ccb92`) and the MAJOR `15.0.0` (`810b9c2`): 14.0.0 /
15.0.0 break the C++ ABI (`SOVERSION` 14 / 15), which does not affect this library (built from source, linked statically); the C API only
gains symbols and the on-disk format is unchanged. Wires in the new upstream interfaces: `bitcask:analyze/2,3` (tokenize with the store's
own analyzer, with offsets and query-side synonym expansion) and `bitcask:term_stats/2,3` (N / Σdl / df, bit-for-bit the numbers BM25
scoring uses); adds BM25F multi-field search `bitcask:search_fields_bm25f/3,4,5` (field term frequencies combined first, one saturation —
boosting a short field such as a title is no longer amplified); `range` batches use the upstream zero-allocation batch view. Upstream fixes:
the query cache not being invalidated when statistics are rebased (S81), and boolean / phrase / near / fuzzy / wildcard search ranking
wrongly before a seal because of per-segment statistics (S82, reported from here). Details in TASK.md M31, M32, M33.

### New application bitcask_sag: the SAG retrieval family ✅

Judge-driven multi-hop retrieval (SAG2) plus graph expansion over author-written structure, ported from Keelson's `clj-sag` /
`clj-sag-bitcask`; capabilities only, no agent and no model. The core gained `bitcask:search_bool/2,3,4` and `bitcask:checkpoint/1` for it.
Details in TASK.md C2 and `apps/bitcask_sag/TASK.md`.

### bitcask_sag: paper-aligned multi-round retrieval + BM25F scoring ✅

The paper preset's multi-round expansion (rejudging with shared context, tentative scores in the final round), paper-style terms and names
(jieba search mode, connected Latin tokens, phrase-mode names, body-only df, name repair, concurrent per-term searches), chunking and
R@k / AE@k evaluation; the bitcask backend takes `field_scoring => per_field | bm25f` and the paper preset uses `bm25f` — on MuSiQue the
BM25 initial retrieval goes from R@10 49.53 to 52.83 and AE@10 13.70 to 16.70. Details in TASK.md M33 and `apps/bitcask_sag/TASK.md` S2.

## 13.2.0 shipped

### Graph layout 2: externalized B+ tree directories ✅

Each edge group becomes a B+ tree over the KV store: chunks are capped by entry count and a large group's chunk directory moves to family
`d`, so write volume no longer grows with degree. New stores default to layout 2 (`g` version 2), which older releases cannot open; layout 1
stores keep working and can be upgraded one way. Details in TASK.md G17.

## 13.1.2 shipped

### libbitcask upgrade 13.1.1 → 13.1.2 ✅

libbitcask moves to the upstream PATCH `13.1.2` (`90fdc5f`): only upstream's own records and tests changed; library source, C API,
C++ ABI (`SOVERSION` 13) and on-disk format are unchanged. Details in TASK.md M30.

## 13.1.1 shipped

### git_subdir downstream build fix + libbitcask upgrade 13.1.0 → 13.1.1 ✅

The 13.1.0 tag failed to initialise the submodule when depended on through `git_subdir` (the hook looked up the wrong submodule path,
and under the sparse checkout the root `third_party/` isn't checked out); the hook now derives the path from the physical location and
extends the sparse patterns when the symlink dangles (details in TASK.md C1-5). libbitcask moves to the upstream PATCH `v13.1.1`
(`8511c09`): only upstream tests, the `check` target and docs changed; library source, C API, C++ ABI (`SOVERSION` 13) and on-disk
format are unchanged. Details in TASK.md M29.

## 13.1.0 shipped

### Graph query language `bitcask_cypher` and a unified data model ✅

An openCypher subset (reads, writes, variable length and shortest path, full-text `@@`, vector `<=>`) in three layers: a
leex / yecc front end → a syntax-independent plan → an executor; write statements run entirely inside a `bitcask_txn`
transaction. The graph API and Cypher share one data model: a single id space (from 1; explicit ids raise the watermark),
labels in meta, and a label index maintained in the same batch as the vertex. Guide in `doc/cypher-en.md`; details in
TASK.md Q2.

> 2026-11-24: the Cypher query layer is now a separate application in this repository, `apps/bitcask_cypher/` (TASK.md
> C0); its guide and task details moved to `apps/bitcask_cypher/doc/` and `apps/bitcask_cypher/TASK.md`. The unified data
> model (`graphdb_model`) stays in this library.

### libbitcask upgrade 12.1.0 → 13.1.0 ✅

Across upstream 12.2.0 / 13.0.0: S69 atomic-batch deletion span (reported by this project), S70 background flushes, S71 / S76
scans and ranges read through index locations via mmap (ranges become snapshots), S73 reopen replay no longer refills the text
cache, S75 allocation-free scan batch views. 13.0.0 breaks the C++ ABI (`SOVERSION` 13), which does not matter here since
libbitcask is built from source; C API and on-disk format unchanged. The submodule moves to upstream `v13.1.0` (`02aa247`).
Details in TASK.md M28.

## 12.1.0 shipped

### libbitcask upgrade 12.0.3 → 12.1.0 ✅

Upstream S67: recovery no longer truncates sealed data files (damaged regions are skipped; only a crashed writer's active
file can be truncated); filtered HNSW search falls back to an exact scan when its budget runs out (fills K for graphs of up
to 2^20 nodes); exact vector ranking within a candidate set. Upstream S66: faster point reads once rows are in a run. The
existing C API, C++ ABI (`SOVERSION` 12) and on-disk format are unchanged. The submodule moves to upstream `12.1.0`
(`1caee1a`).

### `bitcask:vector_rank/3,4` ✅

Exact ranking by vector similarity among a given set of keys (NIF `cask_vector_rank` → `Cask::rank_by_vector`), for queries
whose candidates come from elsewhere and are then ordered by vector (graph + vector, re-ranking full-text hits). Details in
TASK.md M27.

## 12.0.3 shipped

### libbitcask upgrade 12.0.2 → 12.0.3 ✅

Upstream S65: faster point-read hits — the memdelta point-lookup index becomes an open-addressing flat table, and hits in the
active file are served from a read-only mapping (Linux / FreeBSD only). One hit through the NIF drops from 1.3–2.0 µs to
0.26–0.73 µs (1k–400k unflushed keys). The C API, existing C++ ABI (`SOVERSION` 12) and on-disk format are unchanged. The
submodule moves to upstream `12.0.3` (`d995557`).

### Graph-layer read / write paths and NIF scheduling ✅

Adjacency reads select groups by direction and type directly on the head / chunk binaries and decode in one pass; a hub's chunk
directory stays binary and is binary-searched; fixed-width entry lists stay binary inside a session and single edits splice
them; batch inserts resume from the previous position; small atomic batches run directly on a normal scheduler. Together with
the upstream point-read speedup: `out_edges` about 4 → 2 µs, single `put_edge` about 17 → 8 µs, and on a 200k-degree hub
`put_edge` 255 → 20 µs, `neighbors` 102 → 9 ms. On-disk format and API unchanged. Details in TASK.md G11–G13 and M26.

## 12.0.2 shipped

### libbitcask upgrade 12.0.1 → 12.0.2 ✅

Upstream S64: the range iterator's sorted view of the memdelta is now maintained incrementally (immutable
sorted segments plus a small tail), so the first range / iteration after every write no longer copies and
re-sorts all unflushed rows (scanning one row with 400k unflushed rows: 80 ms → 13 µs). The C API, existing
C++ ABI (`SOVERSION` 12) and on-disk format are unchanged. The submodule moves to upstream `12.0.2`
(`ab9b51f`).

### Graph-layer hub performance ✅

`del_vertex` on a hub goes from O(degree²) to linear (200k neighbors: 450 s → 2.1 s); adjacency reads of
chunked vertices use point reads from the chunk directory (`limit` reads only the chunks it needs); loading
a head no longer builds a table of every chunk key; the `put_edges` / `del_edges` sort key now includes dst
(hub load 15.3 s → 3.5 s). On-disk format and API unchanged. Details in TASK.md G10.

## 12.0.1 shipped

### libbitcask upgrade 12.0.0 → 12.0.1 ✅

Upstream S63: an atomic batch is arbitrated as a whole and then published in one index critical
section, making it wholly visible to concurrent readers (previously keys applied one by one in key
byte order, so a graph vertex's head landed before its chunks and a reader could see half a batch).
The C API, existing C++ ABI (`SOVERSION` 12) and on-disk format are unchanged; merge conflicts retry
the rejected batch as a whole; check-only batches write no bytes, allocate no LSN and do not raise
`bitcask.meta`. The submodule moves to upstream `12.0.1` (`c364cd3`).

### Graph write-path read-set validation ✅

The upgrade removes the upstream flaw where a write session could overwrite a chunk based on half a
batch. The graph layer also keeps explicit defence: write-session conditions cover the whole read set
(modified heads, chunks read, vertices read but unmodified), and `#{consistent => true}` validates
read-set versions before returning. Deterministic regression: `apps/bitcask/test/graphdb_batch_isolation_tests.erl`.

## 12.0.0 shipped

### libbitcask upgrade 11.0.0 → 12.0.0 ✅

Spans upstream 11.1.0 / 11.1.1 / 11.2.0 / 12.0.0. Upstream 12.0.0 (S62) adds string arrays to meta (type tag 5) and
`Contains` / `ContainsAny` filters; `meta::MetaValue` gains a `StringArray` alternative, a breaking C++ ABI change
(`SOVERSION` 11→12). This repository's NIF uses the C++ headers directly, so this was not a plain rebuild: `decode_meta`
handles arrays, `encode_meta` accepts `[binary()]`, and filters accept `contains` / `contains_any`; `bitcask_query`
`where` gains the same two conditions, and the secondary index encodes an array field as a whole (serving `exists` only).
⚠️ Once a directory stores an array, `bitcask.meta` is lazily raised to v7 and this library ≤ 11.x refuses to open it;
directories without arrays are unaffected. The submodule moves to upstream `12.0.0` (`62dd725`).

### merge_only sidecar merges of search stores ✅

Upstream 11.1.1 (S58 / S59) fixes the permanent hang when fully merging a search store through `merge/2,3`, and an open
writer failing to read moved keys after a cross-process sidecar merge; the end-to-end "search unchanged after merge" tests
left over from M22 are now in place. M22 ships in the same release: `merge/2,3` and `open/2` share text-option
normalisation (default jieba dictionary directory, string `dict_path`).

### Partial document updates and highlighting ✅

Wires in upstream 11.2.0 (S60 / S61): `update_doc/3` (patch `#{fields, meta}`, `delete` marks removal, returns
`{ok, Lsn}`, conflicts `{error, conflict}`) and `search_fields_highlight/2..5` (`search_fields_attributed` +
`[{Field, [Snippet]}]`), plus `search_text_highlight/2..4` (upstream S13-D3 / S53, `cold => load | skip`, default load).

## 11.0.0 shipped

### libbitcask upgrade 10.0.0 → 11.0.0 ✅

Upstream S56 fixes two `search_fields` scoring mismatches: per-field statistics now
aggregate across segments and the document length is the field's own length, making
`search_fields` and `search_text` agree bit-for-bit and removing score changes after
reopen. This is a breaking C++ ABI change (`FieldSegmentView` / `SealedSegment`
layout, `SOVERSION` 10→11); the C API and on-disk format are unchanged. ⚠️ Scores
and ordering for `search_fields` change on existing stores, with no legacy-mode
switch. This repository needs no NIF / Erlang facade changes, only a rebuild; the
submodule moves to upstream `11.0.0` (`862d735`).

## 10.0.0 shipped

### libbitcask upgrade 9.0.0 → 10.0.0 ✅

An upstream breaking C++ ABI change: `MetaConfig` / `MetaError` / `SearchLayerConfig`
gain members and `SOVERSION` moves 9→10; the C API is purely additive and the C ABI
stays compatible. `bitcask.meta` records the analyzer configuration in an optional C2
trailer while the on-disk format remains v5/v6. Fixes empty ngram snippets and partial
highlighting of multi-word / overlapping tokens; 9.1.0 also stops segment rebuild
fallbacks from writing to the process CWD. This repository needs no NIF / Erlang facade
changes, only a rebuild; the submodule moves to upstream `10.0.0` (`46da576`).

## 9.0.0 shipped

### libbitcask upgrade 8.1.0 → 9.0.0 ✅

An upstream breaking C++ ABI change: `bm25::DocTable` gains a defaulted
`fill_eval_meta()` virtual function and `SOVERSION` moves 8→9; the C API, C ABI and
on-disk format are unchanged. Vector search gets two silent-wrong-result fixes —
`clone_live` relinks the layer-0 graph after merge, and live / meta filters become
traversal-time filters for both HNSW and DiskANN. This repository needs no NIF /
Erlang facade changes, only a rebuild; the submodule moves to upstream `9.0.0`
(`d164744`).

## 8.0.0 shipped

### libbitcask upgrade 7.0.3 → 8.0.0 ✅

An upstream MAJOR (S46 conditional atomic batches): the C API is purely additive, the C++
headers append members and defaulted parameters, `SOVERSION` 7→8, on-disk format unchanged.
The facade gains `get_with_ord/2`, conditional batch ops (`absent | {ord, N}`, `check`) and
`put_batch_atomic/3` (`return_ords`); the transaction layer gains `read_guarded/3` (version
guards, so direct and transactional writes can be mixed). Submodule moved to upstream
`8.0.0` (`eade59e`).

### Graph layer v2: two KVs per vertex ✅

Design: `doc/graph-adjacency-pack-design-en.md`. The adjacency list is packed into one value
(hubs are chunked), taking the key count from "3 × edges" to "2 × vertices"; an edge write is
a conditional write on both endpoint heads with conflict retry, so concurrent writers lose no
edges and the single-writer rule is gone; a one-hop read is a single point read. The cost is
write amplification (about 3× log bytes per edge at degree 50). On-disk breaking change:
`graphdb_migrate:v1_to_v2/2,3` migrates offline.

## 7.0.3 shipped

### libbitcask upgrade 7.0.2 → 7.0.3 ✅

An upstream PATCH makes the index pipeline arbitrate by key + LSN and apply work in shards,
and fixes the large-`put_batch` deadlock, the `close()` escape hatch, overestimated checkpoint
coverage watermarks, and BM25 score drift from legacy OKI indexes. The C API signatures, on-disk
format and ABI are unchanged, `SOVERSION` stays 7, and the C++ headers require a same-version
NIF rebuild. The Erlang facade adds the `index_stale_dropped/1` diagnostic. The submodule moves
to upstream `7.0.3` (`ce7ce13`).

## 7.0.2 shipped

### libbitcask upgrade 7.0.1 → 7.0.2 ✅

An upstream PATCH fixes Windows `atomic_rename` sharing conflicts and moves the MSVC
big-endian read to standard `std::byteswap`. The C API signatures, on-disk format and ABI
are unchanged, `SOVERSION` stays 7, Linux / macOS behavior is unchanged, and the NIF /
Erlang code needs no changes. The submodule moves to upstream `7.0.2` (`76aa98d`).

## 7.0.1 shipped

### libbitcask upgrade 7.0.0 → 7.0.1 ✅

An upstream PATCH fixes a permanent `flush_index` hang when one write follows iterator use.
The C API signatures, on-disk format and ABI are unchanged, `SOVERSION` stays 7, and the
NIF / Erlang code needs no changes. The submodule moves to upstream `7.0.1` (`c7117df`).

## 7.0.0 shipped

### libbitcask upgrade 6.9.1 → 7.0.0 ✅

This is a breaking C++ ABI change (`SOVERSION` 6→7): OKI compaction moves to background,
size-tiered suffix merges, read views are published as immutable snapshots, run blooms grow,
and `StatusInfo` gains compaction diagnostics. Existing C API signatures are unchanged and the
on-disk format is unchanged, so old and new versions can open the same directory. The core NIF
does not use the changed internal C++ interfaces; no NIF / Erlang source changes are needed.

### llama.cpp upgrade b11434 → v1.0.0 ✅

Opt-in local embedder submodule upgrade: `5e03bdd` → `b1b770d` (tag `v1.0.0`, ggml 1.0.0).
The public llama / ggml interfaces used by the NIF remain available; both build targets pass,
and the NIF source is unchanged.

## 6.9.1 shipped

### libbitcask upgrade 6.9.0 → 6.9.1 ✅

An upstream PATCH that formally adopts the local merge-only OKI readiness fix carried after
6.9.0. The C++ / C API, on-disk format and ABI are unchanged, `SOVERSION` stays 6, and the NIF
/ Erlang code needs no changes. The submodule returns to upstream `6.9.1` (`66609a7`).

## 6.9.0 shipped

### libbitcask upgrade 6.8.1 → 6.9.0 ✅

An upstream MINOR: OKI-only authority, data-only recovery, and retirement of the in-memory
KeyDir and hint write paths. Existing C++ / C API signatures and ABI are unchanged, `SOVERSION`
stays 6, and the new `kIndexCorrupt` / `BITCASK_ERR_INDEX_CORRUPT` is appended to the enum.
This repo switches to `IndexRegistry`, exposes `{error, index_corrupt}`, and keeps the existing
multi-Cask same-directory sharing semantics.

## 6.8.1 shipped

### libbitcask upgrade 6.8.0 → 6.8.1 ✅

An upstream PATCH and purely internal memory-structure change: the global DocMap becomes a
live-only store, so hot-key overwrite memory grows with live documents instead of historical
writes (upstream measured only ~0.0625 MiB net RSS growth after 1M overwrites of one live
key). C API / public header signatures, checkpoint sidecar format and on-disk format are
unchanged; there are no NIF / Erlang code changes — just rebuild.

## 6.8.0 shipped

### libbitcask upgrade 6.7.1 → 6.8.0 ✅

An upstream MINOR, purely additive: structured documents can now read back the named fields
written by `put_doc`, and field search can report which field matched. This repo exposes them
as `bitcask:get_doc/2` and `bitcask:search_fields_attributed/2,3,4`. Existing C API layouts
are unchanged, `SOVERSION` stays 6, and the on-disk format is unchanged.

## 6.7.3 shipped

### libbitcask upgrade 6.7.0 → 6.7.1 ✅

An upstream PATCH, bug fixes only: on Windows, retired data files were not deleted by `close`
after a merge (the drain ran before the mmap read handles were released, and `DeleteFileW`
necessarily fails for mapped files; the drain now runs after the handles are released, and
stuck paths get an error log instead of a silent drop). C API unchanged, `SOVERSION` stays 6,
on-disk format unchanged; on Linux `unlink` on a mapped file succeeds anyway, so behaviour is
unchanged — zero code changes in this repo, just rebuild. See M17 in [`TASK.md`](TASK.md).

## 6.7.2 shipped

### libbitcask upgrade 6.6.2 → 6.7.0 ✅

Upstream only touched the C API: new `bitcask_shutdown` (tears down process-wide background threads so
`dlopen`-style hosts can unload the library) and `BITCASK_ERR_BUSY`, plus four internal helpers no longer
leaking into the dynamic symbol table. The NIF does not use the C API; `on_unload` now follows the
`bitcask_shutdown` teardown of the search arena / TBB (limited effect, see CHANGELOG). `SOVERSION`
stays 6, on-disk format unchanged. See M16 in [`TASK.md`](TASK.md).

## 6.7.1 shipped

### Structured query DSL + libbitcask 6.6.1 ✅

Values are tokenized strings, so Mnesia-style match specs / QLC do not fit: text conditions can
only be answered by the inverted index, and structured conditions live in meta. Hence a DSL with a
small planner: `bitcask_query:q/2` splits a query into key, full-text and meta `where` conditions,
drives from one index and pushes `where` down to the engine. BEAM-side `where` evaluation matches
the engine MetaFilter exactly; the tests cross-check search pushdown, range pushdown and BEAM
evaluation against each other.

Reviewing the engine code along the way turned up five upstream issues, filed as libbitcask
`feedbacks/2026-10-06-meta-filter-query-gaps.md`: filtered searches silently returned too few hits;
equal-score top-K selection disagreed with the output order (so offset paging repeated pages);
iterators decoded meta and then dropped it; only three kinds of search accepted a filter; and there
was no meta-only scan. Upstream 6.6.1 took all five. This release adapts to it: filter versions of
each search, `want_meta` / `filter` on `range`, and the query layer's workarounds removed.

### llama.cpp upgrade b10859 → b11434 ✅

Submodule upgrade for the opt-in local embedding backend: `ca86fb2` → `5e03bdd` (tag `b11434`),
ggml 0.23 → 0.26. No libbitcask change; the core `bitcask_cpp.so` is untouched. No NIF source
changes: all 51 llama/ggml calls it uses still exist and none are deprecated. The CPU variant
count (14) and Vulkan auto-detection are unchanged. The llama tests pass 25/25 against a real
model; CPU short-query embedding went from 33–35 ms to 22 ms, and the semantic self-check margin
is 0.590, the same as before.

## 6.7.0 shipped

### Transaction layer: mid-commit lock release fix + idempotency keys ✅

- **Fix**: `txn_commit` is a dirty NIF, so a killed caller's DOWN arrives before
  the batch lands; v1 released locks on DOWN → lost updates. Commit now carries
  a **commit token** (NIF resource) into the NIF; the locker releases only when
  the token's destructor notifies it (which happens only after the NIF returns,
  or after a kill while still queued, when the NIF never runs). A transaction
  whose caller dies mid-commit becomes an orphan and keeps its locks until
  then. `no_sync` throughput is on par with pre-fix (the interim committer-
  process approach cost 25–30% and was replaced).
- **Idempotency keys** `{idem_key, K}`: a key commits at most once, the marker
  commits atomically with the data; `idem_lookup/2`, `idem_purge/2`.

Design: `doc/txn-layer-design-zh.md` §4.5 / §4.5.1.

### Project-wide review: correctness / performance / build & test / cleanup ✅

A six-way parallel review (KV facade, graphdb, lock manager, embedder, C++ NIF,
build & test) produced about 70 findings in four tiers, all landed
(`TASK.md` R1–R4):

- **12 correctness fixes**: NIF `cask_close` use-after-free against in-flight
  calls and live iterators (now a shared_mutex plus iterators keeping the
  parent resource), no exception barrier in the NIF (`bad_alloc` meant
  `std::terminate` for the node), `encode_meta` encoding booleans as null, the
  merge scheduler crashing on first use, the fold family hitting `case_clause`
  on bare atoms, streams keeping the iterator after `done`, `del_vertex`
  counters not converging across batches, counter read errors treated as 0,
  concurrent `register_etype` merging two edge types, a bad option taking down
  the whole locker group, the embedder pool always picking `_0` and
  oversubscribing threads, and a CI that could not pass.
- **Performance**: one dirty NIF call fewer per range / hop, batched folds,
  corrected NIF scheduler classes, +35% for multi-key transactions in the
  locker, O(N+M) PageRank, a new `bitcask:put_docs/2` using one `embed_batch`,
  concurrent HTTP chunks.
- **Build / test**: the submodule hook no longer resets local commits,
  `rebar3 clean` no longer forces a full C++ rebuild, LTO can be turned off,
  switching OTP reconfigures automatically; full eunit 38 s → about 13 s.
- **Cleanup**: removed NIFs and legacy embedder API with no callers and the
  rebar2 / Basho leftovers; unified NIF error shapes (⚠️ two shape changes, see
  CHANGELOG).

⚠️ Minimum OTP is now **27** (stdlib `json`).

## 6.5.1 shipped

### Transaction layer: 2PL + deadlock detection + restart (prefix locks, sharding, victim heuristic) ✅

The engine's atomic batches give A+D but no I; `graphdb`'s deg/degi counters
relied on "callers serialize themselves". 6.5.1 adds Mnesia's trio on the BEAM
side, **zero engine changes, zero new dependencies**:

- **P1**: `bitcask_txn:transaction/2,3` + `read/write/delete/abort`; pdict write
  buffer committed as one `txn_commit` batch; wait-for graph derived from the
  lock table (no edge table); `{retries,N}` restart with jittered backoff;
  `{timeout,Ms}` total budget across restarts; `index_fun`.
- **P2 prefix locks**: `lock_prefix/3`, `prefix_range/2,3` — overlapping-record
  model (no intention locks), sub-locks are free under a covering lock;
  `graphdb`'s `out_edges_txn`/`del_vertex_txn`.
- **P3 sharding + victim**: done only after profiling showed a single locker
  flat at 26k txn/s; N shards (default 8), prefix locks taken on every shard,
  cross-shard DFS "write the edge, then check" never misses a cycle, async
  release; victim = youngest on the cycle, age preserved across restarts.
- **Consumer**: the full `graphdb` transactional API with exact counts under
  concurrency; full-graph invariant test with inserts interleaved with vertex
  deletes.
- Two pitfalls the stress tests forced out are recorded in `TASK.md` X1-5/X1-7:
  a held-lock list inside the locker record is O(n²) (ETS copies whole
  records); re-inserting the same edges into one cask takes the upsert path
  and skews benchmarks.

Design: `doc/txn-layer-design-zh.md` (§11 deviations, §12 prefix locks,
§13 sharding/victim). Not doing: implicit-context API (explicit Tx is clearer),
cross-cask transactions, MVCC read views (design §2).

## 6.5.0 shipped

### Graph layer ✅

`graphdb` + `graphdb_analytics` (KV per-key graph store + in-memory CSR
analytics), with libbitcask 6.3.2 → 6.5.0. See `doc/graph-layer-design-en.md`
§12 and the changelog.

## 6.4.0 shipped

### Local embedding: `slots => K` concurrency slots + discrete-GPU-only device selection ✅

Two product decisions, both confined to the local embedding backend (opt-in);
core KV/search untouched.

- **`slots => K` (new configuration)** — `instances` expresses device
  topology; `slots` expresses concurrency: K identically-configured workers,
  config passed through untouched (no `gpu_index` injection), K weight copies
  = K genuinely concurrent forwards. Zero new mechanisms — it reuses the
  existing pool + the proxy's least-queue pick, which is precisely the
  configuration form of the "N handles = N parallel lanes, the upper layer
  opens N handles" note in select_devices' design comment. Fewer than K
  started is fatal (intent-declaration semantics); mutually exclusive with
  `instances`, conflict rejected on the spot. ⚠️ "One weights copy, many
  contexts" is the better end state (saves K−1 copies) but needs a new NIF
  API shape (a llama_context cannot be shared across threads) — deferred
  until a measured demand shows up.
- **iGPUs never participate in GPU acceleration** — with b10859's `IGPU`
  device type, `select_devices`' `== GPU` filter excludes iGPUs by nature;
  no discrete GPU goes straight to CPU. This one came out right "for free"
  with the upgrade, but regression-proofing matters: the filter point is
  pinned by a source comment (an `!= CPU` "simplification" would silently
  pull iGPUs back in). The device-list `type` grew to five values in sync —
  an iGPU now shows as `igpu` and `gpu_count` does not count it, ending the
  "the iGPU is in the list but the GPU count says zero" confusion.
- **A real bug caught by our own tests on the first version**: the conflict
  check (both `slots` and `instances` given) originally lived in
  `resolve_instances`, but the slots branch returned before reaching it —
  the check was unreachable. The new test went red immediately; fixed in
  `resolve_groups`. Same lesson as M12-1: **precondition checks for a new
  branch must travel with the branch, not stay behind in the old path**.

---

## 6.3.2 shipped

### llama.cpp b10257 → b10859 + CPU/Vulkan build re-verification ✅

A vendored-dependency refresh for the local embedding backend (opt-in), **no
libbitcask change** — the core `bitcask_cpp.so` is untouched. Submodule
`22dc605` → `ca86fb2` (tag `b10859`).

- **Zero NIF changes** — every llama.h / ggml-backend.h symbol the NIF uses
  (including the newer `llama_model_n_embd_out` / `llama_get_memory` /
  `llama_n_ctx_seq`), every injected `GGML_*` / `LLAMA_*` option, and the
  backend subdirectory layout all still exist in b10859. This validates a
  5.1.0 design judgment: because the NIF sits only on the **stable public
  surface** of llama/ggml, a vendored upgrade should be a pure rebuild.
- **All three build modes re-verified end to end** — CPU-only
  (`vulkan_built => false` + truthful `cpu_only_build` diagnostics),
  CPU+Vulkan (AUTO turns on by itself, shaders compiled at build time,
  `libggml-vulkan.so` flattened into priv/), and the Vulkan runtime path
  (enumeration / reporting / device selection all pass with a forced-visible
  device). **llvmpipe is filtered by upstream by default** (Discrete/
  Integrated GPUs only) — that is by design, not a regression: a
  software-rendered Vulkan device cannot run the inference kernels.
- **Stale files on in-place upgrades** — ggml 0.18 → 0.23 leaves the old
  pin's `libggml-*.so.0.18.0` in priv/ (the SONAME chain points at the new
  files, harmless; `rebar3 clean` removes them). Worth recording: one cost of
  pinning an opt-in backend to a tag is that an upgrade changes the SONAME,
  and the flattened priv/ directory has no GC — saying so in the docs beats
  being clever with cleanup logic.

---

## 6.3.1 shipped

### Following upstream 6.3.0 + 6.3.1 ✅

Submodule `f002e58` → `d3d7ac8` (tag `6.3.1`). **No API change** for Erlang
callers (existing C API and public C++ header signatures/enumerators/layouts
untouched, `SOVERSION` stays 6, on-disk format untouched, no migration), zero
NIF source changes — just rebuild. However there is a **new build dependency:
ICU**, with two follow-ons here:

- **ICU replaces utf8proc (upstream S38)** — NFKC_Casefold, Unicode character
  properties and text encoding conversion (GB18030 etc.) now come from ICU.
  The default `BITCASK_ICU_PROVIDER=auto` uses the system ICU development
  package (76.1 locally is fine, ≥ 60 required); the vendored
  `third_party/icu` is a 380 MB `update = none` submodule deliberately skipped
  by `--recursive`, kept only as a fallback. **All five CI jobs gain
  `libicu-dev` in their apt lists**; the `rebar.config` header note is updated
  (the utf8proc example had gone stale).
- **Index ↔ Unicode version binding** — reserved bytes `[12]/[13]` of
  `bitcask.meta` record the ICU/Unicode major version at index-build time
  (all-zero = unrecorded, zero-upgrade pattern, no migration); a mismatch on
  reopen warns but never refuses to open. Worth recording: **tokenization =
  the NFKC_Casefold table = the ICU version** — when the system ICU drifts
  with the distro, recall quietly shrinks with no visible symptom, a new
  failure class that the utf8proc era (version pinned in-tree) did not have;
  pin vendored when reproducibility matters.
- **S39 additive C API (upstream)** — multi-field `bitcask_put_doc_ex`, meta
  codec (encode/lookup/iter, no more hand-rolled varints), search pagination
  `search_text_ex` / `search_phrase_ex` / `bool_search_ex`, and
  `bitcask_search_text_highlight`. Not yet surfaced in the Erlang facade —
  no caller demand yet, and the API surface should not grow for a "might be
  useful" binding; add behind a minor release when a need shows up.

---

## 6.2.2 shipped

### Following upstream 6.2.2 ✅

A pure portability PATCH: it makes upstream compile against **libc++** (the
default standard library on FreeBSD 15 and macOS). No API change for Erlang
callers, and for this repo (GCC/libstdc++) **not even the generated code
changes** — just rebuild.

- **The `AtomicSharedPtr<T>` portability shim** — four
  `std::atomic<std::shared_ptr<T>>` sites now go through the new header
  `bitcask/detail/atomic_shared_ptr.hpp`. On a standard library that has P0718R2
  (libstdc++) it is an alias for `std::atomic`, zero overhead; libc++ still
  lacks that specialization and falls back to a mutex-backed version. This is
  the only public-header change in the release, and it swaps a type alias and
  nothing else.
- **`atomic_ref<const T>` and `-Werror` over bundled TBB headers** — two
  instances of the same shape ("libstdc++ happens to accept it, libc++ does
  not"), both closed upstream. This repo uses the system TBB, so the second one
  is invisible here.
- **libc++ caught a genuine UB** — a `ReducerGate` use-after-scope in
  `IndexPool.TimeoutReturnsFalseAndDoesNotHang`. It had always been green on
  Linux (libstdc++ silently tolerates unlocking a mutex it does not hold);
  libc++ traps outright. Worth recording: compiling against a second standard
  library buys more than one extra platform — it turns silent UB into a
  deterministic failure.

FreeBSD / macOS are not a delivery surface for this repo (the NIF is built on
Linux only); what comes across is that UB fix and the portability layer itself.

---

## 6.2.1 shipped

### Following upstream 6.2.0 + 6.2.1 ✅

**No API change** for Erlang callers (zero changes to the C API and public C++
headers, `SOVERSION` stays 6, on-disk format untouched, no migration) — just
rebuild. Three things worth recording:

- **Torn-tail coverage** — the write offset is anchored to the last complete
  record, so a half-written record at the tail is no longer treated as valid
  data after a crash or power loss. This is the entry with the most production
  value in this upgrade.
- **The symlink workaround is deleted** — upstream moved every path to
  `PROJECT_SOURCE_DIR`, so nothing resolves into the downstream tree when
  embedded via `add_subdirectory`. This could **only** be fixed upstream: CMake
  resets `CMAKE_SOURCE_DIR` on entering a subdirectory scope, so a downstream
  override has no effect.
- **The lock file gained a second line** — a process instance token guarding
  against PID reuse in stale-lock detection (always `0` on POSIX). Deliberately
  a second line rather than an extension of the first, so both parsers (which
  read only the first line) stay compatible in both directions.

The Windows port (native MSVC x64) is not itself a deliverable here — this
repo's NIF isn't built on Windows. What it brings is the hardening that came
with it and that Linux gets too: the io seam, runtime SIMD detection, and the
GCC 14 warning cleanup.

---

## 6.1.0 shipped

### "OKI unavailable" split by cause ✅

`range`'s "index unavailable" goes from one `no_index` to two codes:

- `{error, no_index}` — the index **was never built for this handle** (a
  read-only / `merge_only` open of a directory with no OKI). Reopen read-write
  and it builds automatically.
- `{error, index_rebuild_failed}` (new) — a writable open **attempted a rebuild
  and it failed** (IO / environment problem; details in the log). Fix the
  environment and reopen to retry.

> The split exists because **the remedies differ**, not for the sake of
> precision. With a single code, the only sensible caller reaction is "no index →
> fall back to a full scan" — reasonable for both causes, but the second one is
> actually a broken environment worth alerting on, and the merged code erased
> that signal.
>
> ⚠️ Neither is collapsed into an empty result `[]`: `index_rebuild_failed` means
> **the data is there and the index is not**, so returning empty would be a
> genuine phantom-data-loss. The OKI is only a derived cache — in both cases
> `get` / `put` / `fold` keep working; only range is unavailable.

Upstream 6.1.0 is a MINOR, purely additive release: the new enumerator is
**appended to the end** of `CaskError`, leaving existing values untouched — the C
API's numeric mapping does not shift, the ABI is intact (`SOVERSION` stays 6),
and there is no on-disk format change.

---

## 6.0.0 shipped

### libbitcask v5.0.0 → 6.0.0 upgrade ✅

One step across two upstream releases, **5.1.0 and 6.0.0**. It is an ABI break
(`CaskOptions` gains `keydir_cache_entries` → struct layout change, `SOVERSION`
5 → 6), but this repo depends on libbitcask at the source level (submodule +
`add_subdirectory`), so a rebuild is all it takes — there is no stale `.so.5` to
link against. Upstream's public API is **purely additive** with respect to
everything this repo already touched: the NIF compiled unchanged.

> ⚠️ **Existing directories must be migrated offline first.** Upstream 5.1.0's
> hint-embedded-ord flag day moves `bitcask.meta` v4 → **v5**, so directories
> written by this repo's 5.x line are **cleanly refused** by 6.0.0 (old bytes are
> never reinterpreted under the new semantics). The migration is
> non-destructive — data files are hard-linked with zero byte changes, only
> hints + meta are regenerated — and it is idempotent and re-runnable:
>
> ```sh
> _build/cmake/libbitcask-build/bitcask_migrate hintord <old-dir> <new-dir>
> ```
>
> The reverse does not hold: directories written by 6.0.0 cannot be opened by
> older versions. Upgrade in one direction only.

### Ordered range queries: `range/2,3` + `range_fold/5` ✅

Walks `[Lo, Hi)` in key lexicographic order at **O(range)** cost instead of
filtering the whole table (upstream measured 100k keys at 1/256 selectivity:
8.0 ms → **0.53 ms**). The foundation is upstream S33's OKI ordered-key index (a
derived cache — if it fails validation it is discarded and rebuilt wholesale).
`{prefetch, N}` fetches values concurrently in batches, changing *when* values
are read and **never the output order or contents**.

> ⚠️ Consistency is **per-key weak** (the same tier as `parallel_scan`), not
> `fold/3`'s snapshot semantics — writes concurrent with the iteration may be
> partially visible. That is the deliberate trade: you cannot have O(range) and a
> frozen keydir at once. Call sites that need a snapshot keep using `fold`.

### Crash-atomic batches and multi-key transactions: `put_batch_atomic/2` + `txn_commit/2,3` ✅

After a crash or power loss the batch **either fully applies or does not apply at
all** (the on-disk batch header declares the extent; an incomplete extent
truncates the whole batch at recovery), with no intent-log write amplification.
`txn_commit` layers validation on top (non-empty, non-empty keys, no duplicates,
no `_txn:` prefix); a violation returns `{error, {invalid_option, Msg}}` with
**zero side effects**.

> ⚠️ **You get A and D — not I, and no CAS.** Intermediate transaction state is
> visible to concurrent readers, and concurrent commits with overlapping key sets
> have no ordering guarantee; serialize those in your application. Do not treat
> this as a database transaction.
> ⚠️ **The first call lazily upgrades the directory's meta to v6**, after which
> readers older than upstream 5.1.0 cannot open it. Directories that never call
> it stay at v5 and remain mutually openable with older readers — this
> "upgrade only when used" design leaves deployments that don't need atomic
> batches completely unaffected.

### Disk-resident keydir: `{keydir_cache_entries, N}` ⚠️ (opt-in, off by default)

The keydir degrades to a hot cache; point lookups resolve through cache →
memdelta → BCOK v2 run (embedded bloom + block LRU, cold get ≤2 preads).
Upstream measured 100M `doc:` keys: 11 GB resident → **1.14 GB peak while
loading / 0.80 GB on reopen (-90%)**, with no regression on hot get/put/merge.

> Defaults to `0` (unlimited = today's fully in-memory behaviour). ⚠️ Enabling it
> for the first time on a directory without the Level B stamp triggers a **full
> OKI rebuild** (one slow open); `merge_only` sidecars and Level B directories
> are **mutually exclusive**.
> This repo only wired the option through and smoke-tested it — **the large-scale
> numbers above are upstream's**. Measure on your own data shape before turning
> it on in production.

### Error detail passthrough ✅

`bitcask:open/2` failures now carry their reason:
`{error, {io_error | invalid_option, DetailBinary}}`. Upstream's two
message-only failure classes (no errno, no dedicated enum) previously collapsed
to `{error, unknown}` and `{error, error}`, losing everything — and the epoch
gate's migration hint travels exactly that path. **Every other failure shape is
unchanged** (notably `{error, write_locked}`, still a bare atom).

---

## 5.1.0 shipped

### Local embedding backend (llama.cpp / ggml) ✅

Computes embeddings in-process, with no HTTP endpoint. The artifact is a
**second, independent NIF**, `apps/bitcask/priv/bitcask_llama.so`, with no coupling to the
core `bitcask_cpp.so`; **not built by default** (`BITCASK_WITH_LLAMA=1`), and
with it off the build output is byte-for-byte what 5.0.0 produced. Adds the
`third_party/llama.cpp` submodule (tag `b10257`). **No libbitcask upgrade is
involved**, no ABI change, no on-disk format change.

It is positioned as **a different tier**, not a replacement for the HTTP
endpoint: what runs on CPU is the 0.6B / 1024-dim class, so switching tiers
changes the stored dimension and means a full index rebuild. Measured (8 vCPU,
`Qwen3-Embedding-0.6B-Q8_0`, `n_ctx=512`): query 33–35 ms, document (276 tokens)
≈ 890 ms.

> ⚠️ **ggml's `GGML_ASSERT` calls `abort()`**, which inside the BEAM takes down
> the entire node along with every open cask. Splitting into two `.so`s cannot
> isolate that (same process); all that can be done is catching the predictable
> failures before llama sees them (path / pooling / token count). True process
> isolation means a port — which is exactly the existing HTTP endpoint. If that
> risk is unacceptable, stay on the HTTP tier.

### Standalone embedder process ✅

`bitcask_embedder_server` (gen_server) + `bitcask_embedder_proxy` (provider).
`{embedder, _}` at `open/2` now also accepts a process reference. Three problems,
one fix: **one copy of the weights** (previously one ctx per `open`), **the
lifecycle has an owner** (`bitcask:close/1` does not close the embedder; the
process's `terminate/2` does), and **serialization was required anyway**
(`llama_context` is not thread-safe, and a gen_server's single-process semantics
*are* that constraint).

This also draws the line between the two embedder tiers: the HTTP tier (`openai`
/ `anthropic`) is stateless and wants concurrency — **no process to configure**;
the built-in tier is stateful and must be serialized, so it runs in a process.
Shared logic moved into `bitcask_embedder_util` (openai and anthropic previously
carried verbatim duplicates).

> ⚠️ An embedder that is configured but fails to start (bad GGUF path, pooling
> resolving to NONE, …) fails the whole bitcask application, **deliberately** —
> silently degrading to no embedding capability is only noticed once the search
> results are wrong, by which point the store is dirty. For the same reason
> `bitcask:open/2` no longer swallows an `application:start` failure (it returns
> `{error, {bitcask_app_start_failed, _}}`).

### GPU (NVIDIA CUDA / Vulkan) ✅

The trade-off for a server-side product is **performance first, size is not a
constraint**: CUDA architecture coverage spans Maxwell..Blackwell rather than
narrowing to native, and the CUDA runtime is flattened into `apps/bitcask/priv/` alongside the
package — removing the silent "target is missing libcublas → ggml skips the
backend → degrades to CPU" class of failure.

**Build time probes the SDK, run time probes the GPU** — these happen on
**different machines** (the build box often has no card, the deployment box often
has no SDK), so they are done separately:

- **Build time**: `BITCASK_LLAMA_CUDA` / `BITCASK_LLAMA_VULKAN`, each
  `AUTO|ON|OFF` (default AUTO — compiled in whenever the SDK is detected; both
  can be on). The build-time facts are baked into the `.so` and reported by
  `build_info/0`. ⚠️ Vulkan's AUTO must confirm **all three** of loader /
  `glslc` / SPIRV-Headers before enabling — ggml-vulkan declares both of its
  `find_package` calls `REQUIRED`, so a partial match fails the build outright.
- **Run time**: Erlang decides **by itself** via `backend => auto`
  (CUDA > Vulkan > CPU), taking the first family that actually has a GPU;
  `n_gpu_layers` also defaults to auto. **No per-machine configuration and no
  script** — a deployment box has neither this repository nor cmake.
- `gpu_status/0` reconciles the two: `ok` / `cpu_only_build` (rebuild) /
  `no_gpu_device` (install a driver). Run time alone cannot tell those apart, and
  they need completely different fixes.

> ⚠️ **Picking exactly one family is a correctness requirement, not a policy.**
> With CUDA and Vulkan both compiled in, each enumerates the same physical card
> (one 4090 = `CUDA0` + `Vulkan0`), and `devices=NULL` makes llama split the
> model's layers across what it thinks are two cards — no error, just
> double-booked VRAM and mysterious slowness or OOM.

**Multiple GPUs: one card by default, data parallelism.** llama's `split_mode`
defaults to `LAYER` (split layers across every card). For an embedding model that
is a pessimization: 0.6B of weights fits on one card, so splitting only adds
cross-GPU transfers, and it spends N cards' worth of parallelism on **one serial**
request path (a single `llama_context` serves one forward at a time). Embedding
wants data parallelism — size a pool of embedder processes from
`backend_info/0`'s device list, one bound per card (`gpu_index`), which maps
exactly onto "one handle = one context = serial". Model parallelism
(`split_mode => layer`) is only for a large model that does not fit on one card.

**Multiple GPUs: all layers on one card, N instances (data parallelism).**
`bitcask_embedder_pool` starts N embedder processes from the application env's
`instances => [0,1,2,3]`, one bound per card. llama's `split_mode` defaults to
`LAYER` (split layers across every card), which is a pessimization for embedding
models: 0.6B fits on one card, splitting only adds cross-GPU transfers, and **a
single `llama_context` serves one forward at a time** — after splitting, N cards
are still working on 1 request. Data parallelism is what you want: N requests
genuinely concurrent, and per-card VRAM is still one copy of the weights.

> ⚠️ **No coordinator on the hot path.** The pool is a **supervisor** and
> forwards no `embed`: workers register under stable names (unchanged across
> restarts, so caches stay valid) and callers talk to a worker directly, zero
> hops. Routing through a process that `gen_server:call`s the workers would make
> that process the new serialization point, rendering the N workers pointless.
>
> `instances` takes either an explicit list of cards (or groups) or `auto` (the
> provider probes for cards that are **enumerated and can fit the model**).
> `per_gpu => K` then runs K contexts per card (explicit option; no measured data,
> so never a default).
>
> ⚠️ **The failure policy is deliberately asymmetric**: an explicit list means all
> must start (naming a card is a statement of intent); `auto` is best effort —
> failures are skipped and only zero started is a failure. `status/1` reports
> requested / started / missing, because best effort has to come with saying so.
>
> ⚠️ `auto` does **not guess which cards to take**: visibility is controlled by
> `GGML_CUDA_DEVICES` / `CUDA_VISIBLE_DEVICES` / `GGML_VK_VISIBLE_DEVICES` /
> container passthrough, which is the operator-side standard. With no usable card
> it degenerates to one unbound CPU instance rather than erroring.
>
> ⚠️ **Startup is sequential** (N model loads). Deliberately not parallel or lazy
> — that would let a worker's startup failure bypass the supervisor's start-time
> check, which is exactly what the "configured but failing kills the application"
> policy rests on.

**Three ways out when it does not fit on one card**: partial offload
(`n_gpu_layers => N`, preferred), across cards (`instances => [[0,1]]`,
concurrency traded for capacity), or a smaller quantization. A **coarse
pre-check** before loading returns `{error, {model_too_large, _}}` with those
options when it clearly will not fit — but it is never used to pick
`n_gpu_layers` automatically (guessing low means silently offloading too few
layers). Without it, "does not fit" shows up as llama OOM → fallback → **the
whole model back on CPU**.

**Batch embedding** `embed_batch/2` ✅: the llama backend feeds several sequences
per decode and returns per-item results. It is an optional `bitcask_embedder`
callback, so providers without it fall back to sequential encoding transparently.
With a pool, a batch is split and dispatched concurrently across workers.
⚠️ `n_ctx` must be multiplied by `batch_size` (llama's `n_ctx` is shared across
sequences), or enabling batching silently shrinks each text's usable length N-fold.
The HTTP tier (openai / anthropic) implements native batching too: one request
carries an array, chunked by `max_batch`. ⚠️ Responses are **placed by the `index`
field, not zipped in return order** — zipping by order attaches vectors to the
wrong documents with no error and correct dimensions. The two HTTP providers'
formerly identical request/parse code moved into `bitcask_embedder_util`, with the
parsing exposed as a pure function and 14 network-free unit tests added (it
previously had only a manual, skipped-by-default case).

**Off by default**: measured 7.0x on short texts and 2.9x on medium ones, but the
measurement box had external load which inflates the ratio, and the long-text case
has no trustworthy data — measure on your own hardware before enabling.

The build-time SDK probe `apps/bitcask/scripts/detect-llama-backends.sh`: CMake only says "not
found"; the script says **which package is missing** and prints the build command
pre-filled with whichever switches it detected.

> **The Vulkan build path was exercised for real**: the development box has a
> Vulkan SDK (1.4.309), AUTO detected and compiled it in, and
> `apps/bitcask/priv/libggml-vulkan.so` was produced. Since that machine has no GPU,
> `gpu_status/0` returns `no_gpu_device` rather than `cpu_only_build` — **exactly
> the distinction the build/run-time split exists to make, demonstrated with real
> data**.
>
> ⚠️ **The CUDA compile and any real GPU runtime path remain unexercised** (no
> driver and no toolkit on the development box; the Vulkan backend was only
> compiled, never run against a card). Verified: both AUTO detection branches,
> build-time macro injection and self-report, honest diagnostics when no GPU is
> present, and the validation/error paths for `backend` / `gpu_index` /
> `split_mode`.

### Candidates ⚠️

- **Optional `close/1` callback on `bitcask_embedder`** (gated): would let
  `bitcask:close/1` release a ctx built via the `{Provider, Cfg}` path. Currently
  side-stepped by the process form, and touching the core API has no obvious
  payoff.
- **Trustworthy batch calibration** (gated): the current numbers were taken on a
  box with external load, which inflates the ratio, and the long-text case has no
  conclusion. A re-measure on a quiet machine is needed before recommending a
  default.
- **Real multi-GPU measurement** (gated): the pool mechanism is thoroughly tested
  with the mock provider, but **real GPU behaviour on a multi-card box has never
  been exercised** (no card on the development machine). The `gpu_index` range
  check, the card group's `mp.devices` plumbing and the actual effect of
  `split_mode` have only been verified along the parameter path.
- **ROCm / SYCL backends** (gated): ggml has both, wired the same way as Vulkan.
  Whether to add them depends on whether such cards show up in real deployments.

---

## 5.0.0 shipped

### libbitcask upgrade to v5.0.0 ✅

The submodule advances from v4.1.0 to **v5.0.0** (64-bit timestamp flag-day:
`tstamp` / `expiry_at` widen from u32 to u64 end to end, for Y2038 readiness;
`SOVERSION` 4 → **5**, breaking both the ABI and the **on-disk format**). This
repo aligns to 5.0.0 in lockstep.

The on-disk format turns over wholesale: data record header 23B → 27B, DocValue
v3 → v4, hint `BCH3` → `BCH4`, keydir snapshot BCKS v2 → v3, and `bitcask.meta`
v3 → **v4** (a gate that cleanly refuses old u32-era databases — old bytes are
never silently misread at the new offsets). The library also fixes a u32
wraparound where a huge `expiry_secs` misjudged every key in the database as
expired. NIF adaptation is 2 lines (iterator `tstamp` returns switch to
`enif_make_uint64`); no API change for Erlang callers.

> ⚠️ Migrating existing databases: upstream's unified migration tool
> `bitcask_migrate tstamp64 <src> <dst>` performs a non-destructive offline
> migration (probe the era first with the `detect` subcommand); no re-ingest
> needed.

---

## 4.0.0 shipped

### libbitcask upgrade to v4.0.0 ✅

The submodule advances from v3.1.0 to **v4.0.0** (S32 vector dual-engine +
S29-11-②④ AVX2 int8 kernels + disk-segment UB audit; `SOVERSION` 3 → **4** —
two `bitcask_options_t` layout changes make this an ABI break, while staying
**fully source-compatible**: recompiling the NIF is all it takes). This repo
aligns to 4.0.0 in lockstep.

New `open/2` option `{vector_engine, hnsw | ivfrq | diskann}` (vector dual-engine,
picked once at creation and persisted in `bitcask.meta`), vector-engine tuning
options (`hnsw_m` / `hnsw_ef_construction` / `hnsw_build_nav_int8` /
`vector_rebase_min_docs` / `vector_ivf_nlist` / `vector_ivf_nprobe` /
`vector_diskann_r` / `vector_diskann_l_build`), and
`{auto_checkpoint_min_docs, N}` (bounded crash-recovery replay window). The
library ships with the IVF-RaBitQ-lite engine (100k/384d queries at 36.5µs,
recall loss ≤0.08pt), the DiskANN engine (experimental), AVX2 int8 dot-product
kernels (VNNI512→VNNI256→AVX2 dispatch; full int8 path active on non-VNNI
machines), bounded vector-checkpoint crash recovery (worst case ~4.2M → ≤320K
entries), and HNSW `.qc8` codeword mmap + `clone_live` payload spill. The
`apps/bitcask/examples/` directory gains a Wikipedia search-database example (`wiki_hnsw` /
`wiki_diskann` dual-engine comparison).

> ⚠️ ABI break: soname `libbitcask.so.3` → `libbitcask.so.4`; downstream must
> recompile/relink. No breaking API change for Erlang callers — behavior is
> unchanged when the new options are not passed (vector engine still defaults
> to HNSW).

---

## 3.1.0 shipped

### libbitcask upgrade to v3.1.0 ✅

The submodule advances from v3.0.0 to **v3.1.0** (the S12 whole-library audit
batch; `SOVERSION` stays **3**, ABI unbroken — a backward-compatible feature
addition). This repo aligns to 3.1.0 in lockstep.

New `open/2` option `{max_read_handles, unlimited}` (explicit no-limit),
`{auto_compact_dead_ratio, R}` (index-mode auto compaction inside the reducer
thread, bounding posting-list memory under churn), and error atom `closed`
(calls on an already-closed handle return `{error, closed}`). The library
brings: default read-handle cap (`{max_read_handles, N}` default `0` changes
from "unlimited" to auto-derived from `RLIMIT_NOFILE`), `bitcask.meta` v2 → v3
with CRC32, field.schema FSCH v1 header + CRC, C API batch search ×3 +
`parallel_scan` + `BITCASK_ERR_CLOSED`, and a `-Werror` library-build guard.

> ⚠️ On-disk format is forward-incompatible: `bitcask.meta` bumps to v3 (adds
> CRC32). Databases written by this version cannot be opened by the old 3.0.0;
> backward-compatible — this version reads old databases (v2 meta compat-read,
> legacy field.schema auto-upgraded to FSCH v1). Upgrade one-way only.

---

## 3.0.0 shipped

### libbitcask upgrade to v3.0.0 ✅

The submodule advances from v1.1.0 to **v3.0.0** (libbitcask unifies its three version
numbers: CHANGELOG = library `VERSION` = C API = `3.0.0`, `SOVERSION` 1 → 3); this repo
aligns to 3.0.0 in lockstep. The v1.2.0 engine capabilities it brings are especially
relevant to graph workloads: a **thread-safe `Cask` handle** (one handle shared across
actors: internally serialized writes, concurrent reads/search, fail-fast `close()`),
**`parallel_scan`** full-table parallel scan (analytics / export / reindex — a fit for
parallel whole-graph loading), batch retrieval, and the async-index MapReduce pipeline;
on-disk meta bumped to v2.

Consumer-side adaptation (breaking): **the runtime `bitcask:set_synonym_map/2` is
removed**; the synonym dictionary becomes the open-time immutable `open/2` option
`{synonym_file, Path}` (mirrors libbitcask `CaskOptions::synonym_map`: loaded once at
open, immutable thereafter → naturally concurrency-safe for queries). The NIF is
recompiled/relinked (ABI `SOVERSION` 1 → 3).

> ⚠️ ABI break: soname `libbitcask.so.1` → `libbitcask.so.3`; downstream must
> recompile/relink. On-disk: KV data/hint (meta v2) compatible; swapping synonym
> dictionaries at runtime now requires reopening the database.

---

## 2.2.0 plan

### libcask standalone extraction ✅

> Feasibility assessment: [`doc/libcask-extraction-zh.md`](doc/libcask-extraction-zh.md)

Extract the C++ non-NIF core (`apps/bitcask/cpp/src/` + `apps/bitcask/cpp/include/`, 24 source files + 45 headers)
into a standalone `libcask.so` / `libcask.a`; the Erlang project retains only the NIF
glue layer (`apps/bitcask/cpp/nif/`) and depends on the library.

The architecture is already separation-ready:
- Zero `erl_nif.h` dependency and zero `enif_*` calls in the C++ core
- Build system already modularized (11 static libraries; `apps/bitcask/cpp/CMakeLists.txt` supports
  standalone builds)
- Coupling is one-directional and paper-thin (NIF → C++, no reverse calls; the sole
  bridge is `CaskHandle { unique_ptr<Cask> }`)

**Path A (C++ API direct, recommended)**: export C++ classes, NIF layer includes
directly, minimal changes, preserves LTO.
**Path B (C API wrapper)**: additional `extern "C"` wrapper, stable ABI, enables
cross-language bindings (Python/Rust).

### V7+ vector optimization ⚠️

> Industry analysis: [`doc/vector-ondisk-quant-design-zh.md`](doc/vector-ondisk-quant-design-zh.md) §9-11

- **DiskANN-style large-scale architecture**: V3.5 BCVS snapshot already delivers 46×
  load speedup; 100M+ scale needs DiskANN-style "external graph + PQ coarse filter +
  SSD rerank" layered architecture.
- **Product Quantization (PQ)**: offline training pipeline is a separate project;
  V6.4.1 left a seam.
- **Vamana / robust prune**: DiskANN graph-build algorithm (α parameter + robust prune)
  research reserve; disk-friendliness analysis in §11.
- **HNSW external-memory mmap**: 100M+ scale is a different class of design (paged graph
  mmap + SSD-friendly layout).

---

## 2.1.1 shipped

Three optimizations targeting the **vector-DB memory / disk walls** and the **read path**.

### P5 — HNSW int8-only memory mode ✅

> Design: [`doc/hnsw-int8-only-design-zh.md`](doc/hnsw-int8-only-design-zh.md)

**Problem**: in dot mode the HNSW keeps both f32 `vecs` and int8 `qcodes` resident
(int8 is for VNNI speed, costing +25% memory); P3's on-disk int8 only saves disk,
not memory — and memory is the real wall for a vector DB.

**Approach**: drop the resident f32, run graph traversal *and* rerank at int8
(query also quantized, VNNI int8×int8), opt-in `{vector_inmem_int8, true}`;
composes with P3 on-disk int8 (save both disk and memory).

**Measured** (synthetic clusters, dim=2560, `hnsw_test::Int8OnlyMemoryAndRecall`):
vector memory **−80% (~5×)**, 1M vectors 12.81 GB → 2.57 GB; cost **recall@10 ≈ −3%**
(1.0 → 0.9675).

**Sub-tasks**: P5a config + drop `vecs` from NodeChunk; P5b open/meta wiring +
reopen-consistency check; P5c real-corpus recall gate to set the default.
**Red line**: default stays f32+int8 (recall first); int8-only is an opt-in for
memory-constrained / large-scale deployments.

### P6 — sealed-file mmap read path ✅

> Design: [`doc/sealed-mmap-read-design-zh.md`](doc/sealed-mmap-read-design-zh.md)

**Goal**: mmap **sealed (immutable)** data files for reads — **zero-copy, no pread
syscall**, backed directly by the OS page cache, **no double-caching**. The **active
file always stays pread** (append-growth is mmap-hostile: fixed map length,
SIGBUS-past-EOF, remap address churn).

**Sub-tasks**:
- **P6a** `DataFile` sealed mmap mode: mmap the whole file on first read of a sealed
  file, `read` returns a span into the mapping; active / over-limit fall back to pread;
  close the fd after mmap (also relieves the read_files_ fd accumulation vs ulimit).
- **P6b lifetime across merge (the crux)**: on unlink, **do not munmap immediately** —
  defer munmap to refcount drop via `shared_ptr<DataFile>` (in-flight readers keep it
  alive; on Linux an unlinked-but-mapped file is still readable); re-mmap merge outputs
  / freshly-sealed (rolled) files lazily on the next `read_file`.
- **P6c** `GetResultView` holds the mapping ref + `mmap_limit` (file count / bytes) +
  pread fallback + disable on 32-bit.

**Model**: LevelDB SSTable — immutable files + refcounted deferred deletion + mmap
limit + pread fallback. **Invariant**: only sealed files are mmap'd (merge only
unlinks, never truncates in place → no SIGBUS-on-truncate).

### P7 — derived-value compute cache (on top of mmap) ⚠️ candidate

> Design: [`doc/derived-compute-cache-design-zh.md`](doc/derived-compute-cache-design-zh.md)

**Positioning**: with mmap, an LRU's role **changes** — it caches **derived / decoded
results that cost real CPU to recompute**, **not raw bytes** (mmap + page cache already
optimal; caching raw bytes double-caches and competes with the kernel for RAM). It
saves recompute, not I/O (same split as LevelDB: mmap fetches bytes, block LRU caches
decompressed blocks). Plain KV value decode is ~free → **not cached**.

**Rules**: key by **logical id (key/ord)** (content stable across merge); store owned
`shared_ptr<const Derived>` (**never an mmap span** → decoupled from munmap/merge, no
UAF); byte budget + shared_mutex; invalidate by key on put/delete, no invalidation on
merge.
**First targets**: ① highlight NFKC + tokenize offsets (currently recomputed per
highlight); ② int8→f32 dequantized vectors.
**Gate**: only when derive cost ≫ mmap access. **Depends on P6**.

### P8 — HNSW merge-rebuild threshold gating ✅

> Design: [`doc/hnsw-merge-gate-design-zh.md`](doc/hnsw-merge-gate-design-zh.md)

Merge currently **rebuilds the whole HNSW graph unconditionally** (re-inserts every live
vector); but queries already filter dead nodes via `is_live` → the rebuild is **pure
physical compaction, not needed for correctness**. Gate it on the **dead-node ratio**:
skip rebuild below a threshold, full rebuild at/above. **Same pattern as P2** (BM25 no
re-tokenize) — saves the main CPU cost of a vector-mode merge.

### P9 — read_files_ fd-budget LRU ✅

> Design: [`doc/read-handle-lru-design-zh.md`](doc/read-handle-lru-design-zh.md)

`read_files_` (read-only file handles) keeps one fd resident per file with **no eviction**
→ large stores hit the ulimit. Evict read handles by LRU / count cap (complements P6's
"close fd after mmap").

### P10 — search_hybrid two-leg parallelism ✅

> Design: [`doc/hybrid-parallel-design-zh.md`](doc/hybrid-parallel-design-zh.md)

`search_text` → `search_vector` currently run **serially** before RRF fusion; the two legs
are independent → run them on a thread pool in **parallel**, ~halving hybrid query latency
(mind filter / cache sharing concurrency).

### P11 — merge I/O sequential tuning ✅

> Design: [`doc/merge-io-tuning-design-zh.md`](doc/merge-io-tuning-design-zh.md)

Merge reads old files / writes new files sequentially with no readahead hint. Add
`posix_fadvise(SEQUENTIAL/WILLNEED)` + larger buffers to cut merge IO stalls (low cost).

### P12 — meta_blobs_ on-demand / bounded ⚠️ candidate

> Design: [`doc/meta-blob-residency-design-zh.md`](doc/meta-blob-residency-design-zh.md)

`Index::meta_blobs_` keeps every ord's meta blob **fully resident** (for filter eval);
could switch to a bounded LRU or on-demand disk read. **But filter is on the hot search
path, so on-demand reads would slow it → needs a gate**, hence candidate.

### P13 — on-open on-demand background merge (small-file consolidation) ✅

> Design: [`doc/open-merge-design-zh.md`](doc/open-merge-design-zh.md)

**Root cause**: every read_write session's first write creates a **new** active file
(file_id is monotonic, never reused, never reopens an old file for append — by design);
many "open-write-close" cycles accumulate many small files.
**Correction**: consolidation does **not** speed individual gets (keydir is O(1)); the real
wins are **open cost / fd / mmap-friendliness / dead-space reclaim**.
**Plan A (committed)**: after open (read_write), gate on `needs_merge` (reuse
`small_file_threshold` etc.) and trigger merge **in the background** (merge_worker / dirty
scheduler, **never blocking open**), collapsing to a few sealed files + a fresh active.
Reuses the whole existing merge stack — mostly trigger wiring + a
`{merge_on_open, off|background}` option. **Rejected**: unconditional/synchronous
merge-on-open (O(data) startup, defeats snapshot fast-open).
**Plan B (candidate)**: reopen the last non-full sealed file to append — stops small files
at the source, but needs un-sealing, breaks the sealed-immutable invariant (conflicts with
P6), and is invasive; candidate only.

---

## Shipped (2.1.0, persistence optimizations P1–P4)

- **P1** hint write buffering (halves write-path syscalls)
- **P2** merge without re-tokenization (compact instead of rebuild_index)
- **P3** on-disk int8 vector quantization (opt-in `{vector_quantized}`, ~4× disk)
- **P4** single-writer group commit (`{sync_strategy, {puts, N}}`)

See [`CHANGELOG_EN.md`](CHANGELOG_EN.md).
