# Bitcask 路线图（Roadmap）

English: [`ROADMAP_EN.md`](ROADMAP_EN.md)。详细子任务拆分与历史见 [`TASK.md`](TASK.md)。

状态图例：✅ 承诺（will do） · ⚠️ 备选（candidate，按 gate 决策）。

---

## 16.1.2 落地

### libbitcask 升级 15.1.1 → 15.1.2 ✅

submodule 升到上游 `99ef3d1`（tag `15.1.2`）。上游统一库内短暂读打开：`bitcask.meta`、同义词表、jieba 词典探测、整文件读与检索
checkpoint 均原子带 `CLOEXEC`。上游 PATCH：C / C++ ABI 与盘上格式不变（`SOVERSION` 仍 15），本库 NIF / Erlang API 无需源码改动。
明细见 TASK.md M39。

## 16.1.1 落地

### libbitcask 升级 15.1.0 → 15.1.1 ✅

submodule 升到上游 `dd21486`（tag `15.1.1`）。上游统一检索入口的边界 `k` 口径：`k = 0` 回空、`k` 极大不报错、`_ex` 分页
`k + offset` 饱和。上游 PATCH：C / C++ ABI 与盘上格式不变（`SOVERSION` 仍 15），本库 NIF 无需源码改动；Erlang 门面一直把
`k <= 0` 回落成默认 `10`、把超大 `k` 夹到 `1_000_000`，不触发上游旧边界。明细见 TASK.md M38。

## 16.1.0 落地

### libbitcask 升级 15.0.0 → 15.1.0 ✅

submodule 升到上游 `a4bffbf`（tag `15.1.0`）。上游修复：并发打开同一目录时，空写 / merge 锁文件可能被当成陈旧锁删掉，
导致两方同时拿锁——现在锁文件一出现就带 pid，回收也先换名核验；`release_quiet` 不删别人的锁。高亮片段改为以命中为中心，
带上下文并吸附 UTF-8 / 空白边界，`fragment_size` 明确按字节计。上游 MINOR：C / C++ ABI 与盘上格式不变（SOVERSION 仍 15），
本库 NIF 无需源码改动。明细见 TASK.md M37。

## 16.0.0 落地

### 向量生成拆为独立应用 bitcask_vector + llama.cpp v1.1.1 ✅

embedding provider（openai / anthropic HTTP、本地 llama）、embedder 进程 / 池、本地嵌入 NIF 与 llama.cpp 子模块从核心拆到
`apps/bitcask_vector/`（独立 OTP 应用、独立 CMake 工程）；核心只留 embedder 契约 `bitcask_embedder`，`{embedder, _}` 写法不变，
openai / anthropic / 进程引用在运行期按模块名解析。向量存储与检索（HNSW / IVF-RaBitQ / DiskANN、`search_vector` / `search_hybrid`、
Cypher 的 `embedding`）是引擎能力，留在核心。llama.cpp 跟着应用走并升 v1.0.0 → v1.1.1（NIF 改用 `llama_batch_ext` + `llama_process`）。
libbitcask 已是上游最新 15.0.0，不需要升级。明细见 TASK.md C3。

## 15.2.0 落地

### bitcask_sag：论文档接真打分器 ✅

论文档的墙钟预算 `budget_ms` 缺省改为不限（工具档 60 秒、紧凑档仍 20 秒，每次调用可覆盖）——真打分器一问要几十秒到几分钟，原来的 20 秒让论文档在第一轮后
就被截断。加评估用的 System One 打分器（`test/` 下，不进产物；请求照论文参考实现的 Jev 请求，本地 Laya / 云上决策模型都能接）与 MuSiQue 脚本的
`--judge s1`。本地 Laya（约 3.5 亿参数、每题 1024 token）实测不适合当论文打分器，云上决策模型待接。明细见 TASK.md M36。

## 15.1.0 落地

### bitcask_sag：BM25 初召与论文对齐 ✅

bitcask 后端字段检索缺省改 BM25F（`field_scoring => bm25f`，要旧排序传 `per_field`）；切词器加英文口径（`stop_words => english` 换掉 jieba 停用词表——
它的英文部分含 first / name / major 等实词；`fold => true` 去重音），贴近论文 BM25 基线用的 SQLite FTS5 unicode61。MuSiQue 上 BM25 初召
R@1 / R@2 / R@5 / R@10 = 28.25 / 37.91 / 47.72 / 55.20（论文 28.71 / 37.50 / 47.66 / 54.50），一路过来 49.53 → 52.83 → 55.20。libbitcask 仍是 15.0.0，
核心与 `bitcask_cypher` 不变。明细见 TASK.md M34、M35。

## 15.0.0 落地

（原定的 13.3.0 与 14.0.0 都没有发出去，内容并入本版。）

### libbitcask 升级 13.1.2 → 15.0.0 + 分词 / 词统计接口 + BM25F ✅

libbitcask 先后升到上游 `13.2.0`（`5d69cf2`）、MAJOR `14.0.0`（`f1ccb92`）与 MAJOR `15.0.0`（`810b9c2`）：14.0.0 / 15.0.0 破坏 C++ ABI
（`SOVERSION` 14 / 15），本库从源码编、静态带入，不受影响；C API 只追加，盘上格式不变。接入上游新增的分词与词统计：
`bitcask:analyze/2,3`（用库自己的分析器切词，带偏移，查询侧带同义词展开）、`bitcask:term_stats/2,3`（与 BM25 打分逐位一致的
N / Σdl / df）；新接 BM25F 多字段检索 `bitcask:search_fields_bm25f/3,4,5`（先合成各字段词频、一次饱和，标题这类短字段加权不再被
放大）；`range` 批量取数改用上游的免分配批视图。上游修复：统计重定基准时查询缓存不失效（S81）、布尔 / 短语 / 近邻 / 模糊 / 通配检索
封口前按段内统计打分导致排序错（S82，本库报的）。明细见 TASK.md M31、M32、M33。

### 新应用 bitcask_sag：SAG 检索族 ✅

判定驱动的多跳检索（SAG2）+ 作者结构的图扩展，移植自 Keelson `clj-sag` / `clj-sag-bitcask`；只有能力，不带 agent 与模型。核心为它补了
`bitcask:search_bool/2,3,4` 与 `bitcask:checkpoint/1`。明细见 TASK.md C2 与 `apps/bitcask_sag/TASK.md`。

### bitcask_sag：按论文对齐的多轮检索 + BM25F 口径 ✅

论文档的多轮扩展（共享上下文重判、最终轮暂定分）、论文口径的词与名字（jieba 搜索模式、拉丁连写词、名字短语、正文 df、名字修复、
每词检索并发）、切块与 R@k / AE@k 评估；bitcask 后端可选 `field_scoring => per_field | bm25f`，论文档用 `bm25f`——MuSiQue 上
BM25 初召 R@10 49.53 → 52.83、AE@10 13.70 → 16.70。明细见 TASK.md M33 与 `apps/bitcask_sag/TASK.md` S2。

## 13.2.0 落地

### 图层布局 2：块目录外置 B+ 树 ✅

每组边在 KV 上成一棵 B+ 树：块按条数切，大组的块目录外置到 `d` 家族，写入量不再随度数涨。新库缺省布局 2（`g` 版本 2），旧版本
打不开；布局 1 库照旧可用，也可单向升级。明细见 TASK.md G17。

## 13.1.2 落地

### libbitcask 升级 13.1.1 → 13.1.2 ✅

libbitcask 升到上游 PATCH `13.1.2`（`90fdc5f`）：只动上游自己的记录与测试，库源码、C API、C++ ABI（`SOVERSION` 13）与盘上格式不变。
明细见 TASK.md M30。

## 13.1.1 落地

### 修复 git_subdir 下游构建 + libbitcask 升级 13.1.0 → 13.1.1 ✅

13.1.0 这个 tag 按 `git_subdir` 依赖时子模块初始化失败（hook 找错子模块路径，且 sparse checkout 下根目录 `third_party/` 没检出）；
hook 改为按物理位置算路径、悬空时先补 sparse 范围（明细见 TASK.md C1-5）。libbitcask 升到上游 PATCH `v13.1.1`（`8511c09`）：
只动上游测试、`check` 目标与文档，库源码、C API、C++ ABI（`SOVERSION` 13）与盘上格式不变。明细见 TASK.md M29。

## 13.1.0 落地

### 图查询语言 `bitcask_cypher` 与统一数据模型 ✅

openCypher 子集（读、写、变长与最短路、全文 `@@`、向量 `<=>`），三层：leex / yecc 前端 → 与语法无关的计划 → 执行器；写语句整条在
`bitcask_txn` 事务里。图层 API 与 Cypher 共用一个数据模型：同一个 id 空间（从 1 起、指定 id 推高水位）、标签存 meta、标签索引与顶点同批
维护。使用说明 `doc/cypher-zh.md`，明细见 TASK.md Q2。

> 2026-11-24：Cypher 查询层已拆为同一仓库里的独立应用 `apps/bitcask_cypher/`（见 TASK.md C0），使用说明与明细随之搬到
> `apps/bitcask_cypher/doc/`、`apps/bitcask_cypher/TASK.md`；统一数据模型（`graphdb_model`）留在本库。

### libbitcask 升级 12.1.0 → 13.1.0 ✅

跨上游 12.2.0 / 13.0.0：S69 原子批删除的批头区间（本库提的反馈）、S70 后台落段、S71 / S76 扫描与 range 按索引位置映射读（range 变成
快照语义）、S73 重开重放不回填原文缓存、S75 扫描免分配批视图。13.0.0 破坏 C++ ABI（`SOVERSION` 13），本库从源码编、无影响；C API
与盘上格式不变。submodule 切到上游 `v13.1.0`（`02aa247`）。明细见 TASK.md M28。

## 12.1.0 落地

### libbitcask 升级 12.0.3 → 12.1.0 ✅

上游 S67：恢复不再截断已封口的数据文件（坏区跳过接着读，只有崩溃写者的活跃文件才截断）；带过滤的 HNSW 检索在预算耗尽时退到
精确扫描（≤ 2^20 个节点时回满）；新增候选集内的精确向量排序。上游 S66：行落进 run 之后的点查提速。既有 C API、C++ ABI
（`SOVERSION` 12）与盘上格式不变。submodule 切到上游 `12.1.0`（`1caee1a`）。

### `bitcask:vector_rank/3,4` ✅

在给定的一组 key 里按向量相似度精确排序（NIF `cask_vector_rank` → `Cask::rank_by_vector`）。为「候选先由别处给出、再按向量排序」
的查询准备（图 + 向量、全文召回后重排）。明细见 TASK.md M27。

