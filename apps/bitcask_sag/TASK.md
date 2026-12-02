# bitcask_sag 任务

SAG 检索族的 Erlang 版：Keelson `clj-sag`（算法核）+ `clj-sag-bitcask`（bitcask 后端）移植过来，做成同仓库的独立库应用。
设计以 Keelson `designs/sag-retrieval.md` 为准；Erlang 侧的差别见 [`doc/sag-zh.md`](doc/sag-zh.md) §9。路径都相对本应用目录。

---

## S2 — 按论文对齐 SAG2（非 Agent 部分）（15.0.0）

设计稿：[`doc/sag2-paper-design-zh.md`](doc/sag2-paper-design-zh.md)。依据论文 arXiv 2610.22588v2（Algorithm 1、附录 D、表 10）。仓主定：主要实现非 Agent
的部分，结合 bitcask 自身能力；Agentic SAG2 不做，只给 `tool_defaults/0`。现行行为保留为紧凑档、逐位不变。待定问题见设计稿 §13。

| 编号 | 任务 | 状态 |
|---|---|---|
| **S2-1** | 流水线多轮骨架（状态 Visited / Expanded / Activated / History / FirstRank、`hops` / `rescore` / `max_judgments`、trace rounds） | ✅ |
| **S2-2** | 共享上下文论文口径、最终轮（≤ 20 新段落 + 判过的补满、暂定分）、请求键 `round` / `prior_scores`、同分 `rrf_first_rank` | ✅ |
| **S2-3** | 预设 `compact_defaults` / `paper_defaults` / `tool_defaults`、论文判据文字、`with_concurrency` | ✅ |
| **S2-4** | SAG-Wiki oracle 夹具多轮对拍（定「重激活」与最终池先后两处读法） | ✅ |
| **S2-5** | 切词 jieba 搜索模式 + 拉丁连写词；用 `bitcask:analyze/3`（jieba 库）对拍 | ✅ |
| **S2-6** | 后端 `df_field => body`（命名字段 `term_stats`）；每词检索并发 | ✅ |
| **S2-7** | 名字 `phrase` 口径（大写规则识别、位置索引短语出现 / df / tf、每词列表短语叶子）；布局 `erl-2`、切词器指纹 | ✅ |
| **S2-8** | 名字修复（去重音别名、最长标题短语）+ 标题表 `tt/` `ta/`（KV 原子批维护、旧目录补建）；`attach` 的函数口 | ✅ |
| **S2-9** | 切块辅助 `bitcask_sag_chunk`、R@k / AE@k 指标 `bitcask_sag_eval` + MuSiQue 脚本、规模基准脚本（仓主 2026-12-02 改为做） | ✅ |

### S2 落地记录

- 设计稿 §13 五个问题仓主按建议定（缺省仍紧凑档；名字缺省 token；论文判据缺省英文；S2-9 暂不做——之后改为做；接受 erl-2 补建成本）。
- 紧凑档完全不动：`run/3` 按参数选引擎，缺省参数走原来的单轮实现；`judge_round` 只在给了 `criteria` / `context_note` 时才往请求里加键。
  原有 58 个测试不改、全过。
- 多轮引擎 `run_rounds`（`bitcask_sag_pipeline`）：状态 Visited / Expanded / History / FirstRank / Accum / Protected / Ranking；预设
  `compact_defaults` / `paper_defaults` / `tool_defaults`；论文判据、true / false 描述、暂定分说明（原句取自 oracle 夹具的 Jev 请求，中英）；
  `with_concurrency/2`（`with_batching` 的 `concurrency`）。
- S2-4：oracle 夹具用例 0、1 逐轮对上——每轮激活词（含顺序）、候选集合、每个请求的池子集合、最终轮上下文的标题与暂定分、判定次数（16 / 15）；
  用例 0 第 1 轮上下文逐条一致。据此定了设计稿 §3.0 的五条语义（第 H 轮即最终轮、扩展轮上下文取 K 个新候选、重激活照查、早停不做最终轮、
  输出尾部接上最终池之外的）。用例 2、3 的激活词是参考实现拉丁切词的产物，留给 S2-5。第 0 轮池子用夹具记下的（`pool_fn`），因为它取决于
  参考实现的 FTS5 切词（名字不并词，篇长与本库不同）。
