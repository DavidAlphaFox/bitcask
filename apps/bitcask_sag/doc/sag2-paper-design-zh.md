# bitcask_sag 按论文对齐 SAG2（非 Agent 部分）设计稿

> 2026-12-02，仓主同日审定（§13 按建议定）；**S2-1～S2-9 已实现**（未提交；S2-9 原定暂不做，仓主 2026-12-02 改为做）。任务编号 S2（见 [`../TASK.md`](../TASK.md)）。
> §3 按 S2-4 用 oracle 夹具核出的语义改过（见 §3.0）。
> 依据：Wu, Liang, Li《SAG2: Embedding-Free Multi-Hop Retrieval with BM25 and Decision Models》（arXiv 2610.22588v2，2026-11-10；下称「论文」）
> 的 §3 / Algorithm 1 / 附录 D / 表 3、5、6、10、11、15；现状对照见本次检查（2026-12-02）。
> 仓主同日定：**主要实现非 Agent 的部分，结合 bitcask 自身能力**。⇒ 论文的 Agentic SAG2（生成式 LLM 把 SAG2 当工具调最多 3 次）不做，
> 只给出它调用 SAG2 时用的参数预设（§8），留给将来的 Erlang Agent。

---

## 0. 一句话

在现有流水线上加**论文档**：H 轮迭代扩展（缺省 2）、每轮把「保护块 + 累积种子 + 新候选」放在一起带共享上下文重判、最终轮接纳新段落整体复判；
切词补上 jieba 搜索模式与拉丁连写词；名字支持论文的「查询期短语」口径与两条名字修复。现行行为保留为**紧凑档**（CPU 小预算），逐位不变。

---

## 1. 现状与差距（摘要）

| # | 论文 | 现状 | 本稿 |
|---|---|---|---|
| 1 | H = 2 轮扩展，每轮从「判过、未扩展」的里重选 K 个种子；激活词集、访问集跨轮累积 | 固定 1 轮，没有「已扩展」集合 | §3 多轮 |
| 2 | 扩展轮上下文 E₁ = 累积种子 + 交织序前 10 个新候选；最终轮 E₂ = 上一轮前 10 条 + 暂定分 | 前 3 条已接受的证据、每条截 60 字 | §3.4 |
| 3 | 扩展轮重判 U = 保护 5 + 累积种子 + ≤ 100 新候选 | 第二轮只判新候选 | §3.3 |
| 4 | 最终轮必做：≤ 20 个没判过的新段落 + 判过的补满，整体重判 | `final_pass` 缺省关、只重判第一轮那批 | §3.6 |
| 5 | 预算 B = 100、K = 10、L = 20、F = 5，约 331 次判定 / 问 | 30 / 3 / 10 / 5，≤ 10 次 | §8 预设 |
| 6 | jieba 搜索模式 + 拉丁连写词整个保留并补拆分部分 | DAG 最优路径；拉丁词遇 `-` `.` 断开 | §5.1 |
| 7 | 名字：大写规则查询期识别，M(d,t) 为短语出现；两条名字修复 | 宿主名字表、入索引前并成一个词；无修复 | §5.2、§5.4 |
| 8 | 同分：先按首次检索名次的 1/(60+ρ)，再按 id | 按 id | §3.7 |
| 9 | 单元约 1000 字、句子重叠切块 | 宿主给单元 | §7 可选辅助 |

公式层面（种子权重、桥接词优先级、idf、剔除规则、每词单独列表 + 共享 OR 排序、按名次交织、「必要证据」判据）已一致，不改。

---

## 2. 总体方案

**一个流水线、多个参数，两档预设**（§8）：

- `bitcask_sag:compact_defaults/0`：= 现在的 `defaults/0`，CPU 打分器用（判定 ≤ 10 次 / 问）。**行为逐位不变**，现有测试不改。
- `bitcask_sag:paper_defaults/0`：论文表 10 的值（判定约 331 次 / 问，需要 GPU 或远程打分器）。
- `defaults/0` 仍返回紧凑档（是否改缺省见 §13 问 1）。

紧凑档与论文档的差别全部落在下面这些新参数上，任一参数都可单独调：

