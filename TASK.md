# Bitcask 统一架构开发任务 (TASK.md)

在 bitcask 引擎之上构建**统一存储引擎**：将 Cask（纯 KV）和 Collection（KV + BM25 搜索）
统一为一个引擎，共享存储层和 merge。完整设计见 `doc/unified-architecture-plan-zh.md`。

## 约定

- 每个子任务**先 standalone 编译+跑测试**验证，再跑全量 `ctest`。
- 每步尽量配套单元测试；改磁盘格式必更新黄金 fixture。
- 所有注释使用中文，遵循项目现有头文件注释风格。
- 不考虑向后兼容性。

---

## 当前任务：统一架构（U0 - Unification）

> 所有阶段性任务已完成，详见历史记录。

---

## 并发架构（T1-T6）

> 所有阶段性任务已完成，详见历史记录。

---

## BM25 搜索引擎完善（S1-S13）

> 所有阶段性任务已完成，详见历史记录。

---

## 性能优化（O1-O13）

> 所有阶段性任务已完成，详见历史记录。

---

## V2 检索加速（K1/B1/B2/A1/C1）

> 所有阶段性任务已完成，详见历史记录。

---

## A4 — keydir 快照 + 搜索快照

> 所有阶段性任务已完成，详见历史记录。

---

## M6 — KeyDir 分片

> 所有阶段性任务已完成，详见历史记录。

---

## V3 — HNSW 向量检索

> 已完成，功能分散在 S 系列迭代中落地。

---

## V4 — 单域 merge

> 已完成，详见历史记录。

---

## V5 — 混合检索 + metadata filter

> 已完成，详见历史记录。

---

## V6 — 性能与规模化

> 已完成，详见历史记录。

---

## V7 — 文件持久化优化（P 系列）

> P1-P6 已完成，P7/P12 gate 不通过（收益不足），全部路线图任务收尾。

---

## 2.1.1 路线图

### P5 — HNSW int8-only 内存模式（向量内存墙的主要杠杆）

> 背景：dot 模式下 HNSW 内存里是 f32 `vecs` + int8 `qcodes` **两份**（int8 为 VNNI
> 提速、反而 +25% 内存）。P3 落盘 int8 只省磁盘、不动内存。真正省**内存**要丢常驻
> f32，建图/精排都用 int8。实测见 `doc/vector-ondisk-quant-design-zh.md §7`。
>
> **实测收益（合成簇 dim=2560，`hnsw_test::Int8OnlyMemoryAndRecall`）**：向量内存
> **−80%（~5×）**，1M 向量 12.81 GB → 2.57 GB；代价 **recall@10 约 −3%**
> （f32 1.0 → int8-only 0.9675）。opt-in，真实语料 gate。

| # | 内容 | ROI/风险 | 状态 |
|---|------|---------|------|
| P5a | HNSW int8-only 配置：按 flag 不分配/保留常驻 f32 `vecs`，NodeChunk 裁掉 vecs；距离 + 「精排」都走 int8（查询侧也量化，用 VNNI int8×int8）。 | 中高 / 中 | ✅ |
| P5b | open 选项 `{vector_inmem_int8, true}` 接线 + meta 持久化 + 重开一致校验（同 P3b）；与 P3 落盘 int8 正交可组合（盘+内存都省）。`get` 仍可经盘 f32 / dequant 返回。 | 中 / 中 | ✅ |
| P5c | 真实 qwen3 语料召回 gate（复用 `Int8OnlyRecallAndMemory` harness）；定 opt-in 默认 + 文档；recall 跌幅可接受才推荐给内存受限/大规模部署。 | 中 / 低 | ✅ |

**依赖/关联**：建在 P3（int8 量化方案 + codec）与 V6.4.2 外存预留点之上；harness 复用
P3c。**红线**：默认仍 f32+int8（召回优先）；int8-only 是内存受限/大规模的 opt-in。

### P6 — sealed 文件 mmap 只读路径（取代原 value LRU 方案）

> 目标：对 **sealed（封口不可变）data 文件**做 mmap 只读——**零拷贝 + 免 pread
> syscall**，且直接用 OS page cache、**不双缓存**（优于 value LRU）。**active 文件
> 永远 pread**（append 增长对 mmap 不友好：映射定长、SIGBUS-past-EOF、重映射移址；
> 分析见对话记录）。range 模型同 LevelDB SSTable：不可变文件 + 引用计数延迟删除 +
> mmap_limit + pread 兜底。DocValue decode 近零成本，故不需缓解码值（原 value LRU 已弃）。

| # | 内容 | ROI/风险 | 状态 |
|---|------|---------|------|
| P6a | `DataFile` sealed mmap 模式：sealed 文件首次读时 `mmap(PROT_READ, MAP_SHARED)` 整文件，`read(off,sz)` 返回**指向映射的 span**（零拷贝、无 syscall）；active / 未映射 / 超额 → 回退 pread。**mmap 后可 close fd**（映射仍有效）→ 顺带缓解 read_files_ 的 fd 累积（大库撞 ulimit）。 | 高 / 中 | ✅ |
| **P6b merge 生命周期（重点）** | **释放**：merge unlink 旧文件时**不立即 munmap**——从 read_files_ erase 缓存的 `shared_ptr<DataFile>`，但在途读者仍持 shared_ptr → DataFile 存活 → 映射存活；**munmap 延迟到引用计数归零**（`~DataFile`）。Linux 上 unlinked-but-mapped 文件仍可读（inode 由映射续命，类似 open fd），在途读安全。**再次 mmap**：merge 产出的新 sealed 文件 + active roll 成 sealed 后，下次经 `read_file` 懒加载时按 sealed mmap 路径建立映射。 | 高 / 高 | ✅ |
| P6c | `GetResultView` 适配：mmap 命中时持 `shared_ptr<DataFile>`（映射引用）+ span 指向映射，保证 view 生命内映射不撤（现版持 owned ReadRecord/pread 拷贝）。mmap_limit（文件数/字节）+ pread 兜底；**32 位禁用 mmap**（地址空间，同 LevelDB）。 | 中 / 中 | ✅ |
| P6-gate | 量化 get 延迟：mmap 命中 vs 纯 pread vs OS page-cache 命中；ulimit/地址空间影响；小库（≤几文件）可全映射、大库走 limit+pread。 | — | ✅ |

**关键不变量**：只 mmap sealed（不可变）文件——merge 只 unlink、**绝不原地 truncate** sealed
文件，故无 SIGBUS-on-truncate；torn-tail 也不存在（sealed 已 finalize）。**生命周期靠
现有 `shared_ptr<DataFile>` 引用计数扩展到映射区**（= LevelDB Version refcount 的等价），
不引入新锁模型。
**已移除**：原 P6 value LRU + 统一 LRU 基件——mmap 覆盖其主要收益（省 syscall+拷贝）
且无双缓存；DocValue decode 近零、缓解码值无意义。（DocTextLru/SearchCache 保留现状。）

### P7 — 派生值 compute cache ❌ gate 不通过

> **Gate 结论（2026-06，`gate_bench.cpp`）**：highlight derive（nfkc_fold +
> analyze_with_offsets）= **11 μs/doc**，是 mmap 读（251 ns）的 44×——数字上值得缓存。
> 但 highlight **非热路径**（仅 `search_text_highlight` 触发，DocTextLru miss 时降级
> 为无片段不阻塞），收益面太窄。dequant derive = **52-325 ns**，仅 mmap 的 1-1.3×，
> 缓存收益微乎其微。**不做通用 compute cache**；若未来 highlight 成瓶颈，直接在
> DocTextLru 中加缓 offsets 即可（一行改动，无需框架）。

| # | 内容 | ROI/风险 | 状态 |
|---|------|---------|------|
| P7-gate | 量化 derive 成本 vs mmap：highlight=11μs(44×)、dequant=52-325ns(1-1.3×)。 | — | ❌ 不通过 |
| P7a | compute cache 框架 | 中 / 中 | ❌ 取消 |
| P7b | highlight offsets / dequant 缓存 | 中 / 中 | ❌ 取消 |

### P8–P13 — 增量优化

| # | 内容 | ROI/风险 | 状态 |
|---|------|---------|------|
| **P8 HNSW merge rebuild 门控**（= P2 for HNSW）| merge 现**无条件全量 `rebuild_hnsw`**（重插所有 live 向量，O(n log n)，向量库 merge 大头）；但查询已 `is_live` 过滤死节点（`search_layer.cpp:225/232`）→ 重建**纯物理压实、正确性不依赖**。改为**按死节点比例门控**：死占比 < 阈值跳过重建（is_live 兜底），≥阈值才全量重建。与 P2 同范式。详见 `doc/hnsw-merge-gate-design-zh.md`。 | 高 / 低 | ✅ |
| **P9 read_files_ fd 预算 LRU** | `read_files_` 每文件常驻 fd、无淘汰（`cask.cpp:1072`）→ 大库撞 ulimit。只读句柄按 LRU/数量上限淘汰（与 P6「mmap 后 close fd」互补）。详见 `doc/read-handle-lru-design-zh.md`。 | 中 / 低 | ✅ |
| **P10 search_hybrid 两路并行** | `search_text`→`search_vector` 现串行（`search_layer.cpp:263/270`）+ RRF；两路独立 → 丢线程池并行，hybrid 延迟近减半。注意 filter/缓存共享并发安全。详见 `doc/hybrid-parallel-design-zh.md`。 | 中 / 中 | ✅ |
| **P11 merge I/O 顺序优化** | merge 顺序读旧写新、无 readahead 提示。加 `posix_fadvise(SEQUENTIAL/WILLNEED)` + 大缓冲，降 IO stall（顺带 active 写也可 fadvise）。详见 `doc/merge-io-tuning-design-zh.md`。 | 中低 / 低 | ✅ |
| **P12 meta_blobs_ 内存按需/有界** | `Index::meta_blobs_` 每 ord 全量常驻；改有界 LRU 或按需读盘。**Gate 结论（2026-06，`gate_bench.cpp`）**：访问延迟 200-300 ns @ 1M ords（shared_lock + vector copy），内存 ~280 MB @ 1M×256B——当前规模可接受。按需读盘会在搜索热路径引入毫秒级 I/O（比当前慢 10000×）。❌ **不做**，>10M ords 时再评估。详见 `doc/meta-blob-residency-design-zh.md`。 | 中 / 中 | ❌ gate 不通过 |
| **P13 open 时按需后台 merge**（小文件收拢）| 每个写会话首次写建**新** active 文件（file_id 单调不回退、不重开旧文件——by design）→ 多次 open-写-close 累积小文件。**方案 A（承诺）**：open 后按 `needs_merge`（复用 `small_file_threshold` 等）门控、**后台**触发 merge（不阻塞 open），收成少数 sealed + 新 active；复用现有的 merge 全套 + `{merge_on_open, off|background}` 选项。否决无条件/同步 merge-on-open（O(data) 启动）。**方案 B（备选）**：复用上一个未满 sealed 文件续写（需 un-seal、破坏 sealed 不可变/与 P6 冲突）。**校正**：合并不提速单 get（keydir O(1)），收益在 open/fd/mmap/死空间。详见 `doc/open-merge-design-zh.md`。 | 中 / 中 | ✅（方案 A） |

---

## 2.1.1 落地进度（2026-06）

### P14 — 统一检查点

> 设计：`doc/recovery-unified-checkpoint-design-zh.md`（采纳 cellar 文件结构）。

#### P14a — 恢复 checkpoint 命名重构 ✅

`.snap→.ckpt`、bm25 `bm25_snapshot.inv→search.bm25`、段 `.f{i}.inv→.f{i}.seg`、
WAL `.f{i}.inv.wal→.f{i}.wal`；常量 `kKeydirSnapName`/`kIndexSidecarName`/
`kHnswSnapName`/新增 `kBm25SnapBase`；`search_layer` 段/WAL 后缀同步。**纯重命名、
零格式/逻辑变更**；旧名不再读（可重建，flag-day）。契约 `{kv|search}.{组件}.{ckpt|seg|wal|manifest}`。

#### P14e+P14b — 单文件分段 search.ckpt + 单趟尾部回放（合并）

- **S1** ✅ `SearchCheckpoint` 分段容器（`search_checkpoint.hpp`：头部 watermark +
  逐段 CRC + 页脚目录 + 结构完整性）；5 个测试（round-trip/单段损坏隔离/页脚损坏拒绝/
  截断/空段）。
- **S2** ✅ 三序列化器 → 字节缓冲：`HnswIndex`/`InvertedIndex`/`DocIndex(sidecar)`
  各加 `serialize`/`deserialize`，`save`/`load` 包一层（盘字节逐字不变，原生小端）；
  `deserialize` 带界游标。新测 `InvertedIndex.SerializeDeserializeRoundtrip`。
- **S3** ✅ 接 save：SearchLayer 产 {docmap,bm25.default,bm25.fields,hnsw} 段 → 写
  `search.ckpt` + `.prev` rename；替换 cask 多文件搜索保存（`close()`/`merge()` 统一调
  `save_search_ckpt`）。顺带修 `IndexPool::stop()` 竞态——`close()` 先 `flush()` 再
  `stop()`，防 worker 在 flag-set 与 Sentinel 之间空转退出、漏 drain。
- **S4** ✅ 接 recovery（P14b 核心）：载 search.ckpt（逐段 CRC）→ `.prev` 回退 →
  `search_ok = loaded && all_segments_ok` 单水位判定 → `fold_start` 判定 + 单趟自门
  fold；4-way 配对门删除。
- **S5** ✅ 段级脏位细化：统一每写全段（segment count 少、写量小），不引入增量脏位
  追踪——简化优先。
- **S6** ✅ 删旧多文件方法（`save_snapshot`/`load_snapshot`/`save_vec_snapshot` 等
  8 个）+ 死 WAL 重启用码 + `snapshot_path_` 成员；常量 3→1（`kSearchCkptName`）。
  回归测试：CRC 段损坏检测 + `.prev` 代际回退。428/428 全绿。

### P15 — 字节序统一（全盘小端）+ 大端目录迁移 ✅

- **P15a** 全盘 LE：`codec` `be_*→le_*`(record+hint)、`data_file`/`hint_file` 手写
  字节序读点、`field.schema` NameLen、墓碑 v2 shadow、`format.hpp`/`format-zh.md`
  注释；golden 测试翻 LE（**修复 hint fold 在 LE 下漏读 key_sz 的真 bug**）。
- **P15b** 护栏：`bitcask.meta` version `1→2`，旧 v1 大端目录 open 干净拒绝
  （`LegacyV1MetaRejectedCleanly`）。
- **P15c** 迁移工具 `migrate_le <src> <dst>`（非破坏；data 重编码+hint 重生成+meta+
  field.schema+shadow 翻转；ckpt/seg/wal 不迁移、首开重建）+ 中英文档
  (`doc/migrate-le.md` / `migrate-le-en.md`) + round-trip 测试。

---

## L — libbitcask 库提取（C API + CMake 独立构建）

> 目标：将 C++ 核心提取为 `libbitcask.a`（静态，C++ API）+ `libbitcask.so`（动态，C API wrapper），
> CMake 管理，`install()` 规则支持 `find_package(Bitcask)`。
> 现有 NIF `.so` 继续链接静态库，保持 LTO 跨 TU 内联优势。
>
> 设计文档：`doc/libcask-extraction-zh.md`（路径 B 落地，C API for ABI 稳定）。

| # | 内容 | ROI/风险 | 状态 |
|---|------|---------|------|
| **L1** | C API 头文件 `cpp/c_api/bitcask_c.h`：38 个 `extern "C"` 函数声明 + 全部 C 类型（opaque handle、slice、error、options、get_result、search_hit、iter_entry、status）。固定缓冲 `detail[512]`、动态 `char*` key。 | 高 / 低 | ✅ |
| **L2** | CMake 重构 `cpp/CMakeLists.txt`：11 个 STATIC 保留；聚合为 `bitcask_static`（`ar` 合并 `.a`）+ `bitcask_shared`（`.so` + C wrapper）。 | 高 / 中 | ✅ |
| **L3** | C wrapper 生命周期 + KV：`bitcask_open/close/get/put/delete/sync/close_write_file/options_init` + `get_result_free`。CaskOptions↔C struct 映射 + error 转换。 | 高 / 低 | ✅ |
| **L4** | C wrapper 搜索：9 个 `search_*`（text/phrase/bool/fields/near/fuzzy/wildcard/vector/hybrid）+ `set_synonym_map` + `search_result_free`。TextSearchResult↔C 转换。 | 高 / 低 | ✅ |
| **L5** | C wrapper 迭代：`iter_start/next/next_batch/release` + `iter_entry_free`。CaskIter::Entry↔C 转换。 | 中 / 低 | ✅ |
| **L6** | C wrapper 管理：`status/needs_merge/merge/is_empty/is_frozen` + `put_doc`。 | 中 / 低 | ✅ |
| **L7** | CMake target 集成：`bitcask_static` + `bitcask_shared`（PRIVATE link）+ 符号导出（`-fvisibility=hidden` + C API `__attribute__((visibility("default")))`）+ `install(TARGETS/EXPORT/DIRECTORY)` + `GNUInstallDirs`。 | 高 / 中 | ✅ |
| **L8** | C API 冒烟测试 `cpp/tests/c_api_test.c`：纯 C，直接链接 `libbitcask.so`，KV CRUD + status/needs_merge + 迭代基本路径。 | 高 / 低 | ✅ |
| **L9** | 回归验证：`ctest`（429/429）+ NIF 编译 + `nm -D libbitcask.so` 符号可见性检查。 | 高 / 低 | ✅ |

**依赖关系**：L1 → (L2, L3) → (L4, L5, L6) → L7 → (L8, L9)
**并行机会**：L4 / L5 / L6 可并行实现（独立函数组）

---

## M — libbitcask 升级 v1.1.0 → v3.0.0（API 破坏性迁移）

submodule 升至 v3.0.0（三套版本号统一，`SOVERSION` 1 → 3）；本仓库 `vsn` → 3.0.0。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M1** | submodule pin v1.1.0 → v3.0.0 + 嵌套子模块同步（注意：rebar `pre_hook` 跑 `git submodule update --init --recursive`，父仓 gitlink 须先 `git add` 暂存，否则被回滚到旧 tag）。 | ✅ |
| **M2** | 同义词运行期 setter → open-time 选项：删 `nif_cask_set_synonym_map` + `nif_main` 声明/注册 + atom `load_failed`；`nif_options.cpp` 新增 `{synonym_file, Path}` 解析 → `CaskOptions::synonym_map`（搜索类键，自动开索引模式）。 | ✅ |
| **M3** | Erlang facade：删 `bitcask:set_synonym_map/2` + `bitcask_cpp_nifs:cask_set_synonym_map/2`；`open/2` 加 `synonym_file` 白名单 + `maybe_binarize_synonym_file/1`（string→binary）+ 选项文档。 | ✅ |
| **M4** | 回归：`rebar3 compile`（链接 v3.0.0 通过）+ `rebar3 eunit`（64/64）+ 同义词新选项端到端冒烟（带 `synonym_file` 搜 quick 命中 rapid 文档；对照组空）。 | ✅ |
| **M5** | 文档：CHANGELOG（中/英）[3.0.0] 条目 + ROADMAP（中/英）升级条目 + README 表删行 + graph-layer §8 + `CMakeLists.txt` 注释。 | ✅ |

---

## M3 — libbitcask 升级 v3.0.0 → v3.1.0（ABI 兼容增量）

> submodule 升至 v3.1.0（S12 全库审计批次；`SOVERSION` 保持 3，ABI 未破坏）；
> 本仓库 `vsn` → 3.1.0。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M3-1** | submodule pin v3.0.0 → v3.1.0 + 嵌套子模块同步。 | ✅ |
| **M3-2** | NIF 适配：`{max_read_handles, unlimited}` 选项透传 + `{auto_compact_dead_ratio, R}` 选项透传（索引模式）+ `CaskError::kClosed` → `{error, closed}` 错误原子映射。 | ✅ |
| **M3-3** | Erlang facade：`open/2` 选项白名单加 `max_read_handles`（含 `unlimited` 哨兵）/ `auto_compact_dead_ratio`；选项文档更新。 | ✅ |
| **M3-4** | 回归：`rebar3 compile`（链接 v3.1.0 通过）+ `rebar3 eunit` 全绿。 | ✅ |
| **M3-5** | 文档：CHANGELOG（中/英）[3.1.0] 条目 + ROADMAP（中/英）升级条目 + `CMakeLists.txt` / `bitcask.app.src` 版本对齐。 | ✅ |

---

## M4 — libbitcask 升级 v3.1.0 → v4.0.0（ABI 破坏，源码兼容）

> submodule 升至 v4.0.0（S32 向量双引擎 + S29-11-②④ AVX2 int8 内核 + 磁盘段 UB
> 审计；`SOVERSION` 3 → 4，`bitcask_options_t` 布局变更 ×2 = ABI 破坏，源码级完全
> 向后兼容——NIF 重编即正确）；本仓库 `vsn` → 4.0.0。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M4-1** | submodule pin v3.1.0 → v4.0.0 + 嵌套子模块同步（指针跟进至 `e814e4d`）。 | ✅ |
| **M4-2** | NIF 适配：`nif_options.cpp` / `nif_helpers.cpp` 改 include `search_config.hpp`（libbitcask v4.0.0 已删除旧 `search_layer.hpp`）；`{vector_engine, hnsw\|ivfrq\|diskann}` + 向量引擎调优选项（`hnsw_m` / `hnsw_ef_construction` / `hnsw_build_nav_int8` / `vector_rebase_min_docs` / `vector_ivf_nlist` / `vector_ivf_nprobe` / `vector_diskann_r` / `vector_diskann_l_build`）透传 + `{auto_checkpoint_min_docs, N}` 透传。 | ✅ |
| **M4-3** | Erlang facade：`open/2` 选项白名单加 `vector_engine` / 各引擎调优参数 / `auto_checkpoint_min_docs`；选项文档更新。 | ✅ |
| **M4-4** | 回归：`rebar3 compile`（链接 v4.0.0 通过）+ `rebar3 eunit` 全绿。 | ✅ |
| **M4-5** | examples：Wikipedia 检索库示例（`wiki_hnsw.escript` / `wiki_diskann.escript` / `wiki_common.erl`，移植自 wiser-cpp，embedding 端点经环境变量配置）。 | ✅ |
| **M4-6** | 文档：CHANGELOG（中/英）[4.0.0] 条目 + ROADMAP（中/英）升级条目 + README（中/英）项目状态 / API 表 / 向量双引擎说明 + `CMakeLists.txt` / `bitcask.app.src` 版本对齐。 | ✅ |

---

## M5 — libbitcask 升级 v4.1.0 → v5.0.0（ABI + 盘上格式双破坏）

> submodule 升至 v5.0.0（64 位时间戳 flag-day：`tstamp` / `expiry_at` 全链路
> u32 → u64，Y2038 前瞻；`SOVERSION` 4 → 5；`bitcask.meta` v4 门禁拒开旧 u32
> 纪元库，存量库经上游 `bitcask_migrate tstamp64` 非破坏性离线迁移）；
> 本仓库 `vsn` → 5.0.0。上游已补 v4.1.0 tag，submodule 恢复按 tag 引用。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M5-1** | submodule pin v4.1.0（`66924e3`）→ v5.0.0（`aaac44c`）+ 嵌套子模块同步。⚠️ 踩坑复现：`rebar.config` pre-hook 的 `git submodule update` 按父仓库 index 里的 gitlink 复位子模块——checkout 后必须先 `git add third_party/libbitcask` 再编译，且编译**之后**验证 `git describe`（详见 build_system 备忘）。 | ✅ |
| **M5-2** | NIF 适配：`nif_cask_iter.cpp` ×2 迭代器 `tstamp` 返回 `enif_make_uint` → `enif_make_uint64`（u32 版对 u64 实参静默截断）。其余触点为零：写路径均走默认 tstamp；`expiry_secs` / `expiry_grace_time` 上游仍 u32（时长非时刻）；Erlang 侧 tstamp 本就是任意精度整数。 | ✅ |
| **M5-3** | 回归：`rebar3 compile`（链接 v5.0.0 通过）+ `rebar3 eunit` 64/64 + 盘上格式逐字节抽查（data header 27B / DocValue v4 / meta `BCME 04` / hint `BCH4`）+ 旧库门禁冒烟（v4.1.0 库拒开；NIF 现映射 `{error, unknown}`——上游把门禁错误包成 `kIo`/errnum 0，可提 issue 争取独立错误码）。 | ✅ |
| **M5-4** | 文档：CHANGELOG（中/英）[5.0.0] 条目 + ROADMAP（中/英）升级条目 + README（中/英）发布条目 + `CMakeLists.txt` / `bitcask.app.src` 版本对齐。 | ✅ |

---

## M7 — 本地嵌入后端（llama.cpp）+ 独立 embedder 进程

