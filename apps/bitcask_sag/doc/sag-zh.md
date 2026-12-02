# bitcask_sag 使用说明

English: [`sag-en.md`](sag-en.md)

`bitcask_sag` 是 SAG 检索族的 Erlang 版：**判定驱动的多跳检索（SAG2）**加**作者结构的图扩展**。移植自 Keelson 的
`clj-sag`（算法核）与 `clj-sag-bitcask`（bitcask 后端），设计见 Keelson `designs/sag-retrieval.md`。

本应用**只提供能力**：检索流水线、桥接词、图通道、打分器接口与组合子、存储协议与两个后端。**不带 agent、不带模型**——
判定模型（精排 / 小模型 / 远程服务）由宿主写成一个打分器 map 交进来。以后用 Erlang 写 Agent 时，直接调这里的函数。

---

## 1. SAG2 是什么

建索引时只做 BM25，零模型调用；查询时才调模型：

1. BM25 初召一池；
2. 打分器逐个判「这一段是否提供了回答问题**必需的事实**」（分是对数几率 logit，> 0 = 像必要证据）；
3. 从接受的种子里取**桥接词**（种子里有、问题里没有、少见、和问题词同句出现的词）；
4. 每个桥接词**单独**查一次 BM25，各列表按名次交织；作者写下的图结构（关系边、共现、共享标签）也当一路扩展；
5. 扩展出的候选带着已接受的证据再判一次；
6. 合并排序。

增益主要来自第 3、4 步的扩展：第二跳和问题零词重合时，BM25 初召拿不到，桥接词和图通道能拿到。

---

## 2. 快速上手

```erlang
{ok, _} = application:ensure_all_started(bitcask_sag),

%% 切词器：写入与检索必须是同一个。名字表（卡名 / 别名 / 标题）里的名字整个认出来。
Seg = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:dict(),          % bitcask 自带的 jieba 词典
                                      names => [<<"林舟"/utf8>>, <<"陈伯"/utf8>>]}),

{ok, C} = bitcask_sag_bitcask:open("/data/sag", #{segmenter => Seg}),

%% 写：一个 doc 一次整体替换；DocHash 没变就不动（回 false）
true = bitcask_sag_corpus:put_units(C, <<"ch1">>,
         [#{id => <<"ch1#0">>, title => <<"第一章"/utf8>>, body => <<"林舟拜陈伯为师……"/utf8>>}], <<"h1">>),
true = bitcask_sag_corpus:put_edges(C, [{<<"ch1#0">>, <<"MENTIONS">>, <<"ch2#3">>, #{who => <<"陈伯"/utf8>>}}]),

%% 打分器（宿主实现）：分一律是 logit
Judge = #{name => <<"my-reranker">>,
          score => fun(#{question := Q, context := Ctx, criterion := Crit}, Texts) -> my_model:logits(Q, Ctx, Crit, Texts) end},

{ok, #{hits := Hits, trace := Trace}} =
    bitcask_sag:run(C, <<"林舟的师父和谁结拜过？"/utf8>>,
                    #{segmenter => Seg,
                      judge => bitcask_sag_judge:with_cache(Judge),
                      lanes => [bitcask_sag_lanes:edge_lane(#{graph => C, etypes => [<<"MENTIONS">>],
                                                              via => <<"lane:mention">>})]}),

%% 快档：不判分、不检索，只走图通道
Related = bitcask_sag:related(C, [<<"ch1#0">>], #{lanes => [...], max => 4}),

ok = bitcask_sag_bitcask:close(C).
```

每条命中：`#{id, doc, score, via, why, judged, hop, unit}`（复判过的另有 `previous_score`）。

- `via`：`<<"pool">>`（初召）/ `<<"term">>`（桥接词）/ 通道自己的（如 `<<"lane:mention">>`）；
- `why`：桥接词本身，或通道给的一句话（如 `<<"ch1#0 —MENTIONS→ ch2#3">>`）；没有为 `undefined`；
- `judged`：判过就是 `true`，`score` 是 logit；没判过的 `score` 是 BM25 分或图分，两者不可比；
- `unit`：后端 `fetch` 回来的单元。

`trace`：`#{scorer, judged（判定次数）, pool, seeds, terms（桥接词明细）, lanes, expanded, cut（超时截断）,
error（扩展挂了的原因）, restarts, ms, version}`。