## 12.0.3 落地

### libbitcask 升级 12.0.2 → 12.0.3 ✅

上游 S65：点查命中提速——memdelta 点查索引换成开放寻址的平表，活跃文件的命中读走只读映射（仅 Linux / FreeBSD）。
经 NIF 命中一次由 1.3～2.0 µs 降到 0.26～0.73 µs（库里 1 千～40 万个未落盘 key）。C API、既有 C++ ABI（`SOVERSION` 12）
与盘上格式均不变。submodule 切到上游 `12.0.3`（`d995557`）。

### 图层读写路径与 NIF 调度 ✅

邻接读直接在头 / 块的二进制上按方向、类型挑组并一遍解出；hub 的块目录保持二进制、二分定位；定宽条目表在会话里保持二进制，
单条增删直接拼接；批量加边接着上次的位置插入；小的原子批直接在普通调度器上跑。连同上游的点读提速：`out_edges` 约 4 → 2 µs，
单条 `put_edge` 约 17 → 8 µs，20 万度 hub 上 `put_edge` 255 → 20 µs、`neighbors` 102 → 9 ms。盘上格式与 API 不变。
明细见 TASK.md G11～G13、M26。

## 12.0.2 落地

### libbitcask 升级 12.0.1 → 12.0.2 ✅

上游 S64：范围迭代器的 memdelta 排序视图改增量维护（不可变有序段 + 小尾巴），每次写之后的第一次
range / 迭代不再把全部未落盘行拷一遍、排一遍（40 万未落盘行时扫 1 行 80 ms → 13 µs）。C API、既有
C++ ABI（`SOVERSION` 12）与盘上格式均不变。submodule 切到上游 `12.0.2`（`ab9b51f`）。

### 图层 hub 路径性能 ✅

`del_vertex` 删 hub 由 O(度数²) 降到线性（20 万邻居 450 s → 2.1 s）；分块顶点的邻接读改按块目录逐块
点读（`limit` 只读用到的块）；读头不再为全部块 key 建表；`put_edges` / `del_edges` 排序键加上 dst
（hub 装载 15.3 s → 3.5 s）。盘上格式与 API 不变。明细见 TASK.md G10。

## 12.0.1 落地

### libbitcask 升级 12.0.0 → 12.0.1 ✅

上游 S63：原子批先整体裁决、再在一个索引临界区发布，对并发读者整批可见（此前逐 key、
按 key 字节序生效，graph 同一顶点会「头先于块」，读者可能读到半个批）。C API、既有
C++ ABI（`SOVERSION` 12）与盘上格式均不变；merge 竞争拒批后整批重试；check-only 批
不写字节、不分配 LSN、不升级 `bitcask.meta`。submodule 切到上游 `12.0.1`
（`c364cd3`）。

### 图层写路径的读集校验 ✅

随升级解除「写会话可能基于半个批覆盖块」的上游缺陷；graph 层另保留显式防护：写会话
条件覆盖整个读集（改过的头、读过的块、读过没改的顶点），`#{consistent => true}` 在读集
版本校验后返回。确定性回归 `apps/bitcask/test/graphdb_batch_isolation_tests.erl`。

## 12.0.0 落地

### libbitcask 升级 11.0.0 → 12.0.0 ✅

跨上游 11.1.0 / 11.1.1 / 11.2.0 / 12.0.0。上游 12.0.0（S62）给 meta 加了字符串数组（类型标记 5）和
`Contains` / `ContainsAny` 过滤；`meta::MetaValue` 变体追加 `StringArray`，C++ ABI 破坏（`SOVERSION` 11→12）。
本仓库 NIF 直接用 C++ 头面，这次不是「重编即可」：`decode_meta` 补数组分支，`encode_meta` 收 `[binary()]`，
filter 认 `contains` / `contains_any`；`bitcask_query` 的 `where` 同步这两种条件，二级索引对数组字段整体编码
（只服务 `exists`）。⚠️ 目录写入数组后 `bitcask.meta` 懒升 v7，本库 ≤ 11.x 打不开；不写数组的目录不受影响。
submodule 切到上游 `12.0.0`（`62dd725`）。

### merge_only 旁车合并检索库 ✅

上游 11.1.1（S58 / S59）修好检索库经 `merge/2,3` 整次合并的永久挂死，以及跨进程旁车合并后写者读不到被搬走的
key；M22 遗留的「合并后检索不变」端到端用例已补。同版并入 M22：`merge/2,3` 与 `open/2` 共用分词选项归一
（jieba 缺省词典目录、字符串 `dict_path`）。

### 文档部分更新与高亮 ✅

接入上游 11.2.0（S60 / S61）：`update_doc/3`（补丁 `#{fields, meta}`，`delete` 标记删除，返回 `{ok, Lsn}`，
冲突 `{error, conflict}`）与 `search_fields_highlight/2..5`（`search_fields_attributed` + `[{Field, [Snippet]}]`）；另接 `search_text_highlight/2..4`
（上游 S13-D3 / S53，`cold => load | skip`，缺省 load）。

## 11.0.0 落地

### libbitcask 升级 10.0.0 → 11.0.0 ✅

上游 S56 修复 `search_fields` 的两处打分口径：每字段统计改为跨段聚合、文档长度
改取该字段自身词数，`search_fields` 与 `search_text` 分数逐位一致，重开前后排序
不再漂移。这是 C++ ABI 破坏（`FieldSegmentView` / `SealedSegment` 布局变化，
`SOVERSION` 10→11）；C API 与盘上格式零改动。⚠️ 既有库的 `search_fields` 分数
与排序会变，不提供旧口径开关。本仓库 NIF / Erlang 门面零改动，源码级依赖重编
即可；submodule 切到上游 `11.0.0`（`862d735`）。

## 10.0.0 落地

### libbitcask 升级 9.0.0 → 10.0.0 ✅

上游 C++ ABI 破坏：`MetaConfig` / `MetaError` / `SearchLayerConfig` 追加成员，
`SOVERSION` 9→10；C API 纯加法、C ABI 兼容，`bitcask.meta` 新增可选 C2 分析器
记录，盘上格式仍 v5/v6。修复 ngram 高亮恒空与多词 / 重叠 token 漏标；9.1.0 修复
旧封段 fallback 写进进程 CWD。本仓库 NIF / Erlang 门面零改动，重编即得；子模块
切到上游 `10.0.0`（`46da576`）。

## 9.0.0 落地

### libbitcask 升级 8.1.0 → 9.0.0 ✅

上游 C++ ABI 破坏：`bm25::DocTable` 新增带默认实现的 `fill_eval_meta()` 虚函数，
`SOVERSION` 8→9；C API、盘上格式与 C ABI 零改动。向量检索的两处静默错误修复——
merge 后 `clone_live` 重连 0 层图，live / meta filter 改为 HNSW 与 DiskANN 的遍历期
过滤。本仓库 NIF / Erlang 门面零改动，重编即得；子模块切到上游 `9.0.0`
（`d164744`）。

## 8.0.0 落地

### libbitcask 升级 7.0.3 → 8.0.0 ✅

上游 MAJOR（S46 原子批条件写）：C API 纯加法，C++ 头面追加成员与带缺省值的形参，
`SOVERSION` 7→8，盘上格式零改动。门面新增 `get_with_ord/2`、带条件的批 op
（`absent | {ord, N}`、`check`）、`put_batch_atomic/3`（`return_ords`），事务层新增
`read_guarded/3`（版本守卫，直通写与事务写可混用）。子模块切到上游 `8.0.0`（`eade59e`）。

### 图层 v2：一个顶点两个 KV ✅

设计 `doc/graph-adjacency-pack-design-zh.md`。邻接表打包进一个 value（hub 分块），
key 数从「3 × 边数」降到「2 × 顶点数」；写边 = 两端头的条件写 + 冲突重试，并发不丢边、
不再要求单写者；一跳读取一次点查。代价是写放大（度数 50 时每边日志约 3×）。盘上
破坏性变更：`graphdb_migrate:v1_to_v2/2,3` 离线迁移。

## 7.0.3 落地

### libbitcask 升级 7.0.2 → 7.0.3 ✅

上游 PATCH：索引管线改为 key + LSN 裁决与分片并发应用，并修复大 `put_batch`
死锁、`close()` 逃生门、checkpoint 覆盖水位高估和旧 OKI BM25 分数漂移。C API
签名、盘上格式与 ABI 零改动，`SOVERSION` 保持 7；C++ 头面须同版重编。Erlang
门面新增 `index_stale_dropped/1` 诊断，子模块切到上游 `7.0.3`（`ce7ce13`）。

## 7.0.2 落地

### libbitcask 升级 7.0.1 → 7.0.2 ✅

上游 PATCH：修复 Windows `atomic_rename` 的共享冲突，并把 MSVC 的大端读取切到
标准 `std::byteswap`。C API 签名、盘上格式与 ABI 零改动，`SOVERSION` 保持 7；
Linux / macOS 行为不变，NIF / Erlang 代码零改动，子模块切到上游 `7.0.2`
（`76aa98d`）。

## 7.0.1 落地

### libbitcask 升级 7.0.0 → 7.0.1 ✅

上游 PATCH：修复迭代器用过之后再写一次导致 `flush_index` 永久阻塞的问题。
C API 签名、盘上格式与 ABI 零改动，`SOVERSION` 保持 7；NIF / Erlang 代码
零改动，子模块切到上游 `7.0.1`（`c7117df`）。

## 7.0.0 落地

### libbitcask 升级 6.9.1 → 7.0.0 ✅

C++ ABI 破坏，`SOVERSION` 6→7：OKI 改为分级后台归并，读视图整体不可变发布，
run bloom 加大，`StatusInfo` 追加归并诊断字段。C API 既有签名零增删改，盘上格式
零改动，新旧可互开。核心 NIF 不直接使用变更的内部 C++ 接口；NIF / Erlang 代码
零改动，重编即可。

### llama.cpp 升级 b11434 → v1.0.0 ✅

本地嵌入后端（opt-in）子模块升级：`5e03bdd` → `b1b770d`（tag `v1.0.0`，ggml 1.0.0）。
NIF 用到的 llama / ggml 公开接口仍在；两目标全路径构建通过，NIF 源码零改动。

## 6.9.1 落地

### libbitcask 升级 6.9.0 → 6.9.1 ✅

上游 PATCH，正式收录 6.9.0 后的本地 merge-only OKI readiness 修复。
公共 C++ / C API、盘上格式与 ABI 零改动，`SOVERSION` 保持 6；NIF / Erlang
代码零改动，子模块切回上游 `6.9.1`（`66609a7`）。