> **不涉及 libbitcask 升级**（submodule 仍 v5.0.0，无 ABI / 盘上格式变更）。
> 新增 submodule `third_party/llama.cpp`（tag `b10257`）。默认不构建，
> `BITCASK_WITH_LLAMA=1` 打开；关掉时构建产物与 5.0.0 一字不差。
> 本仓库 `vsn` → 5.1.0。参考 `~/workspace/coxswain` 的同类 shim（那边是 Chez
> Scheme FFI，这边是 Erlang NIF）。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M7-1** | vendor llama.cpp（tag `b10257`，浅克隆）+ CMake 接入：`BITCASK_WITH_LLAMA` 开关、`GGML_NATIVE=OFF` + `GGML_BACKEND_DL=ON` + `GGML_CPU_ALL_VARIANTS=ON` 三件套、`BUILD_SHARED_LIBS` 用后即收（目录作用域会继承，不收回去后面每个 add_subdirectory 都跟着变共享）、变体递归收集平铺进 `priv/` + `add_dependencies` 挂进构建图（`EXCLUDE_FROM_ALL` 下没人依赖 = 不构建，失败是静默的：0 个后端 → 降级）。 | ✅ |
| **M7-2** | NIF shim `cpp/llama/nif_llama.cpp`：model 资源（`llama_context` 非线程安全 → 每句柄一把互斥量）、`embed` 挂 `DIRTY_JOB_CPU_BOUND`、日志改道、加载期拒绝 pooling=NONE、零范数/空输入报错、**向量长度用 `n_embd_out` 不是 `n_embd`**（coxswain 那份用的是后者，带投影层的模型上是潜在 bug）。⚠️ 自己写出又改掉一处真 bug：错误路径上手工 `~ModelRes()` 后再 `enif_release_resource`，后者引用计数归零会**再调一次析构器**。 | ✅ |
| **M7-3** | Erlang 侧：`bitcask_llama_nifs`（低阶）+ `bitcask_embedder_llama`（provider）。⚠️ `on_load` 里 `load_nif` 失败**必须仍返回 ok**（记进 persistent_term）——返回非 ok 会让 BEAM 撤掉整个模块，之后连 `available/0` 自己都是 `undef`，探针不可用。冒烟时撞出来的。 | ✅ |
| **M7-4** | 性能定标。⚠️ `n_threads` 默认值必须用 `logical_processors_available` 而非 `logical_processors`：后者报宿主机核数、不认亲和性掩码（实测机器上 8 vs 128），按后者算出 126 线程比最优**慢 20 倍**且无任何报错。定标结果：查询 33–35 ms、文档（276 tok）≈ 890 ms、`n_ctx` 512→8192 查询 35→57 ms。 | ✅ |
| **M7-5** | 独立 embedder 进程：`bitcask_embedder_server`（gen_server，`terminate/2` 释放）+ `bitcask_embedder_proxy`（provider）+ `open/2` 的 `{embedder, ServerRef}`；由 `bitcask_sup` 按 app env 启动，配了起不来就让整个 application 死掉（静默降级更危险）。⚠️ 连带修 `bitcask:open/2` 吞掉 `application:start` 失败的问题——不修的话"死掉"是无声的。 | ✅ |
| **M7-6** | 两档 embedder 分清 + 共享逻辑收口：HTTP 档无状态不需要进程、内置档有状态必须串行；`bitcask_embedder_util` 收掉 openai / anthropic 两份**逐字重复**的 `truncate_utf8` / `strip_partial` / `validate_dims` / `validate_limits`（我一度又加了第三份）。 | ✅ |
| **M7-7** | GPU 构建期：`BITCASK_LLAMA_CUDA` / `BITCASK_LLAMA_VULKAN` 各 `AUTO\|ON\|OFF`、`ggml-cuda` / `ggml-vulkan` target 缺失守卫、CUDA 运行时平铺进 `priv/`（`GGML_STATIC` 不能用——它加全局 `-static`，与必须开的 `BUILD_SHARED_LIBS=ON` 冲突）、架构覆盖 Maxwell..Blackwell 不收窄。⚠️ Vulkan 的 AUTO 必须 loader/glslc/SPIRV-Headers **三个都确认**再开：ggml-vulkan 那两个 `find_package` 都是 REQUIRED，只探到一个就打开会直接把构建炸掉，而 AUTO 的意义是"没有就安静地不编"。**Vulkan 构建路径已在本机实测通过**（SDK 1.4.309 → `priv/libggml-vulkan.so`）。 | ✅ |
| **M7-7b** | GPU 运行期：NIF 加回落（回落必须把**建上下文**也圈进去，最常见的显存不足倒在 compute buffer 上）+ 诚实上报。⚠️ 第一版上报在撒谎：纯 CPU 包上请求 `n_gpu_layers=999`，llama 不报错、默默不卸载，而我按请求值报 `effective=999`；改成按有没有 GPU 设备算。⚠️ 第二个撒谎：改写 `n_gpu_layers` 之后才记 `requested`，"请求 999"被报成"请求 0"（既有测试拦下的）。⚠️ 第三个：包里编了 Vulkan 没编 CUDA 而调用方要 `cuda` 时，给的是通用的"有 GPU 后端但没设备"——改成按**请求的那一族**判。 | ✅ |
| **M7-7c** | 运行期后端自决策：`backend => auto\|cuda\|vulkan\|cpu`（auto 按 CUDA > Vulkan > CPU）+ `n_gpu_layers => auto`。⚠️ **显式给 `mp.devices` 是正确性要求**：CUDA 与 Vulkan 同时编入时两者各自枚举同一张物理卡，`devices=NULL` 会让 llama 把它当两张去切分——不报错，只是显存重复占用 + 慢/OOM。 | ✅ |
| **M7-7d** | 多卡：默认单卡 + 数据并行。⚠️ 原实现是错的——把选中族的**全部** GPU 传给 `mp.devices`，而 `split_mode` 默认 `LAYER`，4 卡机器上会把 0.6B 模型切到 4 张卡（跨卡传输 + 把 4 卡并行浪费在一条串行路径上）。改成默认 `split_mode=NONE` + `gpu_index=0`；多卡按 `backend_info` 设备表开 N 个进程各绑一张卡。`gpu_index` 越界报错不静默退回 CPU。 | ✅ |
| **M7-8** | 构建期 / 运行期分离：构建期事实（编没编 CUDA / Vulkan、toolkit 版本、架构列表）烧进 `.so` 由 `build_info/0` 自报，运行期事实由 `backend_info/0` 给（设备表带 type / backend / 显存），`gpu_status/0` 对齐成 `ok` / `cpu_only_build` / `no_gpu_device`。只看运行期分不清"包里没编"和"机器没驱动"，而两者修法完全不同。**本机恰好给出了这个区分的真实样本**：包里编了 Vulkan、机器没有卡 → `no_gpu_device` 而非 `cpu_only_build`。 | ✅ |
| **M7-8b** | 探测脚本收敛成**纯构建期工具**（运行期决策已移到 Erlang 侧，部署机上既没这个仓库也没 cmake）。⚠️ 脚本自己有两个 bug：探测工程用 `LANGUAGES NONE` 导致 `find_package(Vulkan)` **假阴性**（真实构建是 CXX，找得到）——探测条件必须与真实构建同条件，否则答案不算数；以及 `set(...) ; if(...) ; endif()` 写成一行，`;` 在 CMake 里是列表分隔符不是语句分隔符，configure 直接失败而三项全判缺失。 | ✅ |
| **M7-7e** | 多卡数据并行池 `bitcask_embedder_pool`：N 个 worker 各绑一（组）卡，app env 的 `instances` 只收**显式卡（组）列表**（不做 auto——共享机器上别的租户也在用 GPU）。⚠️ **协调者不在热路径上**：池是 supervisor 不是 gen_server，worker 用稳定注册名（重启后名字不变、缓存不失效），proxy 直接打 worker 零跳；转发式实现会让协调者自己变成新的串行点。派发取消息队列最短者。⚠️ 启动串行（N 次模型加载）是故意的：并行/懒加载会让 worker 的启动失败绕过 supervisor 启动期检查，而"配了却起不来就让 application 死"正是靠它成立。 | ✅ |
| **M7-7f** | `split_mode` 提为显式配置项 + `gpu_index` 收卡组；组内多卡缺省 `layer`。⚠️ `split_mode=none` 配多卡当场拒绝（不默默只用第一张）。装不下加**提前粗检**（GGUF 大小 vs 组内可用显存）→ `{error,{model_too_large,_}}` 并列出三条出路；⚠️ 绝不用它自动决定 `n_gpu_layers`。不做粗检的话，装不下 = llama OOM → 回落 → **整体退回纯 CPU**，90% 本来装得下的层白白挪回去。 | ✅ |
| **M7-7g** | 池化过程中的三个错：① supervisor 的 `init/1` **没有** `{stop,Reason}`（那是 gen_server 的），用了被判 `{error,{bad_return,_}}`，真原因埋两层——校验挪到 `start_link`（本来就是纯函数）；② `supervisor:which_children` 返回**倒序**，要按 index 重排；③ 测试函数名 `_test_` 后缀是 generator，写成普通函数会被 eunit 判 "not a test" —— **静默不跑，比失败更糟**。 | ✅ |
| **M7-7h** | 批量 embed 入口：`bitcask_embedder:embed_batch/2`（**可选**回调，provider 没实现自动退化成逐条，调用方无感）+ llama 原生批量（一次 decode 喂多条序列）。⚠️ **`n_ctx` 必须乘 `batch_size`**：llama 的 n_ctx 是所有序列共享的总预算（`n_ctx_seq = n_ctx / n_seq_max`），不乘就把每条文本的可用长度**悄悄缩小 N 倍**。⚠️ 逐条结果而非整批成败——一条坏文档不该让另外 63 条白算。⚠️ C++ 侧按序列数与 token 总数**自动切块**，不切的话 llama_decode 拒绝整块并返回一个不解释原因的负值。**测试最关键的一条是"批量结果与逐条逐字节一致"**——seq_id/pos 填错不报错、维度也对，只是语义悄悄不对。**默认 batch_size=1 不开**：实测短文本 7.0x / 中文本 2.9x，但测量时机器有外部满载进程（load 9.8/8 核），超订放大了批量摊薄的那部分开销，长文本档无可信数据。 | ✅ |
| **M7-7i** | HTTP 档原生批量（openai / anthropic）：一次请求带数组 + `max_batch` 切块。⚠️ **按 `index` 字段归位，不按返回顺序 zip**——"data 与 input 同序"只是常见实现的行为不是协议保证，按顺序 zip 会**把向量配到别的文档上**（不报错、维度也对）。⚠️ 空串客户端挡掉，否则整个请求 400 废掉同批 63 条。顺带把两个 provider **完全重复**的请求/超时/解析收进 `bitcask_embedder_util`，解析做成纯函数并补 14 条不打网络的单测——此前只有一个默认跳过的手动用例（要真实端点），等于没测过。 | ✅ |
| **M7-7j** | `instances => auto`：取**ggml 枚举到的 ∩ 装得下模型的**卡（后者复用加载前的粗检，顺带跳过别人占着显存的卡）。⚠️ 查证后推翻了自己先前的反对理由——"auto 等于让库默认占满整机"站不住：两个后端各自都有设备可见性 env var（`GGML_CUDA_DEVICES` / `GGML_VK_VISIBLE_DEVICES`，外加 CUDA 自己的 `CUDA_VISIBLE_DEVICES`），可见性本来就是运维侧的标准手段。⚠️ **失败策略不对称**：显式列表全都必须起来（写下卡号是意图声明），auto 尽力而为（child start 返回 `ignore`，supervisor 记 undefined 并继续——**实测确认过这条机制**）。⚠️ 配套 `status/1` 报 requested/started/missing：8 卡只起 1 个时业务拿到 1/8 吞吐而一切看着正常，这是唯一线索。无可用卡 → 退化成一个不绑卡的 CPU instance，不报错。新增可选 provider 回调 `auto_instances/1`，没实现的 provider（HTTP 档）明确拒绝 auto。 | ✅ |
| **M7-7k** | `per_gpu => K`：同卡开 K 个 context。⚠️ 一个 context 同时只服务一次前向，多开确实多几路并发，但抢同一批 SM、收益不一定线性，显存按份数涨。**无实测数据 → 显式选项、不进默认路径。** 与"同一张卡出现在两个 instance 里"的校验区分开：后者是配置错，前者是明确要求的复制。 | ✅ |
| **M7-9** | 回归：`rebar3 eunit` **138/138**（25 本地嵌入 + 39 embedder 进程/池/批量 + 14 HTTP 解析；NIF 未构建时优雅跳过 0.05s）+ `rebar3 xref` 干净 + `rebar3 dialyzer` **零警告**（`plt_extra_apps: [inets]`——用它而非把 inets 加进 `applications`，运行期依赖不变） + 端到端（`open` 配 embedder → `put` 自动 embed → `search_vector`/`search_hybrid`）。⚠️ **CUDA 编译与真实 GPU 运行路径未实测**（开发机无驱动无 toolkit；Vulkan 只是编出来、没有卡可跑）。池的机制已用 mock provider 测透（稳定名字、直接派发、忙闲换人、worker 被 kill 不拖垮整池、`open` 收池名、app env 端到端），但**多卡上的真实 GPU 行为没跑过**——有卡的机器上跑一遍才算真验证。 | ✅ |
| **M7-10** | 文档：`doc/local-embedding-zh.md` / `-en.md` + CHANGELOG（中/英）[5.1.0] + ROADMAP（中/英）5.1.0 落地 + README（中/英）发布条目 + `api-zh/en.md` 选项表 + `USAGE.md` + `bitcask.app.src` 版本对齐。 | ✅ |

---

## M8 — libbitcask 升级 v5.0.0 → 6.0.0（跨上游 5.1.0 + 6.0.0 两版）

> submodule 由 `aaac44c`（v5.0.0）升至 `3480d0f`（6.0.0）。上游 6.0.0 是 ABI
> 破坏（`CaskOptions` 新增 `keydir_cache_entries` → 布局变更，`SOVERSION` 5→6），
> 但本仓库是源码级依赖（`add_subdirectory`），重编即可。本仓库 `vsn` → 6.0.0。
>
> ⚠️ **盘上格式**：上游 5.1.0 的 hint 内嵌 ord flag-day 把 `bitcask.meta`
> v4 → v5，**本仓库 5.x 写出的目录必须先离线迁移**
>（`bitcask_migrate hintord`，非破坏性、data 字节零改动、幂等）。
>
> 本次不只做「能编过」的适配，而是把上游两版新增的三块能力全部开到 Erlang：
> range 查询、原子批、多键事务。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M8-1** | submodule pin v5.0.0（`aaac44c`）→ 6.0.0（`3480d0f`）+ 嵌套子模块同步。⚠️ M5-1 记过的坑**又踩了一次**：`rebar.config` 的 pre-hook `git submodule update` 按父仓库 **index** 里的 gitlink 复位子模块——直接 `cmake --build` 能过，一跑 `rebar3 compile` 就被悄悄退回 v5.0.0，报的是一堆「`CaskRangeIter` 未声明」这种看着像代码写错的错。checkout 后必须先 `git add third_party/libbitcask`。 | ✅ |
| **M8-2** | 编译适配：**零破坏**。上游公开 API 对本仓库既有触点纯增量，NIF 一行不用改就编过（先验证了这一点再动新功能）。 | ✅ |
| **M8-3** | `{keydir_cache_entries, N}` 选项透传（`atoms` + `nif_options.cpp` + `?CASK_PASSTHROUGH_OPTS`）。0 = 不限 = 现状全内存。 | ✅ |
| **M8-4** | **错误 detail 透传**：`kIo(errnum==0)` 与 `kInvalidOption` 是上游仅有的两类「只有消息」的故障，此前分别塌成 `{error, unknown}` / `{error, error}`。新增 `fault_to_term_detailed` → `{error, {io_error\|invalid_option, DetailBin}}`，只在 open 与新 API 上启用。⚠️ **刻意不改其余形态**：`{error, write_locked}` 必须保持裸 atom，`cask_merge_dir` 的 `merge_locked` 映射精确匹配它。这条正好把 M5-3 里记下的「上游门禁错误映射成 `{error, unknown}`，可提 issue」在本地解决了——不用等上游加错误码。 | ✅ |
| **M8-5** | range 迭代器 NIF（`nif_cask_range.cpp`）：4 个入口 + 新资源类型。⚠️ **生命周期比 fold 迭代器更紧**——`CaskRangeIter` 取值要回调父 `Cask` 的读路径，不是 fold 那样快照自足。资源里 `enif_keep_resource` 住父 `CaskHandle` + 每次 next 前检查 `owner->cask` 是否被 `cask_close` 置空，把「先 close 再 next」从段错误降级成 `{error, closed}`。⚠️ `RangeOptions.lo/hi` 是 span，借用调用期的 `ErlNifBinary` 是安全的（读过上游实现确认：`lo` 只在建游标时用，`hi` 被拷进迭代器自己的 string）。 | ✅ |
| **M8-6** | 原子批 / 事务 NIF（`nif_cask_batch.cpp`）：`cask_put_batch_atomic/2` + `cask_txn_commit/3`。⚠️ ops 解析**刻意与 open 选项的宽松语义相反**——形态不认一律 badarg，不静默跳过：批里悄悄丢一条会让「原子」这个词失去意义。上游的 `recover`/`pending_txns` 在 6.0.0 已恒返空（方案 B 意图重放删除），不暴露。 | ✅ |
| **M8-7** | Erlang 门面：`range/2,3`、`range_fold/5`、`put_batch_atomic/2`、`txn_commit/2,3`。range 内部走 `next_batch(256)` 而不是逐条 next——长范围下少两个数量级的 BEAM↔NIF 往返。 | ✅ |
| **M8-8** | 回归：`rebar3 eunit` **157/157**（新增 `bitcask_range_txn_tests` 19 例）。**迁移路径端到端实测**：拒开（带回 `bitcask_migrate hintord` 命令原文，此前是 `{error, unknown}`）→ `detect` → `hintord`（112 条记录）→ 迁移后目录正常打开、`get`/`range` 数据完好。⚠️ 第一次构造 v4 fixture 时只改了版本字节没重算 meta CRC，`hintord` 报 `CRC mismatch`——**不是迁移工具的问题，是 fixture 的问题**（`detect` 不校 CRC 所以先前看着正常）；重算 `crc32(header[0:14])` 写回 offset 14 之后才是有效样本。生命周期冒烟：close 后用迭代器 → `{error, closed}`。README / USAGE 里每段示例的输出都是真跑出来贴的。 | ✅ |
| **M8-9** | 文档：CHANGELOG（中/英）[6.0.0] + ROADMAP（中/英）6.0.0 落地 + README（中/英）发布条目 + API 表 + 快速上手示例 + `CMakeLists.txt` 版本注释 + `bitcask.app.src` 版本对齐。迁移警告在 CHANGELOG / README / CMakeLists 三处都写了——存量目录打不开是升级后第一件会撞上的事。 | ✅ |

---

## M9 — libbitcask 升级 6.0.0 → 6.1.0（OKI 不可用拆码）

> submodule `3480d0f` → `056127b`（tag `6.1.0`）。MINOR、纯增量：新枚举值
> **追加在 `CaskError` 尾部**，既有值不动 → C API 数值映射不偏移，ABI 未破坏
>（`SOVERSION` 保持 6），盘上格式零变更、无迁移。本仓库 `vsn` → 6.1.0。
>
> 起因是 M8 期间发现的歧义：`make_read_view()` 失败有「本就没建」和「试建而败」
> 两种成因，6.0.0 合成一个 `kNoIndex`。当时的判断是「合成码比压成 `[]` 安全」
> ——那个判断没错，但**上游给了更好的第三选项**：保留报错、按成因拆码。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M9-1** | submodule pin 6.0.0 → 6.1.0 + `git add` 暂存 gitlink（M5-1/M8-1 那个 pre_hook 复位坑，这次一开始就按顺序做了）。 | ✅ |
| **M9-2** | 错误映射：新增 `index_rebuild_failed` atom + `fault_to_term` 的 `kIndexRebuildFailed` 分支。⚠️ 新码**不跟随 `no_index` 的裸 atom legacy 形态**——直接给 `{error, Tag}`；新码没有历史包袱，没理由传播那个疙瘩。⚠️ 也**不附 detail**：上游那条消息是常量（真成因在 log 里），附上只会让它与 `{error, no_index}` 形态不对称，而这两个码调用方通常写在同一个 `case` 里分流。 | ✅ |
| **M9-3** | 新码**真触发过**再写文档，不是照枚举写映射：删掉 OKI + 在 `kv.oki.manifest` 路径放一个**目录**（manifest 是 OKI 唯一 commit point，原子写 rename 到目录上必失败）→ 可写 open 重建失败 → `range` 得 `{error, index_rebuild_failed}`，`get` 照常。测试 `range_rebuild_failed_test_` 固化；⚠️ 该 fixture 依赖上游 OKI 文件名，名字变了本例会**失败**（不是静默失效），那正是想要的信号。 | ✅ |
| **M9-4** | 回归：`rebar3 eunit` **158/158** + xref / dialyzer 干净。 | ✅ |
| **M9-5** | 文档：CHANGELOG / ROADMAP / README（中英）+ `api-zh/en.md` 的 range 错误表 + `USAGE.md` 常见错误表 + `bitcask.erl` / `bitcask_cpp_nifs.erl` 头注释 + `CMakeLists.txt` 版本注释 + `bitcask.app.src`。**把 M8 时写的「为什么不拆码」那段推翻重写**——上游已经拆了，留着旧论证会误导。 | ✅ |

---

## M10 — libbitcask 升级 6.1.0 → 6.2.1（Windows 移植 + 构建路径修复）

> submodule `056127b` → `6e94f77`（tag `6.2.1`，跨上游 6.2.0 + 6.2.1 两版）。
> C API 与 C++ 公开头零改动（`SOVERSION` 保持 6），盘上格式不动、无迁移。
> 本仓库 `vsn` → 6.2.1。
>
> 起因是上游 6.2.1 修掉了本仓库 `CMakeLists.txt` 里那段 `third_party/*` 符号
> 链接 workaround 的**成因**：上游用 `CMAKE_SOURCE_DIR` 引用自己的依赖，被
> `add_subdirectory` 嵌入时那个变量指向下游仓库根。这件事只能在上游修——
> CMake 进子目录作用域会重设该变量，下游覆盖无效。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M10-1** | submodule pin 6.1.0 → 6.2.1 + `git add` 暂存 gitlink（pre_hook 是 `--recursive`，不先入索引会被复位回 6.1.0——M5-1/M8-1 的老坑，照旧先做）。顺带 init 上游新增的 `third_party/zlib`（Windows 那一支才用，Linux 仍走系统 `find_package(ZLIB)`）。 | ✅ |
| **M10-2** | 删掉 `CMakeLists.txt` 的 `file(CREATE_LINK)` 循环 + `third_party/` 下 7 个遗留符号链接。⚠️ `.gitignore` 条目**保留**：老检出里的残留不至于变成未跟踪噪音，注释改成说明来历。 | ✅ |
| **M10-3** | 锁文件格式跟进：上游 6.2.0（S37-5）给 `write.lock` / `merge.lock` 加了第二行进程实例令牌（防 PID 复用误判 stale lock，POSIX 恒 `0`）。Erlang 侧只有 `bitcask_cpp_cask_gap_tests` 断言过行数（写死「恰好 1 行」），改为断言 2 行 + 首行仍是 `<pid> <path>`。⚠️ 这不是回归：两个解析器都只读首行，新旧锁文件双向兼容。 | ✅ |
| **M10-4** | 回归：全新 configure（删 `_build/cmake` 重来）+ 构建 `bitcask_cpp` 通过，**无符号链接**也能解析全部依赖；额外验 `-DBUILD_TESTING=ON` 的 configure（上游第二个 commit 修的是 tests/bench 子目录路径）。`rebar3 eunit` **158/158**。 | ✅ |
| **M10-5** | 文档：CHANGELOG / ROADMAP / README（中英）+ `CMakeLists.txt` 版本注释（补 6.2.0 / 6.2.1 两条，含锁格式那个坑）+ `rebar.config` 一句过时的子模块路径描述 + `bitcask.app.src`。⚠️ 无 API 变更，故 `api-zh/en.md` 与 `USAGE.md` **不动**——没有新错误码/新选项要写进错误表。 | ✅ |

---

## M11 — libbitcask 升级 6.2.1 → 6.2.2（libc++ / FreeBSD 可移植性）