---

## 3. 模块

| 模块 | 内容 |
|---|---|
| `bitcask_sag` | 门面：`run/3`、`related/3`、`defaults/0` |
| `bitcask_sag_pipeline` | 流水线本体（参数与流程见模块头注释） |
| `bitcask_sag_corpus` | 存储协议：behaviour + 分发函数；后端句柄是 `{Module, State}` |
| `bitcask_sag_bitcask` | bitcask 后端：`open/1,2`（自己的目录）、`attach/1`（只读接到宿主已有的库）、`close/1` |
| `bitcask_sag_memory` | 内存参考后端（测试用，一个 gen_server） |
| `bitcask_sag_query` | 问题 ⇒ 查询词（NFKC → 小写 → 切词 → 去停用词 → 去重，至多 80 个） |
| `bitcask_sag_terms` | 桥接词公式、断句、拉丁名字识别 |
| `bitcask_sag_lanes` | 图通道：`edge_lane/1`、`co_lane/1`、`shared_lane/1`，合并 `run_lanes/3`、`top/2` |
| `bitcask_sag_fuse` | `rrf/1,2`、`round_robin/1`、`distinct_by/2` |
| `bitcask_sag_judge` | 打分器接口与组合子：`safe_score/3`、`with_cache/1,2`、`with_batching/1,2`、`first_available/1`、`prob_to_logit/1` |
| `bitcask_sag_cache` | 判定缓存用的 LRU（ETS） |
| `bitcask_sag_segment` | 最小 jieba 切词器（词典 DAG + 最大概率，没有 HMM）+ 名字表；词典按目录缓存进 `persistent_term` |
| `bitcask_sag_aho` | Aho–Corasick 多模式匹配（名字表用） |
| `bitcask_sag_chunk` | 切块辅助：长文 ⇒ 约 1000 字、相邻重叠一整句的单元（§9） |

---

## 4. 流水线参数（`bitcask_sag:defaults/0`）

预算按 CPU 定（锦书 / 观澜两轮实测收敛到这一档）。有 GPU 或远程打分器时由宿主放宽。

| 参数 | 缺省 | 说明 |
|---|---|---|
| `k` | 10 | 返回条数 |
| `pool` | 30 | 初召池大小 |
| `protect` | 5 | 保护块：池前几条恒进第一轮判定、不判分时恒排最前 |
| `judge1` / `judge2` | 6 / 4 | 第一轮 / 第二轮判几条（判定总数 ≤ 10） |
| `seeds` | 3 | 种子数 |
| `accept_floor` | 0.0 | 种子门槛（logit）；`undefined` = 只按名次 |
| `terms` / `per_term` | 10 / 3 | 桥接词个数 / 每个词收几条；`terms => 0` 关掉桥接词 |
| `lane_max` | 6 | 图通道至多收几条 |
| `expand` | `structure` | `structure`（图通道整条在前，桥接词补满）/ `interleave`（与桥接词按名次轮转）/ `terms_only` |
| `context` / `context_chars` | 3 / 60 | 第二轮带几条已接受的证据、每条截几个字 |
| `judge_chars` / `question_chars` / `seed_chars` | 300 / 200 / 3000 | 送判文字 / 问题 / 种子正文的截断长度（码点） |
| `budget_ms` | 20000 | 每问墙钟预算（毫秒或 `infinity`）：第一轮之后超时 ⇒ 跳过扩展、交当前排序（`trace.cut`）。论文档缺省 `infinity`、工具档 60000；每次调用都可传 |
| `final_pass` | `false` | 复判：第一轮判过的带着第二轮的证据再判一次 |
| `per_doc` | `undefined` | 每个 doc 至多留几条 |
| `on_stale` | `restart` | 检索中途版本号变了：`restart`（从头再跑一次，至多一次）/ `abort`（回 `{error, {stale, From, To}}`） |
| `ctx_mode` | `normalized` | 桥接词的上下文分：`normalized`（除以问题词 idf 总和）/ `sum`（SAG-Wiki 原样） |
| `dict_min_idf` | 7.5 | 后端没有真实 df 时（词典近似 idf）桥接词的 idf 下限 |
| `criterion` | 「这一段本身是否提供了回答问题必需的事实……」 | 判据文字，宿主可换 |
| `segmenter` | `undefined` | 切词器；不给 ⇒ 没有查询词与桥接词，只能靠 `pool_fn` 与图通道 |
| `judge` | `undefined` | 打分器；不给 ⇒ 不判分 |
| `lanes` | `[]` | 图通道列表 |
| `pool_fn` | `undefined` | `fun(Ctx, N) -> [命中]`，顶替缺省初召（例如精确 / BM25 / 语义三路 → `bitcask_sag_fuse:rrf/1`） |
| `text_of` | 标题 + 小标题 + 正文 | `fun(单元) -> 送判文字` |
| `exclude` / `filter` | `[]` / `undefined` | 排除的单元 id；透给后端的 meta 过滤（同 `bitcask:search_text/4`） |

