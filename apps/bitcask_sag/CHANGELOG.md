# bitcask_sag 更新日志（中文）

English version: [`CHANGELOG_EN.md`](CHANGELOG_EN.md)。版本号与仓库根目录的 bitcask 同步。

## [16.1.2] — 2026-12-16

本应用没有变化，版本号跟随 `bitcask` 16.1.2（libbitcask 升 15.1.2）。明细见根目录 `CHANGELOG.md`。

## [16.1.1] — 2026-12-16

本应用没有变化，版本号跟随 `bitcask` 16.1.1（libbitcask 升 15.1.1）。明细见根目录 `CHANGELOG.md`。

## [16.1.0] — 2026-12-15

本应用没有变化，版本号跟随 `bitcask` 16.1.0（libbitcask 升 15.1.0）。明细见根目录 `CHANGELOG.md`。

## [16.0.0] — 2026-12-14

本应用没有变化，版本号跟随 `bitcask` 16.0.0（向量生成拆为 `bitcask_vector`、llama.cpp 升 v1.1.1）。明细见根目录 `CHANGELOG.md`。

## [15.2.0] — 2026-12-02

随 `bitcask` 15.2.0 发布（TASK M36）：论文档接真打分器时能跑完全部轮次；评估加 System One 打分器。⚠ 行为变化：论文档缺省不再限时。

### Added

- 评估用的 System One 打分器 `test/bitcask_sag_systemone_judge.erl`（不进产物；TypeSafe System One 协议，本地 Laya 与云上决策模型都说它）：请求的字段与
  键序都照论文参考实现记下的 Jev 请求（有测试比对；键序有意义——Laya 按收到的 JSON 键序拼提示）；上下文按 `context_ids` 取单元拆出标题，最终轮带暂定分与
  说明；`context => none | N`、`context_chars`、`passage_chars` 给短窗口模型截短。`scripts/musique_eval.escript` 加 `--judge s1` 与
  `--s1-url` / `--s1-model` / `--s1-key-env` / `--s1-context` / `--s1-batch` 等、`--budget-ms`（缺省不限）、`--max-judgments`。

### Changed

- 论文档 `paper_defaults/0` 的墙钟预算 `budget_ms` 缺省 20000 → `infinity`（论文没有时间预算；真打分器一问要几十秒到几分钟，原来的 20 秒让论文档
  在第一轮之后就被截断、没有多跳扩展）；工具档 `tool_defaults/0` 缺省 60000（给 Agent 当工具调用，要有上限）。紧凑档仍是 20000。
  `budget_ms` 照旧是调用参数，每次调用都可覆盖；新增可取 `infinity`。

## [15.1.0] — 2026-12-02

随 `bitcask` 15.1.0 发布（TASK M34、M35）：BM25 初召与论文对齐。⚠ 行为变化：bitcask 后端 `field_scoring` 缺省改 `bm25f`，只有 any 词的检索排序变了。

### Added

- 切词器英文口径（贴近 FTS5 unicode61）：`stop_words => dict | english | none`（缺省 `dict` 不变；`english` = 内置英文虚词短表
  `bitcask_sag_segment:english_stop_words/0`，替换 jieba 停用词表——后者英文部分含 first / name / major 等实词，英文查询会丢词）与
  `fold => true`（去重音，入库与查询两侧）。缺省值的指纹不变。MuSiQue 上 BM25F 初召 R@10 52.83 → **55.20**（论文 BM25 54.50）。
- 评估脚本 `musique_eval` / `scale_bench` 的论文口径后端改用英文口径切词（`stop_words => english, fold => true, latin => keep_connected`）。

### Changed

- `title_phrases/2`（bitcask 后端与内存后端）按规范化标题比不上时再按去重音折叠比：`fold => true` 的切词器出的桥接词不带重音，名字修复第 2 条照样能认标题。
- bitcask 后端 `field_scoring` 的缺省 `per_field` → `bm25f`：只有 any 词的字段检索（初召、`related` 的词袋那一路）默认走 `bitcask:search_fields_bm25f`，
  给标题加权不再被放大；要 15.0.0 的排序就显式传 `field_scoring => per_field`。带 `must` 的布尔那一路不受影响。MuSiQue（BM25 初召）R@10：
  论文口径后端 52.83（不变，评估脚本本来就显式用 `bm25f`；之后换英文口径切词到 55.20，见 Added）；紧凑口径后端 47.25 → 47.56（AE@10 11.90 → 13.10，R@1 24.43 → 22.77），见 `doc/sag-zh.md` §9。

## [15.0.0] — 2026-12-02

本应用随 `bitcask` 15.0.0 首次发布（原定的 13.3.0 / 14.0.0 都没有发出去，内容并入本版）。版本号与仓库根目录的 bitcask 同步。