> submodule `6e94f77` → `f002e58`（tag `6.2.2`）。PATCH：纯可移植性，C API 与
> C++ 公开头的签名/枚举/结构体布局零改动（`SOVERSION` 保持 `6`），盘上格式
> 不动、无迁移。本仓库 `vsn` → 6.2.2。
>
> ⚠️ 上游动了公开头（`vector_plugin` / `text_plugin` / `oki_state` /
> `sealed_segment_vector_plugin` 四处），但**只换类型别名**：
> `std::atomic<std::shared_ptr<T>>` → `bitcask::detail::AtomicSharedPtr<T>`，
> 而在 libstdc++ 上后者就是前者的 `using` 别名。本仓库（GCC/libstdc++）的
> 生成代码逐字不变，Erlang / NIF 侧**零改动**——这是本次没有 M11-2「跟进
> 代码」步骤的原因，不是漏了。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M11-1** | submodule pin 6.2.1 → 6.2.2 + **先** `git add` 暂存 gitlink 再跑 `git submodule update --recursive`（顺序反了会被复位回 6.2.1——M5-1/M8-1/M10-1 的老坑，这次又踩了一次，记在这里）。上游无新增嵌套子模块。 | ✅ |
| **M11-2** | 影响面核对：`grep` 本仓库 `cpp/` 有无 `std::atomic<std::shared_ptr>` / `atomic_ref<const` 站点 → **零命中**，无需跟着改 shim；本仓库走系统 TBB（`find_package`），上游那条 bundled TBB 头标 SYSTEM 的修复对这里无感。 | ✅ |
| **M11-3** | 回归：全新 configure（删 `_build/cmake` 重来，`-DBUILD_TESTING=ON`）+ 构建 `bitcask_cpp` 通过；`rebar3 eunit` **158/158**；`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M11-4** | 文档：CHANGELOG / ROADMAP / README（中英）+ `CMakeLists.txt` 版本注释 + `bitcask.app.src` 的 `vsn`。⚠️ 无 API 变更、无新错误码、无新选项，故 `api-zh/en.md` 与 `USAGE.md` **不动**；`rebar.config` 也不动（pre_hook 早就是 `--recursive`）。 | ✅ |

---

## M12 — libbitcask 升级 6.2.2 → 6.3.1（utf8proc → ICU + S39 C API 增量）

> submodule `f002e58` → `d3d7ac8`（tag `6.3.1`，跨上游 6.3.0 + 6.3.1 两版）。
> 既有 C API 与 C++ 公开头签名/枚举/结构体布局零改动（新增皆为 additive，
> `SOVERSION` 保持 `6`），盘上格式不动、无迁移。本仓库 `vsn` → 6.3.1。
>
> 最大的一件事不是 API 而是**构建依赖**：上游把文本底座从 utf8proc 迁到
> ICU（S38）——NFKC_Casefold、字符属性、编码转换全换 ICU。默认
> `BITCASK_ICU_PROVIDER=auto` 走系统 ICU 开发包（≥ 60）；vendored
> `third_party/icu` 是 380 MB 的 `update = none` 子模块，`--recursive`
> 有意跳过（和 llama.cpp 同一哲学：不让全体用户为一个 opt-in 后端背下载）。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M12-1** | submodule pin 6.2.2 → 6.3.1 + **先** `git add` 暂存 gitlink 再跑任何 `rebar3 compile`（M5-1/M8-1/M10-1/M11-1 的老坑这次**又踩了一次**：先 checkout 后编译，pre_hook 把子模块复位回 6.2.2，第一轮 158+750 全绿测的是**旧版**——发现后删 `_build/cmake` 重来，全部门槛按 6.3.1 重验。教训升级：这个坑不再是「记得先 add」，是「**验证前先核对 `git -C third_party/libbitcask describe --tags`**」）。ICU 子模块不拉（`update = none`，系统 76.1 满足 ≥ 60）。 | ✅ |
| **M12-2** | 影响面核对：S39 新增的 C API（`bitcask_put_doc_ex` / meta 编解码 / `*_ex` 分页 / `bitcask_search_text_highlight`）全是 additive，既有结构体布局零改动；`cask.hpp` 的 diff 是 DocInput 上的编码契约注释；`meta_codec.hpp`（NIF 引用的内部头）未动。**NIF 源码零改动**。 | ✅ |
| **M12-3** | CI 跟进：五个 job（eunit 容器 / cpp / asan / tsan / coverage）的 apt 列表补 `libicu-dev`——`auto` provider 走系统 ICU，vendored 回落（380 MB，`update = none`）在 CI 不可行。eunit 容器（erlang 镜像）原本连 ICU 都没有，是本次唯一会**当场红**的 job。 | ✅ |
| **M12-4** | 回归：全新 configure（删 `_build/cmake` 重来，系统 ICU 76.1）+ `rebar3 compile` 通过；`rebar3 eunit` **158/158**；`ctest`（BUILD_TESTING=ON）**769/769**（上游新增 19 例，含 `meta_unicode_version_test`）；`rebar3 do xref, dialyzer` 干净。⚠️ 换了 ICU 后归一化/分词行为可能有微差，文本用例全绿说明 NFKC_Casefold 路径在 76 与 78 间对本仓库测试语料等价。 | ✅ |
| **M12-5** | 文档：CHANGELOG / ROADMAP / README（中英）+ `CMakeLists.txt` 版本注释（6.3.1 条：ICU 依赖、provider 三态、meta [12]/[13]、S39 增量）+ `rebar.config` 头注释（utf8proc 例子 → icu + `update = none` 说明）+ `bitcask.app.src` 的 `vsn`。⚠️ 无 Erlang 侧 API 变更，故 `api-zh/en.md` 与 `USAGE.md` **不动**。README 构建节补 ICU 依赖一句。 | ✅ |

---

## M13 — llama.cpp 升级 b10257 → b10859 + CPU/Vulkan 构建复核

> submodule `22dc605` → `ca86fb2`（tag `b10859`，约 600 个上游提交）。本地嵌入
> 后端（opt-in）的 vendored 依赖刷新，**不涉及 libbitcask**——核心
> `bitcask_cpp.so` 零变化，无 ABI / 盘上格式变更。本仓库 `vsn` → 6.3.2。
>
> 用户诉求是「支持 Vulkan 和 CPU 的构建」——两条路在 5.1.0 就已铺好
> （`BITCASK_LLAMA_VULKAN=AUTO|ON|OFF` + `GGML_CPU_ALL_VARIANTS`），本次的
> 实质是**升级后全路径复核**并修掉路上撞到的东西。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M13-1** | 影响面盘点（升级前）：`nif_llama.cpp` 的 llama.h / ggml-backend.h 全符号清单 + 注入的全部 `GGML_*` / `LLAMA_*` 选项 + 后端子目录布局，逐项对照 b10859 源码——全在位（`LLAMA_CURL` 被上游标废弃但仍接受；`ggml_add_backend*` 函数族与 `ggml/src/ggml-<name>` 布局未变，cpp/llama 的递归 target 收集不受影响；`GGML_BACKEND_DL` 下后端改走 MODULE library，收集器本就覆盖）。**NIF 零改动**。 | ✅ |
| **M13-2** | submodule fetch（shallow tag fetch，网络抖动重试一次）→ checkout `b10859` → `.gitmodules` `branch` 随动 → **先 `git add` 暂存 gitlink**（M5-1/M8-1/M10-1/M11-1/M12-1 老坑；本次 llama 的 pre_hook 是 path-scoped 且只在 `BITCASK_WITH_LLAMA=1` 时跑，风险面比 libbitcask 小，但流程照旧）。 | ✅ |
| **M13-3** | `BITCASK_WITH_LLAMA=1 rebar3 compile` 全量通过：Vulkan AUTO 自动开（glslc + Vulkan 1.4.309 + SPIRV-Headers 三件齐全）、CUDA AUTO 静默关（无 Toolkit，STATUS 一条，符合设计）、vulkan-shaders-gen 现编、14 个 CPU 变体 + `libggml-vulkan.so`（约 55 MB）+ `bitcask_llama.so` 全部落 `priv/`。 | ✅ |
| **M13-4** | 运行期复核：`rebar3 eunit --module=bitcask_llama_tests` **25/25**（tier-B 后端发现 / GPU 上报真值 / batch / pool 端到端）；`gpu_status` 三态诊断如实——`vulkan_built => true` + llvmpipe 被**上游默认过滤**（只认 Discrete/Integrated GPU，软件渲染设备跑不动推理内核，设计行为非回归）；`GGML_VK_VISIBLE_DEVICES=0` 强制下枚举出 `Vulkan0` 设备，选择路径全通；CPU-only 档（`BITCASK_LLAMA_VULKAN=OFF`）`vulkan_built => false` + `status => cpu_only_build`。 | ✅ |
| **M13-5** | ⚠️ 流程坑记录：`rebar3 eunit` 不带 `BITCASK_WITH_LLAMA=1` 会触发 compile pre-hook 把缓存配置回 llama 关（hook 以环境变量为唯一真源，设计如此），之后裸 `cmake --build --target bitcask_llama` 报 `No rule to make target`——第一次 CPU-only 复核就是这样白跑的。教训：**测 llama 全程带环境变量**；per-build 的 `BITCASK_LLAMA_VULKAN` 不经 rebar hook 传递，要变它得直接 cmake configure。另：原地升级 ggml 0.18 → 0.23 会在 priv/ 留 `libggml-*.so.0.18.0` 残骸（SONAME 链指新文件，无害，`rebar3 clean` 清除）。 | ✅ |
| **M13-6** | 文档：CHANGELOG / ROADMAP / README（中英）+ `doc/local-embedding-zh/en.md` 钉版 tag 行（b10257 → b10859）+ `CMakeLists.txt` llama 注释块（tag + CPU 变体数 13 → 14）+ `bitcask.app.src` 的 `vsn`。`api-zh/en.md`、`USAGE.md` 不动——Erlang 门面零变化。 | ✅ |

---

## M14 — 嵌入槽位（`slots => K`）+ 设备选择只认独立 GPU

> 用户诉求两条：① Vulkan AUTO 不用 iGPU，没有独立 GPU 直接走 CPU；
> ② 配置并发槽位，让嵌入可以并发执行。①随 6.3.2 的 b10859 升级已在
> 类型层面成立（`IGPU` 拆分 + 既有 `== GPU` 过滤），本次补诊断与防退化；
> ②是新配置。**不涉及 libbitcask，无 ABI / 盘上格式变更。** 本仓库
> `vsn` → 6.4.0。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M14-1** | 影响面盘点（并发模型端到端）：单 `bitcask_embedder_server` 是硬串行点（gen_server 内联跑 NIF，mailbox 即队列）；真并发只有多句柄一条路（一句柄 = 一 model + 一 ctx + mutex，llama_context 不可跨线程共享）；池 + proxy 的 qlen 挑选是既有调度设施，但被 `instances` 的卡组语义绑着。结论：`slots => K` = K 个不绑卡 worker 的池，零新机制。 | ✅ |
| **M14-2** | `bitcask_embedder_pool`：新增 `resolve_groups/1`——`slots => K` 优先展开成 K × `none`（复用 auto 无卡退化的"不绑卡"组，`worker_spec` 对它不注入 `gpu_index`），Mode 用 `explicit`（起不满就死，意图声明语义）；`init` 的 `maps:without` 补剥 `slots`。 | ✅ |
| **M14-3** | `bitcask_sup:embedder_children`：池路径的判别从 `is_key(instances)` 扩成 `orelse is_key(slots)`；错误 tag `instances_requires_name` → `pool_requires_name`（无测试引用旧 tag，安全）。 | ✅ |
| **M14-4** | ⚠️ 首版真 bug 被自家测试抓住：冲突检查（slots + instances 同时给）写在 `resolve_instances` 里，而 slots 分支在它之前返回——检查永不可达，`sup_slots_conflicts_with_instances_test_` 当场红（application 照常起来了）。修法：冲突检查上提 `resolve_groups`，与分支同在。**教训：新分支的前置检查必须跟着分支走。** | ✅ |
| **M14-5** | iGPU 诊断跟进：`nif_backend_info` 的 type→atom 映射补 `IGPU`/`META` 两档（此前落到 `unknown`——b10859 前不存在这两个枚举值）。`== GGML_BACKEND_DEVICE_TYPE_GPU` 过滤点的"为什么"用源码注释钉死：防将来被简化成 `!= CPU` 静默把核显拉回 GPU 加速。 | ✅ |
| **M14-6** | 回归：`rebar3 eunit` **161/161**（新增 3 例：slots 池端到端经 sup + `{embedder, Name}` 检索、冲突拒绝、坏参数拒绝）；llama tests **25/25**；xref / dialyzer 干净。 | ✅ |
| **M14-7** | 文档：CHANGELOG / ROADMAP / README（中英）+ `doc/local-embedding-zh/en.md` 新增 slots 小节与"不用 iGPU"小节（type 五档、gpu_count 语义）+ `bitcask.app.src` 的 `vsn`。`api-zh/en.md` 不动——`{embedder, ...}` 的配置面在 USAGE 与 local-embedding 文档里。 | ✅ |

---

## X1 — 事务协调层 bitcask_txn（2PL + 死锁检测 + 重跑）

> 设计：`doc/txn-layer-design-zh.md`。引擎原子批只有 A+D 没有 I，
> `graphdb` 的 deg/degi 计数已经在靠"调用方自觉串行"。本任务在 BEAM 侧
> 补齐 Mnesia 三件套，**引擎零改动、零新依赖**。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **X1-1** | `bitcask_txn_locker` gen_server：点锁 `{CaskRef, Key}`、read/write 兼容矩阵（重入、唯一 holder 升级越过队列）、FIFO + 读段合并 + 防写饿死、monitor 清理、单锁等待兜底计时器（`min(lock_wait_timeout, deadline 剩余)`）。⚠️ wait-for 边**不存表**，由锁表推导（冲突 holder ∪ 队列里排前面的冲突请求者）——推导式的图永远与锁表一致；死锁只在入队时检（授予/删边都不造环）。`bitcask_sup` 常驻 child。 | ✅ |
| **X1-2** | `bitcask_txn` 门面：`transaction/2,3` + `read/write/delete/abort`；pdict 写缓冲（同 mnesia_tm），read-your-writes；提交按 key 升序展开为一条 `txn_commit/3`；只读事务不碰引擎；死锁/lock_wait_timeout → 丢缓冲原样重跑（预算 + 抖动）；`{timeout, Ms}` 跨重跑总预算；`index_fun` 额外 op 补写锁 + 同批提交；嵌套 → `tx_nested`；非 owner 进程用 Tx → `error({bitcask_txn, not_owner})`。 | ✅ |
| **X1-3** | eunit `bitcask_txn_tests` 18 例（设计 §7 全部 8 项）。⚠️ 测试 harness 两个坑：① locker 裸 API 的 agent 进程 `release_all` 后事务就注销了，再 acquire 是 `unknown_txn`——agent 要自动重注册；② eunit 用例失败是 normal 退出，**link 不传播**，spawn_link 的 agent 会把锁留给下一个用例——agent 必须 monitor 测试进程。放大压测 8 进程 × 400 次：3200 个高冲突事务 ~170ms（≈19k txn/s），总额守恒，锁表清零。全量 `rebar3 eunit` **218/218**。 | ✅ |
| **X1-4** | 文档：设计稿状态 + §11 实现对账、README（中/英）API 表 + 示例（输出真跑）、CHANGELOG [Unreleased]。 | ✅ |
| **X1-5** | `graphdb` 事务式 API：`transaction/2,3` + `put_edge_txn`/`del_edge_txn`/`edge_txn`/`degree_txn`/`put_vertex_txn`/`get_vertex_txn`——与直通版逐一对应，只换 IO 路径（读走 `bitcask_txn:read/3`、写进缓冲）。边键 + 反向键 + et + 两个计数器全在锁下同批提交，16 进程并发对同一 hub 加边（出入度都是热点）计数精确（`graphdb_txn_tests` 5 例）。顺手：直通 `degree/3` 计数键缺失时的回退原来数**全部** etype，现在只数该 etype。⚠️ 两个性能坑都是这一步压出来的：① locker 把持有锁列表放 `#txn{}` 记录里，ETS insert 整条拷贝 → 大事务 O(n²)，100 边/事务比 1 边/事务还慢——拆成 bag 表后 12.8k → 25.6k edges/s；② 计数器 RMW 先读锁再升级是确定死锁（能跑对但白跑）→ 加 `read/3` 的 write 模式；门面本地缓存已持有锁，重入不再过 locker。代价（8 核被别的进程压着，只记比值）：单边事务 ≈ 直通的 0.4×，100 边/事务批量 ≈ 0.75×。全量 eunit **223/223**。 | ✅ |
| **X1-6** | **前缀锁**（txn P2，设计 §12）：`LockId = {Ref, Bin, point\|prefix}`，锁表改 ordered_set；请求与**重叠记录集**（自身 + 罩住它的前缀记录〔按现存前缀长度集合 `plens` 逐长度查〕+ 自己是前缀时其下全部记录〔一段顺序扫〕）上的 holder / 早到等待者比——跨记录 FIFO 天然防前缀写饿死；持覆盖锁的事务再要其下的锁免费（不建记录）。无前缀锁时点锁路径只查自身一条，与 P1 同价（bench 比值无回退）。门面 `lock_prefix/3`、`prefix_range/2,3`（前缀锁 + range + 合并缓冲）。graphdb：`out_edges_txn`/`in_edges_txn`/`degree_txn/2`/`del_vertex_txn`。测试 +4（locker 矩阵、跨记录公平、覆盖免费 + 经前缀锁的死锁、幻读）+3（缓冲合并、级联含自环、**加边 vs 删点随机交错的全图不变式**，放大 10× 跑 3 轮）。⚠️ 测试 harness 又两个坑：一个 agent 同一时刻只能挂一个 acquire（被阻塞时发第二个请求会 timeout）；测试数据里"abx"不在前缀"abc"下——先写清 key 再断言。全量 eunit **230/230**。 | ✅ |
| **X1-7** | **locker 分片**（txn P3，设计 §13）。先 profiling 再动手：locker-only 微基准单 locker **26k txn/s 且 P=1..16 一条平线**，引擎 P=8 能 44–55k → 单点确证。拓扑：`bitcask_txn_locker_sup`（one_for_all）= 共享表进程 + N 分片（env `txn_locker_shards`，默认 8，⚠️ 不按 schedulers_online 推）；点锁 `phash2({Ref,Key})` 落分片，**前缀锁每分片各拿一份**（分片间零锁语义交互）；事务归属分片管 monitor/DOWN；共享 public `txns`/`held`/`stats`。跨分片 DFS 直读别的分片的 protected 表，"先写边再检"保证不漏报只误报；`status()` 加 `lock_wait_timeouts`（漏检探针，压测断言不变）。释放改 **cast**（同 mnesia_locker）、`check` 直读 ETS——多 key 事务的同步逐分片 release 比拿锁还贵。**分片间只 cast 不 call**。实测 locker-only P=16 26k → 50k+；端到端 put_edge_txn 插入 P=8 22k → 28k（+28%，再上去是引擎 commit）。⚠️ 基准坑：同一 cask 重复灌同一批边走的是 upsert 路径（1 锁 1 写），曾误读成 60k "引擎天花板"——每轮要开新库。语义变化：跨分片 FIFO 只对前缀写已到达的分片成立（有进展保证）。测试 +3（跨分片死锁、跨分片死亡清理、分片崩溃 → 全组重启 → `{aborted, locker_restarted}`）。**victim 启发式**（设计 §13.7）：受害者 = 环上最年轻（age 最大），age 由门面按 `transaction/3` 调用取、重跑不变（同 Mnesia 重启保 Tid）——最老的永远不被牺牲，长事务不再被短事务反复打断；DFS 改带路径栈返回环；非请求者受害者在本分片就地中止、在别的分片 cast `abort_waiter`（核对仍在等同一把锁）。压测 131 次死锁 85 次选非请求者、`lock_wait_timeouts` 仍 0，transfers 3200 事务 0.27–0.5s → 0.2s。测试 +2。环境式 API 不做（显式 Tx 更清楚）。全量 eunit **235/235**。 | ✅ |
| **X1-8** | **提交不确定窗口：committer 移交 + 幂等键**（设计 §4.5 / §4.5.1）。⚠️ 先查出一个 v1 实现漏洞：`txn_commit` 是 dirty NIF，调用方被 kill 时 **DOWN 立即送达**，NIF 却还在跑（实测 DOWN 177µs，4MB 批约 10ms 后才落盘）；locker 按 DOWN 放锁 → 别的事务在落盘前读到旧值再覆盖，造成丢更新。修法：提交交给一个不与调用方 link 的 committer，`bitcask_txn_locker:handoff/2` 把 monitor 移交过去（归属分片串行处理 DOWN 与 handoff，两种先后顺序都有定义），锁持到批落盘。幂等键 `{idem_key, K}`：开跑前持标记写锁并查，有标记就返回首次结果；标记（含结果）与数据同批提交。另加 `idem_lookup/2`、`idem_purge/2`，并保留前缀 `<<0,"bitcask_txn:idem:">>`。测试 +6。⚠️ 测试坑：① 用计数器 RMW 断言会掩盖重复执行（两次执行读到同一个旧值、各写 V+1），改成每次执行写唯一的 exec 键；② 随机延迟 kill 大多打在 Fun 缓冲阶段，改成轮询调用栈，等进入 NIF（或在等 committer）再 kill。反向验证：去掉移交时该例 2/2 失败，有移交时 3/3 通过。代价：单 key + `no_sync` 最坏约 −25~30%（P=8 116k → 81–87k txn/s），`sync_on_commit` 下看不出。全量 eunit **244/244**。 | ✅ |
| **X1-9** | **提交令牌替换 committer 进程**（6.7.0，设计 §4.5）。X1-8 的 committer 正确但每个写事务多一次 spawn 和一次分片 call，`no_sync` 最坏 −25~30%。新方案：提交带一个 NIF 资源（令牌）进 `cask_txn_commit/4`，NIF 执行期间额外 keep 一份，析构时若仍 armed 就通知归属分片；locker 侧 `begin_commit/1` 标 inflight、`end_commit/1` 标 done（都直写 ETS），inflight 时 DOWN → orphan，锁留到令牌通知，30s 兜底并计 `orphan_timeouts`。同时段对比 `no_sync` 单 key：committer 版 P=1 42–47k / P=8 70–89k → 令牌版 47–59k / 100–120k，回到修复前水平。⚠️ 踩坑：① 先试的"NIF 返回前 `enif_send`"有两处漏：调用方已死时用它的 env 发会被 ERTS 按文档丢弃（erl_nif.c：dirty 上 `ERTS_PROC_IS_EXITING → return 0`）；更致命的是 kill 落在 **dirty 队列排队期**时 NIF 根本不执行，通知永远不来——整模块跑、dirty 调度器有负载时稳定复现，孤儿锁挂 30s。令牌靠析构回调的 callback env 发，两种都覆盖。② **`rebar3 eunit --test=M:F` 对 `_test_` 生成器不执行里面的用例**（0.005s 就报 ok），前面好几次"单独跑通过"都不作数，定向跑要用 `--generator`。③ `current_function` 显示在 NIF 里时，进程多半还在 dirty 队列排队——kill 测试若直接 kill，覆盖的是"永不执行"而不是"执行中"，让 DOWN 直接放锁的错误实现也能通过。现在先测 NIF 耗时，进入后再睡 1/4–3/4 个耗时再 kill：错误实现 3/3 失败，令牌实现 3/3 通过；"排队中被 kill"改用 `erts_debug:dirty_io/2` 占满 dirty IO 调度器，确定性覆盖。`commit_failed_test_` 从 mock `txn_commit/3` 改成引擎真实拒绝（`_txn:` 前缀），同时覆盖错误路径上的令牌。 | ✅ |
| **X1-10** | **X1-9 的收尾优化**（6.7.0 发版前自审）。① 窗口：原来先标 inflight 再建令牌，中间被 kill 就没令牌兜着，得等兜底还误计 `orphan_timeouts`——改成先建令牌再 `begin_commit`（`notify_target/1` 拆成纯函数，分片不在 → `locker_restarted`）。② 删掉 `end_commit` 和 `done` 态：NIF 返回后先 `release_all` 再 disarm，两步之间被 kill 由"令牌仍 armed"兜住，之后被 kill 记录已删、通知被忽略；每个写事务少一次 ETS 写。③ 令牌不再带 `ErlNifEnv`：只存 `{Pid, TxnId}`，析构时在回调 env 现构造 `{txn_committed, TxnId}`、`msg_env = NULL`。④ 30s 兜底改 app env `txn_orphan_timeout`，默认 5 分钟——到点放锁等于重开丢更新窗口，文档写明别调小。⑤ `idem_purge` 规模化：标记值改定长头 `<<Ver:8, At:64, Result/binary>>`，purge 不解码结果；不上锁 `range_fold` 只收过期 key；按块（`{chunk, N}` 默认 1000）加前缀锁重读核对后删，块间不持锁。⑥ `{idem_result, false}` 不存 Fun 结果，重来返回 `idem_replayed`。⚠️ 测试坑：eunit 同一进程跑整模块，用例之间信箱不清——新用例复用 `{ran, b}` 这种 tag 会数到上一个用例漏下的消息。全量 eunit **246/246**。 | ✅ |

---

## R1 — 全项目审查：A 档正确性修复（6.7.0）

> 六路并行审查（KV 门面 / graphdb / locker / embedder / C++ NIF / 构建测试）约 70 条
> 发现，按"先修什么"分四档；本节是 A 档 12 条，全部有回归测试。B（性能）、C（构建
> 测试）、D（清理）三档见审查记录，未动。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **R1-1** | **NIF `cask_close` 生命周期**：以前直接 `cask.reset()`——普通调度器上的 get 与 dirty close 并发是 cask.hpp 契约里的 UB；fold 迭代器持裸 `parent_`，close 后 next 是 UAF。`CaskHandle` 加 `shared_mutex` + `closed` 标志，入口经 `lock_cask_checked` 持 shared 锁（返回带锁的 `CaskLock`，`operator->`/隐式转指针让调用点几乎不改），close 持 unique 锁、只 `Cask::close()` 不删对象；`CaskIterHandle` 像 range 那样 keep 住父资源，next 持父 shared 锁、closed → `{error, closed}`。⚠️ 保留"已 close 句柄上普通调用 badarg"的旧行为（`lock_cask_checked` 对 closed 返回空）。 | ✅ |
| **R1-2** | **异常屏障**：函数表 45 个入口全部 `guarded<>`（`bad_alloc` → allocation_error，其它 → `{exception, What}`）。参数上限：k/ef ≤ 10⁶（`get_topk`）、prefetch ≤ 65536、prefetch_threads ≤ 256。 | ✅ |
| **R1-3** | **`encode_meta` 布尔**：`term_to_meta_value` 的"其它 atom → null"排在 true/false 前面。删掉这份拷贝，`parse_meta_value` 加 `other_atoms_as_null` 参数两处共用。 | ✅ |
| **R1-4** | **merge 调度器**：`[_,_,Args3] = Args` 两参必崩；`{stop, State}` 非法返回。改为记日志继续出队；两参 Opts 也 usort；第三参归一 `{Files,Expired}` / 裸列表 / `all`。 | ✅ |
| **R1-5** | **fold 家族裸原子**：五个收集器 + `cask_merge_dir` + stream 统一 `normalize_error`；收集器合并成 `with_fold_iter/5`。 | ✅ |
| **R1-6** | **stream**：`done`/错误即 release（keydir 解冻）；`next` 每次临时 monitor，stop 后 `done` 而不是挂死。⚠️ 踩坑：producer 报错消息里只能带 Reason，外层再包 `{error, _}`——第一版双重包成 `{error, {error, closed}}`。 | ✅ |
| **R1-7** | **`graphdb:del_vertex` 按边切块**（`?DEL_BATCH div 4` 条边一批，每批 ≤ 500 op），计数基值在该批提交前读；最后一批前缀扫掉自身全部计数键。meck 让第 2 批失败 → 重跑收敛（测试）。 | ✅ |
| **R1-8** | **`graphdb` 计数器读错误传播**：`bump/3` 返回 `{ok,N} \| {error,_}`，`counter_ops/2` 整组失败即整批不提交；坏记录 `{invalid_counter, Key}`；事务版同样 abort。`not_found` 仍 0 基（计数键与图层同版本发布，没有无计数键的存量数据）。 | ✅ |
| **R1-9** | **`register_etype` 上锁**：`bitcask_txn` 事务 + `lock_prefix("t", write)`；16 进程 × 16 名并发 → 16 个不同 id。顺带修掉 dialyzer 的两处死分支（199 删、650 让 `bfs` 真的返回 `{error,_}`）。 | ✅ |
| **R1-10** | **locker 选项校验**：门面 `parse_opts` 校验 `timeout`/`lock_wait_timeout`（坏值 badarg，`{timeout,0}` 合法）；分片 `register` 兜底用默认值。`try_wake` 过期分支补 `wake_around`。 | ✅ |
| **R1-11** | **embedder 池**：`pick/1` 负载 = `current_function` 不在 gen_server 模块 (1) + 队列长度，平局 `rand:uniform()` 打破；池按 worker 数均分注入 `n_threads`（`worker_threads/2` 纯函数），GPU 绑定的不动；`default_threads` 兜底改 `schedulers_online`。 | ✅ |
| **R1-12** | **CI**：`erlang.yml` 改 setup-beam + OTP 27/28 + `rebar3`（仓库早已不 vendor `./rebar3`）；`minimum_otp_vsn` 22 → 27（`json` 模块）。 | ✅ |
| **R1-13** | 回归：全量 eunit **254/254**、xref 干净、dialyzer 8 条 → 6 条（余下 4 条是 locker 用记录语法写 match spec、2 条是 graphdb / analytics 的防御性死分支，归 C 档）。新增测试 17 例。⚠️ 两个 harness 坑：eunit 同一进程跑整模块，"信箱为空"这种断言会撞上别的用例留下的 `{'EXIT',_,normal}`，要只看自己的消息；`bitcask:stream/1` 返回 `{ok, S}` 不是 `S`。 | ✅ |