| 参数 | 紧凑档 | 论文档 | 含义 |
|---|---|---|---|
| `hops` | 1 | 2 | 扩展轮数 H |
| `rescore` | `new_only` | `pool` | 扩展轮判谁：只判新候选 / 保护块 + 累积种子 + 新候选一起判 |
| `context_mode` | `accepted` | `paper` | 共享上下文口径（§3.4） |
| `final` | `none`（`final_pass => true` 时 `old_only`） | `paper` | 最终轮（§3.6） |
| `final_new_cap` | — | 20 | 最终轮接纳的没判过的新段落上限 |
| `context` / `context_chars` | 3 / 60 | 10 / `infinity` | 上下文条数 / 每条截断 |
| `pool` / `judge1` | 30 / 6 | 100 / 100 | 初召池 / 第一轮判几条 |
| `judge2` | 4 | 100 | 每轮新候选上限（论文 B） |
| `seeds` / `accept_floor` | 3 / 0.0 | 10 / `undefined` | 种子数 / 种子门槛（论文无门槛） |
| `terms` / `per_term` | 10 / 3 | 20 / `auto` | 桥接词数 L / 每词列表长（`auto` = ⌈B / L⌉ 再按交织补满） |
| `ctx_mode` | `normalized` | `sum` | 桥接词上下文分：归一 / 论文原式 |
| `tie_break` | `id` | `rrf_first_rank` | 同分规则（§3.7） |
| `k` | 10 | 100 | 返回条数 |
| `lanes` | 宿主给 | `[]` | 图通道（论文没有，论文档缺省不开；开了按 `expand` 参与，§3.5） |
| `search_concurrency` | 1 | 8 | 每词检索的并发（§6） |

---

## 3. 多轮算法（Algorithm 1 的落地）

### 3.0 S2-4 用 oracle 夹具核定的语义（覆盖本节下文与论文正文有出入的地方）

SAG-Wiki oracle 夹具记下了参考实现每一轮的候选、激活词、每词查询与发给打分器的整个请求（合成打分器：每篇一个固定概率）。逐轮复算后定下：

1. **第 H 轮就是最终轮**，不是 H 轮之后再加一轮：第 H 轮照常选种子、取桥接词、取候选，算出 U = unique(P ++ A ++ C)；
   然后 New = U 里从没判过的（≤ `final_new_cap`），用上一轮排名补满到 |U|，带「上一轮排名前 `final_context` 条 + 暂定分」判。
   论文的判定数（100 + 115 + 约 116 ≈ 331）与消融「最终轮只判新段落 230,684 次」都对得上这个读法。
2. 扩展轮（r < H）的上下文 = 累积种子 + 交织序前 **K（= `seeds`）** 个新候选（论文的 First_10 里 10 就是 K）；最终轮上下文才是固定的前 10 条。
3. 之前激活过的词在后面的轮又进前 L ⇒ **照样再查**（用例 0 第 2 轮又查了 alice paul / bob smith）。
4. 种子 / 桥接词 / 候选任一为空 ⇒ 停，**不做最终轮**（用例 2、3 只判了 3 次）。有桥接词、没有新候选的那一轮照记在 trace 里
   （激活词 + 空候选、不送判），同参考实现（S2-5 后用例 3 据此对上）。
5. 最终轮的池子 = New + 上一轮排名补满；上一轮排名里排不进来的（如用例 1 的 Single）不再出现在输出里。本库在输出末尾把它们接上
   （判过的按分、没判过的按首次检索序），只影响最后一轮池子之外的尾部。

### 3.1 状态（跨轮）

| 名 | 内容 |
|---|---|
| `Visited`（Ω） | 进过任一轮池子的单元 id（含初召池） |
| `Expanded` | 当过种子的 id（只出现一次） |
| `Activated`（T） | 已激活的桥接词；问题词永不进 |
| `History` | 每个 id 最新的分（logit）与判定轮次 |
| `FirstRank` | 每个 id 首次被检索到时在该轮候选列表里的名次 ρ（同分规则用） |
| `Accum`（A） | 累积种子（按选入顺序） |
| `Protected`（P） | 初召池前 `protect` 条 |

### 3.2 每轮