## 6.9.0 落地

### libbitcask 升级 6.8.1 → 6.9.0 ✅

上游 MINOR：OKI-only 权威、data-only recovery，内存 KeyDir 与 hint 写路径退役。
既有 C++ / C API 签名与 ABI 零破坏，`SOVERSION` 保持 6；新
`kIndexCorrupt` / `BITCASK_ERR_INDEX_CORRUPT` 追加在尾部。本仓库把 registry 换成
`IndexRegistry`，透传 `{error, index_corrupt}`，多 Cask 同目录共享语义不变。

## 6.8.1 落地

### libbitcask 升级 6.8.0 → 6.8.1 ✅

上游 PATCH，纯内部内存结构变更：全局 DocMap 改为 live-only store，热点覆盖写的内存
随 live docs 而不是历史写入增长（上游 1M 次覆盖写仅 1 个 live doc 的 RSS 净增约
0.0625 MiB）。C API / 公共头签名、checkpoint sidecar 格式与盘上格式零改动；NIF /
Erlang 代码零改动，重编即得。

## 6.8.0 落地

### libbitcask 升级 6.7.1 → 6.8.0 ✅

上游 MINOR，纯增量：结构化文档可以读回 `put_doc` 写入的命名字段，字段检索能回答
「命中发生在哪个字段」。本仓库透传为 `bitcask:get_doc/2` 与
`bitcask:search_fields_attributed/2,3,4`。C API 既有入口布局零改动、`SOVERSION`
保持 6、盘上格式不变。

## 6.7.3 落地

### libbitcask 升级 6.7.0 → 6.7.1 ✅

上游 PATCH，纯缺陷修复：Windows 上 merge 之后 `close` 不删退休数据文件（排水排在释放
mmap 读句柄之前，`DeleteFileW` 对被映射文件必败；现在排水挪到释放句柄之后，滞留路径
记错误日志不再静默丢）。C API 零改动、`SOVERSION` 保持 6、盘上格式不变；Linux 上
`unlink` 映射文件本就成功，行为不变——本仓库零代码改动，重编即得。详见
[`TASK.md`](TASK.md) M17。

## 6.7.2 落地

### libbitcask 升级 6.6.2 → 6.7.0 ✅

上游只动 C API：新增 `bitcask_shutdown`（拆进程级后台线程，供 `dlopen` 类宿主卸载动态库）与
`BITCASK_ERR_BUSY`，外加 4 个内部助手不再泄进动态符号表。NIF 不走 C API；`on_unload` 照
`bitcask_shutdown` 的步骤拆 Search 池 / TBB（实测效果有限，见 CHANGELOG）。`SOVERSION` 保持 6，盘上格式不变。详见 [`TASK.md`](TASK.md) M16。

## 6.7.1 落地

### 结构化查询 DSL + libbitcask 6.6.1 ✅

值是要分词的字符串，Mnesia 那种 match spec / QLC 套不上：全文条件只能交给倒排，
结构化条件只能写在 meta 上。所以做成 DSL 加一个小规划器——`bitcask_query:q/2`
把 key、全文、meta `where` 三类条件拆开，选一个索引驱动，`where` 下推给引擎。
`where` 的 BEAM 侧求值与引擎 MetaFilter 逐条一致，测试拿检索下推、range 下推、
BEAM 求值三条路径互相对照。

做的过程中按代码对账，找出上游 5 处问题，报到 libbitcask
`feedbacks/2026-10-06-meta-filter-query-gaps.md`：带 filter 的检索静默少返回、同分
top-K 选取和输出顺序不一致（offset 翻页会出重复页）、迭代器解出 meta 又丢掉、
filter 只挂在三种检索上、没有只按 meta 筛选的扫描。上游 6.6.1 全部收下，这边随即
适配：新增各检索的 filter 参数版本与 range 的 `want_meta` / `filter`，查询层删掉
为绕开这些问题写的补丁。

### llama.cpp 升级 b10859 → b11434 ✅

本地嵌入后端（opt-in）的子模块升级：`ca86fb2` → `5e03bdd`（tag `b11434`），ggml 0.23 → 0.26。
不涉及 libbitcask，核心 `bitcask_cpp.so` 不变。NIF 源码零改动：用到的 51 个 llama/ggml 接口
全都还在，没有被弃用的。CPU 版本数（14）和 Vulkan 自动探测都没变。真实模型跑 llama 测试
25/25 通过；CPU 嵌入短查询 33–35 → 22 ms，语义自检差值 0.590 与升级前一致。

## 6.7.0 落地

### 事务层：提交中途放锁修复 + 幂等键 ✅

- **修复**：`txn_commit` 是 dirty NIF，调用方被 kill 时 DOWN 先于批落盘送达，
  v1 按 DOWN 放锁 → 丢更新。现在带**提交令牌**（NIF 资源）进 NIF，令牌析构（只
  发生在 NIF 返回后、或排队中被 kill 且 NIF 永不执行后）才通知 locker 放锁；
  调用方死在提交途中的事务成为 orphan，锁留到通知到达。`no_sync` 吞吐与修复前
  持平（中途试过的 committer 进程方案慢 25–30%，已替换）。
- **幂等键** `{idem_key, K}`：同键至多提交一次，标记与数据同批原子提交；
  `idem_lookup/2`、`idem_purge/2`。

设计：`doc/txn-layer-design-zh.md` §4.5 / §4.5.1。

### 全项目审查：正确性 / 性能 / 构建测试 / 清理 ✅

六路并行审查（KV 门面、graphdb、锁管理器、embedder、C++ NIF、构建测试）约 70 条，
分四档全部落地（`TASK.md` R1–R4）：

- **正确性 12 条**：NIF `cask_close` 与在途调用 / 迭代器的 use-after-free（改为
  shared_mutex + 迭代器 keep 父资源）、NIF 无异常屏障（`bad_alloc` 直接
  `std::terminate` 节点）、`encode_meta` 布尔编成 null、merge 调度器一用就崩、fold
  家族撞裸原子 `case_clause`、stream 读完不释放迭代器、`del_vertex` 跨批计数器
  不收敛、计数器读错误被当 0、`register_etype` 并发合并两种边类型、坏选项打崩整个
  locker 组、embedder 池永远选 `_0` 且线程超订、CI 跑不过。
- **性能**：range 少一次 dirty NIF / 跳、fold 批量化、NIF 调度分类修正、locker
  多 key 事务 +35%、PageRank O(N+M)、新 API `bitcask:put_docs/2` 走一次
  `embed_batch`、HTTP 分块并发。
- **构建 / 测试**：子模块钩子不再重置本地提交、`rebar3 clean` 不再全量重编 C++、
  可关 LTO、换 OTP 自动重配；全量 eunit 38 s → 约 13 s。
- **清理**：删无调用者的 NIF 与旧 embedder API、rebar2 / Basho 遗留；NIF 错误形态
  统一（⚠️ 两处形态变化见 CHANGELOG）。

⚠️ 最低 OTP 提到 **27**（stdlib `json`）。

## 6.5.1 落地

### 事务协调层：2PL + 死锁检测 + 重跑（含前缀锁、分片、victim 启发式）✅

引擎原子批只有 A+D 没有 I；`graphdb` 的 deg/degi 计数此前靠"调用方自觉
串行"。6.5.1 在 BEAM 侧补齐 Mnesia 三件套，**引擎零改动、零新依赖**：

- **P1**：`bitcask_txn:transaction/2,3` + `read/write/delete/abort`；pdict 写缓冲、
  提交为一条 `txn_commit` 批；wait-for 图推导式死锁检测（不存边表）；
  `{retries,N}` + 抖动退避重跑；`{timeout,Ms}` 跨重跑总预算；`index_fun`。
- **P2 前缀锁**：`lock_prefix/3`、`prefix_range/2,3`——重叠记录集模型（无意向
  锁），持覆盖锁再要其下锁免费；`graphdb` 的 `out_edges_txn`/`del_vertex_txn`。
- **P3 分片 + victim**：profiling 证明单 locker 26k txn/s 平线后才动手；
  N 分片（默认 8）、前缀锁每分片各拿一份、跨分片 DFS"先写边再检"不漏报、
  释放异步 cast；受害者 = 环上最年轻、年龄跨重跑不变。
- **消费**：`graphdb` 事务式 API 全套，并发加边计数精确；加边 vs 删点随机
  交错的全图不变式测试。
- 两个被压测逼出来的实现坑记在 `TASK.md` X1-5/X1-7：locker 记录里放持有锁
  列表是 O(n²)（ETS 整条拷贝）；同一 cask 重复灌边走 upsert 路径会把基准读歪。

设计：`doc/txn-layer-design-zh.md`（§11 实现对账、§12 前缀锁、§13 分片/victim）。
不做：环境式 API（显式 Tx 更清楚）、跨 cask 事务、MVCC 读视图（见设计 §2）。

## 6.5.0 落地

### 图处理层 ✅

`graphdb` + `graphdb_analytics`（KV per-key 图存储 + 内存 CSR 分析层），随
libbitcask 6.3.2 → 6.5.0。详见 `doc/graph-layer-design-zh.md` §12 与 CHANGELOG。

## 6.4.0 落地

### 本地嵌入：`slots => K` 并发槽位 + 设备选择只认独立 GPU ✅

两个产品决定，都只动本地嵌入后端（opt-in），核心 KV/检索零变化。

- **`slots => K`（新配置）** — `instances` 表达设备拓扑，`slots` 表达并发度：
  K 个同配置 worker，配置原样透传（不注入 `gpu_index`），K 份权重 = K 路真正
  并发的 forward。实现零新机制——复用既有池 + proxy 的 least-queue 挑选，
  这正是 select_devices 设计注释里"N 句柄 = N 路并行，上层开 N 个句柄"那条
  路的配置化。起不满就死（意图声明语义）；与 `instances` 互斥，冲突当场拒。
  ⚠️ "一份权重多 context" 是更好的终局（省 K−1 份权重），但需要新的 NIF API
  形状（llama_context 不可跨线程共享），留作有实测诉求再动。
- **iGPU 不参与 GPU 加速** — 随 b10859 的 `IGPU` 设备类型，`select_devices`
  的 `== GPU` 过滤天然把核显排除；没有独显直接走 CPU。这是升级后"顺手就
  对了"的一条，但要防退化：过滤点已用源码注释钉死（`!= CPU` 的"简化"会
  静默把核显拉回来）。设备表 `type` 同步扩为五档，核显现形为 `igpu`，
  `gpu_count` 不计——诊断时不再出现"核显在列表里却算不出 GPU 数"的糊涂账。