---

## R2 — 全项目审查：B 档性能（6.7.0）

> 审查里的 B 档 18 条，四路并行（NIF + fold 家族 / locker / graphdb / embedder）。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **R2-1** | **range / fold**：`range_loop` 短批即止；`fold/3`、`list_keys` 走批量 NIF（128/批）；新 NIF `cask_fold_next_keys_batch/2` 给 `fold_keys/3,6`、`list_keys`。⚠️ key-only 只省了跨边界拷贝：`CaskIter::next()` 一定会 pread value，引擎里不读 value 的路径（`drain_live_keys`）是 `parallel_scan` 私有的——要真省 I/O 得上游开 API。 | ✅ |
| **R2-2** | **NIF 调度**：`cask_fold_start/3,4`、`cask_fold_next_batch`、keys batch → dirty IO。`cask_put` / `cask_delete` 做成分发器：`o_sync` / `{puts,N}` / map value / value > 64 KiB 时 `enif_schedule_nif` 转 dirty，其余内联。为此把 `guarded<>` 从 nif_main.cpp 挪进 nif_helpers（被调度的 impl 也要过异常屏障）。⚠️ `{puts,N}` 是按 cask 判的：没轮到第 N 次的 put 也会转 dirty。 | ✅ |
| **R2-3** | **NIF 小项**：`iter_next_common` 返回 POD `EntryMeta` 不再整拷 Entry；`make_ok/error` 用缓存原子；`make_binary_checked` → `enif_make_new_binary`；`make_search_hits` 分配失败返回错误而不是静默少几条。 | ✅ |
| **R2-4** | **locker**：`wake_around` 空等待守卫；`#state.mons` 取代 DOWN 的全表 `match_object`；`overlapping` 先 `ets:first(Plens)`；`?HELD` 改 `{{TxnId, Shard}, LockId}` duplicate_bag + `ets:take`；`blocked/4` 短路；入队追加；timer 处理先 find 再 take。`status/0` 的 match spec 改 `ets:fun2ms`——dialyzer 在 locker 上的 4 条警告清零。实测同时段对比（`no_sync`）：50 key/事务 P=1 2.5k → 3.4k、P=8 5.7k → 7.6k txn/s（+35%）；单 key 持平。 | ✅ |
| **R2-5** | **`bitcask_txn`**：重跑退避 `rand:uniform(min(10 bsl Attempt, 200))`，sleep 前先看 deadline；`prefix_covers` 空表短路。 | ✅ |
| **R2-6** | **graphdb**：`dedupe` / `bfs_layers` 去 `++`；`expand` 按 `dirty_io_schedulers` 切片 + 带 tag 的 monitor + 单一 deadline + 失败时 kill/demonitor 全部 worker；`do_range_take` 计数器；`count_out` / `degree_txn` strict parse（`16#69 bsl 56` 这种 vid 会把 `ei` 键数进去，有测试）。 | ✅ |
| **R2-7** | **graphdb_analytics**：PageRank 沿反向 CSR 拉取（O(N+M)/轮，测试里对照一份 map 版 scatter 参考实现，逐顶点 < 1e-9）；`sssp` 单 map；`materialize` 一次 usort，正向数组不再重排（index 对 vid 单调）。 | ✅ |
| **R2-8** | **embedder**：新 API `bitcask:put_docs/2`（一次 `embed_batch`）；HTTP 分块并发（`max_inflight` 默认 4）；httpc 独立 profile、init 起一次；`max_batch` 生效；openai / anthropic 并进 `http_init/4`。 | ✅ |
| **R2-9** | 回归：全量 eunit **274/274**、xref 干净、dialyzer **0**（审查前 8 条）。 | ✅ |
| **R2-10** | **审查遗留两处**（代码随 `c3e3f82` / `d5206df` 提交，测试后补）。① `bitcask_embedder_proxy:scatter` 改用 `run_chunks/4`：worker 按负载排序、总 deadline = 最长段超时 + 5 s、`embedder_not_running` 的段换活 worker 重试一次（kill worker 后立刻发批 20 轮全部成功；旧实现下失败）。② `graphdb:shortest_path` 的 `expand_layer` 走 `expand_grouped/4`（按 frontier 同序返回 `[[邻居]]`，父指针不变），frontier ≤ 4 串行；`bidir` 带长度走；展开失败 `{error,_}`。⚠️ scatter 超时那例只是回归：旧收集端真正的问题要等 60 s 以上才复现，不放单测。全量 eunit **278/278**、dialyzer 0、xref 干净。 | ✅ |

---

## R3 — 全项目审查：C 档构建与测试（6.7.0）

| 步骤 | 内容 | 状态 |
|------|------|------|
| **R3-1** | **submodule pre-hook**：`test -d .git` → `test -e .git`（worktree / 被当子模块引用时 `.git` 是文件，以前 compile 直接失败）；只在 `third_party/libbitcask` 为空时 init，不再每次编译把子模块重置回 pin 住的提交。⚠️ 改了 pin 之后要自己 `git submodule update`。llama hook 同改。 | ✅ |
| **R3-2** | **CMake 构建**：`--parallel $(nproc)`（原来裸 `-j` = 无限并行）；新建 `_build/cmake` 时有 ninja 就用 Ninja、有 ccache 就挂 launcher（已有的 Makefiles 目录不强切）；`BITCASK_LTO=OFF rebar3 compile` 关 LTO 给开发循环用（默认仍 ON）；换 OTP（`$ERLANG_ROOT_DIR` 与缓存的 `Erlang_INCLUDE_DIR` 不符）只删 CMakeCache 重配，不重编目标文件。 | ✅ |
| **R3-3** | **clean**：`rebar3 clean` 不再删 `_build/cmake`；新增 `make distclean`。Makefile 的 `REBAR` 默认改为 PATH 上的 `rebar3`。 | ✅ |
| **R3-4** | **死配置**：删 `namespaced_types` / `dirty_file_nif` platform_define 与 `gha` profile；meck 钉 1.2.0。删根目录遮住 libbitcask 新版的 `cmake/BitcaskSanitizers.cmake` 与无人用的 `tsan.supp`。修 `nif_options.cpp` 的 `-Wshadow`（本仓库 NIF 零警告）。 | ✅ |
| **R3-5** | **CI**：ccache、dialyzer PLT 缓存、cpp 作业 OTP 矩阵改 27/28。⚠️ **没开 `BITCASK_WERROR`**：它会连 libbitcask 源码一起 `-Werror`，GCC 14 在上游 `keydir.cpp` 报 `-Wmaybe-uninitialized`（误报），本地试编即挂。 | ✅ |
| **R3-6** | **测试提速 38 s → 12–15 s**：`blocked/2` 固定等 150 ms 改为轮询 `bitcask_txn_txns` 里该 agent 的 `waiting` 字段（`do_acquire` 在回复前写 waiting，正向断言、无竞态）；锁矩阵类测试原来每个多耗 1 s——`wait_clean/0` 要等 `txns := 0`，而 agent 活着时事务一直注册着，每次轮询满 50×20 ms，只断言锁表的调用点改用 `wait_locks_clean/0`；`nif_commit_notify_test_` 用 DOWN 取代 `sleep(1600)`。 | ✅ |
| **R3-7** | **测试基础设施**：`test/bitcask_test_util:with_dir/2`（认 `TMPDIR`、`file:del_dir_r`）取代 11 份拷贝；`idem_killed_mid_commit_test_` 轮数读 `BITCASK_STRESS_ROUNDS`（默认 10）；embedder 测试的收集循环超时不再被吞；eunit surefire 报告写 `_build/test/logs`。不做 `inparallel`：全量只有十几秒，引入不稳定不值。 | ✅ |
| **R3-8** | 回归：全量 eunit 278/278 连跑 3 遍（12–15 s），dialyzer 0，xref 干净。 | ✅ |

---

## R4 — 全项目审查：D 档清理（6.7.0）

| 步骤 | 内容 | 状态 |
|------|------|------|
| **R4-1** | **死 NIF**：删 `cask_iterator/3` 三件套、`cask_bool_search/3`（零调用者）、`CaskHandle::iter` 字段与两个相关原子；删 `cask_range_next/1`（只有一个测试在用，且 prefetch > 1 时会在普通调度器上跑 N 键归并 + 起线程），该测试改用 `cask_range_next_batch`。删无用辅助 `get/make_uint64_bin`、`errno_error_tuple`、`Atoms::filter`。删完 `bitcask_cpp_nifs` 的 export 与 `kNifFuncs` 逐一对齐。 | ✅ |
| **R4-2** | **错误形态统一**：`fault_to_term_detailed` 并入 `fault_to_term`，所有 NIF 同一故障同一形态。⚠️ 两处形态变化：无消息的 `kInvalidOption` `{error, error}` → `{error, invalid_option}`；无 errno 的 `kIo` `{error, unknown}` → `{error, io_error}`；新增 `{error, analyzer_mismatch}`。裸原子与 `{error, write_locked}` 不变。grep 过 src/test/doc：没有代码匹配旧形态。 | ✅ |
| **R4-3** | **rebar2 / Basho 遗留**：删 `package/`、`.travis.yml`、`test/Run-eunit-loop.expect`、PULSE 助手（`handle_errors` / `mute` / `token` / `utils`）、`test/bcfold_*`（调的 `bitcask_fileops` / `bitcask_io` 早已不存在）、Makefile 的 eqc / pulse 目标、src 里的 PULSE `-ifdef`。`merge_worker` 从没跑过的 EQC 属性改成穷举 24³ 的普通 eunit。 | ✅ |
| **R4-4** | **Erlang 去重**：`succ/1` 只留 `bitcask:prefix_succ/1`（`graphdb:succ/1` 是公开 codec 函数，保留名字改为委托）；graphdb 键只构一次；删 `bitcask_embedder_openai` 的旧 API（`embed/1,3`、`dim/0`，B 档重构后其实已经不能用）与 behaviour 的旧回调。`bitcask_embedder_anthropic` 没删（公开 API），README 加了 ⚠️：Anthropic 没有公开 embedding 端点。 | ✅ |
| **R4-5** | 过时注释（模块头 / stream / app）、`open/2` 多余的 `application:load`、test 里 8 条编译告警。 | ✅ |
| **R4-6** | 回归：全量 eunit **279/279** 连跑 2 遍，dialyzer 0，xref 干净，NIF 零警告。 | ✅ |
| **R4-7** | **6.7.0 发版检查**：6.6.1 → **6.7.0**（最低 OTP 27、NIF 错误形态变化、删公开函数，按语义化版本升 minor）。全量连跑时抓到两处偶发：① `graphdb:expand_grouped` 失败清理有真 bug——`kill_workers` kill 完直接 `demonitor(flush)`，已经交了结果的片 worker 的 `{Ref, Idx, Lists}` 会留在调用方信箱；改成等每个 worker 的 DOWN（同一发送者信号有序）再清 `{Ref,_,_}`。单独跑 15 遍复现不出，只在整模块有负载时出现，没法做确定性反向验证。② `scatter_retries_segment_of_dead_worker_test_` 是测试 bug：连 kill 20 次超过池的重启强度 `{one_for_one, 5, 10}`，整池被 supervisor 关掉；压到 4 轮（旧实现下仍 3/3 失败）。修后全量连跑 3 遍 279/279，`prod` 编译零警告，dialyzer 0，xref 干净。 | ✅ |

---

## M15 — llama.cpp 升级 b10859 → b11434（6.7.1）

> submodule `ca86fb2` → `5e03bdd`（tag `b11434`，约 575 个上游提交），ggml 0.23 → 0.26。
> 本地嵌入后端（opt-in）的依赖刷新，不涉及 libbitcask，核心 `bitcask_cpp.so` 不变。流程照 M13。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M15-1** | 影响面盘点：`nif_llama.cpp` 用到的 51 个 `llama_*` / `ggml_*` 符号与全部 `LLAMA_*` / `GGML_*` 常量逐个在 b11434 头文件里核对，全在位、无 deprecated；CMake 注入的 `GGML_*` 选项仍被上游识别。**NIF 零改动**。 | ✅ |
| **M15-2** | 子模块原本未初始化（只有 gitlink），先 `update --init --depth 1`，再浅拉 tag `b11434` 并 checkout；`.gitmodules` 的 `branch`、`CMakeLists.txt` 注释、`doc/local-embedding-zh/en.md` 钉版行随动。 | ✅ |
| **M15-3** | `BITCASK_WITH_LLAMA=1 rebar3 compile` 全量通过，NIF 无新告警：Vulkan AUTO 打开（glslc + Vulkan 1.4.309）、CUDA AUTO 关（无 Toolkit）、14 个 CPU 变体 + `libggml-vulkan.so` + `bitcask_llama.so` 落 `priv/`。 | ✅ |
| **M15-4** | 运行期：`BITCASK_TEST_GGUF=…/Qwen3-Embedding-0.6B-Q8_0.gguf` 下 `bitcask_llama_tests` **25/25**（三档全跑）。同机对比 M13 记录：短查询 33–35 → 22 ms，约 280 token 文档 890 → 720 ms（n_ctx=512，7 次取中位数）；测试用的近义/无关自检差值 0.590，与升级前一致。 | ✅ |
| **M15-5** | 回归：`BITCASK_WITH_LLAMA=1` + 模型下全量 eunit **292/292**。⚠️ 照 M13-5：之后不带 `BITCASK_WITH_LLAMA=1` 跑 rebar3 会把 cmake 缓存配回 llama 关，属设计行为。 | ✅ |

---

## Q1 — 结构化查询 DSL + libbitcask 6.6.1 适配（6.7.1）

> 起因：要「类似 mnesia 的查询语句」。值要经过分词，match spec / QLC 套不上，改做 DSL。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **Q1-1** | `bitcask:decode_meta/1`（NIF `cask_decode_meta`，与 `encode_meta` 对称：null → `undefined`，坏 blob → `badarg`）。 | ✅ |
| **Q1-2** | `bitcask_query:q/2`：`key`（eq/prefix/range）+ `text`（match/phrase/fields/near/fuzzy/wildcard）+ `where`（8 种操作符 + and/or 嵌套）+ `limit` / `select`；查询不合法 → `{error, {bad_query, _}}`。规划：有 text 走 `search_*`，只有 key 走 `range`，都没有走全表 `range`，`no_index` 回落 `fold`。`where` 的 BEAM 侧求值与 `meta_filter.hpp` 逐条对齐（类型不同不相等、缺失字段按 null、无 meta 过不了任何条件）。 | ✅ |
| **Q1-3** | 上游反馈 `~/workspace/libbitcask/feedbacks/2026-10-06-meta-filter-query-gaps.md`，5 条（2 条结果错、不报错，都实际复现）。⚠️ 坑：同分时 K=5 返回 d5..d1，K=1000 时 d1 排最后——「翻倍 K 后只处理新增部分」会漏结果（实测查出 0 条），改成按 key 缓存、每轮从头组装。 | ✅ |
| **Q1-4** | 文档：meta filter 一节按 NIF 实测行为重写（`Key` 只收 binary、`children` 只收 map、8 种操作符、求值语义）；5 处示例里的 `field =>` 改为 `key =>`（原写法照抄会 `badarg`）。 | ✅ |
| **Q1-5** | 子模块 libbitcask 6.6.0 → **6.6.1**（上游收下全部 5 条）。NIF：phrase/fields/near/fuzzy/wildcard 多注册一个带末位 Filter 的 arity；range 收 `{want_meta, true}`（条目变 5 元组，门面转成 `#{text, meta}`）和 `{filter, F}`。上游 `RangeOptions::filter` 是借用指针，所以 filter 由资源句柄持有，析构时先放迭代器。查询层删掉绕开上游问题的补丁，五种检索都下推 `where`，扫描路径不再逐行 `get`。测试 +13（含同分前缀稳定、filter 补满 K 两条上游回归）。全量 eunit **292/292**，xref / dialyzer 干净。 | ✅ |
| **Q1-7** | **分页** `page/2,1`：执行层改成「从游标往后取 Need 条」，`q/2` 与 `page` 共用；每页多取 1 条判断下一页（整除时最后一页满 + `done`，不多出空页）。游标两种：range 驱动 = 下一页起始 key；全文 = 已消费引擎命中数（靠 6.6.1 同分前缀稳定，不重不漏）；向量 / 混合 / `search_fields` 没有前缀关系，改成每次从头取、按已返回 key 去重（不重复，可能漏，文档写明）。`no_index` 的 fold 回落改为收齐后按 key 排序，结果顺序与 range 路径一致、也能分页。行内部始终带 key，`select` 最后裁剪（否则 `select => [text]` 时游标拿不到 key）。 | ✅ |
| **Q1-8** | **向量 / 混合进 DSL**：`vector => VecBin \| {text, Bin}` + `ef`；只给 vector → `search_vector`，与 `{match,_}` 同给 → `search_hybrid`；其它全文类型 + vector → `{bad_query, {hybrid_needs_match, _}}`；`ef` 只对纯向量检索有效。`{text, Bin}` 在 `start` 里 embed 一次存进 plan，翻页 / K 翻倍都不再调 embedder（计数 provider 断言）。测试 +6（range / 全文分页、向量排序与过滤、向量分页去重、混合与直调一致、embed 一次）。 | ✅ |
| **Q1-9** | **二级索引**（初版写入是非原子的三步，Q1-10 改为同批）`bitcask_query_index`：键 `<<0,"bitcask_query:ix:",Len:16,Field,EncVal,PK>>`、定义 `<<0,"bitcask_query:def:",State,Field>>`，值都是空 binary（状态写在 key 里，不让 analyzer 去切 term_to_binary）。EncVal 保序、自定界：bool / int（翻符号位）/ float（IEEE 保序变换，-0.0 归一）/ binary（0 → 0,255 转义，0,0 结尾）；类型间不相交，与 MetaFilter「同类型才相等 / 才比较」一致。规划：无 key/text/vector、顶层 AND 里有 ready 字段上的 eq / in / 比较 / exists → 选一个转 range；`{F,eq,undefined}`、`neq`、多支 `or` 不走。结果按 (值, 主键) 升序，游标 = 下一个索引键。⚠️ 原子批写不进带 meta 的文档（上游反馈 `feedbacks/2026-10-06-atomic-batch-doc-meta.md`）→ 写：bitcask_txn 锁 key，加新项 → 写文档 → 删旧项（崩溃最坏多过期项）；读：回表核对「当前值编码 == 索引项」再判整个 where（过期项不产出行也不重复）。实测空 text 索引项不影响 BM25 打分。全表 range / fold 跳过保留前缀（顺带把事务幂等标记也挡在用户结果外）。测试 +10：编码保序（极值、-0.0、含 0 字节、前缀）、23 组 where 走索引 ≡ `index => none`、顺序 + 分页、维护（改值 / 去 meta / 删除 / drop 后零残留）、绕过写入的过期项、回填跨分块 + 幂等 + KV 模式、16 进程并发改同 key 最终恰好一项。⚠️ 坑：测试里以为 `gte` 会回落全表，其实也走索引——「绕过写入后新值查不到」对所有走索引的条件都成立，文档写明。 | ✅ |
| **Q1-10** | **libbitcask 6.6.1 → 6.6.2 适配**（上游收下 `feedbacks/2026-10-06-atomic-batch-doc-meta.md`：`BatchOp` / `TxnOp` 加 `kPutDoc`）。NIF：`put_batch_atomic` / `txn_commit` 的 `{put, K, V}` 里 V 是 map 时解析成 `DocInput`（槽位 unique_ptr 持有，地址稳定，向量缓冲随槽）走 kPutDoc。Erlang：批 / 事务 / `bitcask_txn:write/3` 收 doc map；自动 embed 抽成 `fill_vectors/3`（put_docs 与批共用，按位置配对——顺带修掉 put_docs 同 key 多次、文本不同时共用一个向量）；非真列表原样交给 NIF 报 badarg（`batch_bad_shape_test_` 抓到的）。索引维护改为一个 bitcask_txn 事务（`lock_key` + 读旧 meta + 文档与新旧索引项同一提交批，`no_sync` 与 put 同持久性），崩溃不再留过期项；读校验保留，只为挡绕过写入。实测：KV 模式批里 doc map 只留 text（与 put 一致）；维度错整批零副作用。测试 +4。 | ✅ |
| **Q1-6** | **6.7.1 发版**：C API 纯加法、盘上格式不变、对既有调用方唯一可见变化是同分命中的先后顺序 → patch。 | ✅ |

---

## M16 — libbitcask 升级 6.6.2 → 6.7.0（6.7.2）