```
r = 0：
  C0 = 初召（缺省 corpus:search({any = 问题词 ≤ 80}), k = pool）；或 pool_fn
  P = take(protect, C0)；Visited = ids(C0)；FirstRank 记录 C0 的名次
  判 W0 = take(judge1, C0)（上下文 E0 = []）→ History
  Ranking = 按 §3.7 排 W0（紧凑档：W0 之外的池尾照原序接后面）
for r = 1..hops：
  S = 前 seeds 个「在 Ranking 里、不在 Expanded、分 ≥ accept_floor」的 → Expanded ∪= S；Accum ++= S
  S 空 ⇒ 停
  X = bridge_terms(S, …) 中**新激活**的前 terms 个（§3.5）→ Activated ∪= X；X 空 ⇒ 停
  C = 扩展候选（每词列表、按名次交织、去 Visited、≤ judge2）；C 空 ⇒ 停；FirstRank 记录 C 的名次
  W = rescore = pool ? unique(P ++ Accum ++ C) : C
  E = 上下文（§3.4）；判 W → History；Visited ∪= ids(C)
  Ranking = 按 §3.7 排 History 里所有判过的（紧凑档沿用现行合并）
  每轮开始前核对 corpus:version（restart / abort 同现行）；墙钟超 budget_ms ⇒ 跳过剩余扩展轮、直接进最终轮（trace.cut = 轮号）
最终轮（final = paper）：
  New = 至多 final_new_cap 个「Visited 里、从没判过」的（按 FirstRank 序）
  F = New ++ 判过的按 Ranking 序补满到 |W_last| 条
  E2 = Ranking 前 context 条，附暂定分（§3.4）；判 F → History；Ranking 重排
输出 take(k, Ranking)，再按 per_doc 收（同现行）
```

- 论文 Algorithm 1 第 10 行写的是「每个 r > 0 的轮都用 E = 累积种子 + 前 K 个新候选」，正文写「第一轮扩展」。H = 2 时两者一样（第二轮之后是最终轮）；
  H > 2 时本稿按算法（每个扩展轮都这样）。
- 论文第 14 行「Old + New 的前 |U| − |New| 项」没说先后；本稿取「New 在前、判过的按排名补满」，池子大小 = 上一轮的 |W|。⚠ 待实测是否影响。
- 判定预算：论文档每问最多 B + (F + K + B) + (F + 2K + B) ≈ 340 次（H = 2）。`budget_ms` 之外再加 `max_judgments`（缺省 `infinity`），到了就跳最终轮。

### 3.3 池子组成

`rescore => pool` 时扩展轮重判 `unique(P ++ Accum ++ C)`：保护块与累积种子每轮带着新上下文重判（论文表 3 的增益主要来自这里与扩展本身）。
紧凑档 `new_only` 保持现行（只判 C，第一轮的分不变）。

### 3.4 共享上下文

| `context_mode` | 第 r 个扩展轮 | 最终轮 |
|---|---|---|
| `accepted`（紧凑档） | 已判、分 ≥ `accept_floor` 的前 `context` 条（现行） | 同左（现行复判口径） |
| `paper` | `unique(Accum ++ take(context, C))`：累积种子 + 交织序里前 `context` 个新候选（**含还没判的**） | `Ranking` 前 `context` 条，附暂定分 |

- 上下文条目的文字 = `text_of(单元)` 截 `context_chars`；论文不截（受请求 32000 token 上限约束），论文档缺省 `infinity`，`with_batching` 照旧按 token 分批。
- 暂定分：打分器请求多一个键 `prior_scores => [logit | undefined]`（与上下文条目对齐），见 §4。论文消融：附不附暂定分 +0.07（不显著），所以是可选键，打分器可以忽略。

### 3.5 桥接词与扩展（多轮细节）

- 只取**新激活**的词进本轮 X；论文：「之前激活过、后来又被选中的词再查一次」——本稿解读为「再次进入前 L 的词照样查」，即 X 取当轮前 L、不剔已激活；
  `Activated` 只用于 trace 与「问题词永不进」的约束。⚠ 论文这句两种读法，取宽的那种，待 oracle 夹具（§10）定。
- 每词列表：候选 = 不在 `Visited` 里、含该词的单元；排序 = 「全部 X + 问题词」的 OR 查询的 BM25（现行 `(+t any…)` 布尔，等价）。名字短语见 §5.2。
- 交织：按词优先级逐名次轮转、去重，至多 `judge2`（论文 B = 100）个；`per_term => auto` 时每词取 ⌈B / L⌉ × 2 条，交织后不够再从各列表剩余补。
- 图通道（`lanes`）：论文没有。开了的话按 `expand`：`structure` = 图通道合并结果整条放在交织列表前面；`interleave` = 当一条列表参与轮转；进 C 之后与桥接词候选一视同仁。