- **首版即被自家测试抓住的一个真 bug**：冲突检查（slots + instances 同时给）
  原本放在 `resolve_instances` 里，而 slots 分支在它之前就返回——那条检查
  永远不可达。新测试当场红，修在 `resolve_groups`。教训同 M12-1：**新分支
  的前置检查必须跟着分支走，不能留在旧路径里**。

---

## 6.3.2 落地

### llama.cpp 升级 b10257 → b10859 + CPU/Vulkan 构建复核 ✅

本地嵌入后端（opt-in）的 vendored 依赖刷新，**不涉及 libbitcask**——核心
`bitcask_cpp.so` 零变化。submodule `22dc605` → `ca86fb2`（tag `b10859`）。

- **NIF 零改动** — `nif_llama.cpp` 的 llama.h / ggml-backend.h 符号面（含较新
  的 `llama_model_n_embd_out` / `llama_get_memory` / `llama_n_ctx_seq`）、
  注入的全部 `GGML_*` / `LLAMA_*` 选项、后端子目录布局在 b10859 全部在位。
  这验证了 5.1.0 的一条设计判断：NIF 只压在 llama/ggml 的**稳定公开面**上，
  vendored 升级就应当是纯重编。
- **三档构建全路径复核** — CPU-only（`vulkan_built => false` +
  `cpu_only_build` 诊断如实）、CPU+Vulkan（AUTO 自动开，shader 现编，
  `libggml-vulkan.so` 落 priv/）、Vulkan 运行期（强制可见设备下枚举/上报/
  选择全通）。**llvmpipe 默认被上游过滤**（只认 Discrete/Integrated GPU）
  是设计行为不是回归——软件渲染的 Vulkan 设备跑不动推理内核。
- **原地升级的残骸** — ggml 0.18 → 0.23，旧 pin 的 `libggml-*.so.0.18.0`
  留在 priv/（SONAME 链指新文件，无害；`rebar3 clean` 清除）。记一笔：
  opt-in 后端做版本钉死（tag pin）的代价之一是升级即换 SONAME，priv/ 平铺
  目录没有 GC，文档里明说比装聪明清理好。

---

## 6.3.1 落地

### 跟随上游 6.3.0 + 6.3.1 ✅

submodule `f002e58` → `d3d7ac8`（tag `6.3.1`）。对 Erlang 调用方**无 API 变更**
（既有 C API 与 C++ 公开头签名/枚举/布局零改动，`SOVERSION` 保持 6，盘上格式
不动、无迁移），NIF 源码零改动，重编即得。但**新增构建依赖 ICU**，两处随动：

- **ICU 取代 utf8proc（上游 S38）** — NFKC_Casefold、Unicode 字符属性与文本
  编码转换（GB18030 等）改由 ICU 提供。默认 `BITCASK_ICU_PROVIDER=auto` 走
  系统 ICU 开发包（本机 76.1 即可，要求 ≥ 60）；vendored `third_party/icu`
  是 380 MB 的 `update = none` 子模块，`--recursive` 有意跳过，只作回落。
  **CI 五个 job 的 apt 列表补 `libicu-dev`**；`rebar.config` 头注释同步
  （utf8proc 例子过时）。
- **索引 ↔ Unicode 版本绑定** — `bitcask.meta` 保留字节 `[12]/[13]` 记建索引
  时的 ICU/Unicode 主版本（全零=未记录，零升级模式，无迁移），重开不一致
  只告警不拒开。值得记一笔：**分词 = NFKC_Casefold 表 = ICU 版本**——系统
  ICU 随发行版漂移时召回悄悄变少且无显式症状，这是 utf8proc 时代（版本钉死
  在源码里）没有的新故障类；要复现性就钉 vendored。
- **S39 C API 增量（上游）** — 多字段文档 `bitcask_put_doc_ex`、meta 编解码
  （encode/lookup/iter，调用方不再手拼 varint）、search 分页
  `search_text_ex` / `search_phrase_ex` / `bool_search_ex`、高亮
  `bitcask_search_text_highlight`。Erlang 门面暂未开到——没有调用方诉求，
  先不让 API 面为「可能有用的绑定」扩表；有需求再随小版本加。

---

## 6.2.2 落地

### 跟随上游 6.2.2 ✅

纯可移植性 PATCH：把上游编译到 **libc++**（FreeBSD 15 / macOS 的默认标准库）上。
对 Erlang 调用方无 API 变更，对本仓库（GCC/libstdc++）**连生成的代码都不变**——
重编即得。

- **`AtomicSharedPtr<T>` 移植 shim** — 四处 `std::atomic<std::shared_ptr<T>>`
  站点改走新头 `bitcask/detail/atomic_shared_ptr.hpp`。有 P0718R2 的标准库
  （libstdc++）上它就是 `std::atomic` 的别名，逐字零开销；libc++ 至今没有那个
  偏特化，落到互斥量兜底。这是本次唯一动到公开头的改动，且只换类型别名。
- **`atomic_ref<const T>` / bundled TBB 头的 `-Werror`** — 两条同类的
  「libstdc++ 恰好接受、libc++ 不接受」，都在上游收口。本仓库走系统 TBB，
  第二条无感。
- **一条真 UB 被 libc++ 抓出来** — `IndexPool.TimeoutReturnsFalseAndDoesNotHang`
  里的 `ReducerGate` use-after-scope，Linux 上一直是绿的（libstdc++ 静默放过
  「解锁未持有的 mutex」），libc++ 直接 SIGILL。值得记一笔：这类跨标准库编译
  的价值不只是多一个平台，还包括把静默 UB 变成必现失败。

FreeBSD / macOS 本身不构成本仓库的交付面（NIF 只在 Linux 构建），带入的是
上面那条 UB 修复与移植层本身。

---

## 6.2.1 落地

### 跟随上游 6.2.0 + 6.2.1 ✅

对 Erlang 调用方**无 API 变更**（C API 与 C++ 公开头零改动，`SOVERSION` 保持 6，
盘上格式不动、无迁移），重编即得。值得记一笔的三件：

- **撕裂尾部（torn tail）覆盖** — 写入偏移锚定到最后一个完整 record，崩溃 /
  掉电后尾部半条 record 不再被当成有效数据。这是本次升级里对生产最有价值的一条。
- **符号链接 workaround 删除** — 上游全部路径改用 `PROJECT_SOURCE_DIR`，被
  `add_subdirectory` 嵌入时不再解析到下游仓库树里。这件事**只能在上游修**：
  CMake 进子目录作用域会重设 `CMAKE_SOURCE_DIR`，下游覆盖无效。
- **锁文件加了第二行** — 进程实例令牌，防 PID 复用误判 stale lock（POSIX 恒为
  `0`）。刻意加成第二行而不是扩第一行，于是两个解析器（只读首行）新旧双向兼容。

Windows 移植（MSVC 原生 x64）本身对本仓库不构成交付面——本仓库的 NIF 不在
Windows 上构建；带入的是它顺手做的那批 Linux 也吃得到的加固（io seam、运行期
SIMD 探测、GCC 14 告警清理）。

---

## 6.1.0 落地

### OKI 不可用按成因拆码 ✅

`range` 的「索引不可用」从一个 `no_index` 拆成两个：

- `{error, no_index}` — 索引在**本句柄上本就不建**（只读 / `merge_only` 打开一个
  从未建过 OKI 的目录）。读写方式重开即自动建。
- `{error, index_rebuild_failed}`（新）— 可写 open 时**试建而败**（IO / 环境
  问题，细节在 log 里）。修完环境重开重试。

> 拆的理由是**补救方式不同**，不是为了精确而精确。合成一个码时，调用方唯一
> 合理的处理是「没索引 → 回落到全表扫」——这对两种成因都说得通，但第二种其实
> 是环境坏了、值得告警，而合成码把这个信号抹掉了。
>
> ⚠️ 两者都没有被压成空结果 `[]`：`index_rebuild_failed` 意味着**数据在、索引
> 不在**，返回空是实打实的数据丢失假象。OKI 只是派生缓存——这两种情况下
> `get` / `put` / `fold` 全部照常，只有 range 不可用。

上游 6.1.0 是 MINOR、纯增量：新枚举值**追加在 `CaskError` 尾部**，既有值不动
→ C API 数值映射不偏移，ABI 未破坏（`SOVERSION` 保持 6），盘上格式零变更。

---

## 6.0.0 落地

### 升级 libbitcask v5.0.0 → 6.0.0 ✅

一次跨上游 **5.1.0 + 6.0.0** 两版。ABI 破坏（`CaskOptions` 新增
`keydir_cache_entries` → 结构体布局变更，`SOVERSION` 5 → 6），但本仓库是源码级
依赖（submodule + `add_subdirectory`），重编即可，不存在链接旧 `.so.5` 的问题。
上游公开 API 对本仓库既有触点是**纯增量**——NIF 一行不改就编过。

> ⚠️ **存量目录必须先离线迁移**。上游 5.1.0 的 hint 内嵌 ord flag-day 把
> `bitcask.meta` v4 → **v5**，本仓库 5.x 写出的目录用 6.0.0 打开会被**干净拒绝**
>（绝不按新语义把旧字节读坏）。迁移是非破坏性的，data 文件硬链接、字节零改动，
> 只重生成 hint + meta，幂等可重跑：
>
> ```sh
> _build/cmake/libbitcask-build/bitcask_migrate hintord <旧目录> <新目录>
> ```
>
> 反过来不成立：6.0.0 写出的目录不能被旧版打开。升级请单向进行。

### 有序范围查询：`range/2,3` + `range_fold/5` ✅

按 key 字典序遍历 `[Lo, Hi)`，代价 **O(range)** 而不是 O(全表) 过滤（上游实测
10 万 key、选择性 1/256：8.0 ms → **0.53 ms**）。底座是上游 S33 的 OKI 有序 key
索引（派生缓存，校验不过即整体弃用重建）。`{prefetch, N}` 批量并发取值，只改
取值时机、**输出序与内容不变**。

> ⚠️ 一致性是 **per-key 弱一致**（与 `parallel_scan` 同档），不是 `fold/3` 的
> 快照语义——迭代期间的并发写可能部分可见。这是刻意的取舍：要 O(range) 就不能
> 冻结 keydir。需要快照的调用点继续用 `fold`。

### 跨崩溃原子批与多键事务：`put_batch_atomic/2` + `txn_commit/2,3` ✅

崩溃/掉电后**整批要么全生效要么全不生效**（盘上批头声明区间，恢复时区间不完整
即整批截断），无意图日志写放大。`txn_commit` 在其上加一层校验（非空 / key 非空 /
key 不重复 / 不占用 `_txn:` 前缀），违反即 `{error, {invalid_option, Msg}}` 且
**零副作用**。