> submodule `97fdc43` → `b8cc3bf`（tag `6.7.0`）。上游 MINOR，但只动 C API：新增 `bitcask_shutdown` +
> `BITCASK_ERR_BUSY = 15`（纯加法），4 个 C API 内部助手不再泄进动态符号表；C++ 层只加两个内部函数
> （`KeyDirRegistry::stop_index_pool_if_idle`、`search::release_search_arena`）。`SOVERSION` 保持 6，
> 盘上格式不动。本仓库 `vsn` 6.7.1 → **6.7.2**（主版本保持 6.7）。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M16-1** | 影响面核对：`git diff 6.6.2 6.7.0 -- include/ src/` 只有上述两个新增函数；NIF 不 include `c_api/bitcask_kv.h`、不用 `BITCASK_ERR_*`、不用 `TbbLifetime` / `tbb::finalize`，`on_unload` 只删 PrivData → 编译层面零改动。 | ✅ |
| **M16-2** | submodule fetch tag → checkout `6.7.0` → **先** `git add third_party/libbitcask` 暂存 gitlink（防 rebar pre_hook 回卷）→ `rm -rf _build/cmake priv/bitcask_cpp.so` 全新构建；构建后 `describe --tags` 复核仍为 `6.7.0`。 | ✅ |
| **M16-3** | 回归：全新 configure 构建 `bitcask_cpp` 通过；`rebar3 eunit` **311/311**；`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M16-5** | **NIF `on_unload` 接上拆线程**：`delete PrivData`（~IndexPool join，原有）后补 `release_search_arena` + `tbb::finalize(attach, nothrow)`，失败静默。不调 `bitcask_shutdown`：它看的是 C API 自己的 `c_api_registry()`，不是 PrivData 里的。实测（peer 外的手工脚本，8 vCPU）：轻负载 272 → 281 → 卸载回 272，**改动前也一样**（这 9 个是索引池线程）；短语检索候选 3000 + 重开库后 272 → 288 → 卸载 **279**，剩 7 个 TBB worker——dirty 调度线程跑过 TBB 并行段，finalize 失败，符合上游 §8.3 的限制。⚠️ Linux 上卸载后 `bitcask_cpp.so` 仍在 `/proc/self/maps`：导出表里有 1 个 GNU_UNIQUE 符号（libstdc++ `_Sp_make_shared_tag::_S_ti()::__tag`），glibc 因此标 NODELETE，`dlclose` 从来不卸。新增 `bitcask_nif_unload_tests`（peer 节点 purge → 重载，断言线程数回基线 + 重载可用）；全量 eunit **313/313**。 | ✅ |
| **M16-4** | 文档：CHANGELOG / README / ROADMAP（中英）、`CMakeLists.txt` 版本注释（顺带把停在 6.6.0 的头注释改到 6.7.0）、`bitcask.app.src` 的 `vsn`。无 Erlang API 变更，`api-zh/en.md` 不动。 | ✅ |

---

## M17 — libbitcask 升级 6.7.0 → 6.7.1（6.7.3）

> submodule `b8cc3bf` → `086fa90`（tag `6.7.1`）。上游 PATCH，纯缺陷修复：C API 零改动（无新符号、
> 无结构体变化）；C++ 层只动 `Cask::close()` 内部次序（`drain_retired_files()` 挪到 `read_files_.clear()`
> 之后——Windows 上 `DeleteFileW` 对仍被 mmap 的退休文件必败）并加一条滞留错误日志。`SOVERSION` 保持 6，
> 盘上格式不动。本仓库 `vsn` 6.7.2 → **6.7.3**。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M17-1** | 影响面核对：`git diff 6.7.0 6.7.1 --name-only` 里 `include/` / `c_api/` 零文件，`src/` 只有 `cask/cask.cpp` 一处（close 内部排水次序 + log_error）→ 编译层面零改动。 | ✅ |
| **M17-2** | submodule fetch tag → checkout `6.7.1` → **先** `git add third_party/libbitcask` 暂存 gitlink（防 rebar pre_hook 回卷）→ `rm -rf _build/cmake priv/bitcask_cpp.so` 全新构建；构建后 `describe --tags` 复核仍为 `6.7.1`。 | ✅ |
| **M17-3** | 回归：全新 configure 构建 `bitcask_cpp` 通过；`rebar3 as prod compile`（warnings_as_errors）零警告；`rebar3 eunit` **313/313**（首轮整套负载下 `nif_commit_notify` 偶发 1 例，单独 3/3 + 整套复跑 313/313，属 R4-7 记录过的负载时序偶发，与上游本次改动无关——close 排水不触及提交令牌路径）；`rebar3 do xref, dialyzer` 干净；escript 冒烟压上游改动点（索引模式 open → put/search → 目录级 merge → **close** → 重开数据/检索完好），`application:get_key(vsn)` = 6.7.3。 | ✅ |
| **M17-4** | 文档：CHANGELOG / README / ROADMAP（中英）、`CMakeLists.txt` 版本注释、`bitcask.app.src` 的 `vsn`。无 Erlang API 变更，`api-zh/en.md` 不动。 | ✅ |

---

## M18 — libbitcask 升级 7.0.3 → 8.0.0（8.0.0）

> submodule `ce7ce13` → `eade59e`（tag `8.0.0`）。上游 MAJOR（S46 原子批条件写，本仓库
> 的下游反馈 `libbitcask/feedbacks/2026-11-17-conditional-atomic-batch.md` 促成）：C API
> 纯加法；C++ 头面 `BatchOp` / `TxnOp` 追加 `expect` / `expect_ord`、新 op 型 `kCheck`、
> `put_batch_atomic` / `TxnCask::commit` 追加可空出参 `BatchOutcome*`——源码兼容、
> C++ ABI 变化（`SOVERSION` 7→8）；盘上格式零改动。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M18-1** | 影响面核对：`git diff ce7ce13 eade59e -- include/` 只有上述追加；NIF 的 `BatchOp` / `TxnOp` 聚合初始化只用前 4 个成员 → 不改 NIF 也能编译通过（先验证过一次）。 | ✅ |
| **M18-2** | submodule 从本机 libbitcask 仓库 fetch → checkout `eade59e`；rebar 的 pre_hook 只初始化空检出，不回卷（未 `git add` gitlink）。 | ✅ |
| **M18-3** | NIF 接入条件写：批 op 解析认 `{put,K,V,Cond}`（V 可为 doc map）/ `{remove,K,Cond}` / `{check,K,Cond}`，`Cond :: absent \| {ord,N}`，形态不认 badarg；`BatchOutcome` → `{error, {conflict, OpIndex}}`（从 1 起）；新 NIF `cask_get_ord/2`、`cask_put_batch_atomic/3`（`[return_ords]` → `{ok, [Ord]}`）；`cask_txn_commit` 透传条件；`kConditionFailed` 兜底 `{error, condition_failed}`。 | ✅ |
| **M18-4** | 门面：`bitcask:get_with_ord/2`、`put_batch_atomic/3`；`fill_batch_vectors` 认带条件的 4 元写 op（doc map 自动 embed 不漏）。`bitcask_txn:read_guarded/3`：读时登记版本（首次从引擎读到才登记），提交时写过的 key 把条件挂在 op 上、只读过的变 `{check, K, Cond}`；冲突 → `{?RESTART, {conflict, _}}`，与死锁同一重跑路径与预算。 | ✅ |
| **M18-5** | 测试 `bitcask_cond_batch_tests` 10 例：get_with_ord、{ord,N} / absent / remove 带条件、check 只校验、批内同 key 对照批前、return_ords 链式、txn_commit 透传、badarg 形态、8 进程 CAS 自增精确、read_guarded 冲突重跑 / 只读守卫变 check / 普通 read 不守卫、直通 CAS 与守卫事务混合自增精确。 | ✅ |
| **M18-6** | 文档：CHANGELOG / ROADMAP（中英）`[Unreleased]`、README（中英）原子批与事务段 + API 表、`doc/api-zh/en.md` 前置条件小节、`doc/txn-layer-design-zh.md` §4.8 版本守卫、`CMakeLists.txt` 版本注释。`bitcask.app.src` 的 `vsn` 7.0.3 → **8.0.0**（2026-11-18 用户定）。 | ✅ |

---

## C0 — Cypher 查询层拆为独立应用（未发版）

背景：bitcask 本身是接口查询（`bitcask:*`、`graphdb:*`、`bitcask_query` 结构化 DSL）的库；Cypher 层（语言前端、语义、规划、执行、
时间时区等）越做越重，拆到同一仓库里的独立 OTP 应用 `apps/bitcask_cypher/`，只依赖核心的公开接口。原 Q2～Q8、G15、G16 的明细
随之搬到 `apps/bitcask_cypher/TASK.md`；那几项里落在图层的部分（统一数据模型 `graphdb_model`、标签索引、属性索引、关系 rank 高水位）
留在核心。

| 编号 | 任务 | 状态 |
|---|---|---|
| **C0-1** | 搬文件：Cypher 的源码、测试、TCK 运行器、基准、文档、示例搬到 `apps/bitcask_cypher/`；`bitcask_exec` / `bitcask_expr` / `bitcask_plan` / `bitcask_temporal` / `bitcask_tz` / `bitcask_ieee` 改名为 `bitcask_cypher_*`；新增 `bitcask_cypher.app.src`（依赖 kernel、stdlib、bitcask）与 `bitcask_cypher_app`（启动时注册值编解码）。rebar3 缺省同时识别根目录与 `apps/*`，NIF / CMake 不动。 | ✅ |
| **C0-2** | 断开核心对 Cypher 的唯一依赖：`graphdb_model` 原先直接调时间 / IEEE 模块存取扩展值，改为编解码挂点 `register_value_codec/1`（回调 `is_value` / `type_tag` / `to_text` / `from_text`）；`bitcask_cypher_values` 实现它（应用启动与各入口第一次调用时注册，幂等）。没注册时写这类值报 `unsupported_property_type`、读出存储文本。回归 `graphdb_model_tests:value_codec_test`。 | ✅ |
| **C0-3** | 配置项 `cypher_import_dir` / `cypher_max_write_vertices` / `tz_dir` / `tz_backzone` 改到 `bitcask_cypher` 应用名下（写进其 `.app.src` 的 env 缺省值）。 | ✅ |
| **C0-4** | 文档与日志：根 README / ROADMAP / examples / 图层设计稿里的 Cypher 改为指向新应用；CHANGELOG 未发版条目按核心 / Cypher 拆开；新应用有自己的 README、TASK、CHANGELOG。 | ✅ |

验证：两个应用一起 eunit 623/623（连跑 2 遍），TCK 3880/3880（`escript apps/bitcask_cypher/test/tck/tck.escript`），`rebar3 as prod compile`、xref、dialyzer 干净。

---

## C1 — 核心也移进 apps/：umbrella 结构（未发版）

仓库改成 rebar3 umbrella：`apps/bitcask`（核心）+ `apps/bitcask_cypher`（查询层）；根目录只留项目级配置与文档。

| 编号 | 任务 | 状态 |
|---|---|---|
| **C1-1** | 搬核心：`src/`、`include/`、`priv/`、`test/`、`cpp/`、`CMakeLists.txt`、`cmake/`、`scripts/`、`examples/` 搬到 `apps/bitcask/`（普通 mv，未动 git 索引）。CMake 里的路径都相对 `${CMAKE_SOURCE_DIR}`，不用改。 | ✅ |
| **C1-2** | 构建配置拆开：`apps/bitcask/rebar.config` 放编译选项、`minimum_otp_vsn` 与 C++ NIF 的 hooks（下游 git_subdir 依赖时 rebar3 读的就是它）；根目录 `rebar.config` 只留项目级的（测试依赖、dialyzer、xref）。hooks 改成在 `apps/bitcask` 里跑：子模块用 `git rev-parse --show-toplevel` / `--show-prefix` 找仓库与路径（下游 git_subdir 时 rebar3 克隆整个仓库带 `.git`，实验确认）；CMake 构建目录是 `$REBAR_ROOT_DIR/_build/cmake`（仓库里仍是原来那个；当依赖时在下游项目的 `_build/cmake`）；缓存的源目录与当前不符时丢掉缓存重新配置（这次搬迁 44 s 重建，ccache 命中）。 | ✅ |
| **C1-3** | 子模块：13.1.0 提交时保留了 `apps/bitcask/third_party` → `../../third_party` 的符号链接、子模块仍注册在根目录。hook 已兼容（C1-5），所以不挪也能用；要挪的话提交时 `git rm` 链接、`git mv third_party/libbitcask apps/bitcask/third_party/libbitcask`（llama.cpp 同）。 | ✅（可选） |
| **C1-5** | 修 hook（13.1.0 的 git_subdir 下游构建失败）：子模块路径按 `third_party/<名>` 的物理位置（`pwd -P`）算；rebar3 的 git_subdir 是只含 `apps/bitcask` 的 sparse checkout，符号链接悬空时先把 `/third_party/` 加进 `info/sparse-checkout` 再 `read-tree`。用临时仓库按 litegate 的写法从零构建验证（2 分 38 秒，子模块、NIF、应用都过）。随 13.1.1 发出（M29），下游用这个 tag 及之后的。 | ✅ |
| **C1-4** | 路径修正：测试 `-include("bitcask.hrl")` 改 `-include_lib("bitcask/include/bitcask.hrl")`；`bitcask_schema_tests` 的 `priv/…`、`test/…` 改成 `code:lib_dir(bitcask)` 下的路径；示例脚本找 ebin 的相对路径上溯三层；`.gitignore`、CI（`cmake -S apps/bitcask`、PLT 缓存键带 `apps/*/rebar.config`）、README（新增「目录结构与作为依赖使用」）、`doc/` 与 ROADMAP 里的源码路径加 `apps/bitcask/` 前缀（TASK / CHANGELOG 是历史记录，不改）。 | ✅ |

下游（`beamai_muse`、`bosun`、`litegate` 现在都是 `{bitcask, {git, Url, {tag, "12.0.1"}}}`）升到这之后的版本时改成
`{bitcask, {git_subdir, Url, {tag, …}, "apps/bitcask"}}`。

验证：两个应用一起 eunit 628/628（连跑 2 遍），TCK 3880/3880，`rebar3 as prod compile`、xref、dialyzer 干净，示例脚本能跑。下游的 git_subdir
端到端构建要等提交、打 tag 之后才能验（机制已用临时仓库实验确认）。

---

## M37 — libbitcask 升级 15.0.0 → 15.1.0（16.1.0）

> submodule `810b9c2` → `a4bffbf`（tag `15.1.0`，上游 S85 + S84）。上游 MINOR：C ABI 零增删改、C++ ABI 兼容（`SOVERSION`
> 保持 15），盘上格式不变；NIF 无需源码改动，重编即生效。

| 步骤 | 内容 | 状态 |
|---|---|---|
| **M37-1** | fetch tag → checkout `a4bffbf`（`15.1.0`）→ **先** `git add third_party/libbitcask` 暂存 gitlink（防 rebar pre_hook 回卷）；上游嵌套子模块无变化（icu 照旧不初始化）。 | ✅ |
| **M37-2** | 影响面核对：上游新增的两个 C++ 入口不导出、本库未用；S85 是 Cask 写 / merge 锁发布与陈旧锁回收行为修复，S84 只改高亮片段内容；Erlang 门面与 NIF 零源码变更。 | ✅ |
| **M37-3** | 回归：`cmake --build _build/cmake --target clean` 后 `rebar3 compile`；构建后 `describe --tags` 复核仍为 `15.1.0`；全量 `rebar3 eunit` **782/782**；`rebar3 as prod compile`、`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M37-4** | 发版记录（2026-12-15 用户定版本 **16.1.0**）：`vsn` 16.0.0 → 16.1.0（`bitcask`、`bitcask_cypher`、`bitcask_sag`、`bitcask_vector` 四个应用同版）；CHANGELOG（根与三个无改动应用，中英）；ROADMAP（中英）；README（中 tag / 英路线图索引与版本列表）；`doc/api-{zh,en}.md` 高亮片段口径；`apps/bitcask/CMakeLists.txt` 版本注释。 | ✅ |

---

## M39 — libbitcask 升级 15.1.1 → 15.1.2（16.1.2）

> submodule `dd21486` → `99ef3d1`（tag `15.1.2`，上游 S87）。上游 PATCH：C ABI 零增删改、C++ ABI 兼容（`SOVERSION` 保持 15）、
> 盘上格式不变；库内短暂打开的读路径统一原子带 `CLOEXEC`。本库 NIF / Erlang 门面无需源码改动。

| 编号 | 任务 | 状态 |
|---|---|---|
| **M39-1** | fetch tag → checkout `99ef3d1`（`15.1.2`）→ **先** `git add third_party/libbitcask` 暂存 gitlink（防 rebar pre_hook 回卷）；上游嵌套子模块无变化（icu 照旧不初始化）。 | ✅ |
| **M39-2** | 影响面核对：上游只改 `read_meta` / 同义词表 / jieba 词典探测 / `read_file_bytes` / `SearchCheckpoint::open` 的读打开与守门、测试；Windows 同义词路径附带改 UTF-8；本库 Erlang 门面与 NIF 零源码变更。 | ✅ |
| **M39-3** | 回归：`cmake --build _build/cmake --target clean` 后 `rebar3 compile`；全量 `rebar3 eunit` **782/782**；`rebar3 as prod compile`、`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M39-4** | 发版记录（2026-12-16 用户定版本 **16.1.2**）：`vsn` 16.1.1 → 16.1.2（`bitcask`、`bitcask_cypher`、`bitcask_sag`、`bitcask_vector` 四个应用同版）；CHANGELOG（根与三个无改动应用，中英）；ROADMAP（中英）；README（中 tag / 英路线图索引与版本列表）；`apps/bitcask/CMakeLists.txt` 版本注释。 | ✅ |

---

## M38 — libbitcask 升级 15.1.0 → 15.1.1（16.1.1）

> submodule `a4bffbf` → `dd21486`（tag `15.1.1`，上游 S86）。上游 PATCH：C ABI 零增删改、C++ ABI 兼容（`SOVERSION` 保持 15）、
> 盘上格式不变；统一检索入口边界 `k` 口径（`k = 0` 回空、`k` 极大不报错、`_ex` 分页 `k + offset` 饱和）。本库 NIF 的
> `get_topk` 一直把 `k <= 0` 回落成默认 `10`、把超大 `k` 夹到 `1_000_000`，Erlang API 不受上游旧边界影响。

| 编号 | 任务 | 状态 |
|---|---|---|
| **M38-1** | fetch tag → checkout `dd21486`（`15.1.1`）→ **先** `git add third_party/libbitcask` 暂存 gitlink（防 rebar pre_hook 回卷）；上游嵌套子模块无变化（icu 照旧不初始化）。 | ✅ |
| **M38-2** | 影响面核对：上游只改检索边界行为与回归测试；本库 Erlang 门面经 `get_topk` 已把 `k <= 0` 回落、超大 `k` 夹顶，NIF / Erlang API 零源码变更。 | ✅ |
| **M38-3** | 回归：`cmake --build _build/cmake --target clean` 后 `rebar3 compile`；全量 `rebar3 eunit` **782/782**；`rebar3 as prod compile`、`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M38-4** | 发版记录（2026-12-16 用户定版本 **16.1.1**）：`vsn` 16.1.0 → 16.1.1（`bitcask`、`bitcask_cypher`、`bitcask_sag`、`bitcask_vector` 四个应用同版）；CHANGELOG（根与三个无改动应用，中英）；ROADMAP（中英）；README（中 tag / 英路线图索引与版本列表）；`apps/bitcask/CMakeLists.txt` 版本注释。 | ✅ |

---

## C3 — 向量生成拆为独立应用 bitcask_vector + llama.cpp v1.0.0 → v1.1.1（16.0.0）

背景（仓主 2026-12-13 定）：升级到最新的 libbitcask；vector 部分剥离到独立项目，内置的 llama.cpp 跟随这个项目并升到最新版本。

**分界**：「vector 部分」= **向量生成**（embedding provider、embedder 进程 / 池、本地 llama.cpp NIF 与子模块）。向量**存储与检索**
（libbitcask 的 HNSW / IVF-RaBitQ / DiskANN 引擎、`{vector_dim, N}` 等打开选项、`search_vector` / `vector_rank` / `search_hybrid`、
`bitcask_query` 的 `vector`、Cypher 的 `embedding` 属性与 `<=>`）是引擎能力，操作的是核心 NIF 的 cask 资源（另一个 .so 拿不到），
`bitcask_cypher` / `graphdb_model` 也在用，留在核心。形态照 C0 / C2 的先例做成同仓库的独立 OTP 应用 `apps/bitcask_vector/`
（自带 rebar.config、CMake 工程、子模块、文档），要挪成单独的仓库只是搬目录 + 改依赖。

**libbitcask**：已是上游最新——`git ls-remote` 上游 `main` = tag `15.0.0` = `810b9c2`，本仓库子模块就钉在它（M33）。本轮不动。

| 编号 | 任务 | 状态 |
|---|---|---|
| **C3-1** | 新应用 `apps/bitcask_vector/`：`bitcask_vector.app.src`（依赖 kernel、stdlib、bitcask；env `embedder`）、`bitcask_vector_app`、`bitcask_vector_sup`（env 配的 embedder 进程 / 池，env 未配时退回读旧位置 `{bitcask, [{embedder, _}]}` 并打 warning）；搬入 `bitcask_embedder_{openai,anthropic,llama,server,pool,proxy,util}`、`bitcask_llama_nifs`（模块名不变；NIF 改从 `priv_dir(bitcask_vector)` 加载）、`cpp/llama/`、`scripts/detect-llama-backends.sh`、`doc/local-embedding-{zh,en}.md`。 | ✅ |
| **C3-2** | 核心断开：`bitcask_embedder` 留作**契约**（behaviour + 上下文 + 分派），`new/2` 的 `openai` / `anthropic` 改为运行期按模块名解析（`code:ensure_loaded`），解析不到 → `{error, {provider_unavailable, Provider, Module}}`、形状不对 → `{error, {bad_provider, _}}`；`bitcask_sup` 去掉 embedder child、`bitcask.app.src` 去掉 env `embedder`；`bitcask_embedder_proxy:init/1` 先 `ensure_all_started(bitcask_vector)`（起不来 → `{error, {bitcask_vector_app_start_failed, _}}`），保住「配了模型却起不来要当场报」。`bitcask:open/2` 的 `{embedder, _}` 三种写法与自动 embed 行为不变。 | ✅ |
| **C3-3** | 构建：核心 rebar.config 去掉 llama 的两个 hook 与 `BITCASK_WITH_LLAMA` 配置项（旧缓存里是 ON 时 `-U` 重配一次），核心 CMake 去掉 llama 一节；`bitcask_vector` 自带 CMake 工程（构建树 `_build/cmake-vector`，同一个开关 `BITCASK_WITH_LLAMA=1`，新增环境变量 `BITCASK_LLAMA_CUDA` / `BITCASK_LLAMA_VULKAN` 透传）；子模块在 `apps/bitcask_vector/third_party/llama.cpp`（2026-12-14 已 `git mv`，见 C3 落地记录）。`.gitignore`、`Makefile distclean`、示例 escript（加 `bitcask_vector` 的 ebin）随之改。 | ✅ |
| **C3-4** | llama.cpp v1.0.0 → **v1.1.1**（`1579b02`）：NIF 前向改 `llama_batch_ext` + `llama_process`（旧批接口上游已 DEPRECATED），去掉废弃的 `LLAMA_CURL`、显式 `LLAMA_CONNECT=OFF`。明细见 `apps/bitcask_vector/TASK.md` L1。 | ✅ |
| **C3-5** | 测试：`bitcask_embedder_server_tests` / `_util_tests` / `bitcask_llama_tests` 搬到新应用；app env 那组改测 `bitcask_vector` / `bitcask_vector_sup`，新增「旧 env 位置仍起」「按名字 open 会拉起 bitcask_vector」两例，「配错要当场报」改为断言 `bitcask_vector_app_start_failed`；put_docs 的 embed_batch 两例留在核心（新文件 `bitcask_embed_batch_tests`，并加 provider 解析三例）；真实端点手动用例挪到 `bitcask_vector_live_tests`。 | ✅ |
| **C3-6** | 文档：新应用 README / CHANGELOG（中英）/ TASK；根 README（中英）、CHANGELOG（中英）`[Unreleased]`、ROADMAP（中英）、`doc/api-{zh,en}.md` 的 embedder 一节、`doc/capabilities-zh.md`、`doc/USAGE.md`、示例 README 指到新位置。 | ✅ |
| **C3-7** | 发版记录（2026-12-14 用户定版本 **16.0.0**）：`vsn` 15.2.0 → 16.0.0（`bitcask`、`bitcask_cypher`、`bitcask_sag`、`bitcask_vector` 四个应用同版）；CHANGELOG（根、`bitcask_vector`、`bitcask_cypher`、`bitcask_sag`，中英）`[Unreleased]` → `[16.0.0] — 2026-12-14`（后两个记「本应用无变化」）；ROADMAP（中英）「未发版」→ 16.0.0；README（中英）安装示例加 `bitcask_vector` 依赖写法、中文版 tag 16.0.0，README_EN 版本列表与路线图索引；本地嵌入文档的拆分说明标 16.0.0。 | ✅ |

### C3 落地记录

- 验证（2026-12-13，.13）：全量 `rebar3 eunit` **782/782**（拆分前 777；+3 provider 解析、+2 app env，put_docs 两例挪到核心）；
  `BITCASK_WITH_LLAMA=1` 构建 llama.cpp v1.1.1（14 个 CPU 变体 + Vulkan，CUDA 无 Toolkit 按 AUTO 跳过；NIF 零告警）后
  `BITCASK_TEST_GGUF=…/Qwen3-Embedding-0.6B-Q8_0.gguf rebar3 eunit --module=bitcask_llama_tests` **25/25**（含近义句语义自检，新批接口出的向量对）；
  `rebar3 as prod compile`、`rebar3 do xref, dialyzer` 干净；`BITCASK_WITH_LLAMA=1 rebar3 compile` 稳态不重配、只做空构建。
- 第一次全量 eunit 与 llama 全量编译并行跑时 `bitcask_cypher_write_tests:write_vertex_cap_test` 超时（锁等待，满核负载），空载重跑通过，与本轮改动无关。
- 子模块挪位：2026-12-14 已 `git mv third_party/llama.cpp apps/bitcask_vector/third_party/llama.cpp` 并 checkout v1.1.1（`1579b02`），
  `.gitmodules` 的 `path` / `branch` 随之改，`.gitmodules` 与 gitlink 已暂存；submodule 名字仍是 `third_party/llama.cpp`。版本号 2026-12-14 用户定 **16.0.0**（见 C3-7）。

---

## M36 — bitcask_sag 论文档墙钟预算缺省不限 + 评估用 System One 打分器（15.2.0）

> 接真打分器（本地 Laya，System One 协议）跑 MuSiQue 时发现：论文档继承紧凑档的 `budget_ms => 20000`，真打分器第一轮 100 次判定就要 30 秒左右，
> 每问都在第一轮后被截断（`trace.cut`），论文档实际只剩「BM25 + 判一轮重排」。论文没有时间预算。

| 步骤 | 内容 | 状态 |
|---|---|---|
| **M36-1** | `paper_defaults/0` 加 `budget_ms => infinity`、`tool_defaults/0` 加 `budget_ms => 60000`（用户定）；紧凑档仍 20000。流水线两处预算比较改用 `over_budget/2`（认 `infinity`）。`budget_ms` 照旧是调用参数。 | ✅ |
| **M36-2** | 测试：`presets_test` 断言三档缺省；`budget_infinity_runs_all_rounds_test`（慢打分器下论文档跑完全部轮次；显式 `budget_ms => 10` 第一轮后截断）。 | ✅ |
| **M36-3** | 文档：`doc/sag-{zh,en}.md` 选项表与 §4.1、CHANGELOG（根与 bitcask_sag，中英）`[Unreleased]`。 | ✅ |
| **M36-4** | 评估用 System One 打分器 `apps/bitcask_sag/test/bitcask_sag_systemone_judge.erl`（不进产物）：请求字段与键序照 oracle 夹具的 Jev 请求（`systemone_request_matches_reference_test`；键序有意义——Laya 按收到的 JSON 键序拼提示，OTP `json:encode` 的排序键序让判断明显变差）；`musique_eval.escript` 加 `--judge s1` / `--s1-*` / `--budget-ms` / `--max-judgments`。本地 Laya 实测（每题 1024 token、不复用前缀；带论文的 10 条上下文就把候选截掉；不带上下文 3 题 SAG2 R@10 44 < BM25 72，每问约 160 s）不适合当论文打分器，用户定暂停，下一步待接云上决策模型。 | ✅ |
| **M36-5** | 发版记录（2026-12-02 用户定版本 **15.2.0**）：`vsn` 15.1.0 → 15.2.0（三个应用同版）；CHANGELOG（根、`bitcask_sag`、`bitcask_cypher`，中英）`[Unreleased]` → `[15.2.0] — 2026-12-02`（`bitcask_cypher` 记「没有变化」）；README（中：依赖示例 tag；英：路线图索引、版本列表）；ROADMAP（中英）「15.2.0 落地」。 | ✅ |

---

## M35 — bitcask_sag 英文口径切词（BM25 初召与论文对齐；15.1.0）

> MuSiQue 上 BM25F 初召 R@10 52.83，比论文（FTS5）54.50 低 1.7。逐项实测（同一后端、只换切词）：jieba 精确 / 搜索模式、拉丁拆分 / 连写都在
> ±0.1；换掉 jieba 停用词表（英文部分 618 个，含 first / name / major / found / one 等实词，查询丢词）为英文虚词短表 +2.0；去重音 +0.3。

| 步骤 | 内容 | 状态 |
|---|---|---|
| **M35-1** | `bitcask_sag_segment`：`stop_words => dict（缺省）| english | none`、`english_stop_words/0`；`fold => true`（入库 / 查询两侧去重音，名字表也折；`with_names` / `without_names` 保留）。指纹只在非缺省时追加 `{stop_words, _}` / `{fold, true}`——缺省指纹与之前逐位相同，已有目录照常打开。 | ✅ |
| **M35-2** | `title_phrases/2`（bitcask / 内存后端）规范化比不上时按去重音折叠比，fold 切词器下名字修复第 2 条照样认标题。 | ✅ |
| **M35-3** | 评估脚本论文口径后端改英文口径（`stop_words => english, fold => true, latin => keep_connected`）。MuSiQue：bm25 R@1/2/5/10 = 28.25 / 37.91 / 47.72 / **55.20**（论文 28.71 / 37.50 / 47.66 / 54.50），AE@10 19.10；sag2 + gold R@5 91.12。 | ✅ |
| **M35-4** | 测试：`bitcask_sag_text_tests` 加 `english_stop_words_test`、`fold_test`、`fingerprint_compat_test`；`bitcask_sag_bitcask_tests` 加 `titles_accent_insensitive_test_`。全量 eunit 774/774、prod、xref、dialyzer 干净。 | ✅ |
| **M35-5** | 文档：`doc/sag-{zh,en}.md` §4.1 / §8 / §9、CHANGELOG（根与 bitcask_sag，中英）`[Unreleased]`。 | ✅ |
| **M35-6** | 发版记录（2026-12-02 用户定版本 **15.1.0**，含 M34 + M35）：`vsn` 15.0.0 → 15.1.0（`bitcask`、`bitcask_cypher`、`bitcask_sag` 同版）；CHANGELOG（根、`bitcask_sag`、`bitcask_cypher`，中英）`[Unreleased]` → `[15.1.0] — 2026-12-02`（`bitcask_cypher` 记「没有变化」）；README（中：依赖示例 tag；英：路线图索引、版本列表）；ROADMAP（中英）「15.1.0 落地」。 | ✅ |