### 3.6 最终轮

`final => paper`：见 §3.2。`final => old_only`：现行复判（第一轮判过的带第二轮证据重判）。`final => none`：不做。

### 3.7 排序与同分

论文：按分降序；同分按 1/(60 + ρ) 降序（ρ = 首次检索到时在该轮候选列表里的名次，从 1 起）；再同分按 id 升序。`tie_break => rrf_first_rank` 实现它
（`FirstRank` 跨轮记录）；`id` 保持现行。

### 3.8 trace

现有字段保留；新增 `rounds => [#{round, seeds, terms, candidates, judged, context_size, ms}]`、`judgments`（总判定数）、`stop`（`no_seed | no_term | no_candidate | hops | budget | max_judgments`）。

---

## 4. 打分器接口

- 请求 `Req` 新增可选键（老打分器忽略即可，**向后兼容**）：
  - `round => 0..H | final`；
  - `prior_scores => [logit | undefined]`，与 `context` 对齐（只在 `context_mode => paper` 的最终轮给）；
  - `context_ids => [id]`（打分器要做缓存或去重时用）。
- 分仍是 logit；论文的打分器回概率 ⇒ 宿主用 `prob_to_logit/1`。
- 判据文字：论文档缺省用论文的「答案链必要证据」判据（附录 D 的英文原句 + 中文译文，由 `criterion_lang => en | zh` 选），紧凑档维持现行中文判据。
  论文消融：换成「同主题」判据 R@10 −1.75。
- 新组合子 `bitcask_sag_judge:with_concurrency(J, #{max => N})`：把 `with_batching` 切出的批并发发出（Erlang 进程，保序收集）；论文的请求并发是 10。

---

## 5. 词与名字

### 5.1 切词：jieba 搜索模式 + 拉丁连写词

`bitcask_sag_segment:segmenter/1` 新选项 `mode => precise | search`（缺省 `precise` = 现行），`latin => split | keep_connected`（缺省 `split` = 现行）：

- `search`：在 DAG 最优路径的结果上，对长度 > 2 的词补上词典里有的 2 字子词，长度 > 3 的再补 3 字子词（jieba `cut_for_search` 的规则）；子词排在原词前面。
- `keep_connected`：`half-ounce`、`A.H.G.` 这类由 `-` `.` `'` 连接的拉丁串整个保留为一个词，同时补上其中长度 ≥ 2、含字母的部分（论文附录 D）。
- **对拍用 bitcask 自己的 jieba**：实测（2026-12-02）bitcask 的 jieba 分析器索引侧与查询侧都是搜索模式（「中华人民共和国图书馆」⇒
  中华 华人 人民 共和 共和国 中华人民共和国 图书 书馆 图书馆），但拉丁连写词照样拆开（`half | ounce | A | H | G`），与论文不同；名字表也接不进去。
  ⇒ 切词仍在 Erlang 侧做（名字表与拉丁规则要可控），测试里用 `bitcask:analyze/3`（jieba 库）核中文部分逐词一致。
- 切词器影响入库的词 ⇒ 换了 `mode` / `latin` / 名字口径就要重建索引；后端记切词器指纹（§9）。

### 5.2 名字：两种口径

`name_mode => token | phrase`（后端选项，写进布局；流水线跟随后端的能力 `phrase_names`）：

- `token`（现行）：宿主名字表里的名字切词时并成一个词，入索引就是一个编码过的词；df 走 `term_stats`，精确、快。适合中文卡名 / 别名。
- `phrase`（论文）：名字的各个词**单独入索引**；名字是查询期的短语词：
  - 识别：问题与种子句子的**原文大小写**上跑 `bitcask_sag_terms:latin_names/1`（论文的大写规则），再加宿主名字表（中文名字的词边界交给搜索模式切词）；
  - 出现关系 M(d, t)：bitcask 位置索引上的**短语匹配**——实测 `search_phrase(<<"alice paul">>)` 与布尔短语叶子 `(+"alice paul" bob)`
    在 whitespace 库上都只命中连续出现的那篇（libbitcask `index_positions` 缺省开）；
  - df：短语没有 `term_stats` ⇒ 用 `search_phrase` 取命中数，上限 `phrase_df_cap`（缺省 10000，到上限当作很常见，idf 按上限算）；
    论文统计显示四分之三以上的激活词 df ≤ 58，计数成本可接受；每次查询内按名字缓存；
  - tf：种子正文逐句数短语出现次数，名字的组成词不再单独计（同现行）；
  - 每词列表：布尔短语叶子 `(+"w1 w2" any…)`。