**降级**：打分器挂了 / 回的条数不对 ⇒ 这一轮当没判；扩展挂了 ⇒ 交第一轮的排序（`trace.error`）；任何一条图通道挂了 ⇒ 当它空。
检索不会整个失败。**取消**：结束运行检索的进程即可。

---

### 4.1 论文档（多轮，S2）

`bitcask_sag:paper_defaults/0` 给出论文表 10 的一套参数（初召 100、每轮新候选 100、种子 10、桥接词 20、保护 5、扩展 2 轮、返回 100），并走**多轮引擎**：

- 第 r 个扩展轮：从当前排名里取前 10 个没当过种子的作种子，取桥接词、按名次交织取新候选；把「保护块 + 累积种子 + 新候选」一起判，
  上下文 = 累积种子 + 前 10 个新候选（含还没判的）。
- 第 H 轮就是最终轮：只接纳 ≤ 20 个没判过的新段落，用上一轮排名补满，上下文 = 上一轮前 10 条并附暂定分（请求里的 `prior_scores`）。
- 种子 / 桥接词 / 候选任一为空就停；同分按首次被检索到的名次排。
- 判据用论文原句（`bitcask_sag:paper_criterion(en)`，中文 `zh`），请求里另有 `criteria`（true / false 描述）、`context_note`、`round`、`context_ids`。
- 每问约 331 次判定，要 GPU 或远程打分器；可用 `max_judgments` 封顶。墙钟预算 `budget_ms` 缺省不限（同论文；工具档 60 秒）。`tool_defaults/0` = 论文档 + 一轮、返回 20 条（论文 Agentic 调用 SAG2 的口径）。
- 新参数（`hops` / `rescore` / `context_mode` / `final` / `final_new_cap` / `final_context` / `tie_break` / `max_judgments`）也能在紧凑档上单独打开；
  任一取非缺省值就走多轮引擎。语义细节见 [`sag2-paper-design-zh.md`](sag2-paper-design-zh.md) §3。
- `search_concurrency`（论文档 8，紧凑档 1）：每个桥接词一条检索，并发跑，结果与顺序跑相同。
- `name_repair`（论文档 `true`，紧凑档 `false`）：后端有 `titles` 能力时修两类名字（论文附录 D）——
  ① 没有词面命中的多词名字，若有标题与它去重音后相同且有命中（`Rene Descartes` ⇒ `René Descartes`），idf 用标题的、桥接词改写成标题写法
  （原写法留在 `raw`），问题里的名字同样补进初召；② 多词桥接词在没访问过的单元里没有命中 ⇒ 退到它里面最长的、是某个单元标题、
  且有新命中的子短语（命中的 `why` 是这个子短语）。
- 配套的论文口径后端：`bitcask_sag_bitcask:open(Dir, #{name_mode => phrase, df_field => body, field_scoring => bm25f, segmenter => S})`（§6.1），
  英文语料 `S = bitcask_sag_segment:segmenter(#{stop_words => english, fold => true, latin => keep_connected})`（§8 英文口径）。
  后端有 `phrase_names` 能力时，流水线的问题词不认多词名字（名字的词单独当问题词），桥接词的切词另外认出种子原文与问题里的大写名字。

## 5. 打分器

```erlang
#{name => binary(),
  score => fun((Req, Texts) -> [Logit]),     % Req = #{question, context => [证据摘要], criterion}
  available => fun(() -> boolean())}          % 可选，不给 = 装得上
```