---

## M34 — bitcask_sag `field_scoring` 缺省改 `bm25f`（15.1.0）

| 步骤 | 内容 | 状态 |
|---|---|---|
| **M34-1** | `bitcask_sag_bitcask:field_scoring/1` 缺省 `per_field` → `bm25f`（用户 2026-12-02 定）；`field_scoring_test_` 的逐字段对照改为显式 `per_field`。别的测试没有依赖旧排序，全量 eunit 770/770 不改即过。 | ✅ |
| **M34-2** | 重跑 MuSiQue 评估（论文口径 / 紧凑口径两种后端；读数见 `apps/bitcask_sag/doc/sag-zh.md` §9）。 | ✅ |
| **M34-3** | 文档：`doc/sag-{zh,en}.md` 选项表与 §9、根与 `bitcask_sag` 的 CHANGELOG（中英）`[Unreleased]`。 | ✅ |

---

## M33 — libbitcask 升级 14.0.0 → 15.0.0：BM25F 多字段检索（15.0.0）

> submodule `f1ccb92` → `810b9c2`（tag `15.0.0`，上游 S83，本库在 SAG2 MuSiQue 评估时报的反馈）。上游 MAJOR：C++ ABI 破坏（SOVERSION 15；
> 本库从源码编、静态带入，不受影响），C API 只追加，盘上格式不变。

| 步骤 | 内容 | 状态 |
|---|---|---|
| **M33-1** | submodule checkout `810b9c2`（`15.0.0`）；上游嵌套子模块无变化（icu 照旧不初始化）；`apps/bitcask/CMakeLists.txt` 子模块注释同步。 | ✅ |
| **M33-2** | NIF `cask_search_fields_bm25f(Ref, Query, Fields, K, Filter)`（`nif_cask.cpp`，dirty CPU）：Fields 解析成 `search::FieldWeight`（形态错 ⇒ badarg，取值错由上游回 `kInvalidOption`）；门面 `bitcask:search_fields_bm25f/3,4,5`。 | ✅ |
| **M33-3** | `bitcask_sag` 的 bitcask 后端选项 `field_scoring => per_field（缺省）| bm25f`：自建目录两条字段检索（token / phrase 口径）与 `attach` 都接；打开前校验取值。评估脚本 `musique_eval` / `scale_bench` 的论文口径后端用 `bm25f`。 | ✅ |
| **M33-4** | 测试：`apps/bitcask/test/bitcask_bm25f_tests.erl`（4：两字段手算与 `search_fields` 反序对照、每字段 B、单字段 = `search_text`、`^boost` 倍数与 K 前缀、错误）；`bitcask_sag_bitcask_tests:field_scoring_test_`（per_field / bm25f 反序、must 那一路不受影响、短语口径、错误取值）。 | ✅ |
| **M33-5** | 验证：全量 eunit 770/770、`rebar3 as prod compile`、xref、dialyzer 干净。MuSiQue（`musique_eval.escript`）：bm25 R@10 49.53 → **52.83**、AE@10 13.70 → 16.70；sag2 + gold 打分器 R@5 91.35 → 90.61（判定主导，基本不变）。 | ✅ |
| **M33-6** | 文档：`doc/api-{zh,en}.md`（`search_fields_bm25f`、`search_fields` 补注）、CHANGELOG（中英）`[Unreleased]`、`bitcask_sag` 的 `doc/sag-{zh,en}.md` / CHANGELOG。版本号、README、ROADMAP 留发版时改。 | ✅ |
| **M33-7** | 发版记录（2026-12-02 用户定版本 **15.0.0**，原定的 13.3.0 与 14.0.0 都没发出去、内容并入本版）：`vsn` 14.0.0 → 15.0.0（`bitcask`、`bitcask_cypher`、`bitcask_sag` 同版）；CHANGELOG（中英）把 `[14.0.0]` 与 `[Unreleased]` 合成 `[15.0.0] — 2026-12-02`；README（中：依赖示例 tag；英：路线图索引、版本列表）；ROADMAP（中英）「15.0.0 落地」；`doc/api-{zh,en}.md` 的版本标注；`bitcask_sag` 的 CHANGELOG / TASK；`apps/bitcask/CMakeLists.txt` 的版本注释。 | ✅ |

---

## M32 — libbitcask 升级 13.2.0 → 14.0.0（并入 15.0.0）

> submodule `5d69cf2` → `f1ccb92`（tag `14.0.0`，上游 S82 + S75-3）。上游 MAJOR：C++ ABI 破坏（SOVERSION 14；本库从源码编、静态带入，
> 不受影响），C API 只追加，盘上格式不变。

| 步骤 | 内容 | 状态 |
|---|---|---|
| **M32-1** | submodule checkout `f1ccb92`（`14.0.0`）；上游嵌套子模块无变化；`apps/bitcask/CMakeLists.txt` 子模块注释同步。 | ✅ |
| **M32-2** | 上游 S82（本库 C2 时报的反馈）：布尔 / 短语 / 近邻 / 模糊 / 通配检索改用全局 N / avgdl / df 打分，封口前各分片 building 段的分可比了。本库不用改代码；`bitcask.erl` 的 `search_bool` 注释、CHANGELOG（中英）里 C2 那条的 ⚠️、`bitcask_sag` 的 TASK 与 `doc/sag-{zh,en}.md` 改为「14.0.0 已修」。 | ✅ |
| **M32-3** | 上游 S75-3 `CaskRangeIter::next_batch_view` 接进 NIF：`cask_range_next_batch` 改为一次取整批，借迭代器存储的 span 直接拷进 Erlang binary，不再每行先拷一份 owned Entry（两次堆分配）；语义不变（同一快照、`lo` / `hi` / `prefetch` / `want_meta` / `filter`、输出序）。 | ✅ |
| **M32-4** | 测试：`bitcask_sag_bitcask_tests` 的 `core_bool_and_checkpoint` 改回封口前断言 `(+beta alpha)` 排序并与 `search_text` 同分；新增 `per_segment_searches_score_globally`（八篇相同正文，五种逐段检索封口前同分）。range 批量走既有 `bitcask_range_batch_tests` / `bitcask_range_txn_tests` 等。 | ✅ |
| **M32-5** | 验证：全量 eunit 723/723、`rebar3 as prod compile`、xref、dialyzer 干净。 | ✅ |
| **M32-6** | 发版记录（2026-12-02 用户定版本 **14.0.0**，原定的 13.3.0 没发出去、并入本版；14.0.0 最终也没发出去，内容并入 **15.0.0**，见 M33-7）：`vsn` 13.3.0 → 14.0.0（`bitcask`、`bitcask_cypher`、`bitcask_sag` 同版）；CHANGELOG（中英）把 `[13.3.0]` 与 `[Unreleased]` 合成 `[14.0.0] — 2026-12-02`；README（中：依赖示例 tag；英：路线图索引、版本列表）；ROADMAP（中英）「14.0.0 落地」；`doc/api-{zh,en}.md` 的版本标注；`bitcask_sag` 的 CHANGELOG / TASK。 | ✅ |

---

## C2 — 新应用 bitcask_sag：SAG 检索族（15.0.0）

用户定（2026-12-02）：把 Keelson 的 SAG2 能力加进本仓库，应用名 `bitcask_sag`；**只加能力、不加 agent**，以后用 Erlang 开发 Agent 时直接用。
明细在 [`apps/bitcask_sag/TASK.md`](apps/bitcask_sag/TASK.md)（S1）；这里只记核心这边的改动。

| 编号 | 任务 | 状态 |
|---|---|---|
| **C2-1** | 核心补 `bitcask:search_bool/2,3,4`：NIF `cask_search_bool/3,4`（`Cask::bool_search`，dirty CPU，末位可带 meta filter，形态同 `search_phrase`）。SAG 的桥接词那一路要 `(+must any…)`。 | ✅ |
| **C2-2** | 核心补 `bitcask:checkpoint/1`：NIF `cask_checkpoint/1`（`Cask::checkpoint`，dirty IO）。SAG 的 bitcask 后端写入时删了东西就封口 building 段，让 `term_stats` 立刻归正。 | ✅ |
| **C2-3** | 新应用 `apps/bitcask_sag`（库应用，依赖 kernel / stdlib / crypto / bitcask）：算法核、存储协议、bitcask 后端、内存参考后端、切词器；57 个测试。 | ✅ |
| **C2-4** | 验证：全量 eunit **722/722**，`rebar3 as prod compile`、xref、dialyzer 干净；中文端到端冒烟（bitcask 自带词典、假打分器、一条图通道）通过。 | ✅ |
| **C2-5** | 文档：应用自己的 README / `doc/sag-{zh,en}.md` / TASK / CHANGELOG；根 README（中英）、CHANGELOG（中英）、`doc/api-{zh,en}.md`（`search_bool`、`checkpoint`）、`doc/capabilities-zh.md`。随 15.0.0 发（M33-7）。 | ✅ |

---

## M31 — libbitcask 升级 13.1.2 → 13.2.0 + 分词 / 词统计接口（并入 15.0.0）

> submodule `90fdc5f` → `5d69cf2`（tag `13.2.0`，上游 S80 + S81）。上游 MINOR：既有 C / C++ ABI（`SOVERSION` 13）与盘上格式不变，
> 只追加 `Cask::analyze_text` / `Cask::term_stats`（C API `bitcask_analyze` / `bitcask_term_stats`）。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M31-1** | submodule checkout `5d69cf2`（`13.2.0`）；上游嵌套子模块无变化；`apps/bitcask/CMakeLists.txt` 子模块注释同步。 | ✅ |
| **M31-2** | NIF：新文件 `cpp/nif/nif_cask_text.cpp`——`cask_analyze/3`（`Side = index \| query`，dirty CPU）、`cask_term_stats/3`（`Field = undefined \| binary()`，先过读屏障 ⇒ dirty IO）；atoms 加 `index` / `query` / `normalized` / `tokens` / `original` / `synonym` / `doc_count` / `sum_doc_len` / `df`（C++ 字段名 `side_index` / `side_query` 避开 `index()`）。非检索库在 NIF 里先判 `has_search()` 回 `{error, no_index}`。 | ✅ |
| **M31-3** | 门面：`bitcask:analyze/2,3` → `{ok, #{normalized, tokens => [{Term, Pos, Start, End, original \| synonym}]}}`；`bitcask:term_stats/2,3` → `{ok, #{doc_count, sum_doc_len, df}}`（df 与 Terms 同序）。`Side` 守卫在门面（其它值 `function_clause`），Terms 必须是 binary 的 proper list（否则 `badarg`）。 | ✅ |
| **M31-4** | 上游 S81（统计重定基准时查询缓存整体失效）对本库只是行为修正：命中缓存的检索分与此刻的统计对得上；不用改代码。 | ✅ |
| **M31-5** | 测试 `apps/bitcask/test/bitcask_analyze_tests.erl`（7 个）：索引侧切词 / 偏移 / normalized / 空串、查询侧同义词展开（`{synonym_file, _}`）与 search_text 词集一致、jieba 切片与偏移、默认字段 / 命名字段 / 没有的字段的统计、用 term_stats 的数按 BM25 公式复算 search_text 的分（相对误差 ≤ 1e-4）、错误形态（KV 模式、坏参数、关闭后）。 | ✅ |
| **M31-6** | 验证：`rebar3 compile`、eunit **665/665**、`rebar3 as prod compile`、xref、dialyzer 干净。上游 `check` 本库不跑（`BUILD_TESTING=OFF`）。 | ✅ |
| **M31-7** | 文档：`doc/api-{zh,en}.md` 新增 `analyze` / `term_stats` 两节、`doc/capabilities-zh.md`、CHANGELOG（中英）。 | ✅ |
| **M31-8** | 发版记录：原定 `vsn` 13.2.0 → 13.3.0（已改过 CHANGELOG / README / ROADMAP），没提交；2026-12-02 用户定与后续改动一起发 **14.0.0**，13.3.0 并入；14.0.0 最终也没发出去，内容并入 **15.0.0**（见 M32-6、M33-7）。 | ✅ |

---

## G17 — 图层布局 2：块目录外置成 KV 上的 B+ 树（13.2.0）

> 来源：keelson 一侧的布局 2（keelson `designs/graph-layout-2.md`、D-51）在本库同步实现。设计稿 [`doc/graph-layout-2-zh.md`](doc/graph-layout-2-zh.md)（英文版
> `graph-layout-2-en.md`）。盘上**值**与 keelson 逐字节相同；键仍是本库的二进制编码（与 keelson 的十六进制文本不同，统一与否待定）。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **G17-1** | 盘上格式：`d` 家族目录节点 `<1,"_g:"> d vid dir etype level o r`（35 B）与值 `<<1, Level, Count:16, (O, R) × Count>>`；头的组标志 bit3 = 目录外置，组体 `<<NChunks:32, Levels:8>>`；`g` 版本 2（23 B，多 chunk_entries / chunk_count_max / dir_inline_max / dir_node_max）。`graphdb_adj`：`dir_node_key/5`、`parse_dir_node_key/1`、`encode_node/2`、`decode_node/1`（校验长度、层号、下界严格升序）、`layout1_cfg/0`、`layout2/1`；`default_cfg/0` 改为布局 2。 | ✅ |
| **G17-2** | 写会话：节点按 key 缓存（`nodes` / `ndirty` / `ndels` / `ondisk`），直通读到的版本进读集；`xwalk` / `xall` / `xput_path`（溢出向上分裂、根分裂长一层）/ `xbuild` / `xremove`（摘空删节点、摘首项给节点改名）/ `xrelabel` / `xshrink`（根只剩一个子节点降一层）；块按条数切（`split_chunk` / `split_initial` / 安全阀 `eff_entries`），布局 1 的库照旧按字节；`xrebalance`（> dir_inline_max 外置、< 一半转回内联）；整组删空连节点一起删；读树遇到缺失节点 ⇒ 会话 `stale`，直通提交回 `conflict`、事务走 `bitcask_txn` 重启。 | ✅ |
| **G17-3** | 读路径：`rg_xdir`（自根深度优先、limit 到了就停、Guard 时节点进读集）、`lookup` 逐层定位、`sel_groups` / `groups_info` / `out_ids` / `out_entries` 认外置组。 | ✅ |
| **G17-4** | 门面：`graphdb:open/2` 新选项 `adj_layout`、`adj_chunk_entries`、`adj_chunk_count_max`、`adj_dir_inline_max`、`adj_dir_node_max`（参数不合法在打开库之前报 badarg——原先在 open 之后报、句柄泄漏）；`graphdb:upgrade_layout/2`（布局 1 → 2，只改 `g`，带版本条件，数据碰到再转）；`check_invariants/1` 扫 `d` 家族核对每棵树、报孤儿节点。 | ✅ |
| **G17-5** | 测试：新增 `graphdb_layout2_tests`（11 个：编解码、新库是布局 2、小参数逼出 ≥ 3 层的树随机加删与模型对照、5 个种子随机交替、rank + 外置属性、安全阀、缺省按 512 条切、布局 1 照旧 + 升级、过期目录当冲突、事务、8 进程并发写 hub、校验发现孤儿 / 缺失节点）；`graphdb_tests` 两处改为布局 2 的预期 / 钉在布局 1（`chunked_read_by_directory_test_` 测的是头里目录的点读次数）。 | ✅ |
| **G17-6** | 基准 `apps/bitcask/test/graph_layout2_bench`（入度 3 千～300 万，批量建好后逐条加 2000 条）：每条边写入 30 万入度 22089 → 4214 B、300 万 56837 → 4432 B；加边约快一倍；点查 3 万 1.8 → 3.9 µs、30 万 3.6 → 4.6 µs、300 万 7.0 → 5.2 µs；前 100 条、入度更快；全读 300 万条慢 18%。节点读校验从逐项切子二进制改成一遍匹配（点查 11.9 → 4.6 µs）。数字见设计稿 §7。 | ✅ |
| **G17-7** | 验证：两个应用一起 eunit 658/658，TCK 3880/3880，`rebar3 as prod compile`、xref、dialyzer 干净。 | ✅ |
| **G17-8** | 发版记录：`vsn` 13.1.2 → **13.2.0**（`bitcask` 与 `bitcask_cypher` 同版；libbitcask 与 KV 盘上格式不变，只演进图层的邻接布局）；CHANGELOG（中英）、Cypher CHANGELOG（中英）、ROADMAP（中英）。 | ✅ |

没做（设计稿 §8）：键编码与 keelson 统一；半空块 / 稀疏节点合并；组提交写入器；`put_edges` 的 `batch_vids` 缺省值。

---

## M28 — libbitcask 升级 12.1.0 → 13.1.0（13.1.0）

> submodule `1caee1a` → `02aa247`（tag `v13.1.0`，跨上游 12.2.0 / 13.0.0 / 13.1.0：S69～S76）。上游 13.0.0 破坏 C++ ABI（`SOVERSION` 13），
> 本库从源码编 libbitcask，NIF 不受影响；C API 与盘上格式不变。对应本库提的反馈：
> `2026-11-23-atomic-batch-remove-span-overcounts-tombstone-shadow.md`（S69，🔴）。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M28-1** | submodule checkout `02aa247`（`v13.1.0`）；NIF 重编（NIF 源码不用改）。 | ✅ |
| **M28-2** | 测试修正：`bitcask_doc_ops_tests:text_highlight_test_` 假设「小库重开会被重放焐热原文缓存」——上游 S73 起重放已进过索引的文档不再回填，重开后 `cold => skip` 可能没有片段。改为 skip 只断言命中、`cold => load` 断言有片段。 | ✅ |
| **M28-3** | range 一致性口径改成快照（上游 S76）：`bitcask:range/2,3` / `range_fold/5` 文档注释、`bitcask_cpp_nifs`、`bitcask_query` 模块头、`nif_cask_range.cpp`、`doc/api-zh.md` / `doc/api-en.md`。执行逻辑没有动。 | ✅ |
| **M28-4** | 验证：eunit 528/528，`rebar3 as prod compile`、xref、dialyzer 干净。 | ✅ |
| **M28-5** | 发版记录：`vsn` 12.1.0 → **13.1.0**（用户定，与 Q2 同版）；CHANGELOG（中英）、README（中英）、ROADMAP（中英）、`CMakeLists.txt` 子模块注释。 | ✅ |

注意（上游这几版对本库调用方可见的变化）：
- **range 是快照了**：`range` / `range_fold` 读开始那一刻的版本，迭代期间的写（含删除）不可见（12.x 是 per-key 弱一致：被删的跳过、被改的交
  新值）；迭代期间被 merge 合并掉快照版本的 key 交出当前值。图层逐跳 range 的「跨跳弱一致」不变（每跳一个新的快照）。
- 原子批删除的批头区间修好了（S69）：12.1.0 写出、重开 `bad_crc` 的库，新版本能直接打开、删除生效、文件不改；12.0.3 及更早已经截断掉的数据
  救不回来。CHANGELOG 里这一条从 Known issues 挪到 Fixed。
- 读写打开的库第一次写到 memdelta 阈值（64 MiB）时多起一条后台落段线程，`close` 时停。
- 重开时的恢复重放不再把已进过索引的文档原文填回缓存（S73）：重开后高亮更常走冷路径，`cold => load`（缺省）照常出片段。
- 实测（上游数字）：单条写最大延迟 153 ms → 约 1.5 ms；全表扫描每行约 950 → 250～440 ns；range 重开后每行约 600～830 → 270～410 ns。
  本库的图读 / 写基准没有重跑。

---

## M30 — 发 13.1.2：libbitcask 升级 13.1.1 → 13.1.2（13.1.2）

> submodule `8511c09` → `90fdc5f`（tag `13.1.2`，上游 S79）。上游库源码与 13.1.1 逐字节相同（`CMakeLists.txt` 只改版本号），
> C API、C++ ABI（`SOVERSION` 13）与盘上格式不变；NIF 不用改。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M30-1** | submodule checkout `90fdc5f`（`13.1.2`）；`apps/bitcask/CMakeLists.txt` 子模块注释同步。上游嵌套子模块无变化。 | ✅ |
| **M30-2** | 上游这版动了什么（对本库都不可见）：S79 风险报告 / 遗留表按代码对账；上游测试跑完不留临时文件（`scratch_dir()` 等）。 | ✅ |
| **M30-3** | 验证：`rebar3 compile`、eunit 628/628、xref、dialyzer 干净。CMake 重新生成了上游 `bitcask_version.h`（13.1.2），但它只被上游 C API 源文件包含、不在 `bitcask_cpp` 目标里，其余源码与 13.1.1 相同，故 `priv/bitcask_cpp.so` 不重链（预期行为）。上游 `check` 本库不跑（`BUILD_TESTING=OFF`）。 | ✅ |
| **M30-4** | 发版记录：`vsn` 13.1.1 → **13.1.2**（`bitcask` 与 `bitcask_cypher` 同版）；CHANGELOG（中英）、README（中英）、ROADMAP（中英）。 | ✅ |

---

## M29 — 发 13.1.1：修 git_subdir 下游构建 + libbitcask 升级 13.1.0 → 13.1.1（13.1.1）

> submodule `02aa247` → `8511c09`（tag `v13.1.1`，上游 S77 + S78）。上游库源码与 13.1.0 逐字节相同，C API、C++ ABI
> （`SOVERSION` 13）与盘上格式不变；NIF 不用改。发这版的直接原因：C1-5 的 hook 修复要新 tag 下游才拿得到。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M29-1** | submodule checkout `8511c09`（`v13.1.1`）；`apps/bitcask/CMakeLists.txt` 子模块注释同步。 | ✅ |
| **M29-2** | 上游这版动了什么（对本库都不可见）：S77 两个时序敏感用例满载时假红，改由同步点保证读写交叠；`check` 目标去掉封顶 8；S78 README 拆到 `doc/`。上游的 range 免分配批视图（S75-3）没发，已移回分支 `s75-3-range-batch-view`。 | ✅ |
| **M29-3** | 验证：`rebar3 compile`、eunit 628/628、xref、dialyzer 干净。上游 `check`（1002 项）本库不跑（`BUILD_TESTING=OFF`）。 | ✅ |
| **M29-4** | 发版记录：`vsn` 13.1.0 → **13.1.1**（`bitcask` 与 `bitcask_cypher` 同版）；CHANGELOG（中英）、README（中英，13.1.0 的 tag 在 git_subdir 下会失败的提示改成「13.1.1 起已修」）、ROADMAP（中英）。 | ✅ |

下游（`litegate` 等）的 git_subdir 端到端构建：hook 的机制已用临时仓库验证过（C1-5），按这个 tag 的真实依赖要在 tag 推上去之后才能验。

---

## M27 — libbitcask 升级 12.0.3 → 12.1.0 + `vector_rank`（12.1.0）

> submodule `d995557` → `1caee1a`（tag `12.1.0`，上游 S66 + S67）。既有 C API、C++ ABI（`SOVERSION` 12）与盘上格式不变；
> 上游有新增入口（`Cask::rank_by_vector`），本库接成 `bitcask:vector_rank/3,4`。对应本库提的三条上游反馈：
> `2026-11-23-recovery-truncates-synced-data-on-bad-record-header.md`、
> `2026-11-23-filtered-vector-search-incomplete-no-candidate-scoring.md`、
> `2026-11-23-point-get-after-flush-scans-run-block-linearly.md`。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M27-1** | submodule checkout `1caee1a`（`12.1.0`）；NIF 重编。 | ✅ |
| **M27-2** | `bitcask:vector_rank(H, Query, Keys[, K])`：NIF `cask_vector_rank/4`（dirty IO——每个候选一次点读）→ `Cask::rank_by_vector`。`Keys` 必须是 binary 的正规列表（否则 badarg）；`Query` 收 VecBin 或 `{text, Bin}`；不要求索引模式已 flush，无向量配置 / 维度不符 → `{error, _}`。 | ✅ |
| **M27-3** | `bitcask_query` 模块头与翻页说明里「向量检索带 filter 时引擎可能少给」的口径改成 12.1.0 的现状（HNSW ≤ 2^20 节点回满；更大的图与 IVF-RQ / DiskANN 仍可能少给）。执行逻辑没有动。 | ✅ |
| **M27-4** | 回归 `test/bitcask_vector_rank_tests.erl`：候选内排序与暴力结果逐条一致、与 `search_vector` 同口径、跳过不存在 / 无向量 / 已删 / 重复、重开后结果相同、坏参数；无向量配置的库；带 filter 的 `search_vector` 在通过率 0.15%（2 万篇里 30 篇）、K=10、Ef=16 下回满且与精确结果一致。 | ✅ |
| **M27-5** | 测试修正（与升级无关，12.0.3 上同样偶发）：`bitcask_txn_tests:nif_commit_notify_test_` 的「NIF 执行中被 kill」一段用 `wait_in_commit` 判断进入 NIF，但那时进程可能还排在 dirty 队列里，kill 之后整批不落、断言失败（机器忙时 8 次里 1～2 次）。改用 `wait_running_in_commit`（再要求 `status = running`）。 | ✅ |
| **M27-6** | 发版记录：`vsn` 12.0.3 → **12.1.0**；CHANGELOG（中英）、README（中英）、ROADMAP（中英）、`doc/api-zh.md` / `doc/api-en.md`、`CMakeLists.txt` 子模块注释。 | ✅ |

注意（上游 12.1.0 的行为变化，对本库调用方可见）：
- 正常关闭过的库，数据文件尾部的残缺不再被截掉，而是留在原处、读的时候跳过；只有上一个写者没有正常关闭（留下陈旧写锁）时，
  它正在写的文件的尾巴才截断。本库测试里没有靠「正常关闭 + 掐文件」模拟掉电的用例，无需改。