- 两种口径的库不能互开（入库的词不同）⇒ 布局里记 `name_mode`。

### 5.3 df 与 N 的口径

论文：df(t) = **正文**含 t 的单元数，N = 单元数。现状：缺省字段（标题 + 小标题 + 正文合并）的统计。
本稿：后端新选项 `df_field => default | body`（论文档 `body`）；`body` 时 `term_stats` 走 bitcask 的命名字段统计（`bitcask:term_stats(Idx, <<"body">>, Terms)`，
与 `search_fields` 的 `body:t` 同口径），N 取缺省字段的文档数（= 单元数）。短语 df 只能在缺省字段上数（`search_phrase` 不分字段），记为已知差异。

### 5.4 名字修复（论文 §3.2 / 附录 D）

两条规则，都只在名字**没有词面命中**（df = 0）时才动：

1. **去重音别名**：标题里有 `René Descartes`，问题写 `Rene Descartes` ⇒ 用标题的写法。
2. **最长标题短语**：多词扩展名字（如 `Ernest Hemingway Foundation`）在未访问过的单元里没有命中 ⇒ 换成它里面最长的、有命中的语料标题短语。

落在 bitcask 上：

- 后端写单元时，把标题规范化（NFKC + 小写 + 空白归一）写进 `sag.graph` 的 KV：`tt/<规范化标题>` → 计数，`ta/<去重音折叠>` → 原写法列表；
  与单元的登记表在同一个原子批里写（`put_units` 的第 ③ 步），删单元时扣减。
- 规则 1：`ta/<fold(名字)>` 点查 → 候选写法逐个过 `term_stats` / 短语 df，取第一个 df > 0 的。
- 规则 2：名字的连续子短语（词数 n ⇒ n(n+1)/2 个，名字通常 ≤ 6 个词）按长度从长到短点查 `tt/`，命中且在未访问单元里有短语命中的取第一个。
  不建全语料标题自动机（50 万篇规模时常驻内存太大），全部走 KV 点查。
- 旧目录（没有 `tt/` `ta/`）打开时扫一遍 `u/` 家族补建，布局版本升到 `erl-2`（§9）。
- `attach` 模式：宿主给 `title_aliases => fun(Name) -> [写法]` 与 `title_phrases => fun(Phrase) -> boolean()`；不给就不修。

---

## 6. 用到的 bitcask 能力

| 能力 | 用在哪 |
|---|---|
| `bitcask:term_stats/3`（缺省字段 / 命名字段） | 真实 N / df；论文档 df 取 `body` 字段（§5.3） |
| `bitcask:search_bool/2,3,4`（`+t` / `+"短语"` 叶子） | 每词列表：候选 = 含该词，排序 = 共享 OR 查询的 BM25（§3.5） |
| `bitcask:search_phrase/3` + 位置索引 | `phrase` 名字口径的出现关系与 df（§5.2） |
| `bitcask:search_fields/4` | 初召（标题 2 / 小标题 2 / 正文 1，同论文） |
| libbitcask 14.0.0 S82（逐段检索全局统计） | 多轮的每词列表在新写入后排序正确——本库报上游、已修，论文档依赖它 |
| `bitcask:checkpoint/1` | 写入时删了东西就封口，df / N 立刻归正（现行） |
| KV 原子批 | 标题表 `tt/` `ta/` 与单元登记同批写（§5.4） |
| `bitcask:analyze/3`（jieba 库） | 切词搜索模式的对拍（§5.1，测试用） |
| meta 过滤 | 宿主的 `filter` 透传到初召与每词列表（现行） |
| `bitcask:search_hybrid` / 向量 | 可选初召（`pool_fn`）。论文：BGE 首段把池子 R@10 从 54.50 提到 64.05，最终只 +0.14 ⇒ 论文档缺省不用 |
| 并发读（dirty NIF、读不加锁） | `search_concurrency` 个 Erlang 进程并行跑每词检索（论文 8 线程）；结果按词序收 |