> ⚠️ **只有 A 和 D，没有 I，也没有 CAS**。事务中间态对并发读者可见；键集重叠的
> 并发提交无定序保证，需应用层串行化。别把它当数据库事务用。
> ⚠️ **首次调用把目录 meta 懒升级为 v6**，此后不能被早于上游 5.1.0 的读端打开。
> 从不调用的目录停留在 v5，与旧读端双向互开——这个「用了才升」的设计让不需要
> 原子批的部署完全不受影响。

### keydir 磁盘驻留：`{keydir_cache_entries, N}` ⚠️（opt-in，默认关）

keydir 降级为热点缓存，点查权威走 缓存 → memdelta → BCOK v2 run（内嵌 bloom +
块 LRU，冷 get ≤2 次 pread）。上游 1 亿 `doc:` key 实测：常驻 11 GB →
**加载峰值 1.14 GB / 重开 0.80 GB（-90%）**，热 get/put/merge 零回归。

> 默认 `0`（不限 = 现状全内存）。⚠️ 首次在未带 Level B 戳的目录上开启会**全量
> 重建 OKI**（open 慢一次）；`merge_only` 旁车与 Level B 目录**互斥**。
> 本仓库只做了选项透传与冒烟，**大库上的实测归属上游数据**——真要在生产上开，
> 先在自己的数据形态上量一遍。

### 错误 detail 透传 ✅

`bitcask:open/2` 的失败现在带得上原因：`{error, {io_error | invalid_option,
DetailBinary}}`。此前上游那两类「只有消息、没有 errno」的故障分别塌成
`{error, unknown}` 与 `{error, error}`，信息全丢——而纪元门禁的迁移提示正好走
这条路。**其余故障形态一律不变**（尤其 `{error, write_locked}` 仍是裸 atom）。

---

## 5.1.0 落地

### 本地嵌入后端（llama.cpp / ggml）✅

在 BEAM 进程内直接算 embedding，不经 HTTP 端点。产物是**独立的第二个 NIF**
`apps/bitcask/priv/bitcask_llama.so`，与核心 `bitcask_cpp.so` 互不依赖；**默认不构建**
（`BITCASK_WITH_LLAMA=1`），关掉时构建产物与 5.0.0 一字不差。新增 submodule
`third_party/llama.cpp`（tag `b10257`）。**本次不涉及 libbitcask 升级**，无 ABI
变更、无盘上格式变更。

定位是**另开一档**而不是替换 HTTP 端点：CPU 上跑得动的是 0.6B / 1024 维这一类，
换档 = 落库维度变了 = 全量重建索引。实测（8 vCPU、`Qwen3-Embedding-0.6B-Q8_0`、
`n_ctx=512`）查询 33–35 ms、文档（276 token）≈ 890 ms。

> ⚠️ **ggml 的 `GGML_ASSERT` 是 `abort()`**，在 BEAM 里等于整个 node 连同所有打开
> 的 cask 一起没。分成两个 `.so` 不能隔离这一点（同进程），只能把可预期的失败挡
> 在 llama 之前（路径 / 池化 / token 数）。真要进程级隔离只能上 port —— 那正是
> 现有的 HTTP 端点方案。不能接受这条就继续用 HTTP 档。

### 独立 embedder 进程 ✅

`bitcask_embedder_server`（gen_server）+ `bitcask_embedder_proxy`（provider）。
`open/2` 的 `{embedder, _}` 现在也接受进程引用。一次解决三件事：**权重只装一份**
（此前每 `open` 一次建一个 ctx）、**生命周期有主**（`bitcask:close/1` 不关
embedder，进程的 `terminate/2` 才关）、**串行本来就是要的**（`llama_context` 非
线程安全，gen_server 单进程语义就是这个约束）。

两档 embedder 就此分清：HTTP 档（`openai` / `anthropic`）无状态、请求该并发，
**不需要配置任何进程**；内置档有状态、必须串行，走进程。共享逻辑收进
`bitcask_embedder_util`（此前 openai / anthropic 各有一份逐字重复的拷贝）。

> ⚠️ 配了 embedder 却起不来（GGUF 路径写错、pooling 解析成 NONE …）会让整个
> bitcask application 起不来，**这是有意的**——静默降级成没有嵌入能力，要等到
> 检索结果不对才发现，那时候库已经写脏了。为此 `bitcask:open/2` 也不再吞掉
> `application:start` 的失败（返回 `{error, {bitcask_app_start_failed, _}}`）。

### GPU（NVIDIA CUDA / Vulkan）✅

服务器产品的取舍是**性能优先、体积不是约束**：CUDA 架构覆盖 Maxwell..Blackwell
不收窄成 native，CUDA 运行时随包平铺进 `apps/bitcask/priv/`——换掉的是"目标机缺 libcublas →
ggml 静默跳过 → 降级纯 CPU"这一整类不报错的故障。

**构建期探测 SDK，运行期探测显卡** —— 这两件事在**不同的机器**上发生（构建机常常
没有卡，部署机常常没有 SDK），所以分开做：

- **构建期**：`BITCASK_LLAMA_CUDA` / `BITCASK_LLAMA_VULKAN` 各自 `AUTO|ON|OFF`
  （默认 AUTO，探到 SDK 就编入，两个可同时开）。构建期事实烧进 `.so`，由
  `build_info/0` 自报。⚠️ Vulkan 的 AUTO 必须 loader / `glslc` / SPIRV-Headers
  **三个**都确认再开——ggml-vulkan 那两个 `find_package` 都是 `REQUIRED`，只探到
  一个就打开会直接把构建炸掉。
- **运行期**：由 Erlang **自己**按 `backend => auto`（CUDA > Vulkan > CPU）挑第一个
  真的有 GPU 的后端族，`n_gpu_layers` 默认也是 auto。**不需要按机器改配置，也不
  需要脚本**——部署机上既没有这个仓库也没有 cmake。
- `gpu_status/0` 把两者对到一起：`ok` / `cpu_only_build`（要重新构建）/
  `no_gpu_device`（要装驱动）。只看运行期分不清这两种，而修法完全不同。

> ⚠️ **只选一族是正确性要求，不是策略。** CUDA 与 Vulkan 同时编进包里时两者各自
> 枚举同一张物理卡（一张 4090 = `CUDA0` + `Vulkan0`），`devices=NULL` 会让 llama
> 把它当成两张去切分模型层——不报错，只是显存重复占用 + 莫名其妙的慢或 OOM。

**多卡：默认只用一张，走数据并行。** llama 的 `split_mode` 默认是 `LAYER`（把层切
到所有卡上）。对嵌入模型那是反优化：0.6B 权重一张卡装得下，切开只多出跨卡传输，
还把 N 张卡的并行浪费在**一条串行**的请求路径上（一个 `llama_context` 同时只服务
一次前向）。嵌入要的是数据并行——按 `backend_info/0` 的设备表开 N 个 embedder 进程、
各绑一张卡（`gpu_index`），正好对上"一句柄 = 一 context = 串行"的结构。真需要模型
并行（大模型单卡装不下）才配 `split_mode => layer`。

**多卡：一卡跑全部 layer，N 个 instance（数据并行）。** `bitcask_embedder_pool`
按 application env 的 `instances => [0,1,2,3]` 起 N 个 embedder 进程，各绑一张卡。
llama 的 `split_mode` 默认 `LAYER`（把层切到所有卡上）对嵌入模型是反优化：0.6B
一张卡装得下，切开只多出跨卡传输，而且**一个 `llama_context` 同时只服务一次前向**
——切完之后 N 张卡仍然只在处理 1 个请求。数据并行才是要的：N 个请求真并发，单卡
显存占用仍是一份权重。

> ⚠️ **协调者不在热路径上。** 池是个 **supervisor**，不转发任何 `embed`：worker
> 用稳定注册名注册（重启后名字不变，缓存不失效），调用方直接打 worker，中间零跳。
> 让一个进程去 `gen_server:call` worker 的话，它自己就成了新的串行点，N 个 worker
> 等于白开。
>
> `instances` 可以是显式卡（组）列表，也可以是 `auto`（provider 探测：**枚举到的、
> 且装得下模型的**卡）。`per_gpu => K` 在此基础上同卡开 K 个 context（显式选项，
> 无实测数据不默认）。
>
> ⚠️ **失败策略不对称，有意如此**：显式列表 = 全都必须起来（写下卡号是意图声明）；
> `auto` = 尽力而为，起不来的跳过、一个都没起来才失败。配套 `status/1` 报
> requested / started / missing —— 尽力而为必须配得上说得出来。
>
> ⚠️ `auto` **不猜"该用哪几张卡"**：可见性由 `GGML_CUDA_DEVICES` /
> `CUDA_VISIBLE_DEVICES` / `GGML_VK_VISIBLE_DEVICES` / 容器透传控制，那是运维侧的
> 标准手段。没有可用卡时退化成一个不绑卡的 CPU instance，不报错。
>
> ⚠️ **启动串行**（N 次模型加载）。故意没做并行/懒加载——那样 worker 的启动失败会
> 绕过 supervisor 的启动期检查，而"配了却起不来就让 application 死"正是靠它成立的。

**单卡装不下的三条出路**：部分卸载（`n_gpu_layers => N`，首选）/ 跨卡
（`instances => [[0,1]]`，拿并发换容量）/ 换量化档。加载前有一次**粗检**，明显
装不下时报 `{error, {model_too_large, _}}` 并列出出路——但绝不用它自动决定
`n_gpu_layers`（算错就是静默少卸载几层）。不做这一步的话，装不下的表现是 llama
OOM → 回落 → **整体退回纯 CPU**。

**批量 embed** `embed_batch/2` ✅：llama 后端一次 decode 喂多条序列，逐条返回结果。
`bitcask_embedder` 的可选回调，provider 没实现就退化成逐条，调用方无感。池化时一批
会拆开并行打到各 worker。⚠️ `n_ctx` 必须乘上 `batch_size`（llama 的 n_ctx 是所有
序列共享的总预算），否则一开批量就把每条文本的可用长度悄悄缩小 N 倍。
HTTP 档（openai / anthropic）也实现了原生批量：一次请求带数组，`max_batch` 切块。
⚠️ 响应**按 `index` 字段归位不按返回顺序 zip**——按顺序 zip 会把向量配到别的文档上，
不报错、维度也对。顺带把两个 HTTP provider 完全重复的请求/解析收进
`bitcask_embedder_util`，解析做成纯函数并补了 14 条不打网络的单测（此前只有一个
默认跳过的手动用例）。