- 读索引里有、盘上已坏的记录统一是 `{error, bad_crc}`。
- 带 filter 的向量检索在过滤全拒 / 极严时多一遍对全部节点的过滤求值（HNSW，≤ 2^20 个节点）。
- 没做：`bitcask_query` 还没有用 `vector_rank`（「先 where 得到候选、再按向量排序」的执行路径）；Cypher 设计稿（`doc/cypher-query-design-zh.md`）
  里 `<=>` 的候选排序可以直接落在它上面。重开之后的图读（行在 run 里）本库没有重新测。

---

## M26 — libbitcask 升级 12.0.2 → 12.0.3（12.0.3）

> submodule `ab9b51f` → `d995557`（tag `12.0.3`，上游 S65）。点查命中提速：memdelta 点查索引由节点式哈希表换成开放寻址的
> 平表；活跃文件的命中读走只读映射（零拷贝、无系统调用；仅 Linux / FreeBSD）。C API、既有 C++ ABI（`SOVERSION` 12）与盘上
> 格式均不变。NIF / Erlang 门面零改动，重编即得。对应本库提的上游反馈
> `feedbacks/2026-11-23-point-get-hit-cost-grows-with-unflushed-rows.md`。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M26-1** | submodule checkout `d995557`（`12.0.3`，已在上游 `origin/main`）；NIF 重编，生成头 `BITCASK_VERSION_STRING "12.0.3"`。全量 `rebar3 eunit` 401/401；`rebar3 as prod compile` 零警告；`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M26-2** | 实测见下表（同一台机器；改前 = 12.0.2 + G11～G13）。 | ✅ |
| **M26-3** | 发版记录：`bitcask.app.src` 的 `vsn` 12.0.2 → **12.0.3**（沿用「跟上游版本号」的惯例，G11～G13 一并并入）；CHANGELOG（中英）`[Unreleased]` → `[12.0.3]`；README（中英）项目状态与路线图索引、ROADMAP（中英）新增 12.0.3 节；`CMakeLists.txt` 子模块注释更新。 | ✅ |

| 操作 | 12.0.2 | 12.0.3 |
|---|---|---|
| 点读命中（经 NIF，128 B），库里 1 千 / 10 万 / 40 万个未落盘 key | 1.29 / 1.84 / 2.00 µs | 0.26 / 0.62 / 0.73 µs |
| `graphdb:out_edges` / `in_edges`（1 万顶点 / 5 万边） | 3.9 / 3.5 µs | 2.0 / 1.8 µs |
| `graphdb:neighbors` out / both | 3.1 / 4.2 µs | 1.2 / 2.3 µs |
| `graphdb:degree` / `edge` | 2.6 / 2.6 µs | 1.1 / 1.0 µs |
| `graphdb:shortest_path` | 445 µs | 262 µs |
| `graphdb:put_edge` / `del_edge`，度数 5 的顶点之间 | 12.6 / 13.3 µs | 7.9 / 7.3 µs |
| `graphdb:put_edge`，度数 50 | 14.0 µs | 8.8 µs |
| `graphdb:put_edge(hub → 新顶点)`（20 万度） | 24 µs | 20 µs |
| `test/graphdb_bench` 度数 5：逐条 `put_edge` / 批量 `put_edges` | 7.8 万 / 13.0 万边/秒 | 13.1 万 / 17.6 万边/秒 |
| `test/graphdb_bench` 度数 50：逐条 / 批量 | 5.7 万 / 13.9 万边/秒 | 9.8 万 / 20.2 万边/秒 |

注意（上游 12.0.3 的行为变化，对本库调用方可见）：活跃文件被点读过的页计入进程 RSS（文件页，可回收）；映射读遇到底层 I/O
错误是 SIGBUS 而不是 `{error, _}`——两点都与已封口文件既有的映射读相同。基准里重开之后的一跳读（行已落盘、走 run）仍是
4～6 µs，上游这次没动那条路。

---

## G14 — 图层：小 frontier 串行展开、`edges_by_type` limit 提前截断（未发版）

> 来源：12.1.0 之后的图层分析（2 万顶点 / 10 万条边幂律图，新写入与重开两种状态各测一遍）。原定三项，第 3 项实测无收益已撤回。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **G14-1** | `EXPAND_SEQ_MAX` 4 → 256：frontier 不超过 256 个顶点就地串行展开。阈值 4 / 32 / 64 / 128 / 256 / 无穷对比过：起进程 + 把邻居列表拷回调用方的开销在 frontier 上百时仍吃掉并行收益；1.5 万顶点的 hub 三层 BFS 完全串行与并行持平。`wide_graph` 测试扩到每层 300 个顶点，仍覆盖并行路径与失败清理。 | ✅ |
| **G14-2** | `edges_by_type/3` 带 limit：`graphdb_adj:out_entries/3`、`decode_chunk/2` 只解还差的条数（定宽组取条目区前缀；带属性组逐条解到第 N 条，其后不再校验）；range 按 `max(16, min(256, limit div 2))` 取批。`bitcask:range_fold/5` 新增 `{batch, N}`（1..1024——NIF 一批最多 1024，再大「批未满即到尾」会判错）。回归 `graphdb_tests:edges_by_type_limit_prefix_test_`（内联 / 分块 / 带属性 / 带 rank，14 个 limit 取值逐个对全量前缀，重开再验）、`bitcask_range_batch_tests`。 | ✅ |
| **G14-3** | ~~批量点读 NIF `bitcask:get_many/2`，`neighbors_where` 改用它~~：实现并测过后撤回。单次 `get` 经 NIF 实际只要约 0.21 µs/key，`get_many` 在 1～200 个 key 的批上都持平（分析时按 eprof 估的「每次 NIF + 门面约 0.9 µs」被 profile 开销放大了）；`neighbors_where` 6.5 → 7.3 µs，无改善。代码已还原，留下 `neighbors_where_many_test_`（300 个邻居、一半悬挂）作回归。 | ❌ 撤回 |

实测（同机 A/B，旧 = HEAD 的 graphdb，两轮取值；单位 µs）：

| 操作 | 新写入：旧 → 新 | 重开后：旧 → 新 |
|---|---|---|
| `shortest_path` 随机点对 | 278～286 → 149～152 | 324～328 → 192～196 |
| `bfs` 两跳 | 23 → 11～13 | 27～29 → 14 |
| `bfs` 双向两跳 | 95 → 46～54 | 108～110 → 53～56 |
| `bfs` 四跳 | 381～418 → 326～341 | 428～442 → 367～397 |
| `bfs` 三层，从 hub（1.5 万顶点） | 9471～9807 → 10215～10923 | 8870～10224 → 9424～9724 |
| `edges_by_type` limit 10 / 100 | 见注 | 221 / 225 → 30 / 69 |
| `edges_by_type` limit 1000 / 全量 | 持平 | 持平 |

注：新写入状态下写完之后第一次 range 会一次性重建 memdelta 排序视图（10 万行约 40 ms），A/B 脚本里 `edges_by_type` 恰是第一个用 range
的，两边都摊进了这笔，表里不列；扣掉之后 limit 10 约 25 µs。hub 三层 BFS 新版两轮都略高（约 +5%），在本机噪声范围内，没有再追。

---

## G13 — NIF：小原子批直接在普通调度器上跑（12.0.3）

> 2026-11-23 第四轮排查：图层自己的开销已贴近 NIF 调用的下限，剩下的在图层之下。`put_batch_atomic` 的 NIF 原先一律挂
> dirty IO，而图层的单条写边只是 2～3 条 op 的小批，转一次调度器的切换比批本身还贵。上游一条（点查命中耗时随未落盘
> 行数涨）已提 libbitcask `feedbacks/2026-11-23-point-get-hit-cost-grows-with-unflushed-rows.md`。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **G13-1** | `cpp/nif/nif_cask_batch.cpp`：`cask_put_batch_atomic/2,3` 入口改为 flag 0，自己分流（同 `put` / `delete` 的做法）。轻批直接跑：op ≤ 16 条、value 合计 ≤ 64 KiB、没有 doc map / iolist、句柄没有 sync 策略，且批里有写入时本句柄已成功提交过带写入的原子批（`CaskHandle::batch_warm`——目录的第一条原子批要懒升 `bitcask.meta`，重写文件 + fsync 目录，不能在普通调度器上跑）；只含 `check` 的批不写盘，不看 `batch_warm`。其余 `enif_schedule_nif` 到 dirty IO。判轻重只扫表的前 17 个表元，不做完整解析。`txn_commit` 不变（恒 dirty）。 | ✅ |
| **G13-2** | 测试 `bitcask_cond_batch_tests:batch_scheduling_paths_test_`：冷句柄上只含 check 的批、冷句柄第一条写批、小批的条件成立 / 冲突 / remove / 空批 / badarg、16 与 17 条、value 合计 64 KiB 整与多 1 字节、16 进程并发条件自增 3200 次不丢更新、带 `o_sync` 的句柄。全量 `rebar3 eunit` **401/401**；`rebar3 as prod compile` 零警告；`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **G13-3** | 文档：CHANGELOG（中英）`[Unreleased]`、NIF 文件头与 `nif_main.cpp` 表注释。 | ✅ |

实测（同一台机器；改前数字取自 G12 当轮）：

| 操作 | 改前 | 改后 |
|---|---|---|
| `put_batch_atomic`，2 条无条件小写入 | 4.84 µs | 3.14 µs |
| `put_batch_atomic`，2 条带 `absent` 条件 | 5.33 µs | 3.26 µs |
| `put_batch_atomic`，1 条 | 4.54 µs | 2.45 µs |
| 只含 2 条 `check` 的批（一致性读的读集校验） | 2.41 µs | 0.72 µs |
| `graphdb:put_edge` 度数 5 的顶点之间 | 17.3 µs | 12.6 µs |
| `graphdb:del_edge` 度数 5 | 17.0 µs | 13.3 µs |
| `graphdb:put_edge` 度数 50 | 20.5 µs | 14.0 µs |
| `graphdb:put_edge(hub → 新顶点)`（20 万度） | 29 µs | 24 µs |
| `test/graphdb_bench` 逐条 `put_edge` 装载 | 61.1k 边/秒 | 77.6k 边/秒 |

批量 `put_edges`（每批 256 个顶点，走 dirty）不受影响。

---

## G12 — 图层：定宽条目表保持二进制、单条增删直接拼接（12.0.3）

