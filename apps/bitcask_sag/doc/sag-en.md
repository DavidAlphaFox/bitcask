# bitcask_sag guide

中文：[`sag-zh.md`](sag-zh.md)

`bitcask_sag` is the Erlang version of the SAG retrieval family: **judge-driven multi-hop retrieval (SAG2)** plus **graph expansion
over author-written structure**. It is ported from Keelson's `clj-sag` (algorithm core) and `clj-sag-bitcask` (bitcask backend); the
design is Keelson's `designs/sag-retrieval.md`.

This application provides **capabilities only**: the retrieval pipeline, bridge terms, graph lanes, the judge interface and combinators,
the storage protocol and two backends. It ships **no agent and no model** — the judge (a reranker, a small model, a remote service) is a
map the host writes and passes in. A future Erlang agent calls these functions directly.

---

## 1. What SAG2 does

Indexing is plain BM25 with zero model calls; models are only called at query time:

1. BM25 recalls a pool;
2. the judge scores each candidate on "does this passage provide a fact **required** to answer the question" (scores are log-odds;
   > 0 means "looks like required evidence");
3. **bridge terms** are taken from the accepted seeds (rare terms that appear in the seeds, not in the question, and in the same sentence
   as question terms);
4. each bridge term is searched **on its own** and the lists are interleaved by rank; the author's graph (relation edges, co-occurrence,
   shared tags) is another expansion source;
5. the expanded candidates are judged again with the accepted evidence as shared context;
6. results are merged.

Most of the gain comes from steps 3–4: a second hop that shares no words with the question is out of reach for BM25 recall, but bridge
terms and graph lanes reach it.

---

## 2. Quick start

```erlang
{ok, _} = application:ensure_all_started(bitcask_sag),

%% The segmenter used for writes and for queries must be the same one. Names are recognised whole.
Seg = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:dict(),          % the jieba dictionary bundled with bitcask
                                      names => [<<"Lin Zhou">>, <<"Old Chen">>]}),

{ok, C} = bitcask_sag_bitcask:open("/data/sag", #{segmenter => Seg}),

%% Writes replace a whole doc; an unchanged DocHash is a no-op (returns false)
true = bitcask_sag_corpus:put_units(C, <<"ch1">>,
         [#{id => <<"ch1#0">>, title => <<"Chapter 1">>, body => <<"Lin Zhou became Old Chen's student...">>}], <<"h1">>),
true = bitcask_sag_corpus:put_edges(C, [{<<"ch1#0">>, <<"MENTIONS">>, <<"ch2#3">>, #{who => <<"Old Chen">>}}]),

%% The judge (host-implemented): scores are log-odds
Judge = #{name => <<"my-reranker">>,
          score => fun(#{question := Q, context := Ctx, criterion := Crit}, Texts) -> my_model:logits(Q, Ctx, Crit, Texts) end},

{ok, #{hits := Hits, trace := Trace}} =
    bitcask_sag:run(C, <<"Who did Lin Zhou's teacher become sworn brothers with?">>,
                    #{segmenter => Seg,
                      judge => bitcask_sag_judge:with_cache(Judge),
                      lanes => [bitcask_sag_lanes:edge_lane(#{graph => C, etypes => [<<"MENTIONS">>],
                                                              via => <<"lane:mention">>})]}),

%% Fast tier: no judging, no search, graph lanes only
Related = bitcask_sag:related(C, [<<"ch1#0">>], #{lanes => [...], max => 4}),

ok = bitcask_sag_bitcask:close(C).
```

Each hit: `#{id, doc, score, via, why, judged, hop, unit}` (plus `previous_score` after a final pass).

- `via`: `<<"pool">>` (recall) / `<<"term">>` (bridge term) / the lane's own (e.g. `<<"lane:mention">>`);
- `why`: the bridge term, or the lane's sentence (e.g. `<<"ch1#0 —MENTIONS→ ch2#3">>`); `undefined` when there is none;
- `judged`: `true` when judged, and then `score` is a logit; unjudged scores are BM25 or graph scores and are not comparable to logits;
- `unit`: the unit returned by the backend's `fetch`.