**默认不开**：实测短文本 7.0x / 中文本 2.9x，但测量时机器有外部满载进程，安静机器
上倍数会小得多，长文本档无可信数据——开之前在自己的硬件上量。

构建期 SDK 探测脚本 `apps/bitcask/scripts/detect-llama-backends.sh`：CMake 只会说"没找到"，它说
**缺哪个包**并给出带上探到的开关的构建命令。

> **Vulkan 构建路径已实测**：开发机上有 Vulkan SDK（1.4.309），AUTO 探到并编入，
> `apps/bitcask/priv/libggml-vulkan.so` 落地。因为这台机器没有 GPU，`gpu_status/0` 给的是
> `no_gpu_device` 而不是 `cpu_only_build`——**这正是构建期/运行期分离要区分的那两
> 种情况，本次是用真实数据验证的**。
>
> ⚠️ **CUDA 编译与真实 GPU 运行路径仍未实测**（开发机无驱动无 toolkit，Vulkan 也
> 只是编出来、没有卡可跑）。已验证：两条 AUTO 探测分支、构建期宏注入与自报、无
> GPU 时的诚实诊断、`backend`/`gpu_index`/`split_mode` 的校验与错误路径。

### 后续候选 ⚠️

- **`bitcask_embedder` 加可选 `close/1` 回调**（按 gate）：让 `bitcask:close/1`
  能自动释放 `{Provider, Cfg}` 那条路建的 ctx。当前用进程形态规避，动核心 API
  的收益不明显。
- **批量的可信定标**（按 gate）：现有数字是在有外部负载的机器上测的，比值被放大，
  长文本档没有可信结论。安静机器上重测一遍才能给出该不该默认开的建议。
- **多卡实测**（按 gate）：池的机制已用 mock provider 测透，但**多卡上的真实 GPU
  行为没跑过**（开发机无卡）。`gpu_index` 越界检查、卡组的 `mp.devices` 传递、
  `split_mode` 的实际效果都只验证了参数路径。
- **ROCm / SYCL 后端**（按 gate）：ggml 都有，与 Vulkan 同一个接法。要不要加取决于
  实际部署里有没有这类卡。

---

## 5.0.0 落地

### libbitcask 升级到 v5.0.0 ✅

submodule 由 v4.1.0 升至 **v5.0.0**（64 位时间戳 flag-day：`tstamp` / `expiry_at`
全链路 u32 → u64，Y2038 前瞻；`SOVERSION` 4 → **5**，ABI + **盘上格式**双破坏）。
本仓库版本同步对齐 5.0.0。

盘上格式全面换代：data record header 23B → 27B、DocValue v3 → v4、hint `BCH3` →
`BCH4`、keydir 快照 BCKS v2 → v3、`bitcask.meta` v3 → **v4**（门禁：旧 u32 纪元库
干净拒开，绝不按新偏移静默读坏旧字节）。随库修复极大 `expiry_secs` 下 u32 求和
回绕致全库 key 误判过期。NIF 适配仅 2 处（迭代器 `tstamp` 返回改
`enif_make_uint64`）；对 Erlang 调用方无 API 变更。

> ⚠️ 存量旧库迁移：上游统一迁移工具 `bitcask_migrate tstamp64 <src> <dst>`
> 非破坏性离线迁移（`detect` 子命令先探测纪元），无须重灌数据。

---

## 4.0.0 落地

### libbitcask 升级到 v4.0.0 ✅

submodule 由 v3.1.0 升至 **v4.0.0**（S32 向量双引擎 + S29-11-②④ AVX2 int8 内核 +
磁盘段 UB 审计；`SOVERSION` 3 → **4**，`bitcask_options_t` 布局变更 ×2 = ABI 破坏，
**源码级完全向后兼容**——NIF 重编即正确）。本仓库版本同步对齐 4.0.0。

新增 `open/2` 选项 `{vector_engine, hnsw | ivfrq | diskann}`（向量双引擎，建库时
选定并持久化进 `bitcask.meta`）、向量引擎调优选项（`hnsw_m` / `hnsw_ef_construction` /
`hnsw_build_nav_int8` / `vector_rebase_min_docs` / `vector_ivf_nlist` / `vector_ivf_nprobe` /
`vector_diskann_r` / `vector_diskann_l_build`）、`{auto_checkpoint_min_docs, N}`（崩溃恢复
重放窗口有界）。随库引入 IVF-RaBitQ-lite 引擎（100k/384d 查询 36.5µs、召回损失 ≤0.08pt）、
DiskANN 引擎（实验性）、AVX2 int8 点积内核（VNNI512→VNNI256→AVX2 分发，非 VNNI 机器全
int8 路径激活）、向量 ckpt 崩溃恢复有界（最坏 ~4.2M 条 → ≤320K 条）、HNSW `.qc8` 码字
mmap 化 + `clone_live` payload 外溢。`apps/bitcask/examples/` 增加 Wikipedia 检索库示例
（`wiki_hnsw` / `wiki_diskann` 双引擎对比）。

> ⚠️ ABI 破坏：soname `libbitcask.so.3` → `libbitcask.so.4`，下游须重新编译链接。
> 对 Erlang 调用方无破坏性 API 变更——未传新选项时行为不变（向量引擎默认仍 HNSW）。

---

## 3.1.0 落地

### libbitcask 升级到 v3.1.0 ✅

submodule 由 v3.0.0 升至 **v3.1.0**（S12 全库审计批次；`SOVERSION` 保持 **3**，
ABI 未破坏——向后兼容的功能新增）。本仓库版本同步对齐 3.1.0。

新增 `open/2` 选项 `{max_read_handles, unlimited}`（显式不限）、
`{auto_compact_dead_ratio, R}`（索引模式 reducer 线程内自动 compaction，posting list
内存随 churn 有界）、错误原子 `closed`（对已 close 的 handle 调用返回 `{error, closed}`）。
随库引入 read 句柄默认上限（`{max_read_handles, N}` 默认 `0` 由「不限」改为按
`RLIMIT_NOFILE` 自动推导）、`bitcask.meta` v2 → v3 加 CRC32、field.schema 加 FSCH v1
格式头 + CRC、C API 批量检索 ×3 + `parallel_scan` + `BITCASK_ERR_CLOSED`、`-Werror`
库构建护栏。

> ⚠️ 盘上格式前向不兼容：`bitcask.meta` 升至 v3（加 CRC32）。本版写出的库不能被
> 旧 3.0.0 打开；反向兼容——本版能读旧库（v2 meta 兼容读、legacy field.schema
> 自动升级为 FSCH v1）。升级请单向进行。

---

## 3.0.0 落地

### libbitcask 升级到 v3.0.0 ✅

submodule 由 v1.1.0 升至 **v3.0.0**（libbitcask 三套版本号统一：CHANGELOG = 库
`VERSION` = C API = `3.0.0`，`SOVERSION` 1 → 3）。本仓库版本同步对齐 3.0.0。随库
引入的 v1.2.0 引擎能力对图工作负载尤为相关：**`Cask` handle 多线程安全**（同一句柄
可被多 actor 共享：写路径内部串行化、读/搜索并发、`close()` fail-fast）、
**`parallel_scan` 全表并行扫描**（analytics / export / reindex，正合并行整图加载）、
批量检索、异步索引 MapReduce 流水线；meta 格式升至 v2。

消费侧适配（破坏性）：**移除运行期 `bitcask:set_synonym_map/2`**，同义词词典改为
`open/2` 的 open-time 不可变选项 `{synonym_file, Path}`（对齐 libbitcask
`CaskOptions::synonym_map`：开库一次性加载、构造后不可变 → 并发查询天然安全）。
NIF 重新编译链接（ABI `SOVERSION` 1 → 3）。

> ⚠️ ABI 破坏：soname `libbitcask.so.1` → `libbitcask.so.3`，下游须重新编译链接。
> 盘上格式：KV data/hint（meta v2）兼容；同义词运行期更换需重开库。

---

## 2.2.1 规划

### libbitcask 升级到 v1.1.0 ✅

submodule 由 v1.0.0 升至 v1.1.0（当时 libbitcask 最高版本；现已升至 v3.0.0，见上节）。对图工作负载（读多、
整图加载密集）的收益：稠密扁平 keydir（`ankerl::unordered_dense`，海量 key 省内存）、
256 分片锁改 `std::mutex`（多图并行加载不互锁）、单 `pread` 取值（整图一次 syscall）、
fstats 无锁发布 + `thread_local` scratch 复用。

消费侧适配：`SynonymMap::load_from_file` 改 `[[nodiscard]] bool`（NIF 失败回 `{error,
load_failed}`）；`StatusInfo::index_errors` 经新 `bitcask:index_errors/1` 透出（异步索引
漂移计数）；根 CMake 补 `unordered_dense` 依赖软链。

> ⚠️ v1.1.0 改了盘上搜索格式（`search.ckpt` / 倒排 v6 / 外存向量），v1.0.0 建的索引
> 目录需重建；KV data/hint（meta v2）不变。

### 图处理层（libbitcask 存储 + Erlang 执行）✅（设计 2026-09 重订）

> 设计文档：[`doc/graph-layer-design-zh.md`](doc/graph-layer-design-zh.md)

以 libbitcask 为单一存储、Erlang 为执行层的图存储方案。**KV per-key 版**，覆盖本节
原「CSR 整图一个 value」方案——其核心约束（keydir 无序、前缀扫描退化 O(全部 key)）
已被 6.0.0 的 OKI 有序 range 推翻：

- **Key 布局**：`n<vid>` 顶点 DocValue + `e<src><etype><dst><rank>` 出边 + `ei` 反向
  导航键，家族字节 + 定宽大端、零分隔符（字典序 = 数值序）；取邻居 = OKI 前缀 range，
  O(出度)；点查 = O(1) keydir。
- **写路径**：边经 `put_batch_atomic` 原子双写双向键（反向键值留空只做导航）；顶点走
  `put_doc`，BM25 / 向量检索免费生效；每写即持久，无检查点窗口与 `value_too_large`
  封顶。
- **执行模型**：无 owner 进程——共享 Cask 句柄并发读写；遍历在 BEAM 逐跳展开，
  frontier 进程级并行（一进程一 range 迭代器）；全图分析经 `parallel_scan` 物化内存
  CSR（旧 CSR 方案降级为 OLAP 缓存层）。
- **边界**：一跳成本比 CSR 切片慢 10–100×（图 OLTP 定位，全图迭代走物化层）；跨跳
  per-key 弱一致（全局快照只有 fold）；单 key ≤ 64 KiB；etype intern 需 open-time
  schema 或单进程注册。