- 分一律是对数几率。只回概率的模型用 `bitcask_sag_judge:prob_to_logit/1` 换算（p 夹在 [1e-6, 1 − 1e-6]）。
- `with_cache/1,2`：按 (打分器名, 判据, 问题, 上下文, 候选文字) 缓存 logit（LRU，缺省 4096 条）。缓存的 ETS 表归调用
  `with_cache` 的进程，要长期共用就在长寿进程里建。
- `with_batching/1,2`：按条数（缺省 64）/ 估算 token（缺省 32000）分批；`score` 抛 `batch_too_large`（或
  `{batch_too_large, _}`，throw / error / exit 都行）⇒ 对半拆开重发。
- `with_concurrency/2`（或 `with_batching` 的 `concurrency`）：切出的批并发发出，结果按原序拼回（论文的请求并发是 10）。
- `first_available/1`：按顺序取第一个 `available` 的打分器——宿主的「模型开关」就是这条顺序表。

---

## 6. 存储后端

### 6.1 `bitcask_sag_bitcask:open/2`

一个目录两棵库：`sag.idx`（检索库，whitespace 分析器）+ `sag.graph`（纯 KV：图层、登记表、标题表、版本号）。能力 `[df, fields, titles]`
（`name_mode => phrase` 再加 `phrase_names`）：df / N 直接问检索库（`bitcask:term_stats/3`），与 BM25 打分用的数逐位一致。

| 选项 | 缺省 | 说明 |
|---|---|---|
| `segmenter` | 没有词典的切词器 | ⚠ 必须与检索时交给 `run/3` 的同一个；名字表变了要重写受影响的 doc |
| `store_body` | `true` | `false` ⇒ 正文只进索引不存原样，`fetch` 的 body 由 `text_fn` 给 |
| `text_fn` | `undefined` | `fun(单元-无-body) -> 正文 \| undefined`；`undefined` ⇒ 当没有这个单元（宿主核 hash 对不上时） |
| `batch_vids` | 65536 | 批写边每批的顶点上限 |
| `vid_fn` | SHA-256 前 63 位 | 顶点 id ⇒ vid；同一个目录要一直用同一个 |
| `name_mode` | `token` | `phrase`（论文口径）⇒ 多词名字的各个词单独入索引，查询时多词名字按短语（位置索引上连续出现）匹配，df 按短语命中数；中文名字两侧仍整词 |
| `phrase_df_cap` | 10000 | 短语 df 至多数到几篇（到上限按上限算） |
| `df_field` | `default` | `body` ⇒ `term_stats` 的 df 只数正文（论文口径），N 仍是单元数 |
| `field_scoring` | `bm25f` | 只有 any 词的字段检索怎么合分：`bm25f` = `bitcask:search_fields_bm25f`（libbitcask 15.0.0，先合成各字段词频、一次饱和，论文 / FTS5 口径；15.0.0 之后的缺省）；`per_field` = `bitcask:search_fields`（逐字段各算 BM25 再乘权重相加，标题加权会被放大；15.0.0 的缺省）。`attach/1` 也收 |
| `allow_segmenter_change` | `false` | 目录记着切词器指纹（mode / latin / 停用词 / 词典，不含名字表）与 `name_mode`，不符 ⇒ `{error, {segmenter_mismatch, 已存, 本次}}`；`true` ⇒ 覆盖记录（宿主自担重建） |

- 库里存的是切词器切好、编码过的词（a-z、0-9、CJK 统一表意文字原样，其余 `_xxxx`），保证索引词 == 切词器的词 ==
  `term_stats` 查的词。编码与 Keelson 相同。
- 一个 doc 的写入分三步、每步一个原子批；崩在中间时登记表还是旧 hash，宿主比对 `doc_hash` 重写即可收尾、不留孤儿。
- 删除 / 覆盖后 df / N 按段收敛：写入时删了东西就 `checkpoint` 一次，building 段里的、整段删光的立即精确；删在较老的封口段里、
  又不到一半的，到段合并前高估（检索结果不受影响）。
- 桥接词那一路（`(+t any…)`）的布尔检索与 `search_text` 同口径打分（libbitcask 14.0.0 起；13.2.0 在段封口前按各 building 段的
  统计打分，列表内部先后会错）。