`trace`: `#{scorer, judged (number of judgements), pool, seeds, terms (bridge-term details), lanes, expanded, cut (budget cut),
error (why expansion failed), restarts, ms, version}`.

---

## 3. Modules

| Module | Contents |
|---|---|
| `bitcask_sag` | facade: `run/3`, `related/3`, `defaults/0` |
| `bitcask_sag_pipeline` | the pipeline (options and flow in the module header) |
| `bitcask_sag_corpus` | storage protocol: behaviour + dispatch; a backend handle is `{Module, State}` |
| `bitcask_sag_bitcask` | bitcask backend: `open/1,2` (own directory), `attach/1` (read-only over the host's existing store), `close/1` |
| `bitcask_sag_memory` | in-memory reference backend (for tests; a gen_server) |
| `bitcask_sag_query` | question ⇒ query terms (NFKC → lowercase → segment → drop stop words → dedupe, at most 80) |
| `bitcask_sag_terms` | bridge-term formula, sentence splitting, Latin name detection |
| `bitcask_sag_lanes` | graph lanes: `edge_lane/1`, `co_lane/1`, `shared_lane/1`; merging `run_lanes/3`, `top/2` |
| `bitcask_sag_fuse` | `rrf/1,2`, `round_robin/1`, `distinct_by/2` |
| `bitcask_sag_judge` | judge interface and combinators: `safe_score/3`, `with_cache/1,2`, `with_batching/1,2`, `first_available/1`, `prob_to_logit/1` |
| `bitcask_sag_cache` | LRU for the judge cache (ETS) |
| `bitcask_sag_segment` | minimal jieba segmenter (dictionary DAG + max probability, no HMM) + name list; dictionaries cached per directory in `persistent_term` |
| `bitcask_sag_aho` | Aho–Corasick multi-pattern matching (for the name list) |
| `bitcask_sag_chunk` | chunking helper: long text ⇒ units of about 1,000 characters overlapping by a full sentence (§9) |

---

## 4. Pipeline options (`bitcask_sag:defaults/0`)

The budget is sized for CPU judges (both host applications converged on these numbers); hosts with a GPU or remote judge can raise it.

| Option | Default | Meaning |
|---|---|---|
| `k` | 10 | number of results |
| `pool` | 30 | recall pool size |
| `protect` | 5 | protected head of the pool: always judged in round 1, always first when nothing is judged |
| `judge1` / `judge2` | 6 / 4 | judged in round 1 / round 2 (at most 10 judgements) |
| `seeds` | 3 | number of seeds |
| `accept_floor` | 0.0 | seed threshold (logit); `undefined` = rank only |
| `terms` / `per_term` | 10 / 3 | bridge terms / hits per term; `terms => 0` disables bridge terms |
| `lane_max` | 6 | at most this many graph-lane hits |
| `expand` | `structure` | `structure` (graph lanes first, bridge terms fill up) / `interleave` (round-robin with bridge-term lists) / `terms_only` |
| `context` / `context_chars` | 3 / 60 | accepted evidence passed to round 2, and its truncation |
| `judge_chars` / `question_chars` / `seed_chars` | 300 / 200 / 3000 | truncation of judged text / question / seed body (code points) |
| `budget_ms` | 20000 | per-question wall-clock budget (ms or `infinity`): over budget after round 1 ⇒ skip expansion, return the current ranking (`trace.cut`). The paper preset defaults to `infinity`, the tool preset to 60000; any call may pass its own |
| `final_pass` | `false` | re-judge round-1 candidates with round-2 evidence |
| `per_doc` | `undefined` | at most this many hits per doc |
| `on_stale` | `restart` | version changed mid-search: `restart` (run once more, at most once) / `abort` (return `{error, {stale, From, To}}`) |
| `ctx_mode` | `normalized` | bridge-term context score: `normalized` (divided by the question's idf sum) / `sum` (SAG-Wiki as is) |
| `dict_min_idf` | 7.5 | idf floor for bridge terms when the backend has no real df (dictionary-approximated idf) |
| `criterion` | "does this passage itself provide a fact required to answer…" (Chinese) | judging criterion, host-replaceable |
| `segmenter` | `undefined` | segmenter; without it there are no query terms or bridge terms, only `pool_fn` and graph lanes |
| `judge` | `undefined` | judge; without it nothing is judged |
| `lanes` | `[]` | graph lanes |
| `pool_fn` | `undefined` | `fun(Ctx, N) -> [hit]` replacing the default recall (e.g. exact / BM25 / semantic → `bitcask_sag_fuse:rrf/1`) |
| `text_of` | title + heading + body | `fun(Unit) -> text to judge` |
| `exclude` / `filter` | `[]` / `undefined` | unit ids to exclude; meta filter passed to the backend (as `bitcask:search_text/4`) |

**Degradation**: a failing judge or a wrong count ⇒ that round counts as unjudged; a failing expansion ⇒ the round-1 ranking is returned
(`trace.error`); a failing lane ⇒ treated as empty. Retrieval never fails as a whole. **Cancellation**: end the process running the search.

---

### 4.1 Paper preset (multi-round, S2)

`bitcask_sag:paper_defaults/0` gives the parameters of the paper's Table 10 (pool 100, 100 new candidates per round, 10 seeds, 20 bridge terms,
5 protected, 2 expansion rounds, 100 results) and runs the **multi-round engine**:

- Expansion round r: the first 10 not-yet-expanded passages of the current ranking become seeds; bridge terms are extracted and new candidates
  interleaved by rank; "protected + accumulated seeds + new candidates" are judged together, with context = accumulated seeds + the first 10 new
  candidates (including unjudged ones).
- Round H is the final round: at most 20 never-judged passages are admitted, topped up from the previous ranking, with context = the previous
  top 10 plus tentative scores (`prior_scores` in the request).
- It stops when there are no seeds, no bridge terms or no candidates; ties break by first-retrieval rank.
- The criterion is the paper's wording (`bitcask_sag:paper_criterion(en)`, Chinese `zh`); requests also carry `criteria` (true / false
  descriptions), `context_note`, `round` and `context_ids`.