**bitcask 不足、本稿的处理**：

- 没有「按 key 排除」的检索过滤 ⇒ 每词检索过取 `n = need + |Visited|` 条再在 Erlang 侧剔（论文档 `Visited` 至多约 340 条，可接受）；
  若实测慢，再给 libbitcask 提「key 集合排除」的反馈（不在本稿范围）。
- 没有布尔 / 短语的批接口 ⇒ Erlang 侧并发（上一条）。
- 短语没有 `term_stats` ⇒ 用命中数（§5.2），有上限。

---

## 7. 切块辅助（可选）

`bitcask_sag_chunk:split(Text, #{target => 1000, max => 1200, overlap_sentences => 1})` ⇒ `[#{body, start_byte, end_byte}]`：按 `bitcask_sag_terms:sentences/1`
的句子边界攒到约 `target` 个码点、不超过 `max`（单句超长整句保留），相邻块至少重叠一句（论文 §3.2）。纯函数，宿主用不用随意；不改后端。

---

## 8. 预设

| 函数 | 用途 |
|---|---|
| `compact_defaults/0` | 现行（CPU 打分器） |
| `paper_defaults/0` | 论文表 10：pool 100、judge1 100、judge2 100、seeds 10、accept_floor undefined、terms 20、protect 5、hops 2、rescore pool、context_mode paper、context 10、context_chars infinity、final paper、final_new_cap 20、ctx_mode sum、tie_break rrf_first_rank、k 100、lanes []、search_concurrency 8、判据 = 论文原句 |
| `tool_defaults/0` | 论文 Agentic SAG2 调 SAG2 的口径：论文档 + `hops => 1`、`k => 20`。**只是参数**——将来 Erlang Agent 把它当工具调；本稿不做 Agent |

切词器与名字口径是后端 / 切词器的选项，不在流水线预设里；论文档配套建议：`segmenter(#{mode => search, latin => keep_connected})`、后端
`name_mode => phrase`、`df_field => body`。

---

## 9. 兼容性

- 紧凑档逐位不变：现有 57 个测试不改；`defaults/0` 不变（§13 问 1）。
- 打分器请求多出的键都是可选的，老打分器不受影响。
- 后端布局：`sag/schema` `erl-1` → `erl-2`（新增 `tt/` `ta/` 家族；`sag/seg` 记切词器指纹 + `name_mode` + `df_field`）。
  - 打开 `erl-1` 目录：扫 `u/` 补建标题表、写指纹、升 `erl-2`（一次性，单元数量级的点读）；
  - 指纹与本次打开给的切词器不符 ⇒ `{error, {segmenter_mismatch, Stored, Given}}`（入库的词不一样，查不准）；宿主重建或给 `allow_segmenter_change => true` 自担后果。
- `attach` 模式没有布局，不受影响；新能力靠宿主传函数（§5.4）。

---

## 10. 测试与验证

1. **轮次机制单测**（内存后端 + 可预测的假打分器）：H = 0 / 1 / 2 / 3 的停止条件；Expanded 不重复；池子组成（P + A + C）；上下文两种口径的内容；
   最终轮 New ≤ 20、池子大小；同分规则；`max_judgments` 截断；每轮 version 核对；trace 的 rounds。
2. **Algorithm 1 手算对拍**：10 篇左右的小语料，手算每轮的种子、激活词、候选、上下文，与 trace 逐项比。
3. **SAG-Wiki oracle 多轮**：夹具里的 4 个用例带 `rounds`（每轮 ids / terms / term_scores / queries），参数 candidate_k = 3、seed_k = 1、L = 2、
   max_hops = 2——现在有多轮了，按夹具参数 + 夹具里的分数当打分器跑：比每轮的激活词与候选集合（BM25 实现不同，只比集合、不比分；
   切词差异照旧单列）。这一步也用来定 §3.5 的「重激活」读法与 §3.2 最终池的先后。