> 2026-11-23 第三轮排查（脚本在开发机 `/tmp/gprof/{r3,enc,r4}.escript`）。只改图层内部，盘上格式与 API 不变。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **G12-1** | 会话里的条目表加第三种表示 `{b, W, Bin, NOps}`：定宽（无属性）的内联组 / 块从盘上读进来不解码，保持条目区二进制（`dec_entries_s/3`、`decode_chunk_s/1`）；`ent_put` / `ent_del` 在二进制上二分定位（`b_find/4`）、直接拼接；写回时原样落盘（`e_enc/1`）。加属性、8 字节宽的表里加带 rank 的边、或同一张表一个会话里改满 16 次时转成列表走拉链。带 rank 的表删到没有 rank 时在 `finalize` 收窄回 8 字节宽（`e_canon/1`），落盘字节与一次建成的相同。没改过的组 / 块写回头时也不再解码重编。 | ✅ |
| **G12-2** | 列表的定宽编码走一遍式（条目数 ≥ 32 时；小表保持逐条拼，实测更快）。 | ✅ |
| **G12-3** | `graphdb_analytics:materialize` 与 `graphdb:edges_by_type` 改用挑组解码：新 `graphdb_adj:out_ids/2`、`chunk_ids/1`（直接出对端 id）、`out_entries/2`（某类型内联出边组的条目），不再把整头（含入边组、块目录）解成记录；`build_csr` 收集顶点少建一遍小列表。 | ✅ |
| **G12-4** | `put_edges` 归一化成 `{S, T, D, R, Seq, Props}`（Seq = 输入序号），整元组 `lists:sort` 即按 (src, etype, dst, rank) 的稳定序；去掉「套排序键 → keysort → 剥掉」两遍。 | ✅ |
| **G12-5** | 测试 `graphdb_tests` 加 2 项：逐条加删（含原样已在、不存在、rank 出现又删光、加属性又清掉）后的落盘字节与一次建成的**完全相同**；分块 hub 上 1500 步逐条随机加删（穿过块分裂 / 空块删除）对模型、整段删光后邻接清空；一个会话里对同一张表改 85 次（二进制表转拉链）与逐条提交结果、字节相同。全量 `rebar3 eunit` **400/400**；`rebar3 as prod compile` 零警告；`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **G12-6** | 文档：设计稿 §14（中英）、CHANGELOG（中英）`[Unreleased]`。 | ✅ |

实测（同一台机器、同一轮前后对比，`/tmp/gprof/r4.escript`）：

| 操作 | G11 | G12 |
|---|---|---|
| `put_edge(hub → 新顶点)`（20 万度） | 56 µs | 29 µs |
| `put_edge(叶子 → hub)`（hub 的入边一侧） | 68 µs | 38 µs |
| `del_edge(hub)` | 40 µs | 33 µs |
| `put_edge` 度数 50 的顶点之间 | 29.6 µs | 20.5 µs |
| `put_edge` / `del_edge` 度数 5 的顶点之间 | 16.7 / 16.2 µs | 17.3 / 17.0 µs |
| `materialize`（2 万顶点、20 万条边） | 214 ms | 168 ms |
| `materialize`（20 万度 hub + 5 万入边） | 721 ms | 645 ms |
| `edges_by_type`（10 万条） | 57 ms | 57 ms |

`test/graphdb_bench` 两档、hub 批量装载（4.2 µs/边）、`del_vertex(hub)` 都在噪声内。**没达到预期的**：度数 5 的单条写没变（原估
10%～15%）——那里图层自己的部分已经很小，16～17 µs 里读图参数、读两个头、原子批共约 9 µs；hub 单条 `put_edge` 原估约 20 µs，
实际 29 µs；G12-2、G12-4 在基准里看不出差别（批量装载本来每批每块只编一次、预处理占比小），留着是因为代码更直接。

---

## G11 — 图层：读路径一遍解码、块目录二分、会话条目拉链（12.0.3）

> 2026-11-23 第二轮排查（eprof + 原型，脚本在开发机 `/tmp/gprof/{ep2,proto,low,hub}.escript`）。只改 `graphdb_adj` / `graphdb`
> 内部，盘上格式与 API 不变。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **G11-1** | 邻居 id 直出（`graphdb_adj:neighbor_ids/4`）：从头 / 块的二进制直接解出对端 id；同一组里同一对端的多条 rank 相邻去重；结果只来自一个组时标 `Unique`，`neighbors` 不再逐个过去重表；`both` 一次读头取两个方向（原来读两次头、各解一遍）。BFS / 最短路的展开走同一入口。 | ✅ |
| **G11-2** | 分块组的块目录在会话里保持盘上的二进制：定位块用二分（`locate_lb/2`），写回时目录没变原样复用；`normalize_group` 只看本组里改过的块（从 dirty 表反查），目录只在有块被删 / 分裂时展开重建；`first_entries` 边走目录边读，不先展开。`finalize` 算头大小时的编码结果记进 `#vs.henc`，写出时直接用（原来编两遍）。 | ✅ |
| **G11-3** | 读路径不建会话状态：`sel_groups/3` 在头二进制上按方向 / 类型挑组，别的组按字节数跳过（带属性的组走一遍跳过）；`dec_body/5` 把条目区一遍解成调用方要的形态（条目元组 / 边 map / id）。`entries/5`、`entries_guarded/5`、新 `edge_maps/6`、`counts/2`（只读各组的头）、`lookup/6`（定宽条目区上二分；分块组二分块目录后点读一块）都走它。`graphdb:adj_edges` 直接拿边 map，只有选中的组带属性时才再过一遍换外置属性。结构校验与 `decode_head/1` 同口径。删掉 `collect_groups` / `guarded_groups` / `guarded_chunks` / `get_entry` / 列表版 `locate_lb`、`graphdb:to_edges/5` / `edge_endpoints/3`。 | ✅ |
| **G11-4** | 会话里的条目表可以是拉链 `{z, RevLeft, Right}`，游标停在上次改动处：`ent_put` / `ent_del` 从上次的位置接着找（`e_seek`），批内升序的一串插入摊下来每次 O(1)；「查原值」与「写入」合成一次定位（`put_entry` 返回 `same` 表示原样已在，不标脏）。拉链只存在于 touched 的组 / dirty 的块，`finalize` 开头统一拍平。 | ✅ |
| **G11-5** | 测试 `graphdb_tests` 加 4 项：按方向 / 类型挑组（跳过带属性、带 rank、外置属性、分块的组）、limit 跨组、consistent / 事务读同结果、`edge` 点查各形态；邻居 id 去重保序、`both` 恰好 1 次读头、跨块 rank 去重、BFS / 最短路结果；坏头 / 坏块各读入口报错（`degree` 只看头）；一个会话里升序 / 降序 / 乱序加改删（内联与分块、含 rank 与属性）三轮对模型。全量 `rebar3 eunit` **398/398**；`rebar3 as prod compile` 零警告；`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **G11-6** | 文档：设计稿 §14（中英）、CHANGELOG（中英）`[Unreleased]`、模块注释。 | ✅ |

实测（同一台机器，G10 → G11）。20 万度 hub、4 KiB：

| 操作 | G10 | G11 |
|---|---|---|
| `put_edges` 装载 hub（dst 乱序） | 3.5 s | 0.95 s |
| `put_edge(hub → 新顶点)` | 255 µs | 64 µs |
| `del_edge(hub)` | 240 µs | 52 µs |
| `edge(hub, d)` | 32 µs | 8.5 µs |
| `degree(hub)` | 18 µs | 4.8 µs |
| `out_edges(hub, #{limit => 10})` | 30 µs | 11 µs |
| `neighbors(hub, out)` | 102 ms | 9.0 ms |
| `out_edges(hub)` 全量 | 57 ms | 43 ms |
| `out_edges(hub, #{consistent => true})` | 63 ms | 46 ms |
| `del_vertex(hub)` | 2.07 s | 1.94 s |

低度数（1 万顶点 / 5 万边，同一轮前后对比）：`neighbors(both)` 7.5 → 4.2 µs，`in_edges` 4.2 → 3.5 µs，`neighbors(out)` 3.5 → 3.0 µs，
`out_edges` 4.1 → 3.9 µs，`shortest_path` 513 → 445 µs；5 万条边指向同一顶点的装载 11.4 → 5.9 µs/边。`test/graphdb_bench` 两档
在噪声内（`put_edges` 100k → 114k、96.5k → 92.5k 边/秒）。**没达到预期的**：低度数 `out_edges` 原型估 30%，实际约 6%
（一次点读占 2 µs，剩下的是门面与通用读路径的固定开销）；`del_vertex(hub)` 与从 hub 出发的 BFS 基本没变——前者的时间在每轮
重写 12.5 KiB 的头和 64 个邻居的头，后者在 20 万个顶点进 visited 表。

---

## M25 — libbitcask 升级 12.0.1 → 12.0.2（12.0.2）

> submodule `c364cd3` → `ab9b51f`（tag `12.0.2`，上游 S64）。范围迭代器的 memdelta 排序视图改增量维护：每次写之后的
> 第一次 range / 迭代不再整份拷贝 + 重排未落盘的行。C API、既有 C++ ABI（`SOVERSION` 12）与盘上格式均不变。
> NIF / Erlang 门面零改动，重编即得。对应本库提的上游反馈 `feedbacks/2026-11-23-range-iter-after-write-resorts-memdelta.md`。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M25-1** | submodule checkout `ab9b51f`（`12.0.2`，已在上游 `origin/main`）；NIF 重编，生成头 `BITCASK_VERSION_STRING "12.0.2"`。全量 `rebar3 eunit` 394/394；`rebar3 as prod compile` 零警告；`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M25-2** | 实测（`/tmp/gprof/rng.escript`，纯 KV，「写 1 条无关 key + `range_fold` 扫 1 行」每轮）：1 千 / 1 万 / 10 万 / 40 万未落盘行，12.0.1 为 0.14 / 1.44 / 14.9 / 80.1 ms，12.0.2 为 **9.9 / 10.0 / 9.4 / 12.9 µs**；无写时的 range（5 µs）与写后点查（3 µs）不变。 | ✅ |
| **M25-3** | 发版记录：`bitcask.app.src` 的 `vsn` 12.0.1 → **12.0.2**（沿用「跟上游版本号」的惯例，G10 一并并入）；CHANGELOG（中英）`[Unreleased]` → `[12.0.2]`；README（中英）项目状态与路线图索引、ROADMAP（中英）新增 12.0.2 节；`CMakeLists.txt` 子模块注释更新。 | ✅ |

---

## G10 — 图层：hub 路径性能（12.0.2）

> 2026-11-23 排查（`test/graphdb_bench` 的低度数口径没有明显浪费，问题都在 hub 上）。基准：一个顶点 2 万 / 20 万条出边，
> 4 KiB 阈值，脚本在开发机 `/tmp/gprof/hub.escript`；函数占比用 eprof。只改图层内部，盘上格式与 API 不变。
> 上游一条：写后首次 range 重排整个未落盘 memdelta，已提 libbitcask `feedbacks/2026-11-23-range-iter-after-write-resorts-memdelta.md`，上游 12.0.2 已修（见 M25）。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **G10-1** | `del_vertex` 删 hub 由 O(度数²) 降到线性：原来每轮 `all_entries` 把顶点的全部块读一遍再挑 64 个邻居；新增 `graphdb_adj:first_entries/3`（按组序逐块读，够 `batch_neighbors` 个以上不同对端就停，返回是否已读完），每轮只碰当前几个块。同一邻居在没读到的块里的边留给后面的轮；最后一轮的判定改为「已读完且剩余邻居不超过一批」。`all_entries/2` 改为 `first_entries(…, infinity)`。 | ✅ |
| **G10-2** | 分块组的直通读改按头的块目录逐块点读（`read_chunks/7`，直通与事务共用；事务读因此也在 limit 处停）。原来走前缀 `range_fold`：一次往返按批搬块（limit 10 也搬一批 4 KiB 的块），且受上游「写后首次 range 重排 memdelta」拖累。目录里有、盘上读不到的块按空处理（弱一致读；原子快照仍用 `consistent => true`）。删掉 `io_fold/4`。 | ✅ |
| **G10-3** | 读头不再为全部块 key 建表：`#vs.orig` 改存读到时的组，盘上已有的块集合只在提交时真有块要删才算。eprof：20 万度 hub 上 `degree` / `edge` / `put_edge` 约 75% 的时间原先花在这张表上。 | ✅ |
| **G10-4** | `put_edges` / `del_edges` 默认排序键由 src 改为 (src, etype, dst, rank)，仍是稳定排序（同一条边多次 upsert 最后一次生效）。只按 src 排时，hub 的一批 255 条边散在两百多个块上、每批全部重写。 | ✅ |
| **G10-5** | 去掉两处 `Acc ++ Es`（`load_group_chunks`、`check_invariants` 的 `chunk_entries`）：块数 × 条目数的拷贝，改为逆序攒、最后拼一次。 | ✅ |
| **G10-6** | 测试 `graphdb_tests` 加 3 项（用 meck 数门面调用次数 / 比写盘字节，不看墙钟）：删分块 hub 的读次数 ≤ 轮数 × (批大小 + 8)、不开 range、跨组 / 跨方向 / 自环删干净；分块组 `limit => 5` 恰好 2 次点读、`degree` 1 次、全量 / etype / 跨组 limit / 事务读结果不变、缺块跳过；dst 乱序的 hub 装载与 `sort => false` 结果相同、写盘量不到一半。全量 `rebar3 eunit` **394/394**；`rebar3 as prod compile` 零警告；`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **G10-7** | 文档：设计稿 §6.4 / §7.1 / §14（中英）、CHANGELOG（中英）`[Unreleased]`、模块注释。 | ✅ |

实测（同一台机器，改前 → 改后；hub 装载的 dst 为乱序输入）：

| 操作 | 2 万度 hub | 20 万度 hub |
|---|---|---|
| `del_vertex(hub)` | 1.11 s → 0.12 s | **450 s → 2.1 s** |
| `put_edges` 装载 hub | 0.30 s → 0.22 s | 15.3 s → 3.5 s |
| `out_edges(hub, #{limit => 10})` | 230 µs → 13 µs | 1133 µs → 30 µs |
| `degree(hub)` | 32 µs → 5 µs | 345 µs → 18 µs |
| `edge(hub, d)` | 48 µs → 12 µs | 939 µs → 32 µs |
| `put_edge(hub → 新顶点)` | 106 µs → 67 µs | 752 µs → 255 µs |
| `del_edge(hub)` | 95 µs → 52 µs | 786 µs → 240 µs |
| `out_edges(hub)` 全量 | 2.7 ms → 2.5 ms | 66 ms → 57 ms |
| 事务里 `out_edges_txn(hub)` 全量 | 11.1 ms → 4.8 ms | 646 ms → 55 ms |
| BFS 从 hub 出发 1 跳 | 13.2 ms → 7.3 ms | 238 ms → 112 ms |

`test/graphdb_bench` 两档（1 万顶点 / 5 万边、2000 顶点 / 10 万边）改前改后在噪声内：`put_edge` 54.8k → 60.6k 边/秒，`put_edges`
128.5k → 125.7k；度数 50 那档 `put_edges` 76.3k、423 B/边（M24-4 同日基线 77.8k）。没做的：读一个方向也解两个方向 / `both`
读两次头（低度数读估计 15%～25%，未实测）；大 hub 每次写边重写整个头（块目录两级化，属盘上格式变更）。

---

## G2 — 图层：写会话 / 一致性读的读集校验（12.0.1）

> keelson 适配 libbitcask 时压测确认：≤ 12.0.0 的原子批对并发读者不是整批可见。核对上游：`put_batch_atomic` 在
> `write_mu_` 内逐条 `apply_*`、读路径不拿锁；生效顺序是 key 字节序（`cask.cpp` 的 `std::map`），与 op 顺序无关 ⇒
> 图层同一顶点总是头先于块生效，「只对头设条件」（设计稿 §5.1 原推理）不成立。上游反馈 libbitcask
> `feedbacks/2026-11-20-atomic-batch-no-read-isolation.md`。上游 12.0.1（S63，见 M24）已修引擎缺陷；本图层仍把
> 读集校验作为显式防护，确定性用例同时作为 12.0.0 缺陷的回归。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **G2-1** | 写会话读集校验（`graphdb_adj`）：块读改走 `io_head`（直通 `get_with_ord` 记进 `#vs.rconds`；事务 `read_guarded` 由 bitcask_txn 登记），提交时读过的块带读到时的版本——改了的挂在 put / remove 上，没改的发 `check`，读到缺失的用 `absent`；会话读过但没改的顶点发头 + 读过块的 `check`（`guard_ops/1`）；什么都不写的会话不提交批。缺块自愈保留，但改由 `absent` 条件守住（此前只靠头条件，读到半个批会把刚建好的块写空）。删掉不再使用的 `io_get/2`、`head_cond/2`。 | ✅ |
| **G2-2** | 一致性读（`graphdb` `consistent_read`）：新增 `graphdb_adj:entries_guarded/5`（头 + 按块目录逐块带版本点读，返回读集 `check` op），读完用只含 `check` 的 `put_batch_atomic` 在写锁下校验（不写盘、等在途批整批应用完），冲突重读；只读句柄（`{error, read_only}`）不校验。替换原「读前读后比头的 LSN」。 | ✅ |
| **G2-3** | 回归 `test/graphdb_batch_isolation_tests.erl`（4 项，用裸 `bitcask:put` / `delete` 确定性地造 12.0.0 那种「读到半个批，随后批的剩余部分生效」；12.0.1 后引擎自己的批不会这样交错，但裸写仍模拟同一版本迁移）：读到旧块后块变了 ⇒ 提交冲突；读到缺块后块落盘 ⇒ 冲突、一条边不丢；会话里读过没改的顶点的块变了 ⇒ 整批冲突，无人改时照常提交、无写会话不提交；一致性读的读集校验（含 limit、未分块 / 不存在顶点、只读句柄）。**修复前前三项的提交全部返回 `ok`（会覆盖别人的块），第四项接口不存在。** | ✅ |
| **G2-4** | 文档：设计稿 §5.1 / §7.3（中英）加更正，`graphdb.erl` 一致性一节、`graphdb_adj.erl` 不变式 2 改写，CHANGELOG（中英）。 | ✅ |

---

## M24 — libbitcask 升级 12.0.0 → 12.0.1 + 原子批整批可见（12.0.1）

> submodule `62dd725` → `c364cd3`（tag `12.0.1`，上游 S63）。修复 `put_batch_atomic` 对并发读者
> 逐 key 生效的问题：现整批先裁决、再在一个索引临界区发布；merge 竞争拒批后整批重试；check-only
> 批不写字节、不分配 LSN、不升级 `bitcask.meta`。C API、既有 C++ ABI（`SOVERSION` 12）与盘上格式
> 均不变。NIF / Erlang 门面零改动，重编即得。上游实测 400 行大批 + 4 点查读者 p99 7.4 µs。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M24-1** | submodule checkout `c364cd3`（`12.0.1`）；复核实打 tag 指向该提交；NIF 全新重编，生成头 `BITCASK_VERSION_STRING "12.0.1"`。G2 的确定性 graph 回归 4/4；全量 `rebar3 eunit` 391/391。 | ✅ |
| **M24-2** | 发版记录：`bitcask.app.src` 的 `vsn` 12.0.0 → **12.0.1**；CHANGELOG（中英）`[12.0.1]`；README（中英）项目状态与路线图索引、ROADMAP（中英）新增 12.0.1 节；`CMakeLists.txt` 子模块注释更新。 | ✅ |
| **M24-3** | 同步原子批可见性语义：README / API 文档（中英）与 `bitcask` / NIF 注释改为「12.0.1 起并发读者要么整批可见、要么完全不可见；这不是快照隔离，重叠无条件提交仍后写覆盖」。 | ✅ |
| **M24-4** | `test/graphdb_bench` 对照（2026-11-23，8 vCPU）：12.0.0 基线（`c927fc2` + 子模块 `62dd725`，`git archive` 导出到 `/tmp` 独立构建）与 12.0.1（G2 + S63）用同一份脚本交替各跑 3 轮，取中位数（边/秒）。度数 5、4 KiB：`put_edge` 52.7k → 49.6k，`put_edges` 107.2k → 99.3k；度数 5、1 KiB：54.3k → 55.2k，107.3k → 111.4k；度数 50、4 KiB：`put_edge` 35.8k / 35.8k，`put_edges` 78.5k → 77.8k。一跳 0.003–0.005 ms（度数 50 约 0.01 ms）两边相同。轮间波动 ±15–30%（单轮最低 37k / 68k），两版差在噪声内：G2 的读集条件与 S63 的整批发布没有可测开销。注：本机当天整体比 §14.3（2026-11-18）慢约 20%（同轮 v1 参照也在 72–87k），绝对值不与 §14.3 直接比；基准不走 `#{consistent => true}`，一致性读的写锁校验开销未覆盖。 | ✅ |

---

## M23 — libbitcask 升级 11.1.0 → 12.0.0 + meta 字符串数组（12.0.0）

> submodule `967b5f7` → `62dd725`（tag `12.0.0`，跨上游 11.1.1 / 11.2.0）。11.1.1（S58/S59）修检索库 merge_only
> 旁车合并挂死与跨进程旁车合并后写者读不到被搬走的 key（M22-4 的阻塞解除）；11.2.0（S60/S61）新增逐字段片段与
> `update_doc`（M23-7 接入）；12.0.0（S62）meta 新增字符串数组（类型标记 5）+ `Contains` / `ContainsAny` 过滤，
> C++ `meta::MetaValue` 变体追加 `StringArray` ⇒ C++ ABI 破坏（`SOVERSION` 11→12），目录写入数组后 `bitcask.meta`
> 懒升 v7（≤ 11.2 打不开）。NIF 用的是 C++ 头面，`decode_meta` 的 `std::visit` 不补数组分支编译不过 ⇒ 本轮必须改 NIF。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M23-1** | submodule → `62dd725`（`12.0.0`）；重编后生成头 `BITCASK_VERSION_STRING "12.0.0"`。 | ✅ |
| **M23-2** | NIF：`nif_cask_meta.cpp` encode 收 `[binary()]` → `StringArray`（`[]` = 空数组；元素须全为 binary，charlist / 混合 / improper list → badarg；只在 encode 入口收，filter 字面值不收数组），decode 数组 → `[binary()]`（保持写入顺序，visitor 末分支 `static_assert` 防再漏类型）；`atoms` 加 `contains` / `contains_any`，`parse_meta_op` 映射到 `MetaOp::Contains` / `ContainsAny`，`contains_any` 与 `in` 一样取非空 `values`。 | ✅ |
| **M23-3** | `bitcask_query`：where 新增 `{F, contains, Bin}` / `{F, contains_any, [Bin, ...]}`（字面值只收 binary，否则 `bad_query`），下推成引擎 filter；BEAM 侧求值 `has/2` 与引擎同义（数组任一元素相等、单个 binary 当单元素集合、其它恒假）；既有 eq/neq/in/大小比较对数组本就按类型不匹配，无需改。`bitcask_query_index`：数组整体编码 `<<5, {1, 转义, 0, 0}×N, 0>>`（自定界）只为 `exists` 进索引，避免对数组字段 `enc/1` function_clause；contains 不选索引。 | ✅ |
| **M23-4** | 文档：`bitcask.erl` encode/decode_meta 注释、`doc/api-zh.md` / `doc/api-en.md`（Meta 过滤、encode/decode_meta、where 语义、⚠️ v7 纪元）、`CMakeLists.txt` 子模块注释。 | ✅ |
| **M23-5** | 回归：新增 `test/bitcask_meta_array_tests.erl`（7 项：往返 / 坏数组 badarg / 引擎 filter 真值表经 search_text 与 range 两路 + 重开 / 坏 filter 形态 / where 三路（range 下推、BEAM `{eq,K}`、检索下推）逐条一致 / 数组字段上的二级索引 auto 与 none 一致 + 改值 + 重建 / 索引编码自定界）；`test/bitcask_jieba_merge_tests.erl` 补 M22-4 的端到端用例 2 项：检索库 `merge/2` 整次合并返回、输入回收、重开分数逐一不变、值最新；写者开着同节点旁车合并后写者读写检索正常。全量 `rebar3 eunit` 378/378；`rebar3 as prod compile`、`xref`、`dialyzer` 干净。 | ✅ |
| **M23-6** | 发版记录：`bitcask.app.src` 的 `vsn` 11.0.0 → **12.0.0**（2026-11-20 用户定，M22 一并并入）；CHANGELOG（中英）`[Unreleased]` → `[12.0.0]`；README（中英）项目状态与路线图索引、ROADMAP（中英）新增 12.0.0 节。 | ✅ |
| **M23-7** | 接入上游 11.2.0（S60 / S61，2026-11-20 用户定形态、并入 12.0.0）：新文件 `cpp/nif/nif_cask_doc.cpp`——`cask_update_doc/3`（补丁 `#{fields => #{F => Text \| delete}, meta => #{K => V \| delete}}`，未知键 / 非 binary 名 / 除 `undefined` 外的 atom 值 → badarg；`kConditionFailed` → `{error, conflict}`；dirty IO）与 `cask_search_fields_highlight/5`（Filter + HlOpts `#{pre_tag, post_tag, fragment_size, max_fragments}`，返回 `{Key, Ord, Score, Fields, [{Field, [Snippet]}]}`；dirty IO）。meta 条目值解析抽成共用 `parse_meta_entry_value`（encode_meta 与 update_doc 共用，数组只在写入入口收）。门面 `bitcask:update_doc/3`（`not_found` 归一为 `{error, not_found}`）、`search_fields_highlight/2..5`。测试 `test/bitcask_doc_ops_tests.erl` 6 项：字段 / meta 设置删除、正文与向量保留、LSN = get_with_ord、索引跟随、空补丁、重开；错误形态；8 进程并发加键不丢更新；逐字段只标本字段词、与 attributed 一致、同序；自定义标签 + filter + 默认字段 + 冷读 + 坏选项；KV 模式 no_index。全量 eunit 384/384；prod / xref / dialyzer 干净。文档 api-zh/en、CHANGELOG / README / ROADMAP（中英）同步。 | ✅ |
| **M23-8** | 接入 `search_text_highlight`（2026-11-20 用户要求，并入 12.0.0）：`cask_search_text_highlight/4`（同在 `nif_cask_doc.cpp`，dirty IO），HlOpts 复用 `parse_hl_opts` 并只在此入口多收 `cold => load \| skip`（缺省 load，上游缺省 skip——门面取更有用的那个；上游无 filter 参数，不收 Filter）；返回 `{Key, Ord, Score, [Snippet]}`。门面 `bitcask:search_text_highlight/2,3,4`。测试 `bitcask_doc_ops_tests` 加 3 项：与 search_text 命中排序一致、标签 / 段数、热文档 skip / load 都有片段、坏选项（含 `search_fields_highlight` 不收 `cold`）；冷文档（同上游做法：目标 + 1500 篇填充，重开载段不重放）skip 空、缺省 load 补出（含正文空取命名字段）、load 不回填缓存；KV 模式 no_index。全量 eunit 387/387；prod / xref / dialyzer 干净。文档 api-zh/en、CHANGELOG / README / ROADMAP（中英）同步。 | ✅ |
| **M23-9** | 补跑（发版后，2026-11-20）：上游 `BUILD_TESTING=ON` Release `ctest`（子模块 `62dd725`，独立构建目录）**960/960** 通过（另 1 项按环境跳过、2 项保留禁用）。`graphdb_bench` 见 M24-4（与 12.0.1 对照）。 | ✅ |

---

## M22 — libbitcask 升级 11.0.0 → 11.1.0 + merge 的 dict_path 修复（并入 12.0.0）

> submodule `862d735` → `967b5f7`（`11.1.0`，上游 S57：jieba 缺词典 open 返回 `INVALID_OPTION` 不再 abort、
> `needs_merge` 用实时账本；C ABI / C++ ABI 兼容，`SOVERSION` 仍 11）。本仓库侧修 bosun 反馈
> （libbitcask `feedbacks/2026-11-19-jieba-missing-dict-aborts-process.md` 第 ②条）：`merge/2,3` 的临时
> merge_only 打开漏了 `open/2` 的缺省词典目录，带 `{analyzer, jieba}` 合并时 `dict_path` 为空；
> `dict_path` 给字符串被 NIF 静默当成没给。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M22-1** | `src/bitcask.erl`：新增 `normalize_text_opts/1`（`dict_path` 字符串按 UTF-8 转 binary、别的类型报 `{error, {invalid_option, <<"dict_path must be a binary or a string">>}}`；jieba 未给 `dict_path` 补 `priv/dict`；`synonym_file` 照旧转 binary），`open_1/2` 与 `cask_open_opts/1`（merge 用）共用；`cask_open_opts/1` 改返回 `{ok, Opts} \| {error, _}`；缺省词典路径改 `unicode:characters_to_binary`（非 ASCII 的 priv 路径不再 badarg）；`{dict_path, _}` 选项文档更新。 | ✅ |
| **M22-2** | submodule → `967b5f7`（11.1.0）。 | ✅ |
| **M22-3** | 回归 `test/bitcask_jieba_merge_tests.erl`（4 项）：jieba 库 `merge/3` 不带 `dict_path` 打开成功、检索不变；坏词典目录 open / merge 返回 `invalid_option` 且报文带缺失路径（需 11.1.0）；字符串 `dict_path` 可用；错误类型报类型错。旧门面上 4 项全红。全量 `rebar3 eunit` 369/369；`rebar3 as prod compile`、`xref`、`dialyzer` 干净。 | ✅ |
| **M22-4** | 检索库的整次 merge_only 合并在 libbitcask 11.1.0（及 11.0.0）里永久挂住（`Cask::merge` → `flush_index` 的 `wait_lsn` 无界），已提上游反馈 `feedbacks/2026-11-20-merge-only-search-merge-hangs.md`。上游 11.1.1（S58）已修，随 M23 升级解除；端到端用例见 M23-5。 | ✅（M23） |

---

## M21 — libbitcask 升级 10.0.0 → 11.0.0（11.0.0）

> submodule `46da576` → `862d735`（tag `11.0.0`）。上游 S56 是 C++ ABI
> 破坏：`FieldSegmentView` / `SealedSegment` 布局变化，`SOVERSION` 10→11。
> C API 与盘上格式零改动。`search_fields` 改为每字段跨段统计 + 字段自身
> `dl`，结果与 `search_text` 同口径；既有库分数 / 排序会变。NIF 不直接使用
> 变更后的新接口，门面零改动。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M21-1** | 影响面核对：上游只改检索段视图与 BM25 字段打分内部实现；既有 NIF 的 search 入口只透传 Cask 接口，Erlang 门面无需源码变更，本仓库随源码级依赖重编即可。 | ✅ |
| **M21-2** | submodule fetch → checkout `11.0.0`；Release 重新配置 / 构建后复核产物 SONAME `libbitcask.so.11`、库 tag `11.0.0`。 | ✅ |
| **M21-3** | 回归：`rebar3 eunit` 365/365；上游 `BUILD_TESTING=ON` Release `ctest` 933/933 通过（另 2 项默认 disabled）；`rebar3 as prod compile`、`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M21-4** | 文档：CHANGELOG / ROADMAP / README（中英）新增 11.0.0 记录，`CMakeLists.txt` 子模块注释更新；`bitcask.app.src` 的 `vsn` 10.0.0 → **11.0.0**。 | ✅ |

---

## M20 — libbitcask 升级 9.0.0 → 10.0.0（10.0.0）

> submodule `d164744` → `46da576`（tag `10.0.0`，跨上游 9.1.0）。上游 C++ ABI
> 破坏：`MetaConfig` / `MetaError` / `SearchLayerConfig` 追加成员，`SOVERSION`
> 9→10。C API 纯加法、C ABI 兼容；`bitcask.meta` 新增可选 C2 分析器记录，
> 盘上格式仍 v5/v6。NIF 不直接使用变更后的新接口，门面零改动。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M20-1** | 影响面核对：上游 9.1.0 + 10.0.0 只改 meta / 分析器 / 高亮 / 封段 fallback 与 C API 新增；既有 NIF 的 `SearchLayerConfig` 初始化路径随源码级依赖重编即可，Erlang 门面无需源码变更。 | ✅ |
| **M20-2** | submodule fetch → checkout `10.0.0`；Release 重新配置 / 构建后复核产物 SONAME `libbitcask.so.10`、库 tag `10.0.0`。 | ✅ |
| **M20-3** | 回归：`rebar3 eunit` **365/365**；上游 `BUILD_TESTING=ON` Release `ctest` 执行 **928/928** 全绿（另有 2 条保留禁用）；`rebar3 as prod compile`、`rebar3 do xref, dialyzer` 干净。 | ✅ |
| **M20-4** | 文档：CHANGELOG / ROADMAP / README（中英）新增 10.0.0 记录，`CMakeLists.txt` 子模块注释更新；`bitcask.app.src` 的 `vsn` 9.0.0 → **10.0.0**。 | ✅ |

---

## M19 — libbitcask 升级 8.1.0 → 9.0.0（9.0.0）

> submodule `13322bd` → `d164744`（tag `9.0.0`）。上游 C++ ABI 破坏：
> `bm25::DocTable` 新增带默认实现的 `fill_eval_meta()` 虚函数，`SOVERSION` 8→9。
> C API 签名 / C ABI / 盘上格式零改动；NIF 不直接使用新 C++ 接口，门面零改动。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **M19-1** | 影响面核对：上游只改向量 / `DocTable` 内部实现与公开 C++ 头新增接口；NIF / Erlang 门面无需源码变更，本仓库随源码级依赖重编即可。 | ✅ |
| **M19-2** | submodule fetch → checkout `9.0.0` → 先暂存 gitlink；Release 重新配置 / 构建后复核产物 SONAME `libbitcask.so.9`、库 tag `9.0.0`。 | ✅ |
| **M19-3** | 回归：`rebar3 eunit` **365/365**；上游 `BUILD_TESTING=ON` Release `ctest` 执行 **907/907** 全绿（另有 1 条按环境跳过、2 条保留禁用）；`rebar3 xref` / `dialyzer` 干净。 | ✅ |
| **M19-4** | 文档：CHANGELOG / ROADMAP / README（中英）新增 9.0.0 记录，`CMakeLists.txt` 子模块注释更新；`bitcask.app.src` 的 `vsn` 8.1.0 → **9.0.0**。 | ✅ |

---

## G — 图层 v2：一个顶点两个 KV（8.0.0）

> 设计 `doc/graph-adjacency-pack-design-zh.md`（§14 实现对账）。`n<vid>` 顶点 + `a<vid>`
> 邻接表头（出 / 入边组 + 度数）；hub 分块 `a<vid><dir><etype><o><r>`（下界语义）；大属性
> `p` 家族；`g` 键记布局版本与参数。写边 = 两端头的条件写 + 冲突重试。盘上破坏性变更。

| 步骤 | 内容 | 状态 |
|------|------|------|
| **G1** | `graphdb_adj`：头 / 块 / 条目编解码（定宽 / rank / 属性 / 外置属性；畸形输入一律拒绝）；读原语 `entries` / `lookup` / `counts`；IO 抽象 `{direct, H}` / `{txn, Tx, Lock}`，直通与事务共用一套逻辑。 | ✅ |
| **G2** | `graphdb_migrate:v1_to_v2/2,3` + `verify/2,3`：`e` / `ei` 两路 range 游标按 vid 归并、逐顶点 `build_vertex`、攒批写；拷贝 `n` / `t` / `tn`，丢 `et` / `deg` / `degi`；源库只读、目标非空拒绝、迁移后逐顶点核对 + 头数核对。`graphdb_analytics:materialize` 改扫 `a` 家族。 | ✅ |
| **G3** | 写会话：`put_edge`（upsert，原样存在不写）/ `del_edge`（幂等）/ `all_entries` / `commit`（每个改过的头带 `absent \| {ord,N}`）；门面 `put_edge` / `del_edge` / `put_edges` / `del_edges`（每批 ≤ 256 顶点）/ `del_vertex`（每批 64 个邻居、最后一批删头 + 顶点键，无邻接时带 `{check, 头, absent}`）；冲突重试默认 8 次、指数抖动，`retries => N \| infinity`。 | ✅ |
| **G4** | 分块：头超 `adj_inline_max` → 最大的内联组按字节装满切块（块 0 下界 (0,0)）；已有块超 `adj_chunk_max` → 切成约等大的 ⌈字节/上限⌉ 片；空块删（块 0 除外）、整组空连块 0 删；分块组缩到 `inline_max/4` 以下转回内联（滞回）；超大组块上限放宽到 组字节/1024。`consistent => true` 读：读前读后比头 LSN，撞写带抖动退避，32 次耗尽 `{error, inconsistent_read}`。 | ✅ |
| **G5** | 事务 API 改锁邻接表头（不再前缀锁），头经 `read_guarded` 读，直通 / 事务可混用；`del_vertex_txn` 单批；`check_invariants/1`（对称、Count、块目录与区间、外置属性 ⟺ p 键）；布局 `g` 键与 v1 库拒开（`{error, graph_layout_v1}`，拒开时释放写锁）。 | ✅ |
| **G6** | 测试：`graphdb_tests`（改写为 v2 + 新增 key 数、大属性生命周期、自环 / rank、批量接口、布局、16 进程直通打同一 hub、加删 + del_vertex 随机交错不变式、分块 hub 读写并发）、`graphdb_txn_tests`（直通 + 事务混写同一 hub）、`graphdb_adj_tests`（编解码往返 200 轮、字节布局、畸形输入、分块增长 / 分裂 / 回内联 / 滞回、分块顶点上的事务）、`graphdb_migrate_tests`（v1 夹具含病理 $i vid / 自环 / 平行边 / 大属性；hub 分块迁移与逐条 v2 写入逐顶点相同；守卫）。全量 `rebar3 eunit` **362/362**；`rebar3 as prod compile`（warnings_as_errors）零警告；`rebar3 do xref, dialyzer` 干净。基准 `test/graphdb_bench` 改 v2 口径 + v1 参照，结果见设计稿 §14.3：key 数降 17×（度数 5）/ 145×（度数 50），一跳 0.002–0.012 ms，度数 50 时每边日志约 3×、单边写约 0.36×。文档：设计稿状态 + §14、v1 设计稿（中英）加取代说明、README / CHANGELOG / ROADMAP（中英）。 | ✅ |
| **G7** | `put_edges` / `del_edges` 按 src 稳定排序（`sort => false` 可关）+ `batch_vids` 可调（默认 256）。同一份边：度数 5 图 84.6k → 138.7k 边/秒、261 → 134 B/边；度数 50 图 42.7k → 88.6k 边/秒（v1 的 1.05×）、941 → 420 B/边；`batch_vids => 4096`（整图一批）253k 边/秒、17 B/边。测试 `put_edges_sort_and_batch_opts_test_`（跨 src 交错重复边仍是最后一次生效、四种选项结果相同、坏选项 badarg）；基准加两条对照。全量 eunit **363/363**。2026-11-18 用户定：默认 `batch_vids` 保持 256（离线装载按需调大）。 | ✅ |
| **G8** | 自审修两处：① `encode_head` 的组数字段 16 位，超 65535 组原会静默截断写坏 → 改为报错（`finalize` 返回 `{error, {too_many_groups, Vid}}`）；② `read_guarded` 守卫过、但只由 `index_fun` 写的 key 会同时出 check 与 put，被 TxnCask 判重复 key → 条件改挂在 index op 上。各补一例测试；全量 eunit **365/365**，prod 编译、xref、dialyzer 干净。 | ✅ |
| **G9** | 自审小问题全修：① 同一会话里新建又删掉的块不再发删除（只删读到时盘上已有的块）；② 图参数去掉 `persistent_term` 缓存，改为每次写会话读 `g`（低度数逐条加边约 −5–10%：68–77k → 65k 边/秒），`bitcask:close` 关库不留残留、绕过 `graphdb:open` 的句柄也按建库参数写；③ v1 探测要求出边 key 配对的 `ei` 也在（最多核对 64 条），应用的 29 字节 "e…" key 不再误判；④ `del_vertex/3`（`retries`、`batch_neighbors => N \| infinity`），`n<V>` 删除不带条件写进文档（后写胜出，同 `bitcask:delete`）；⑤ 事务读分块组改按块目录点读，不拿前缀锁。新增 3 例测试 + 1 处断言；全量 eunit **368/368**，prod 编译、xref、dialyzer 干净。2026-11-18 用户定：保持随用随读 `g`，不改回缓存。 | ✅ |

> 2026-11-18 用户定：版本号 **8.0.0**；分块阈值默认 **4 KiB**；`edges_by_type` 降为全扫描
> **接受**。英文版 v2 设计稿 `doc/graph-adjacency-pack-design-en.md` 已补（2026-11-18）。

---

## 明确排除（V7+ 或永久取消）

| 条目 | 决策 | 理由 |
|------|------|------|
| Product Quantization (PQ) codebook | ❌ V7+ | 离线训练管线是独立项目；V6.4.1 留 seam |
| HNSW 外存 mmap | ❌ V7+ | V3.5 BCVS 已给 46×；100M+ 规模问题是另一类设计 |
| ord 重编号 | ❌ 正式取消 | format "never reused" 约束正确；gap 测量结论正式取消 |
| wildcard trie/FST/DAWG | ❌ V7+ | 中缀全扫 141μs 已亚毫秒，suffix array/n-gram 收益用户无感知，工程 ROI 不足 |
| value 压缩 zstd/LZ4 | ❌ 永久取消 | P6 mmap 零拷贝读路径已全量落地，压缩破坏 mmap 直接映射，不可逆 |
| A4-P2 live gate re-open | ❌ 永久取消（被 P14e 取代） | P14e S4 统一 checkpoint + 自门模型已实现水位恢复；docmap 作为 search.ckpt 段持久化，4-way 配对门删除 |
| WAL group-commit 跨线程 | ❌ 永久取消（被 P14e 取代） | P14e S6 删除整个 WAL 系统，统一 checkpoint 替代增量 WAL 持久化，无 WAL 可优化 |