阶段：P1 key codec + CRUD + 前缀遍历 → P2 BFS / k-hop / 双向最短路 → P3 属性过滤
遍历 + deg/et 索引 → P4 CSR 物化 + 样例算法 → P5 基准与一致性测试。
**落地（2026-09）**：P1–P5 全部实现——`graphdb`（codec/CRUD/遍历/计数器/et 索引/
etype registry）+ `graphdb_analytics`（CSR 物化 + PageRank/连通分量/SSSP）+
一致性语义测试 + `apps/bitcask/test/graphdb_bench`（稳态一跳 ~0.02 ms/op，未 flush memdelta
上 ~12 ms/跳——装载型负载装载后建议 checkpoint/reopen）。

---

## 2.2.0 规划

### libcask 独立库拆分 ✅

> 可行性评估：[`doc/libcask-extraction-zh.md`](doc/libcask-extraction-zh.md)

将 C++ 非 NIF 核心（`apps/bitcask/cpp/src/` + `apps/bitcask/cpp/include/`，24 源文件 + 45 头文件）独立为
`libcask.so` / `libcask.a`，当前 Erlang 项目仅保留 NIF 胶水层（`apps/bitcask/cpp/nif/`）依赖之。

现有架构已具备分离条件：
- C++ 核心零 `erl_nif.h` 依赖、零 `enif_*` 调用
- 构建系统已模块化（11 个 static library，`apps/bitcask/cpp/CMakeLists.txt` 支持独立构建）
- 耦合单向且极薄（NIF → C++，无反向调用；唯一桥接是 `CaskHandle { unique_ptr<Cask> }`）

**路径 A（C++ API 直出，推荐）**：导出 C++ 类，NIF 层直接 include，改动最小，保留 LTO。
**路径 B（C API 封装）**：额外 `extern "C"` wrapper，ABI 稳定，支持跨语言绑定（Python/Rust）。

### V7+ 向量优化 ⚠️

> 行业对标分析：[`doc/vector-ondisk-quant-design-zh.md`](doc/vector-ondisk-quant-design-zh.md) §9-11

- **DiskANN 式大规模架构**：V3.5 BCVS 快照已给 46× 加载提速；100M+ 规模需
  DiskANN 式「外存图 + PQ 粗筛 + SSD 精排」分层架构。
- **Product Quantization (PQ)**：离线训练管线是独立项目；V6.4.1 已留 seam。
- **Vamana / robust prune**：DiskANN 建图算法（α 参数 + robust prune）研究储备，
  磁盘友好性分析详见 §11。
- **HNSW 外存 mmap**：100M+ 规模问题是另一类设计（图结构分页 mmap + SSD 友好布局）。

---

## 2.1.1 已落地

围绕**向量库的内存 / 磁盘瓶颈**、**读路径**与**恢复持久化**的一组优化（P5–P15）。

### P5 — HNSW int8-only 内存模式 ✅

> 详细设计：[`doc/hnsw-int8-only-design-zh.md`](doc/hnsw-int8-only-design-zh.md)

**问题**：dot 模式下 HNSW 内存里同时存 f32 `vecs` + int8 `qcodes`（int8 为 VNNI
提速、反而 +25% 内存）；P3 落盘 int8 只省磁盘、不动内存——向量库的真正墙是内存。

**方案**：丢掉常驻 f32，建图 / 精排都走 int8（查询侧也量化、用 VNNI int8×int8），
opt-in `{vector_inmem_int8, true}`，可与 P3 落盘 int8 组合（盘 + 内存都省）。

**实测收益**（合成簇 dim=2560，`hnsw_test::Int8OnlyMemoryAndRecall`）：向量内存
**−80%（~5×）**，1M 向量 12.81 GB → 2.57 GB；代价 **recall@10 约 −3%**（1.0 → 0.9675）。

**子任务**：**P5a** ✅ `HnswConfig.inmem_int8` + NodeChunk 裁 vecs + 建图/查询/收缩全 int8 +
query 量化 + BCVS save/load 适配（盘仍存 f32）+ 非 VNNI 标量 int8 兜底；真实模式测试
`VectorQuant.Int8OnlyRealModeRecallAndRoundtrip` recall@10=0.9725、save/load round-trip 一致，
411 测试通过。**P5b** ✅ open 接线 `{vector_inmem_int8}`（NIF + erl 透传）+ meta offset[10] 持久化 +
重开一致校验 + kL2 拒绝 + 与 P3 落盘 int8 正交可组合；3 个端到端测试（open/search/reopen、
kL2 拒绝、quantized 组合）。**P5c** ✅（部分）召回 gate `Int8OnlyRecallGate_Dim2560`（真实
inmem_int8 + query 量化，dim=2560 recall@10=**0.9650**、红线 0.90）+ 默认定为 opt-in（默认
f32+int8）+ 用户文档（`bitcask.erl` 选项注释）；**未完**：真实 qwen3 语料复测须部署侧做
（CI 无 embedding 端点，合成簇代理）。415 测试通过。
**红线**：默认仍 f32+int8（召回优先）；int8-only 面向内存受限 / 大规模 opt-in。

### P6 — sealed 文件 mmap 只读路径 ✅

> 详细设计：[`doc/sealed-mmap-read-design-zh.md`](doc/sealed-mmap-read-design-zh.md)

**目标**：对 sealed（封口不可变）data 文件 mmap 只读——**零拷贝 + 免 pread syscall**，
直接用 OS page cache、**不双缓存**。**active 文件永远 pread**（append 增长对 mmap 不友好：
映射定长、SIGBUS-past-EOF、重映射移址）。

**子任务**：
- **P6a** `DataFile` sealed mmap 模式：sealed 首读 mmap 整文件、`read` 返回映射 span；
  active / 超额回退 pread；mmap 后 close fd（顺带缓解 read_files_ 的 fd 累积撞 ulimit）。
- **P6b merge 生命周期（重点）**：unlink 旧文件时**不立即 munmap**——靠
  `shared_ptr<DataFile>` 引用计数**延迟 munmap**（在途读者续命，Linux 上 unlinked-but-mapped
  仍可读）；merge 新文件 / active roll 成 sealed 后，下次经 `read_file` 懒加载重新 mmap。
- **P6c** `GetResultView` 持映射引用 + `mmap_limit`（文件数 / 字节）+ pread 兜底 + 32 位禁用。

**范式**：LevelDB SSTable——不可变文件 + 引用计数延迟删除 + mmap 限额 + pread 兜底。
**不变量**：只 mmap sealed（merge 只 unlink、绝不原地 truncate → 无 SIGBUS-on-truncate）。

**状态 ✅（核心落地）**：**P6a** DataFile sealed mmap（`read_mmap` 零拷贝、`DataFile::open`
新增 `mmap_enabled`、自定义 move/dtor 管 munmap、32 位 `sizeof(void*)<8` 禁用、纯 fold 的
recovery/merge/迭代器 pin 传 `mmap_enabled=false`）；**P6b** merge unlink 延迟 munmap——
复用现有 `shared_ptr<DataFile>` 引用计数（无新锁），测试 `P6MmapViewSurvivesMergeUnlink`
持 view 跨 merge unlink 仍读、**ASAN(address+leak)全过**；**P6c** `GetResultView` 持映射
`shared_ptr` 锚定 + 32 位禁用 ✅。416 测试通过。
**偏差（诚实）**：① **不 close fd**——保留 fd 让 `read()`/`fold()` 的 pread 在 mmapped 句柄上
可用（迭代器/恢复要走）；fd/mmap 回收（驱逐时随句柄析构 close+munmap）**已由 P9 兜住**。
② `mmap_limit` 按映射**数**的上限**已由 P9 `max_read_handles` 实现**（每句柄 = 1 fd + 可能 1 映射）；
按**字节**的上限仍未做（备选）。

### P7 — 派生值 compute cache（建在 mmap 之上）⚠️ 备选

> 详细设计：[`doc/derived-compute-cache-design-zh.md`](doc/derived-compute-cache-design-zh.md)

**定位**：有 mmap 后 LRU **改定位**——只缓**派生 / 解码后、recompute 有真实 CPU 成本**
的结果，**不缓 raw bytes**（mmap + page cache 已最优、缓了是双缓存 + 跟内核抢 RAM）。
省的是 recompute、不是 I/O（同 LevelDB：mmap 取字节 / block LRU 缓解压块）。
纯 KV value decode 近零 → **不缓**。

**规则**：按**逻辑键（key/ord）**缓（跨 merge 内容稳定）；存 owned
`shared_ptr<const Derived>`（**绝不存 mmap span** → 与 munmap/merge 解耦、无 UAF）；
byte budget + shared_mutex；put/delete 按键失效、merge 不失效。
**首批目标**：① highlight 的 NFKC + 分词 offsets（现每次高亮重算）；
② int8→f32 dequant 向量。
**gate**：仅当 derive 成本 ≫ mmap 访问才上。**依赖 P6**。

### P8 — HNSW merge rebuild 阈值门控 ✅

> 详细设计：[`doc/hnsw-merge-gate-design-zh.md`](doc/hnsw-merge-gate-design-zh.md)

merge 现**无条件全量重建 HNSW 图**（重插所有 live 向量）；但查询已用 `is_live` 过滤死
节点 → 重建**纯物理压实、正确性不依赖**。改为**按死节点比例门控**：死占比 < 阈值跳过
重建，≥阈值才全量重建。与 **P2（BM25 不重分词）同范式**——向量库 merge 的主要 CPU 省下来。

### P9 — read_files_ fd 预算 LRU ✅

> 详细设计：[`doc/read-handle-lru-design-zh.md`](doc/read-handle-lru-design-zh.md)

`read_files_`（只读文件句柄）每文件常驻一个 fd、**无淘汰** → 大库读过多文件**撞 ulimit**。
改为按 LRU / 数量上限淘汰只读句柄（与 P6「mmap 后 close fd」互补）。

**状态 ✅（落地）**：`read_files_` 值改为 `ReadHandle{shared_ptr<DataFile> + atomic atime}`；
命中在共享锁下置 `atime`（近似 LRU，零锁升级）；miss 在独占锁下 `try_emplace` 后
`evict_read_handles_locked()`——超 `max_read_handles` 时淘汰 `atime` 最旧的**空闲
(use_count==1)** 句柄，**在途读者持 shared_ptr 续命**（fd/mmap 随最后引用析构才释放，同
O10/merge-unlink）。选项 `{max_read_handles, N}`（0=不限，NIF + erl 透传）。**一并兜住 P6
延后的 fd 回收 + mmap 数上限**：每个缓存句柄 = 1 fd（+ 可能 1 映射），cap 即同时限两者。
测试 `P9ReadHandleCapEvictsAndRereads`（>cap 文件后常驻 ≤ cap、淘汰后重读正确、cap=0 不限），
420 测试通过 + ASAN 全过。**偏差**：`mmap_limit` 按**字节**的上限未做（按句柄数的 cap 已足够
控两者；字节级留备选）。