4. **切词对拍**：`mode => search` 的中文部分与 `bitcask:analyze(jieba, query)` 逐词一致（同一词典）；`keep_connected` 的拉丁用例（`half-ounce`、`A.H.G.`）。
5. **名字**：`phrase` 口径的命中 / df / tf / 每词列表；两条修复（去重音、最长标题短语）；标题表随写入 / 删除维护、旧目录补建。
6. **紧凑档回归**：现有全部测试。
7. **规模与成本**（基准脚本，不进 eunit）：论文档在 1 万 / 10 万单元上每问的检索耗时、判定数（应 ≤ 340）、`search_concurrency` 1 / 8 对比。
8. **效果评估（可选，S2-9）**：移植一个最小指标模块（R@k、AE@k）+ MuSiQue 夹具脚本（不进产物），给接入真打分器之后量用。没有 Jev 时数字不会与论文相同。

---

## 11. 分刀（建议）

| 刀 | 内容 | 判据 |
|---|---|---|
| **S2-1** | 流水线多轮骨架：§3.1 状态、§3.2 循环、`hops` / `rescore` / `max_judgments`、trace rounds；紧凑档逐位不变 | §10-1、§10-6 |
| **S2-2** | 共享上下文 `paper` 口径、最终轮 `paper`、`prior_scores` / `round` 请求键、同分 `rrf_first_rank` | §10-1、§10-2 |
| **S2-3** | 预设 `compact_defaults` / `paper_defaults` / `tool_defaults`；论文判据文字（中英）；`with_concurrency` | §10-1 |
| **S2-4** | oracle 夹具多轮对拍；据此定「重激活」与最终池先后两处读法 | §10-3 |
| **S2-5** | 切词 `mode => search`、`latin => keep_connected`；bitcask jieba 对拍 | §10-4 |
| **S2-6** | 后端 `df_field => body`；每词检索并发 `search_concurrency` | §10-6、§10-7 |
| **S2-7** | 名字 `phrase` 口径（识别、短语出现 / df / tf、每词列表）；布局 `erl-2` 与切词器指纹 | §10-5 |
| **S2-8** | 名字修复两条 + 标题表（`tt/` `ta/`）维护与旧目录补建；`attach` 的函数口 | §10-5 |
| **S2-9**（可选） | 切块辅助 `bitcask_sag_chunk`；指标模块 + MuSiQue 夹具脚本；规模基准 | §10-7、§10-8 |

S2-1～S2-4 只动流水线与核（不碰后端布局），可先合；S2-5～S2-8 动切词器与后端布局，各自独立；S2-9 随时。

---

## 12. ⛔ 不做

| 项 | 为什么 |
|---|---|
| Agentic SAG2（生成式 LLM 把 SAG2 当工具多次调用） | 仓主定只做非 Agent 部分；只给 `tool_defaults/0` |
| 打分器适配器（Jev / Noul、精排、小模型） | 同前：打分器由宿主或将来的 Agent 接；本库只有接口 |
| 全语料标题自动机 | 50 万篇规模内存太大；名字修复走 KV 点查（§5.4） |
| SQLite / FTS5 后端 | 仓主此前定不做；论文的 FTS5 能力用 bitcask 的布尔 / 短语 / 命名字段统计替代 |
| 改 libbitcask | 本稿只用现有接口；「按 key 排除」等若实测需要，另提反馈 |

## 13. 已定（仓主 2026-12-02，按建议）

1. `defaults/0` 仍是紧凑档；论文档显式用 `paper_defaults/0`。
2. 后端 `name_mode` 缺省 `token`；论文档配套时用 `phrase`（S2-7）。
3. 论文档判据缺省英文原句（`paper_criterion(en)`，原句取自 oracle 夹具里的 Jev 请求），中文语料用 `paper_criterion(zh)` / `paper_criteria(zh)`。
4. S2-9 暂不做（没有真打分器时数字没有参照意义）。
5. 接受 `erl-1` → `erl-2` 打开时补建标题表的一次性成本（S2-8）。

## 14. 落地记录（S2-5～S2-8，2026-12-02）

- **S2-5**：`mode => search` 与 bitcask 的 `jieba` 分析器（同一份词典，查询侧）逐词对拍；`latin => keep_connected` 与 oracle 夹具的切词用例
  逐词一致（只差参考实现 unicode61 把 café 拆成 caf + é 的那一处）。keep_connected 下 oracle 用例 0、1、3 逐轮对上；用例 2 的激活词
  `a.h` / `g alston` 是参考实现大写名字正则把 A.H.G. Alston 拆错的伪迹，不照搬。