- `open/2` 起一个服务进程持有两棵库并 link 调用方：写在它里面串行，读在调用方直接做。调用方退出 ⇒ 关库。
- 盘上的单元、登记表、边属性是 `term_to_binary`，与 Keelson 的目录（EDN）不通用；布局版本 `sag/schema` = `erl-2`，
  不认得 ⇒ `{error, {schema_mismatch, Have}}`。`erl-1` 目录打开时一次性升级：扫登记表补建标题表、写切词器记录（一个原子批）。
- 标题表：`tt/<规范化标题>` → 单元数、`ta/<去重音折叠>` → 各写法的单元数，随每个 doc 写入 / 删除的第三步同批维护；
  `name_aliases/2`、`title_phrases/2` 只做点查。

### 6.2 `bitcask_sag_bitcask:attach/1`

只读接到宿主**已有**的检索库（+ 可选的图库）上，用于「先换算法、不搬数据」。

| 选项 | 缺省 | 说明 |
|---|---|---|
| `index` | 必给 | 宿主的检索库句柄 |
| `prefix` | `<<>>` | 单元键的前缀；别的键的命中跳过 |
| `fields` | `#{body => <<>>}` | 协议字段 ⇒ 库里的字段名（`<<>>` = 正文 text） |
| `weights` | title 2 / heading 2 / body 1 | 字段权重 |
| `unit_of` | 按 `fields` 取字段、meta 里的 `doc` / `hash` | `fun(Id, bitcask:get_doc/2 的结果) -> 单元 \| undefined` |
| `doc_of` | 取 `unit_of` 的 doc | `fun(Id) -> 所属 doc` |
| `version_fn` | 恒 0 | 宿主的版本号；宿主改库时最好给 |
| `graph` / `vid_fn` / `id_of` | 没有图 | 宿主的图库、vid 方案、「顶点 ⇒ 原 id」 |
| `over_fetch` | 3 | 多取几倍（前缀不对的命中会被丢掉） |
| `df` | `false` | `true` ⇒ 能力加 `df`：每个词过宿主分析器的查询侧（`bitcask:analyze/3`），恰好切出一个词的给统计 |
| `title_aliases` / `title_phrase` | 没有 | `fun(名字) -> [标题写法]`、`fun(短语) -> boolean()`；给了任一个 ⇒ 能力加 `titles`，流水线的名字修复可用 |

查询词交给宿主库的分析器再切：只有 `any` ⇒ 字段检索；有 `must` ⇒ 布尔 + 短语叶子。没有 df ⇒ 桥接词用词典近似 idf。

### 6.3 自己实现后端

实现 `bitcask_sag_corpus` 的回调（读：`capabilities/1`、`version/1`、`search/3`、`search_batch/3`、`term_stats/2`、`fetch/2`；
写、图、名字（`name_aliases/2`、`title_phrases/2`，配能力 `titles`；按短语处理多词名字的后端声明 `phrase_names`）是可选回调），
句柄写成 `{你的模块, State}`。协议细节（查询形状、命中排序、邻居顺序）见 `bitcask_sag_corpus` 模块头注释；
`test/bitcask_sag_protocol_suite.erl` 是两个后端共用的判据，自己的后端也可以拿它跑。

---

## 7. 图通道

通道是普通函数 `fun(Ctx, Seeds) -> #{Id => #{score, why => [句子], via}}`，宿主可以自己写（例如按故事时间过滤关系）。
内置三种，都建在 `bitcask_sag_corpus:neighbors/3` 上：

| 通道 | 结构 | 分 |
|---|---|---|
| `edge_lane(#{graph, etypes, direction, weight, why, via, limit, keep})` | 一跳邻居 | 按边类型加权（缺省 1.0；`weight` 可以是 `fun(边) -> 分`），`keep` 过滤边 |
| `co_lane(#{graph, etype, weight, via, why, limit, max})` | 种子 ←etype— 中介 —etype→ 别人 | 共同中介数 ÷ log2(2 + 别人的入度)，归一到 weight（缺省 0.3） |
| `shared_lane(#{graph, etype, weight, max_cover, via, why, limit})` | 种子 —etype→ 标签 ←etype— 别人 | 每个标签 1 / log2(2 + 覆盖数)，覆盖超过 max_cover（缺省 200）的跳过，归一到 weight（缺省 1.0） |

多条通道的分相加，显式 / 隐式的权重比 1.0 / 0.5 / 0.3 是观澜实测的口径。