- About 331 judgments per question — needs a GPU or remote judge; cap with `max_judgments`. The wall-clock budget `budget_ms` defaults to
  no limit (as in the paper; 60 s for the tool preset). `tool_defaults/0` = paper preset + one round,
  20 results (how the paper's agentic variant calls SAG2).
- The new options (`hops` / `rescore` / `context_mode` / `final` / `final_new_cap` / `final_context` / `tie_break` / `max_judgments`) can also be
  switched on individually on top of the compact preset; any non-default value selects the multi-round engine. Details in
  `sag2-paper-design-zh.md` §3.
- `search_concurrency` (paper 8, compact 1): one search per bridge term, run concurrently; results equal the sequential run.
- `name_repair` (paper `true`, compact `false`): when the backend has the `titles` capability, two kinds of names are repaired (paper
  appendix D) — ① a multi-word name with no literal hits whose accent-folded form equals a title that has hits (`Rene Descartes` ⇒
  `René Descartes`) takes the title's idf and the bridge term is rewritten to the title (the original stays in `raw`); names in the
  question are added to the initial query the same way; ② a multi-word bridge term with no hits among unvisited units falls back to its
  longest sub-phrase that is a unit title and has new hits (the hits' `why` is that sub-phrase).
- The matching paper-style backend: `bitcask_sag_bitcask:open(Dir, #{name_mode => phrase, df_field => body, field_scoring => bm25f,
  segmenter => S})` (§6.1), for English corpora with `S = bitcask_sag_segment:segmenter(#{stop_words => english, fold => true,
  latin => keep_connected})` (§8, English profile). With a `phrase_names` backend the pipeline's question terms don't merge multi-word names (their words
  become question terms) and bridge-term segmentation also recognises capitalised names in the seed text and the question.

## 5. Judges

```erlang
#{name => binary(),
  score => fun((Req, Texts) -> [Logit]),     % Req = #{question, context => [evidence summaries], criterion}
  available => fun(() -> boolean())}          % optional; missing = available
```

- Scores are always log-odds. Models that return probabilities convert with `bitcask_sag_judge:prob_to_logit/1` (p clamped to
  [1e-6, 1 − 1e-6]).
- `with_cache/1,2`: caches logits by (judge name, criterion, question, context, candidate text) in an LRU (default 4096). The ETS tables
  belong to the process that calls `with_cache`; create it in a long-lived process to share it.
- `with_batching/1,2`: batches by count (default 64) and estimated tokens (default 32000); when `score` raises `batch_too_large` (or
  `{batch_too_large, _}`, as throw / error / exit) the batch is split in half and resent.
- `with_concurrency/2` (or `concurrency` in `with_batching`): batches are sent concurrently and the results stitched back in order (the paper
  uses 10 concurrent requests).
- `first_available/1`: the first available judge in order — the host's model switch is this list.

---

## 6. Storage backends

### 6.1 `bitcask_sag_bitcask:open/2`

One directory, two stores: `sag.idx` (search store, whitespace analyzer) + `sag.graph` (plain KV: graph layer, registry, title table,
version). Capabilities `[df, fields, titles]` (plus `phrase_names` with `name_mode => phrase`): df / N come from the search store itself
(`bitcask:term_stats/3`), bit-for-bit the numbers BM25 uses.

| Option | Default | Meaning |
|---|---|---|
| `segmenter` | dictionary-less segmenter | ⚠ must be the one given to `run/3`; rewrite affected docs when the name list changes |
| `store_body` | `true` | `false` ⇒ bodies are indexed but not stored; `fetch` gets the body from `text_fn` |
| `text_fn` | `undefined` | `fun(Unit without body) -> Body \| undefined`; `undefined` ⇒ treat the unit as missing (e.g. hash mismatch) |
| `batch_vids` | 65536 | vertex cap per edge-write batch |
| `vid_fn` | first 63 bits of SHA-256 | vertex id ⇒ vid; keep it the same for a directory |
| `name_mode` | `token` | `phrase` (paper style) ⇒ the words of multi-word names are indexed separately; at query time a multi-word name matches as a phrase (consecutive positions) and its df is the phrase hit count; CJK names stay whole tokens on both sides |
| `phrase_df_cap` | 10000 | count phrase df up to this many units (the cap is used when reached) |
| `df_field` | `default` | `body` ⇒ `term_stats` df counts the body only (paper style); N is still the unit count |
| `field_scoring` | `bm25f` | how any-term field search combines fields: `bm25f` = `bitcask:search_fields_bm25f` (libbitcask 15.0.0: field term frequencies combined first, one saturation; paper / FTS5 style; the default after 15.0.0); `per_field` = `bitcask:search_fields` (each field scored with its own BM25, weighted sum — boosting the title over-weights it; the 15.0.0 default). `attach/1` takes it too |
| `allow_segmenter_change` | `false` | the directory records the segmenter fingerprint (mode / latin / stop words / dictionary, not the name list) and `name_mode`; a mismatch gives `{error, {segmenter_mismatch, Stored, Given}}`; `true` ⇒ overwrite the record (rebuilding is up to the host) |

- The store holds segmenter tokens in an encoded form (a-z, 0-9 and CJK unified ideographs as is, everything else `_xxxx`), so index terms
  == segmenter terms == the terms `term_stats` looks up. The encoding matches Keelson's.
- Writing a doc takes three steps, each an atomic batch; after a crash in between, the registry still holds the old hash, and the host
  rewriting the doc (compare `doc_hash`) cleans up without orphans.
- After deletes / overwrites df / N converge per segment: a write that removed something triggers a `checkpoint`, so removals in the
  building segment and fully dead segments are exact immediately; removals in an older sealed segment that is less than half dead are
  overestimated until the segment merge (search results are unaffected).
- The boolean search behind each bridge-term list (`(+t any…)`) is scored like `search_text` (since libbitcask 14.0.0; 13.2.0 scored
  with each building segment's own statistics before a seal, so the order inside a list could be off).
- `open/2` starts a server process that owns both stores and links to the caller: writes are serialised there, reads run in the caller.
  The caller exiting closes the stores.
- Units, registry entries and edge properties are stored with `term_to_binary`, so directories are not interchangeable with Keelson's
  (EDN); the layout version `sag/schema` is `erl-2`, an unknown one gives `{error, {schema_mismatch, Have}}`. An `erl-1` directory is
  upgraded once on open: the registry is scanned to build the title table and the segmenter record is written (one atomic batch).
- Title table: `tt/<normalised title>` → unit count, `ta/<accent fold>` → unit count per spelling, maintained in the same batch as the
  third step of every doc write / removal; `name_aliases/2` and `title_phrases/2` are point lookups.

### 6.2 `bitcask_sag_bitcask:attach/1`

Read-only over the host's **existing** search store (+ optional graph store), for "swap the algorithm, don't move the data".

| Option | Default | Meaning |
|---|---|---|
| `index` | required | the host's search store handle |
| `prefix` | `<<>>` | unit key prefix; other keys are skipped |
| `fields` | `#{body => <<>>}` | protocol field ⇒ store field name (`<<>>` = the body text) |
| `weights` | title 2 / heading 2 / body 1 | field weights |
| `unit_of` | fields per `fields`, `doc` / `hash` from meta | `fun(Id, result of bitcask:get_doc/2) -> Unit \| undefined` |
| `doc_of` | the `doc` of `unit_of` | `fun(Id) -> doc` |
| `version_fn` | always 0 | the host's version; give it if the host changes the store |
| `graph` / `vid_fn` / `id_of` | no graph | the host's graph store, vid scheme, and "vertex ⇒ original id" |
| `over_fetch` | 3 | over-fetch factor (hits with other prefixes are dropped) |
| `df` | `false` | `true` ⇒ adds `df`: each term goes through the host analyzer's query side (`bitcask:analyze/3`); terms that become exactly one token get statistics |
| `title_aliases` / `title_phrase` | none | `fun(Name) -> [TitleSpelling]`, `fun(Phrase) -> boolean()`; either one adds `titles`, enabling the pipeline's name repair |

Query terms are re-analysed by the host store: `any` only ⇒ field search; with `must` ⇒ boolean search with phrase leaves. Without df,
bridge terms use dictionary-approximated idf.

### 6.3 Writing your own backend

Implement the `bitcask_sag_corpus` callbacks (reads: `capabilities/1`, `version/1`, `search/3`, `search_batch/3`, `term_stats/2`,
`fetch/2`; writes, graph and names — `name_aliases/2`, `title_phrases/2` with the `titles` capability; declare `phrase_names` if
multi-word names are matched as phrases — are optional) and use `{YourModule, State}` as the handle. Protocol details (query shape, hit ordering,
neighbour ordering) are in the `bitcask_sag_corpus` module header; `test/bitcask_sag_protocol_suite.erl` is the shared test suite both
backends run, and yours can run it too.

---

## 7. Graph lanes

A lane is a plain function `fun(Ctx, Seeds) -> #{Id => #{score, why => [sentence], via}}`; hosts can write their own (e.g. filtering
relations by story time). Three built-in lanes, all on `bitcask_sag_corpus:neighbors/3`:

| Lane | Structure | Score |
|---|---|---|
| `edge_lane(#{graph, etypes, direction, weight, why, via, limit, keep})` | one-hop neighbours | weighted by edge type (default 1.0; `weight` may be `fun(Edge) -> score`); `keep` filters edges |
| `co_lane(#{graph, etype, weight, via, why, limit, max})` | seed ←etype— mediator —etype→ other | shared mediators ÷ log2(2 + other's in-degree), normalised to weight (default 0.3) |
| `shared_lane(#{graph, etype, weight, max_cover, via, why, limit})` | seed —etype→ tag ←etype— other | 1 / log2(2 + coverage) per tag, tags covering more than max_cover (default 200) skipped, normalised to weight (default 1.0) |

Scores from several lanes add up; the explicit / implicit weight ratio 1.0 / 0.5 / 0.3 comes from measurements in one of the host
applications.

---

## 8. Segmenter

`bitcask_sag_segment:segmenter(#{dict, names, stop, mode, latin})`:

- `dict`: `bitcask_sag_segment:dict()` (bitcask's bundled `priv/dict`) or `dict(Dir)` (another jieba dictionary directory); about
  0.4 s the first time, then cached per directory in `persistent_term` (the segmenter holds only a reference, so passing it between
  processes does not copy the dictionary); `undefined` = no dictionary (Han characters one by one, runs of 2–4 merged).
- `names`: the name list, recognised whole before segmentation with Aho–Corasick (leftmost, longest at the same start, compared in
  lowercase, 2–32 characters).
- `stop`: extra stop words.
- `mode`: `precise` (default) | `search` (jieba search mode: besides long words, also the 2- and 3-character sub-words found in the
  dictionary — same as bitcask's `jieba` analyzer, checked token for token).
- `latin`: `split` (default, `half-ounce` ⇒ half, ounce) | `keep_connected` (paper appendix D: strings joined by `-` `.` give their parts
  plus the whole, `A.H.G.` ⇒ `a.h.g`, `C++` is one token).
- `stop_words`: `dict` (default, the dictionary's stop list — jieba's has 618 English entries including content words such as first / name /
  major / found / one, so English queries lose words) | `english` (the built-in short list of English function words,
  `english_stop_words/0`, replacing the dictionary's) | `none`. Extra `stop` words are added in all three cases. Affects query terms only
  (plus single-character merging for Han text without a dictionary).
- `fold`: `true` ⇒ strip diacritics (`café` ⇒ `cafe`) on both the index and the query side (like FTS5 unicode61's remove_diacritics); the
  name list is folded too.
- **English profile**: `segmenter(#{stop_words => english, fold => true})` (no dictionary; add `latin => keep_connected` for paper
  appendix D) is close to FTS5 unicode61. On MuSiQue the BM25F initial retrieval goes from R@10 52.83 (jieba dictionary and stop list) to
  55.20, level with the paper's BM25 (FTS5). With default `stop_words` / `fold` the fingerprint is unchanged.
- `with_names/2`, `without_names/1` (drops multi-word names), `fingerprint/1` (excludes the name list; storage backends check directories
  with it).

It is used only for **query terms and bridge terms** (and for pre-tokenising text before the bitcask backend indexes it). When attaching
to a host store, the host's own analyzer may differ.

---

## 9. Chunking and evaluation (S2-9)

**Chunking** (paper §3.2): `bitcask_sag_chunk:split(Text, #{target => 1000, max => 1200, overlap_sentences => 1})` ⇒
`[#{index, body, start_byte, end_byte, chars}]`. Sentences are added until about `target` characters (code points), never past `max`; a
single sentence longer than `max` becomes its own unit, kept whole; the next unit starts at the previous one's last sentence (no overlap
that time if the overlap sentence plus the next one already exceeds `max`). `bitcask_sag_chunk:units(DocId, Title, Text, Opts)` returns
units ready for `put_units/4` (id `<<DocId, "#", Index>>`, byte range in meta). Pure functions, optional; corpora whose units are already
short (MuSiQue: one unit per passage) need no chunking.

**Metrics** (paper §4): `test/bitcask_sag_eval.erl` (not shipped; compiled only in the test profile, and the scripts compile it into
memory at startup) —
- R@k = share of a question's supporting passages among the first k **unique sources**, macro-averaged; AE@k (AllEvidence@k) = share of
  questions whose supporting passages are all in the top k; plus MRR, judgments per question, p50 / p90 ms, cut / failed questions (failed
  ones are excluded from the means).
- Case `#{id, query, gold => [source id], src}`; method `fun(Case) -> [source id] | #{ids, judgments, cut}`; when hits are chunks, map
  and dedupe with `source_ids/1,3`.
- `evaluate/3` runs several methods ⇒ summary + per-case rows; `report_md/2` renders the table; `results/3` + `write_results/3` archive
  (`.eterm`, read back with `file:consult/1`); `sample/3` samples deterministically.

**Scripts** (`scripts/`, not shipped; `rebar3 compile` first, run from the repository root):
- `musique_eval.escript`: the paper's MuSiQue setting (HippoRAG's 1,000-question dev subset + 11,656 passages, one unit each; `--fetch`
  downloads to `~/.cache/bitcask-sag-eval`). Methods `bm25` (initial retrieval only) / `sag2`; judges `none` / `gold` (synthetic:
  supporting passages 0.95, others 0.02 — checks the mechanics only) / `mod:M` (`M:judge()` supplies a real judge) / `s1` (a decision
  model speaking the System One protocol — local Laya or a cloud decision model; the judge lives in
  `test/bitcask_sag_systemone_judge.erl`, not shipped). Also `--budget-ms` (per-question wall-clock budget, no limit by default),
  `--max-judgments` (judgement cap per question), `--s1-url` / `--s1-model` / `--s1-key-env` / `--s1-context` /
  `--s1-context-chars` / `--s1-passage-chars` / `--s1-batch`. Readings on 2026-12-02 (paper-style backend:
  `field_scoring => bm25f`, English-profile segmenter):

  | Method | R@1 | R@2 | R@5 | R@10 | AE@10 | Judgments / q |
  |---|---|---|---|---|---|---|
  | bm25 | 28.25 | 37.91 | 47.72 | 55.20 | 19.10 | — |
  | sag2 + gold judge | 40.26 | 77.81 | 91.12 | 91.12 | 79.00 | 272 |
  | paper BM25 / SAG2 (Jev) | 28.71 / 34.30 | 37.50 / 62.18 | 47.66 / 80.68 | 54.50 / 86.62 | — / 69.50 | — / ~331 |

  The gold judge is an upper-bound style synthetic criterion and not comparable with Jev; it shows that with correct judgments the
  pipeline brings the whole evidence chain into the top 5. The BM25 initial retrieval matches the paper
  (every k within ±0.7). The path there (R@10): per-field scoring (`per_field`) 49.53 → BM25F 52.83 → English-profile segmenter 55.20;
  most of the last step is the jieba stop list dropping English content words (+2.0 with the short English list), diacritic folding +0.3. Compact-style backend (token names, default df, name list = capitalised names from the corpus): BM25 `per_field` →
  `bm25f` moves R@1 / R@10 / AE@10 from 24.43 / 47.25 / 11.90 to 22.77 / 47.56 / 13.10 (BM25F helps little here — merging names into
  single tokens is the weak point); sag2 + gold judge R@5 83.20, AE@10 64.40, p50 about 2.6 s per question (large name list, slow
  segmentation). The paper preset belongs with the paper-style backend.
- `scale_bench.escript`: time and judgments of the paper preset on a synthetic corpus (zero-cost fake judge). On 2026-12-02: 10k units
  p50 148 → 127 ms per question (`search_concurrency` 1 → 8), 100k units 282 → 175 ms; judgments per question mean 272 / 338, at most 340
  (paper ≈ 331).

---

## 10. Differences from Keelson

| | Keelson (Clojure) | bitcask_sag (Erlang) |
|---|---|---|
| Protocol | `defprotocol` | behaviour + `{Module, State}` handle |
| Cancellation | `InterruptedException` | end the process running the search |
| Version changed with `abort` | throws `ex-info :sag/stale` | returns `{error, {stale, From, To}}` |
| Judge adapters | `clj-sag-models` (reranker / small model / Laya / remote) | none: the host implements the judge map |
| SQLite backend | `clj-sag-sqlite` | not provided |
| Evaluation framework | `clj-sag-eval` (recall@k / unnamed@k / MRR, hub stripping, named marking, leak-guard graph wrapper) | `bitcask_sag_eval` (the paper's R@k / AE@k + MRR, judgments; no hubs / named marking / graph wrapper) |
| Stored values | EDN | `term_to_binary` (index term encoding is the same) |
| Lengths | UTF-16 code units | Unicode code points |
| Judge cache | LinkedHashMap + lock | two ETS tables (approximate LRU) |

The oracle fixture (SAG-Wiki `sag2_v10_oracle.json`, MIT) is reused: the bridge-term score formula is checked for every case, and the two
purely Latin cases are compared end to end from the corpus.