- **名字表与指纹**：`without_names/1` 只去掉**多词**名字。中文名字照旧整词——无词典 / 未登录时单字合并随上下文变（「林舟」单独是一个词，
  在长句里是两个单字），拆开没法稳定地按短语对上。`fingerprint/1` 不含名字表（名字表随语料增删，不该挡住打开），目录记录 =
  指纹 + `name_mode`。
- **S2-6**：`df_field => body` 用 `bitcask:term_stats(Idx, <<"body">>, …)`，N 另问缺省字段；每词检索并发走 `bitcask_sag_par:pmap/3`
  （与打分器批并发共用）。
- **S2-7**：词是不是短语由 `bitcask_sag_query:term_tokens/2` 判（索引切词器切出来不含它本身 ⇒ 短语）；bitcask 后端用布尔短语叶子
  `"w1 w2"`，有短语时 any 查询也走布尔（失去字段权重，同 `must` 那一路）；内存后端存每个字段的词序列算短语出现次数。
  流水线在后端有 `phrase_names` 时：问题词用去掉多词名字的切词器，桥接词切词器另加种子原文与问题里的大写名字，ctx 算句子词集时把名字的
  组成词也算上（`bitcask_sag_terms` 的 `name_words`）。
- **S2-8**：规则 1 在 idf 处做（idf 为 0 的词本来会被丢掉），改写记录在一次扩展内有效，桥接词行换成标题写法、原写法放 `raw`；
  问题里的名字有别名时把别名的词并进问题词。规则 2 在每词列表里做：多词词在未访问单元里没命中 ⇒ 依次试最长的标题子短语，取第一个有新命中的，
  命中的 `why` 是子短语。标题表在第 ③ 步同批维护，登记表记 `titles`；`erl-1` 升级扫 `d/` 前缀一次。
- 选项 `name_repair`（论文档 `true`、紧凑档 `false`）；紧凑档原有测试不改、全过。

## 15. 落地记录（S2-9，2026-12-02）

- **切块** `bitcask_sag_chunk`：按 §7。句子区间用新导出的 `bitcask_sag_terms:sentence_spans/1`（与 `sentences/1` 同一个正则）；长度按码点；
  body 是原文切片、去首尾空白，带字节区间。重叠句加下一句超过 `max` 时那一次不重叠（否则推不动），这是论文没写的边界。
- **指标** `bitcask_sag_eval`：按论文 §4 的定义（R@k = 前 k 个不同来源里支持段落的比例、宏平均；AE@k = 支持段落全在前 k 的题的比例，
  即 HippoRAG 的 AR@k）；跑法、汇总、报告、存档、抽样移植自 Keelson `clj-sag-eval`，另加每问判定次数；枢纽剔除 / 点名标注 / 图包装
  是 Keelson 宿主（锦书、观澜）的需求，没搬。模块放在 `test/`（仓主定不进产物；脚本启动时编进内存），数据集脚本在 `scripts/`，也不进产物。
- **MuSiQue 脚本** `scripts/musique_eval.escript`：HippoRAG `reproduce/dataset/musique{,_corpus}.json`（1000 题、11,656 段，与论文同），
  金标准 2648 段全部能按 标题 + 正文 唯一对到语料。论文口径后端入库 4 s。读数（2026-12-02）：BM25 R@10 49.53（论文 54.50）；
  sag2 + 合成 gold 打分器 R@2 77.96 / R@5 91.35 / AE@10 79.50、每问 272 次判定、p50 80 ms；没打分器时 sag2 退成检索序（≈ BM25）。
  BM25 差的 5 点来自 FTS5 与本库 BM25 的实现差异（未调；紧凑口径后端 47.25 更低）。真打分器经 `--judge mod:M` 接入后才能与论文的 Jev 数字比；
  System One 协议的决策模型（本地 Laya 或云上）用 `--judge s1` 接入（打分器 `test/bitcask_sag_systemone_judge.erl`，不进产物）。
  论文档的墙钟预算 `budget_ms` 缺省不限（真打分器一问要几十秒到几分钟，限时会在第一轮后截断、没有多跳扩展）。
- **规模基准** `scripts/scale_bench.escript`：合成语料（Zipf 词表 + 两词大写名字串成链）。1 万单元每问 p50 148 / 127 ms
  （search_concurrency 1 / 8），10 万单元 282 / 175 ms；判定 / 问 272（1 万）、338（10 万），最多 340——与论文约 331 同量级、在 §10-7 的上限内。