---

## 8. 切词器

`bitcask_sag_segment:segmenter(#{dict, names, stop, mode, latin})`：

- `dict`：`bitcask_sag_segment:dict()`（bitcask 自带的 `priv/dict`）或 `dict(Dir)`（别的 jieba 词典目录），首次约 0.4 s，
  之后按目录缓存在 `persistent_term`（分词器里只存引用，跨进程传递不拷贝词典）；`undefined` = 不用词典（汉字按单字、2–4 个单字并词）。
- `names`：名字表，切词前用 Aho–Corasick 整个认出（最左优先、同起点最长，按小写比，2–32 个字）。
- `stop`：追加的停用词。
- `mode`：`precise`（缺省）| `search`（jieba 搜索模式：长词之外再出词典里有的 2 字 / 3 字子词，与 bitcask 的 `jieba` 分析器同口径，已对拍）。
- `latin`：`split`（缺省，`half-ounce` ⇒ half、ounce）| `keep_connected`（论文附录 D：用 `-` `.` 连起来的串在各段之外再出整串，
  `A.H.G.` ⇒ `a.h.g`，`C++` 整个是一个词）。
- `stop_words`：`dict`（缺省，词典自带的停用词表——jieba 的英文部分有 618 个，含 first / name / major / found / one 这类实词，英文查询会丢词）|
  `english`（内置英文虚词短表 `english_stop_words/0`，替换词典的）| `none`。追加的 `stop` 三种都照加。只影响查询词（以及无词典时中文单字并词）。
- `fold`：`true` ⇒ 去重音（`café` ⇒ `cafe`），入库与查询两侧都做（同 FTS5 unicode61 的 remove_diacritics）；名字表也折。
- **英文口径**：`segmenter(#{stop_words => english, fold => true})`（不带词典；论文附录 D 再加 `latin => keep_connected`）贴近 FTS5 unicode61。
  MuSiQue 上 BM25F 初召 R@10 52.83（jieba 词典与停用词）⇒ 55.20，与论文的 BM25（FTS5）持平。`stop_words` / `fold` 取缺省时指纹不变。
- `with_names/2`、`without_names/1`（去掉多词名字）、`fingerprint/1`（不含名字表的指纹，存储后端拿它核对目录）。

它只用于**查询词与桥接词**（以及 bitcask 后端入库前的预切词）。只读接入宿主库时，宿主库自己的分析器可以与它不同。

---

## 9. 切块与评估（S2-9）

**切块**（论文 §3.2）：`bitcask_sag_chunk:split(Text, #{target => 1000, max => 1200, overlap_sentences => 1})` ⇒
`[#{index, body, start_byte, end_byte, chars}]`。按句子边界攒到约 `target` 个字（码点）就收、加下一句会超过 `max` 就不加；
一整句超过 `max` 时单独成块、整句保留；下一块从上一块最后一句开始（重叠的句子加上下一句已超过 `max` 时这一次不重叠）。
`bitcask_sag_chunk:units(DocId, Title, Text, Opts)` 直接给出单元列表（id `<<DocId, "#", 序号>>`，meta 里记字节区间），交给 `put_units/4`。
纯函数，用不用随宿主；单元本来就短的语料（如 MuSiQue 每段一个单元）不用切。

**指标**（论文 §4）：`test/bitcask_sag_eval.erl`（不进产物，只在测试档编译；脚本启动时编进内存）——
- R@k = 前 k 个**不同来源**里支持段落的比例，按题宏平均；AE@k（AllEvidence@k）= 支持段落全在前 k 里的题的比例；另有 MRR、每问判定次数、
  p50 / p90 毫秒、被切 / 出错的题数（出错的不进平均）。
- 用例 `#{id, query, gold => [来源 id], src}`；方法 `fun(用例) -> [来源 id] | #{ids, judgments, cut}`；命中是块时用 `source_ids/1,3` 映射去重。
- `evaluate/3` 跑多个方法 ⇒ 汇总 + 逐题；`report_md/2` 出表；`results/3` + `write_results/3` 存档（`.eterm`，`file:consult/1` 读回）；
  `sample/3` 确定性抽样。