### Added
- 新应用 `bitcask_sag`（TASK S1）：SAG 检索族的 Erlang 版，移植自 Keelson `clj-sag` / `clj-sag-bitcask`。只有能力，不带 agent、
  不带模型。
  - 流水线 `bitcask_sag:run/3`（判定驱动的多跳检索：BM25 初召 → 打分器判 → 种子 → 桥接词 + 图通道扩展 → 带共享上下文再判 →
    合并；预算、降级、版本核对）与快档 `bitcask_sag:related/3`。
  - 打分器接口与组合子 `bitcask_sag_judge`（缓存、分批对半重发、按顺序取第一个可用的、logit 换算）。
  - 图通道 `bitcask_sag_lanes`（一跳边、共现、共享标签）、融合 `bitcask_sag_fuse`、桥接词 `bitcask_sag_terms`、查询词 `bitcask_sag_query`。
  - jieba 词典切词器 `bitcask_sag_segment`（名字表整名识别，缺省用 bitcask 自带词典）与 Aho–Corasick `bitcask_sag_aho`。
  - 存储协议 `bitcask_sag_corpus`（behaviour），bitcask 后端 `bitcask_sag_bitcask`（`open/2` 自己的目录、真实 df；`attach/1` 只读接入
    宿主已有的库）与内存参考后端 `bitcask_sag_memory`。
- bitcask 后端选项 `field_scoring => per_field | bm25f`（libbitcask 15.0.0，TASK M33）：`bm25f` 用 `bitcask:search_fields_bm25f` 做只有 any 词的字段检索
  （BM25F：先合成各字段词频、一次饱和），缺省 `per_field` 不变；`attach/1` 也收。评估脚本的论文口径后端改用 `bm25f`：MuSiQue BM25 R@10 49.53 → 52.83。
- **按论文对齐的多轮检索**（TASK S2-1～S2-4，设计 `doc/sag2-paper-design-zh.md`）：`bitcask_sag:paper_defaults/0`（论文表 10：
  H = 2 轮扩展、每轮「保护块 + 累积种子 + 新候选」带共享上下文重判、第 H 轮为最终轮——≤ 20 个新段落 + 上一轮排名补满、附暂定分）、
  `tool_defaults/0`、`compact_defaults/0`（= `defaults/0`，行为不变）、`paper_criterion/1`（论文判据原句 / 中文）；新参数 `hops` / `rescore` /
  `context_mode` / `final` / `final_new_cap` / `final_context` / `tie_break` / `max_judgments`；打分器请求的可选键 `round` / `context_ids` /
  `prior_scores` / `criteria` / `context_note`；`bitcask_sag_judge:with_concurrency/2`。多轮语义与 SAG-Wiki oracle 夹具（论文作者的参考实现）逐轮对过。
- **论文口径的词与名字**（TASK S2-5～S2-8）：
  - 切词器 `mode => search`（jieba 搜索模式，与 bitcask `jieba` 分析器逐词一致）、`latin => keep_connected`（`half-ounce`、`A.H.G.`、`C++`）；
    `with_names/2`、`without_names/1`、`fingerprint/1`。
  - bitcask 后端 `name_mode => phrase`（多词名字按短语匹配、df 按短语命中数，`phrase_df_cap`）、`df_field => body`、标题表与
    `name_aliases/2` / `title_phrases/2`（能力 `titles` / `phrase_names`）、`allow_segmenter_change`；`attach/1` 的 `title_aliases` / `title_phrase`。
    内存后端同样支持 `name_mode` / `df_field` / 标题能力。存储协议加可选回调 `name_aliases/2`、`title_phrases/2`。
  - 流水线 `name_repair`（去重音别名、最长标题短语，论文档开）、`search_concurrency`（每词检索并发，论文档 8）。
- **切块与评估**（TASK S2-9）：`bitcask_sag_chunk`（约 1000 字、最多 1200、相邻重叠一整句；`units/4` 直接出单元）、
  `bitcask_sag_terms:sentence_spans/1`；评估（不进产物）：`test/bitcask_sag_eval.erl`（论文的 R@k / AE@k + MRR、判定次数；跑法、markdown 报告、
  `.eterm` 存档、确定性抽样）与脚本 `scripts/musique_eval.escript`（论文的 MuSiQue 设置）、`scripts/scale_bench.escript`（规模与成本）。

### Changed
- bitcask 后端布局 `erl-1` → `erl-2`：目录记切词器指纹（不含名字表）与 `name_mode`，不符 ⇒ `{error, {segmenter_mismatch, 已存, 本次}}`；
  `erl-1` 目录打开时一次性补建标题表。能力多了 `titles`。
- 多轮引擎：有桥接词、没有新候选的那一轮也记进 trace（空候选、不送判），同参考实现。

