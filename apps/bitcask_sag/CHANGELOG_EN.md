# bitcask_sag changelog (English)

中文版见 [`CHANGELOG.md`](CHANGELOG.md). Versions follow bitcask at the repository root.

## [16.1.2] — 2026-12-16

No changes in this application; the version follows `bitcask` 16.1.2 (libbitcask bumped to 15.1.2). Details in the root `CHANGELOG_EN.md`.

## [16.1.1] — 2026-12-16

No changes in this application; the version follows `bitcask` 16.1.1 (libbitcask bumped to 15.1.1). Details in the root `CHANGELOG_EN.md`.

## [16.1.0] — 2026-12-15

No changes in this application; the version follows `bitcask` 16.1.0 (libbitcask bumped to 15.1.0). Details in the root `CHANGELOG_EN.md`.

## [16.0.0] — 2026-12-14

No changes in this application; the version follows `bitcask` 16.0.0 (vector generation split into `bitcask_vector`, llama.cpp bumped to v1.1.1). Details in the root `CHANGELOG_EN.md`.

## [15.2.0] — 2026-12-02

Released with `bitcask` 15.2.0 (TASK M36): the paper preset runs all rounds with a real judge; evaluation gains a System One judge.
⚠ Behaviour change: the paper preset no longer has a time limit by default.

### Added

- An evaluation-only System One judge `test/bitcask_sag_systemone_judge.erl` (not shipped; the TypeSafe System One protocol spoken by local
  Laya and cloud decision models): request fields and key order follow the Jev requests recorded by the paper's reference implementation
  (checked by a test; key order matters — Laya builds its prompt in the received JSON key order); context units are fetched by
  `context_ids` to split titles, and the final round carries tentative scores and their note; `context => none | N`, `context_chars`,
  `passage_chars` clip for short-window models. `scripts/musique_eval.escript` gains `--judge s1` with `--s1-url` / `--s1-model` /
  `--s1-key-env` / `--s1-context` / `--s1-batch` etc., `--budget-ms` (default no limit) and `--max-judgments`.

### Changed

- The paper preset `paper_defaults/0` now defaults the wall-clock budget `budget_ms` to `infinity` instead of 20000 (the paper has no time
  budget; a real judge takes tens of seconds to minutes per question, so 20 s cut the paper preset off after round 1 with no multi-hop
  expansion); the tool preset `tool_defaults/0` defaults to 60000 (tool calls from an agent need a limit). The compact preset stays at
  20000. `budget_ms` is still a per-call option and can be overridden on every call; `infinity` is now accepted.

## [15.1.0] — 2026-12-02

Released with `bitcask` 15.1.0 (TASK M34, M35): the BM25 initial retrieval now matches the paper. ⚠ Behaviour change: the bitcask
backend's `field_scoring` defaults to `bm25f`, so the ranking of any-term searches changes.

### Added

- English segmenter profile (close to FTS5 unicode61): `stop_words => dict | english | none` (default `dict` unchanged; `english` = the
  built-in short list of English function words, `bitcask_sag_segment:english_stop_words/0`, replacing the jieba stop list, whose English
  part includes content words such as first / name / major) and `fold => true` (strip diacritics on both index and query side). The
  fingerprint of the defaults is unchanged. On MuSiQue the BM25F initial retrieval goes from R@10 52.83 to **55.20** (paper BM25 54.50).
- The evaluation scripts `musique_eval` / `scale_bench` use the English profile for the paper-style backend
  (`stop_words => english, fold => true, latin => keep_connected`).

### Changed

- `title_phrases/2` (bitcask and memory backends) falls back to accent-folded comparison when the normalised title does not match, so name
  repair rule 2 still recognises titles from the accent-free bridge terms of a `fold => true` segmenter.
- bitcask backend: the `field_scoring` default changes from `per_field` to `bm25f`: any-term field search (initial retrieval, the
  bag-of-words lane of `related`) uses `bitcask:search_fields_bm25f` by default, so boosting the title is no longer amplified; pass
  `field_scoring => per_field` for the 15.0.0 ranking. The boolean `must` lane is unaffected. MuSiQue (BM25 initial retrieval) R@10: the
  paper-style backend stays at 52.83 (the evaluation script already set `bm25f` explicitly); the compact-style backend goes 47.25 → 47.56
  (AE@10 11.90 → 13.10, R@1 24.43 → 22.77), see `doc/sag-en.md` §9.

## [15.0.0] — 2026-12-02

First release of this application, shipped with `bitcask` 15.0.0 (the planned 13.3.0 / 14.0.0 were never shipped; their changes are part of this release). Versions follow bitcask at the repository root.