- S2-5～S2-8（明细见设计稿 §14）：切词搜索模式 / 拉丁连写词；`bitcask_sag_par` 并发；后端 `df_field`、`name_mode => phrase`
  （短语叶子、短语 df）、标题表 `tt/` `ta/`、布局 `erl-2`（切词器记录、`segmenter_mismatch`、`erl-1` 打开时升级）、`attach` 的
  `title_aliases` / `title_phrase`；流水线名字修复两条（`name_repair`）与短语口径的问题词 / 桥接词。中文名字在短语口径下仍整词；指纹不含名字表。
  keep_connected 下 oracle 用例 3 也对上（有词没新候选的那一轮照记）；用例 2 是参考实现名字正则的伪迹，不跑。
- S2-9（明细见设计稿 §15）：`bitcask_sag_chunk`（切块，`bitcask_sag_terms:sentence_spans/1`）、`test/bitcask_sag_eval.erl`（不进产物；论文 R@k / AE@k + MRR、
  判定次数；跑法移植 Keelson clj-sag-eval）、`scripts/musique_eval.escript`（HippoRAG 1000 题子集；BM25 R@10 49.53，sag2 + gold 打分器 R@5 91.35 /
  AE@10 79.50）、`scripts/scale_bench.escript`（1 万 / 10 万单元每问 p50 127 / 175 ms @ 并发 8，判定 / 问 ≤ 340）。测试 `bitcask_sag_chunk_tests`（6）、
  `bitcask_sag_eval_tests`（5，含内存后端端到端）。数据缓存在 .13 `~/.cache/bitcask-sag-eval`（不进仓库）。
- 测试 `test/bitcask_sag_rounds_tests.erl`（11 个）：多轮够到第 2 / 3 跳、种子不重复、判定数 = 各轮池子之和、池子组成与两种上下文、
  最终轮新段落上限、`max_judgments` / `budget_ms`、停止原因、同分规则、没打分器 / 打分器挂了的退路、多轮里的 stale 重跑、预设与判据、
  `with_concurrency` 的保序与并发、oracle 多轮；S2-5～S2-8 加：oracle keep_connected（用例 0、1、3）、内存后端短语口径 / df_field / 去重音别名；
  `bitcask_sag_text_tests` 加切词搜索模式、拉丁连写、指纹与名字表、查询辅助；`bitcask_sag_bitcask_tests` 加与 bitcask jieba 对拍、df_field、
  短语口径、布局与指纹、标题表维护、erl-1 升级、论文档跑在短语后端上（别名、桥接名字、规则 2、并发 = 顺序）。

---

## S1 — 移植 SAG2 能力（15.0.0）

用户定（2026-12-02）：应用名 `bitcask_sag`；**只加能力、不加 agent**（以后用 Erlang 开发 Agent 时直接用这些能力）。
⇒ 不移植 Keelson 的 `clj-sag-models`（打分器适配器：精排 / 小模型 / Laya / 远程）、`clj-sag-sqlite`、`clj-sag-eval`；打分器只留接口与组合子。