**脚本**（`scripts/`，不进产物；先 `rebar3 compile`，在仓库根跑）：
- `musique_eval.escript`：论文的 MuSiQue 设置（HippoRAG 的 1000 题开发子集 + 11,656 段，每段一个单元；`--fetch` 下载到
  `~/.cache/bitcask-sag-eval`）。方法 `bm25`（只用初召）/ `sag2`；打分器 `none` / `gold`（合成：支持段落 0.95、其余 0.02，只核机制）/
  `mod:M`（`M:judge()` 给真打分器）/ `s1`（System One 协议的决策模型：本地 Laya 或云上的决策模型；打分器在
  `test/bitcask_sag_systemone_judge.erl`，不进产物）。另有 `--budget-ms`（每问墙钟预算，缺省不限）、`--max-judgments`
  （每问判定上限）、`--s1-url` / `--s1-model` / `--s1-key-env` / `--s1-context` / `--s1-context-chars` / `--s1-passage-chars` /
  `--s1-batch`。2026-12-02 在 .13 的读数（论文口径后端：`field_scoring => bm25f`、英文口径切词）：

  | 方法 | R@1 | R@2 | R@5 | R@10 | AE@10 | 判定 / 问 |
  |---|---|---|---|---|---|---|
  | bm25 | 28.25 | 37.91 | 47.72 | 55.20 | 19.10 | — |
  | sag2 + gold 打分器 | 40.26 | 77.81 | 91.12 | 91.12 | 79.00 | 272 |
  | 论文 BM25 / SAG2（Jev） | 28.71 / 34.30 | 37.50 / 62.18 | 47.66 / 80.68 | 54.50 / 86.62 | — / 69.50 | — / ~331 |

  gold 打分器是上限式的合成判据，与 Jev 的数字不可比；它说明的是「判对了时流水线能把整条证据链够进前 5」。BM25 初召与论文
  持平（各 k 差在 ±0.7 内）。一路过来的读数（R@10）：逐字段合分（`per_field`）49.53 → BM25F 52.83 → 英文口径切词 55.20；最后一步的大头是
  jieba 停用词表丢了英文实词（换英文短表 +2.0），去重音 +0.3。
  紧凑口径后端（token 名字口径、缺省 df，名字表 = 语料里的大写名字）：BM25 `per_field` → `bm25f` 时 R@1 / R@10 / AE@10 = 24.43 / 47.25 / 11.90 →
  22.77 / 47.56 / 13.10（BM25F 在这里帮得很少——整名并成一个词的切法本身是短板）；sag2 + gold 打分器 R@5 83.20、AE@10 64.40，每问 p50 约 2.6 s
  （名字表大，切词慢）。论文口径就该配论文口径的后端。
- `scale_bench.escript`：合成语料上论文档的耗时与判定次数（零开销假打分器）。2026-12-02 在 .13：1 万单元每问 p50 148 → 127 ms
  （`search_concurrency` 1 → 8）、10 万单元 282 → 175 ms；判定 / 问平均 272 / 338，最多 340（论文约 331）。

---

## 10. 与 Keelson 版的差别

| | Keelson（Clojure） | bitcask_sag（Erlang） |
|---|---|---|
| 协议 | `defprotocol` | behaviour + `{Module, State}` 句柄 |
| 取消 | `InterruptedException` | 结束运行检索的进程 |
| 版本变了且 `abort` | 抛 `ex-info :sag/stale` | 回 `{error, {stale, From, To}}` |
| 打分器适配器 | `clj-sag-models`（精排 / 小模型 / Laya / 远程） | 不带：宿主实现打分器 map |
| SQLite 后端 | `clj-sag-sqlite` | 不做 |
| 评估框架 | `clj-sag-eval`（recall@k / unnamed@k / MRR，枢纽剔除、点名标注、图包装防偷看） | `bitcask_sag_eval`（论文的 R@k / AE@k + MRR、判定次数；不带枢纽 / 点名 / 图包装） |
| 盘上值 | EDN | `term_to_binary`（索引里的词编码相同） |
| 长度 | UTF-16 码元 | Unicode 码点 |
| 判定缓存 | LinkedHashMap + 锁 | 两张 ETS 表（近似 LRU） |

oracle 夹具（SAG-Wiki `sag2_v10_oracle.json`，MIT）照搬：全部用例的桥接词分数公式逐个核对，两个纯拉丁用例从语料起整条路径比对。