### Added
- New application `bitcask_sag` (TASK S1): the Erlang version of the SAG retrieval family, ported from Keelson's `clj-sag` /
  `clj-sag-bitcask`. Capabilities only — no agent, no model.
  - Pipeline `bitcask_sag:run/3` (judge-driven multi-hop retrieval: BM25 recall → judge → seeds → bridge-term and graph-lane expansion →
    second judging round with shared context → merge; budget, degradation, version checks) and the fast tier `bitcask_sag:related/3`.
  - Judge interface and combinators `bitcask_sag_judge` (cache, batching with split-in-half retries, first available, log-odds conversion).
  - Graph lanes `bitcask_sag_lanes` (one-hop edges, co-occurrence, shared tags), fusion `bitcask_sag_fuse`, bridge terms
    `bitcask_sag_terms`, query terms `bitcask_sag_query`.
  - jieba-dictionary segmenter `bitcask_sag_segment` (whole-name recognition; bitcask's bundled dictionary by default) and Aho–Corasick
    `bitcask_sag_aho`.
  - Storage protocol `bitcask_sag_corpus` (a behaviour), the bitcask backend `bitcask_sag_bitcask` (`open/2` with its own directory and
    real df; `attach/1` read-only over the host's existing store) and the in-memory reference backend `bitcask_sag_memory`.
- bitcask backend option `field_scoring => per_field | bm25f` (libbitcask 15.0.0, TASK M33): `bm25f` runs any-term field search through
  `bitcask:search_fields_bm25f` (BM25F: field term frequencies combined first, one saturation); the default `per_field` is unchanged;
  `attach/1` takes it too. The evaluation scripts' paper-style backend now uses `bm25f`: MuSiQue BM25 R@10 49.53 → 52.83.
- **Paper-aligned multi-round retrieval** (TASK S2-1–S2-4, design `doc/sag2-paper-design-zh.md`): `bitcask_sag:paper_defaults/0` (the
  paper's Table 10: H = 2 expansion rounds, each round rejudging "protected + accumulated seeds + new candidates" with shared context, round H
  being the final round — at most 20 new passages topped up from the previous ranking, with tentative scores), `tool_defaults/0`,
  `compact_defaults/0` (= `defaults/0`, unchanged behaviour), `paper_criterion/1` (the paper's criterion / Chinese); new options `hops` /
  `rescore` / `context_mode` / `final` / `final_new_cap` / `final_context` / `tie_break` / `max_judgments`; optional judge request keys `round`
  / `context_ids` / `prior_scores` / `criteria` / `context_note`; `bitcask_sag_judge:with_concurrency/2`. The multi-round semantics are checked
  round by round against the SAG-Wiki oracle fixture (the paper authors' reference implementation).
- **Paper-style terms and names** (TASK S2-5–S2-8):
  - Segmenter `mode => search` (jieba search mode, token for token the same as bitcask's `jieba` analyzer), `latin => keep_connected`
    (`half-ounce`, `A.H.G.`, `C++`); `with_names/2`, `without_names/1`, `fingerprint/1`.
  - bitcask backend `name_mode => phrase` (multi-word names match as phrases, df is the phrase hit count, `phrase_df_cap`), `df_field => body`,
    a title table with `name_aliases/2` / `title_phrases/2` (capabilities `titles` / `phrase_names`), `allow_segmenter_change`; `attach/1`
    takes `title_aliases` / `title_phrase`. The memory backend supports `name_mode` / `df_field` / titles too. The storage protocol gains the
    optional callbacks `name_aliases/2` and `title_phrases/2`.
  - Pipeline `name_repair` (accent aliases, longest title sub-phrase; on in the paper preset) and `search_concurrency` (concurrent per-term
    searches, 8 in the paper preset).
- **Chunking and evaluation** (TASK S2-9): `bitcask_sag_chunk` (about 1,000 characters, at most 1,200, consecutive units overlapping by a full
  sentence; `units/4` returns units directly), `bitcask_sag_terms:sentence_spans/1`; evaluation (not shipped): `test/bitcask_sag_eval.erl`
  (the paper's R@k / AE@k + MRR, judgments; runner, markdown report, `.eterm` archive, deterministic sampling) and the scripts
  `scripts/musique_eval.escript` (the paper's MuSiQue setting) and `scripts/scale_bench.escript` (scale and cost).

### Changed
- bitcask backend layout `erl-1` → `erl-2`: the directory records the segmenter fingerprint (excluding the name list) and `name_mode`; a
  mismatch gives `{error, {segmenter_mismatch, Stored, Given}}`; an `erl-1` directory gets its title table built once on open. The
  capabilities now include `titles`.
- Multi-round engine: a round that found bridge terms but no new candidates is now recorded in the trace (empty candidates, nothing judged),
  as in the reference implementation.