| 编号 | 任务 | 状态 |
|---|---|---|
| **S1-1** | 核心补两个入口（根 TASK C2）：`bitcask:search_bool/2,3,4`（libbitcask `Cask::bool_search`；桥接词那一路 `(+must any…)` 要用）、`bitcask:checkpoint/1`（`Cask::checkpoint`；写入时删了东西就封口 building 段，让 df / N 立刻归正）。 | ✅ |
| **S1-2** | 文字底座：`bitcask_sag_aho`（Aho–Corasick，码点下标）、`bitcask_sag_segment`（jieba 词典 DAG + 最大概率、2–4 单字并词、名字表整名识别、词典近似 idf；词典按目录缓存进 `persistent_term`，分词器只存引用；缺省用 bitcask 自带的 `priv/dict`）、`bitcask_sag_query`（NFKC → 小写 → 切词 → 去停用词 → 去重 ≤ 80）。 | ✅ |
| **S1-3** | 算法核：`bitcask_sag_terms`（桥接词公式、断句、拉丁名字）、`bitcask_sag_fuse`（RRF / 轮转 / 去重）、`bitcask_sag_judge`（打分器接口、`safe_score`、`with_cache`、`with_batching` 对半重发、`first_available`、logit 换算）、`bitcask_sag_cache`（两张 ETS 表的近似 LRU）、`bitcask_sag_lanes`（edge / co / shared 三种图通道与合并）、`bitcask_sag_pipeline`（run：初召 → 第一轮判 → 种子 → 扩展 structure / interleave / terms_only → 第二轮判 → 复判 → 合并；预算、降级、版本核对 restart / abort；related 快档）、门面 `bitcask_sag`。 | ✅ |
| **S1-4** | 存储协议 `bitcask_sag_corpus`：behaviour + 分发，句柄 `{Module, State}`；读回调必选，写与图回调可选。内存参考后端 `bitcask_sag_memory`（gen_server）。 | ✅ |
| **S1-5** | bitcask 后端 `bitcask_sag_bitcask`：`open/2`（`sag.idx` whitespace 检索库 + `sag.graph` 纯 KV；词编码同 Keelson；三步原子批写入与崩溃收尾；删了东西就 checkpoint；版本号持久化；服务进程串行写、link 调用方、读在调用方；`store_body` / `text_fn` 正文不入库；布局版本 `erl-1`）、`attach/1`（只读接入宿主库：前缀、字段映射、unit_of / doc_of、宿主版本号、宿主图与 vid 方案、可选 df 走 `bitcask:analyze/3` 查询侧）；图 `bitcask_sag_bitcask_graph`（vid = SHA-256 前 63 位，撞车当没有并记 warning；边属性 `term_to_binary`；入边属性回出边取）。 | ✅ |
| **S1-6** | 测试（57 个）：`bitcask_sag_protocol_suite`（两个后端共用的协议判据）、`bitcask_sag_pipeline_tests`（流水线 + 内存后端）、`bitcask_sag_bitcask_tests`（编码、库分析器核编码、重开、真实 df 与删除收敛、与内存后端逐步对拍、崩溃收尾、布局版本、正文不入库、vid 撞车、只读接入 ngram 宿主 + df、关闭、调用方退出关库、核心 search_bool / checkpoint）、`bitcask_sag_core_tests`（融合、打分器组合子、LRU、桥接词公式与 SAG-Wiki oracle 夹具、图通道）、`bitcask_sag_text_tests`（自动机与 indexOf 随机对拍、切词器、bitcask 自带词典）。全量 eunit 722/722，prod / xref / dialyzer 干净。 | ✅ |
| **S1-7** | 文档：`README.md`、`doc/sag-zh.md` / `doc/sag-en.md`、本文件、CHANGELOG（中英）；根目录 README / CHANGELOG / TASK / API 文档同步。 | ✅ |

### 落地记录

- 实测（.13，bitcask 自带词典 35 万词）：首次 `bitcask_sag_segment:dict()` 约 0.4 s，之后 0.2 ms；五条中文单元、带假打分器与一条
  图通道的 `run/3` 约 16 ms。
- ⚠ libbitcask 13.2.0 的布尔检索：`(+beta alpha)` 在三篇文档（a = alpha beta、b = alpha、c = beta gamma）时 c 排在 a 前。查实不是
  可选叶子不加分，而是段封口前（新写入、没 checkpoint）`bool_search` 按各分片 building 段自己的 N / avgdl / df 打分、段间分数不可比
  （三篇相同正文得 0.288 / 0.182 / 0.182，`search_text` 都是 0.357）；checkpoint / 重开后正常。短语 / 近邻 / 模糊 / 通配同形。
  已报上游：libbitcask `feedbacks/2026-12-02-bool-and-per-segment-searches-score-with-local-stats-before-seal.md`。对本应用只影响每个
  桥接词列表内部的先后（候选集合对，列表之间本来就按名次交织）。**libbitcask 14.0.0（S82）已修**，本库升级后（根 TASK M32）
  核心测试改回在封口前断言排序与 `search_text` 一致。
- Erlang 侧的坑：binary 字面量里的非 ASCII 必须写 `/utf8`（`<<"。"/utf8>>`），字符串里有大于 255 的码点不能直接 `iolist_to_binary`
  （用 `unicode:characters_to_binary/1`）；`gen_server:start_link` 的 init 失败会给调用方发退出信号 ⇒ 后端用 `start` + 打开成功后
  再 link，init 失败回 `{error, R}`（OTP 26+ 不出崩溃报告）；独立的 `*_tests` 模块（不与源模块同名）`rebar3 eunit --app` 不跑。