### P10 — search_hybrid 两路并行 ✅

> 详细设计：[`doc/hybrid-parallel-design-zh.md`](doc/hybrid-parallel-design-zh.md)

`search_text` → `search_vector` 现**串行** + RRF 融合；两路相互独立 → 丢线程池**并行**，
hybrid 查询延迟近减半（注意 filter / 缓存共享的并发安全）。

### P11 — merge I/O 顺序优化 ✅

> 详细设计：[`doc/merge-io-tuning-design-zh.md`](doc/merge-io-tuning-design-zh.md)

merge 顺序读旧文件 / 写新文件，无 readahead 提示。加 `posix_fadvise(SEQUENTIAL/WILLNEED)`
+ 大缓冲，降低 merge 的 IO stall（低成本）。

### P12 — meta_blobs_ 内存按需 / 有界 ⚠️ 备选

> 详细设计：[`doc/meta-blob-residency-design-zh.md`](doc/meta-blob-residency-design-zh.md)

`Index::meta_blobs_` 每 ord 一份 meta blob **全量常驻**（filter 求值用）；可改有界 LRU 或
按需读盘。**但 filter 在搜索热路径，按需读盘会拖慢 → 需 gate**，故备选。

### P13 — open 时按需后台 merge（小文件收拢）✅

> 详细设计：[`doc/open-merge-design-zh.md`](doc/open-merge-design-zh.md)

**根因**：每个 read_write 会话首次写都建一个**新** active 文件（file_id 单调、不回退、
不重开旧文件续写——by design）；多次「open-写-close」累积大量小文件。
**校正**：合并**不提速单次 get**（keydir O(1)）；真正收益是 **open 成本 / fd / mmap 友好 /
死空间回收**。
**方案 A（承诺）**：open（read_write）后按 `needs_merge`（复用 `small_file_threshold` 等
阈值）门控、**后台**触发 merge（merge_worker / dirty 调度器，**不阻塞 open**），收成少数
sealed + 新 active。复用现有 merge 全套，主要是触发接线 + `{merge_on_open, off|background}`
选项。**否决**无条件/同步 merge-on-open（O(data) 启动、毁掉快照快开）。
**方案 B（备选）**：open 复用上一个未满 sealed 文件续写——从源头止小文件，但需 un-seal、
破坏 sealed 不可变（与 P6 冲突）、invasive，故仅备选。

### P14 — 恢复持久化统一：checkpoint 命名 + 单趟尾部回放 ✅

> 详细设计：[`doc/recovery-unified-checkpoint-design-zh.md`](doc/recovery-unified-checkpoint-design-zh.md)

**三个痛点**：① `.snap` 后缀盖在裸 checkpoint（keydir/index/hnsw）与 checkpoint+WAL（bm25）
两种契约上，命名混乱；② **双重日志**——一次搜索 put 既写 data 文件（本身已是带 ord 的全量
WAL），又追加 bm25 WAL，写放大 2；③ **重用率 ≈ 0**——checkpoint 仅 close/merge 落盘，崩溃后
成对门按最弱环判定 → 全量 fold，bm25 WAL 形同白记。

**方案（路线 A）**：认 **data 文件为唯一 WAL**，所有派生索引统一「周期性 checkpoint + open 单趟
fold 尾部回放」。后缀编码契约（`.ckpt`/`.wal`/`.seg`/`.manifest`），`index→docmap` 去歧义。
回放下界取**各块水位最小值 wm_min**，一趟 fold 同时喂 keydir/docmap/bm25/hnsw——成对门从
「最弱环→全量 fold 悬崖」降为「从 wm_min 多读点尾巴」，这是重用率从 0 起来的机理。

**子阶段**：**P14a** ✅ 纯重命名 + 契约文档化（零格式/逻辑变更；旧名不再读——可重建，
升级后首次 open 一次全量 fold、close 落新名；410 测试通过）；
**P14b** wm_min 单趟回放（替双轨 + 消门悬崖）；**P14c** 周期性 checkpoint（`checkpoint_interval`
+ worker 静止窗口）；**P14d** 摘 bm25 WAL（profiling 驱动决定是否留 `terms` 纯缓存）；
**P14e** 搜索快照收编为单个分段 `search.ckpt`（逐段 CRC + 页脚目录 + 段级脏位复用 + docmap/meta/terms
可选加速缓存，缺失从 keydir⋈postings+fold 派生）+ 代际 `search.ckpt.prev`（与 cellar 全面收敛于路线 A；见设计文档 §10）。
**收益**：命名契约清晰 · 写放大 2→1 · 文件数大降（搜索多文件→1）· 损坏隔离到段 · 崩溃后不再全量 fold。

### P15 — 字节序统一（全盘小端）+ 大端目录迁移 ✅

> 详细设计：[`doc/format-zh.md`](doc/format-zh.md)（字节序说明 + §十 checkpoint 格式）、
> [`doc/migrate-le.md`](doc/migrate-le.md) / [`doc/migrate-le-en.md`](doc/migrate-le-en.md)（迁移工具）。
> 路线图外插入项（从字节序审计衍生），已落地。

**问题**：盘格式字节序**二分**——核心 record/hint/field.schema/墓碑 shadow 为**大端**（对齐
legacy Erlang `<<X:N>>`），而向量/各 snapshot/meta/bm25 为**小端**。大端字段每次从 mmap 读都要
bswap，与 P6 零拷贝方向相悖；且"靠 native memcpy 碰巧 LE"非显式规范。

**方案（flag-day）**：全盘统一**小端**（LE-only 主机原生零转换 + mmap 零拷贝友好），不留读大端
路径；旧大端目录**干净拒绝**而非静默读坏；提供离线迁移工具。

**子任务**（均已落地，419 测试通过 + ASAN/Erlang 编译过）：
- **P15a** ✅ 全盘 LE:`codec` 的 `be_*→le_*`(record + hint)、`data_file`/`hint_file` 手写字节序读点、
  `field.schema` NameLen、墓碑 v2 shadow file_id、`format.hpp`/`format-zh.md` 规范注释;golden 测试翻 LE
  （含修复 hint fold 在 LE 下漏读 key_sz 的真 bug）。
- **P15b** ✅ 护栏:`bitcask.meta` version `1→2`,旧 v1(大端)目录 open 时干净报错"需重建"
  （`LegacyV1MetaRejectedCleanly`）。
- **P15c** ✅ 迁移工具 `migrate_le <src> <dst>`（非破坏性;data 重编码 + hint 重生成 + meta v1→2 +
  field.schema + shadow 翻转;ckpt/seg/wal 不迁移、首开重建）+ 中英文档 + round-trip 测试。

**收益**：字节序规范统一显式（`static_assert` 守护）· mmap 读无 bswap · 旧目录 fail-loud 不静默坏 ·
有迁移路径不丢数据。**红线**:旧大端数据须迁移或重建,新代码不读 v1。

---

## 开发顺序（2.1.1，重拍）

> P 编号是**标识符不是顺序**。下列波次按**依赖 + 风险 + 收益**排，波内可并行，
> ⚠️ 备选项一律压到其依赖满足之后、波次末尾。

- **W0 清债（立即，零风险）**：**P14a** 纯重命名——独立可上线，当场消除命名混乱，不阻塞任何项。
- **W0.5 字节序统一（跨切面，已落地）**：**P15** 全盘小端 + meta v2 护栏 + `migrate_le`。逻辑上应早于 W2
  （mmap 零拷贝要求盘序=主机序），本轮已随手完成；旧大端目录走迁移/重建。
- **W1 内存墙（独立 headline）**：**P5** HNSW int8-only（向量内存 −80%，已实测，无外部依赖）。
- **W2 读路径地基**：**P6** sealed mmap → **P9** read fd LRU（P6「mmap 后 close fd」的互补，紧随）。
- **W3 恢复核心**：**P14b** 单趟回放——fold sealed 文件时直接吃 W2 的 mmap；消门悬崖、抬重用率。
- **W4 merge**：**P8** HNSW merge 门控 + **P11** merge I/O（同 merge 主题、捆绑）→ **P13** open 后台 merge。
- **W5 周期 checkpoint + 去 WAL**：**P14c** 周期 checkpoint（触发点对齐 W4 的 merge/open-merge 时机）
  → **P14d** 摘 bm25 WAL（依赖 P14b 回放已验证）。
- **W5.5 搜索快照收口**：**P14e** 多文件搜索 checkpoint → 单个分段 `search.ckpt`（逐段 CRC + 页脚目录
  + 段级脏位复用）+ 代际 `search.ckpt.prev`。排在 W5 之后——它要在「P14b 分段载入语义 + P14c 写流程
  + P14d 无 WAL」都就位后做收口（脏位复用挂在 P14c 的写流程上、去 WAL 后段集才稳定）。
- **W6 查询（顺序无关，可浮动）**：**P10** search_hybrid 两路并行（独立，任意波次可插）。
- **W7 备选（gate 后置）**：**P7** 派生值 compute cache（依赖 P6）⚠️ · **P12** meta_blobs 有界（filter 热路径）⚠️。

**关键依赖边**：P7→P6 · P9↔P6 · P14b 受益于 P6 · P14c 对齐 P8/P13 的 merge 时机 · P14d 依赖 P14b ·
**P14e 依赖 P14b（分段载入）+ P14c（段级脏位复用写流程）+ P14d（去 WAL 后段集稳定）**。
**为何 P14 拆多段**：P14b（恢复模型）须先于 merge 改动，给 P8/P13 一个干净的回放语义；
P14c（周期 checkpoint）须**后于** P8/P13——它把 checkpoint 触发挂在 merge/open-merge 静止点上；
P14e（单文件收口）放最后——格式收编依赖前三者就位，且它会再做一次 flag-day（旧多文件名不再读，可重建）。

---

## 已落地（2.1.0，持久化优化 P1–P4）

- **P1** Hint 写缓冲（写路径 syscall 减半）
- **P2** merge 不重分词（compact 替代 rebuild_index）
- **P3** 向量落盘 int8 量化（opt-in `{vector_quantized}`，~4× 磁盘）
- **P4** 单写者组提交（`{sync_strategy,{puts,N}}`）

详见 [`CHANGELOG.md`](CHANGELOG.md)。
