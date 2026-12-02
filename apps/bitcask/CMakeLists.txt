cmake_minimum_required(VERSION 3.20)
project(bitcask CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

# 根 cmake/ 只放本仓库自己的模块（FindErlang）。⚠️ 别在这里放与 libbitcask
# 同名的模块：本行先 APPEND，libbitcask 后 APPEND 自己的 cmake/，同名时根的
# 这份先被找到——以前根目录留着一份旧的 BitcaskSanitizers.cmake（没有 MSVC
# 分支），libbitcask 的 include(BitcaskSanitizers) 实际加载的是它。已删除。
list(APPEND CMAKE_MODULE_PATH "${CMAKE_SOURCE_DIR}/cmake")
find_package(Erlang REQUIRED)

# Output the NIF .so directly into priv/.
set(BITCASK_PRIV_DIR "${CMAKE_SOURCE_DIR}/priv")
file(MAKE_DIRECTORY "${BITCASK_PRIV_DIR}")

# ---------------------------------------------------------------------------
# libbitcask — git submodule at third_party/libbitcask (15.0.0, commit 810b9c2)。
# 提供 C++ 核心库全部 target（bitcask_cask, bitcask_keydir, ...）。
#
# ⚠️ 6.2.1 起**不再需要 third_party 符号链接**。此前 libbitcask 的
# CMakeLists.txt 用 CMAKE_SOURCE_DIR 引用自己的 third_party/ 依赖，被
# add_subdirectory 进来时那个变量指的是**本仓库根**，于是要把
# libbitcask/third_party/* 逐个链射到本仓库 third_party/* 下才找得到。
# 上游改成 PROJECT_SOURCE_DIR 后路径自解析（且覆盖了链接方案从没覆盖到的
# third_party/zlib），那段 file(CREATE_LINK) 已删除。旧检出里遗留的
# third_party/{utf8proc,cppjieba,...} 符号链接无害，删掉即可。
# v1.1.0 新增 unordered_dense（KeyDir 稠密扁平表）依赖。
# v3.0.0：破坏性 ABI 变更（SOVERSION 1→3），同义词词典改为 open-time 不可变
# 配置（CaskOptions::synonym_map），运行期 set_synonym_map 已删除。
# v3.1.0：向后兼容功能新增（SOVERSION 保持 3、ABI 未破坏）——read 句柄默认上限
# （max_read_handles=0 改为按 RLIMIT_NOFILE 自动推导，unlimited 显式不限）、reducer
# 线程内自动 compaction（auto_compact_dead_ratio）、CaskError::kClosed。
# v4.0.0：破坏性 ABI 变更（SOVERSION 3→4，bitcask_options_t 布局变更；源码级
# 向后兼容，重编即可）——向量双引擎 vector_engine（hnsw 默认 / ivfrq 磁盘档 /
# diskann 实验性，建库选定持久化进 meta，不符 → mode_mismatch）、AVX2 int8
# 内核 + HNSW 混合精度建图导航（hnsw_build_nav_int8，默认开）、向量 ckpt
# 崩溃恢复有界（vector_rebase_min_docs）、search_layer.hpp 拆分为
# search_config.hpp（NIF include 已随迁）。
# ⚠️ 盘上格式：bitcask.meta 升至 v3（加 CRC），本版写出的库不能被 3.0.0 打开（反向
# 兼容旧库读）。升级请单向进行。
# v4.1.0：纯修复 + 内部重构（SOVERSION 保持 4、ABI 未破坏、盘上格式不变）——
# Phase 5/6 深度审计：IndexPool::submit 计数泄漏 + unregister_lib 无界 flush
# 导致的进程级挂死、RowChunks/MmapSegment 分配抛出泄漏、hnsw 三处原子写
# rename 前补 fdatasync（此前无 sync，崩溃即半截文件）。公开 API 零变更，
# NIF 无需改动（仅被移除的 meta_codec::detail::vbyte_* / to_codepoints_reuse
# 等内部符号，NIF 全未引用）。
# v5.0.0：64 位时间戳 flag-day（SOVERSION 4→5，ABI + 盘上格式双破坏）。
# 6.0.0：一次跨上游 5.1.0 + 6.0.0 两版。ABI 破坏（CaskOptions 新增
# keydir_cache_entries → 结构体布局变更，SOVERSION 5→6），但本仓库是源码级
# 依赖（add_subdirectory），重编即可，不存在链接旧 .so.5 的问题。
# 新增可用的公开 API：Cask::make_range_iter / CaskRangeIter（OKI 有序范围
# 查询）、Cask::put_batch_atomic（引擎原子批）、TxnCask（多键事务）——三者
# 都已在 cpp/nif/nif_cask_range.cpp 与 nif_cask_batch.cpp 里开到 Erlang 侧。
# ⚠️ 盘上格式：上游 5.1.0 的 hint 内嵌 ord flag-day 把 bitcask.meta v4 → v5，
# **本仓库 5.x 写出的目录必须先离线迁移**才能被本版打开：
#     _build/cmake/libbitcask-build/bitcask_migrate hintord <src> <dst>
# 非破坏性（data 硬链接、字节零改动，只重生成 hint + meta），幂等可重跑。
# 6.0.0 自身新增的 BCOK v2 / BCOM v2-v3 / BCKS v4 都是派生缓存演进，旧版遇到
# 即弃用重建，不需要迁移。
# 6.1.0：MINOR，纯增量（新枚举值**追加在 CaskError 尾部**，既有值不动 →
# C API 映射不偏移，ABI 未破坏）。OKI 不可用按成因拆两个码：
# kNoIndex（RO/merge_only 打开无 OKI 的目录 = 本就不建）与新增的
# kIndexRebuildFailed（可写 open 试建而败 = IO/环境问题）。NIF 侧新增
# `index_rebuild_failed` atom 映射；无盘上格式变更、无迁移。
# 6.2.0：Windows 移植（MSVC 原生 x64）+ I/O 稳健性收口。C API 与 C++ 公开
# 头的签名/枚举/结构体布局零改动（SOVERSION 保持 6），盘上格式不动、无迁移。
# 对本仓库是纯收益：撕裂尾部覆盖（崩溃后尾部半条 record 不再当有效数据）、
# 全库裸 POSIX 调用收进 bitcask::io seam、SIMD 改运行期 CPU 探测 + 按 ISA
# 分 TU。新增 third_party/zlib 子模块（仅 Windows 自带 zlib 那一支用；
# Linux 仍走系统 find_package(ZLIB)）——rebar.config 的 pre_hook 本来就是
# `--recursive`，会自动带上。
# ⚠️ 唯一对外可见的行为变化：bitcask.write.lock / merge.lock 的内容多了
# **第二行**——进程实例令牌（防 PID 复用误判 stale lock，POSIX 恒为 "0"）。
# 格式 "<pid> <activefile>\n<token>\n"，两个解析器都只看首行，新旧双向兼容；
# 本仓库只有 test/bitcask_cpp_cask_gap_tests.erl 断言过行数，已随之更新。
# 6.2.1：PATCH，只动构建系统——libbitcask 全部路径改用 PROJECT_SOURCE_DIR /
# PROJECT_BINARY_DIR，被 add_subdirectory 嵌入时不再解析到下游仓库树里。
# 这正是本文件上面那段符号链接 workaround 的成因，随本次升级一并删除。
# 6.2.2：PATCH，纯可移植性——把库编译到 libc++（FreeBSD 15 / macOS）上。
# 公开头有改动但**只换类型别名**：四处 std::atomic<std::shared_ptr<T>> 站点
# （vector_plugin 的 hnsw_、text_plugin 的 building 槽、oki_state 的
# runs_snap_、sealed_segment_vector_plugin 的 sealed_/window_）改走新头
# bitcask/detail/atomic_shared_ptr.hpp 的 AtomicSharedPtr<T>——libstdc++ 上
# 它就是 std::atomic 的 alias，**本仓库（GCC/libstdc++）逐字零变化**，
# 无 ABI/行为影响；libc++ 缺 P0718R2 偏特化，那边落到互斥量兜底实现。
# 另有 hnsw adj_load 去掉 atomic_ref 的 const（libc++ 不接受 const 特化）、
# bundled oneTBB 头改标 SYSTEM（-Werror 在没有系统 TBB 的平台上才可用）。
# C API 零改动，SOVERSION 保持 6，盘上格式不动、无迁移。
# 6.3.1：跨上游 6.3.0 + 6.3.1 两版。文本底座 utf8proc → **ICU**（S38）：
# NFKC_Casefold、字符属性与文本编码转换（GB18030 等）改由 ICU 提供，
# **新增构建依赖**——BITCASK_ICU_PROVIDER=auto（默认）先找系统 ICU 开发包
# （libicu-dev，要求 ≥ 60），没有才回落 vendored third_party/icu 子模块
# （380 MB，.gitmodules 标 update = none，`--recursive` 有意跳过，要用需
# 按 -c submodule.third_party/icu.update=checkout 显式拉）。CI 的 apt 列表
# 随之补 libicu-dev。C API 纯增量（S39：bitcask_put_doc_ex 多字段文档、
# meta 编解码、search_text_ex / search_phrase_ex / bool_search_ex 分页、
# bitcask_search_text_highlight 高亮），既有签名/枚举/结构体布局零改动，
# SOVERSION 保持 6，NIF 源码零改动。盘上格式：bitcask.meta 保持 v5/v6，
# 保留字节 [12]/[13] 现记建索引时的 ICU/Unicode 主版本（全零=未记录的
# 零升级模式，无迁移）；运行期版本不一致只经 log_fn 告警、不拒开。
# ⚠️ 索引可复现性：分词 = NFKC_Casefold 表 = ICU 版本，系统 ICU 随发行版
# 漂移时新旧文档可能切成不同 term（召回悄悄变少、无显式症状）；要钉死
# 版本用 -DBITCASK_ICU_PROVIDER=vendored。
# 6.7.0：C API 纯加法（bitcask_shutdown 拆进程级后台线程供宿主 dlclose，
# 新错误码 BITCASK_ERR_BUSY=15）+ 4 个 C API 内部助手不再泄进动态符号表。
# NIF 不走 C API；on_unload 照 bitcask_shutdown 的步骤拆 Search 池 + tbb::finalize
# （cpp/nif/nif_main.cpp）。SOVERSION 保持 6，盘上格式不动。
# 6.7.1：纯缺陷修复——Windows 上 merge 后 close 不删退休数据文件（排水排在
# 释放 mmap 读句柄之前，DeleteFileW 对被映射文件必败；挪后 + 滞留路径记
# log_error）。C API 零改动、NIF 零改动；Linux 上 unlink 映射文件本就成功。
# 6.8.0：MINOR，纯增量（C API 新结构 + 新函数；既有 get / search_fields 布局
# 与语义零改动，SOVERSION 保持 6，盘上格式不动）。C++ 新增 get_doc 读回
# 命名字段与 search_fields_attributed 字段命中归属；本仓库分别透传为
# `bitcask:get_doc/2` 与 `bitcask:search_fields_attributed/2,3,4`。
# 6.8.1：PATCH，纯内部内存结构变更——全局 DocMap 改为 live-only store，热点
# 覆盖写内存随 live docs 而非历史写入增长。C API / 公共头签名、checkpoint
# sidecar 格式与盘上格式零改动；NIF / Erlang 代码零改动，重编即得。
# 6.9.0：MINOR，公共 C++ / C API 既有签名与 ABI 零破坏（SOVERSION 保持 6；
# 新 CaskError::kIndexCorrupt / BITCASK_ERR_INDEX_CORRUPT 追加在尾部）。上游
# OKI-only 架构把 KeyDir/hint 写路径退役，BCOK v3 sparse CRC + BCOM v4 提交点
# 让健康目录 data-only 恢复；索引读回 key/ord 不一致时新增 `index_corrupt`
# 错误原子。NIF 的共享 registry 改持 IndexRegistry，fold start 的历史
# out-of-date 分支消失；`keydir_cache_entries` 字段保留作恢复档位。
# 6.9.1：PATCH，正式收录 6.9.0 后的本地 merge-only readiness 修复
# （50417f4 → 8de3319），子模块回归上游 tag（66609a7）。公共 C++ / C API、
# 盘上格式与 ABI 零改动，SOVERSION 保持 6；NIF / Erlang 门面零改动。
# 7.0.0：C++ ABI 破坏（SOVERSION 6→7）——StatusInfo 追加 OKI 归并诊断字段，
# OkiState / ReadView / OkiMergeCursor 接口与布局变更；本仓库是源码级依赖
# （add_subdirectory），重编即可。C API 既有签名零增删改；盘上格式零改动
# （manifest v4 / run v3，新旧可互开，无迁移）。核心 NIF 不直接使用这些
# 内部 C++ 接口，Erlang / NIF 门面零改动。
# 7.0.1：PATCH——修复迭代器用过之后再写一次导致 flush_index 永久阻塞的问题。
# C API 签名、盘上格式与 SOVERSION 零改动；NIF / Erlang 门面零改动，重编即得。
# 7.0.2：PATCH——Windows atomic_rename 对共享冲突做有界重试；MSVC 的大端
# 读取改用 std::byteswap。C API 签名、盘上格式与 SOVERSION 零改动；Linux /
# macOS 行为不变，NIF / Erlang 门面零改动，重编即得。
# 7.0.3：PATCH——索引管线改为 key + LSN 裁决与分片并发应用，修复大 put_batch
# 死锁、close 逃生门、checkpoint 水位高估与旧 OKI BM25 分数漂移。C API 签名、
# 盘上格式与 SOVERSION 零改动；NIF 必须与头文件同版重编，Erlang 门面新增
# index_stale_dropped/1 诊断。
# 8.0.0：MAJOR（SOVERSION 7→8）——S46 原子批条件写。C API 纯加法（错误码 17 +
# bitcask_cond_op_t + *_cond 函数）；C++ 头面 BatchOp / TxnOp 追加 expect /
# expect_ord、新 op 型 kCheck、put_batch_atomic / TxnCask::commit 追加可空出参
# BatchOutcome*——源码兼容、C++ ABI 变化，重编即可。盘上格式零改动。NIF 接入：
# 批 op 认 {put,K,V,Cond} / {remove,K,Cond} / {check,K,Cond}，冲突映射为
# {error, {conflict, OpIndex}}；新增 cask_get_ord/2、cask_put_batch_atomic/3。
# 9.0.0：C++ ABI 破坏（SOVERSION 8→9）——bm25::DocTable 新增带默认实现的
# fill_eval_meta() 虚函数，HNSW / DiskANN 过滤检索改遍历期过滤，merge 后
# clone_live 做连通性重连。本仓库是源码级依赖，重编即可；C API 签名、C ABI、
# 盘上格式零改动。NIF / Erlang 门面零改动。
# 10.0.0：跨上游 9.1.0 + 10.0.0 两版。C++ ABI 破坏（SOVERSION 9→10）——
# MetaConfig / MetaError / SearchLayerConfig 追加成员；bitcask.meta 新增可选
# C2 分析器记录，ngram 高亮偏移与多词 / 重叠高亮修复，旧封段 fallback 不再写
# 进进程 CWD。C API 纯加法、C ABI 兼容，盘上格式仍 v5/v6。本仓库 NIF /
# Erlang 门面零改动，源码级依赖重编即可。
# 11.0.0：C++ ABI 破坏（SOVERSION 10→11）——`FieldSegmentView` 追加 `live`、
# `SealedSegment` 追加字段级打分状态，`search_fields` 改用每字段跨段统计与
# 字段自身 dl；结果修成与 `search_text` 同口径，既有库分数 / 排序可能变化，
# 无旧口径开关。C API 与盘上格式零改动。本仓库 NIF / Erlang 门面零改动，
# 源码级依赖重编即可。
# 11.1.0 / 11.1.1 / 11.2.0：ABI 兼容（SOVERSION 11）——jieba 缺词典报错不 abort、
# needs_merge 用实时账本；检索库 merge_only 旁车合并不再挂死、跨进程旁车合并后
# 写者自愈；新增逐字段片段与 update_doc（12.0.0 起 NIF 已接：cask_update_doc /
# cask_search_fields_highlight，见 cpp/nif/nif_cask_doc.cpp）。
# 12.0.0：C++ ABI 破坏（SOVERSION 11→12）——meta::MetaValue 变体追加
# StringArray；meta 新类型标记 5、MetaOp::Contains / ContainsAny；目录写入数组
# 后 bitcask.meta 懒升 v7（≤ 11.2 打不开）。NIF 的 decode_meta visitor 补了数组
# 分支（不补编译不过），encode_meta / filter 接入数组与 contains / contains_any。
# 12.0.1：ABI / C API / 盘上格式不变（SOVERSION 12）——S63 原子批先裁决、再在一个
# 索引临界区整批发布；并发读者不再看到半个批。merge 竞争拒批后整批重试；check-only
# 批承诺不写字节、不分配 LSN、不升级 bitcask.meta。
# 12.0.2：ABI / C API / 盘上格式不变（SOVERSION 12）——S64 范围迭代器的 memdelta 排序
# 视图改增量维护：每次写之后的第一次 range / 迭代不再整份拷贝 + 重排未落盘的行。
# 12.0.3：ABI / C API / 盘上格式不变（SOVERSION 12）——S65 点查命中提速：memdelta 点查
# 索引换开放寻址平表；活跃文件的命中读走只读映射（仅 Linux / FreeBSD），不再每次 pread。
# 12.1.0：既有 ABI / C API / 盘上格式不变（SOVERSION 12），有新增入口——S67 恢复不再截断
# 已封口的数据文件（坏区跳过）、带过滤的 HNSW 检索回满、Cask::rank_by_vector（NIF 的
# cask_vector_rank 用它）；S66 行落进 run 之后的点查提速。
# 13.1.0（跨 12.2.0 / 13.0.0 两版）：C++ ABI 破坏（SOVERSION 13，本库从源码编、静态带入，无影响），
# C API 与盘上格式不变——S69 原子批删除的批头区间（本库提的反馈）、S70 memdelta 落段挪到后台线程、
# S71 / S76 全表扫描与 range 按视图位置映射读（range 语义变成快照）、S73 重开重放不再回填原文缓存、
# S75 扫描免分配批视图（本库没用）。
# 13.2.0：既有 C / C++ ABI 与盘上格式不变（SOVERSION 13），纯新增——S80 Cask::analyze_text /
# Cask::term_stats（NIF 的 cask_analyze / cask_term_stats 用，见 cpp/nif/nif_cask_text.cpp）；
# S81 统计重定基准（封口 / 段合并 / 段全死）时查询缓存整体失效。
# 14.0.0：C++ ABI 破坏（SOVERSION 14，本库从源码编、静态带入，无影响），C API 只追加、盘上格式不变——
# S82 布尔 / 短语 / 近邻 / 模糊 / 通配检索改用全局 N / avgdl / df 打分（本库提的反馈：封口前各分片
# building 段分数不可比）；S75-3 CaskRangeIter::next_batch_view（NIF 的 cask_range_next_batch 用它，
# 见 cpp/nif/nif_cask_range.cpp）。
# 15.0.0：C++ ABI 破坏（SOVERSION 15，本库从源码编、静态带入，无影响），C API 只追加、盘上格式不变——
# S83 多字段 BM25F 检索（NIF 的 cask_search_fields_bm25f 用它，见 cpp/nif/nif_cask.cpp）。

# ---------------------------------------------------------------------------
add_subdirectory("${CMAKE_SOURCE_DIR}/third_party/libbitcask"
                 "${CMAKE_BINARY_DIR}/libbitcask-build")

# ---------------------------------------------------------------------------
# llama.cpp — 本地嵌入后端，git submodule at third_party/llama.cpp（tag v1.0.0）。
#
# **默认关**。打开：cmake -DBITCASK_WITH_LLAMA=ON。理由不是保守，是成本：
# 打开之后 priv/ 下会多出 ggml-base + 14 个 CPU 变体 + llama 一组共享库，首次
# 全量编译是分钟级。核心 NIF（priv/bitcask_cpp.so）与它**完全无关**，不链接
# 任何 ggml 符号——关掉这个开关时本仓库的构建与从前一字不差。
#
# 产物是**独立的第二个 NIF**：priv/bitcask_llama.so ← cpp/llama/。
# 布局与调用约定见 cpp/llama/CMakeLists.txt 与 nif_llama.cpp 的头注释。
# ---------------------------------------------------------------------------
option(BITCASK_WITH_LLAMA "Build the local llama.cpp embedding NIF (priv/bitcask_llama.so)" OFF)

if(BITCASK_WITH_LLAMA)
    if(NOT EXISTS "${CMAKE_SOURCE_DIR}/third_party/llama.cpp/CMakeLists.txt")
        message(FATAL_ERROR
            "BITCASK_WITH_LLAMA=ON 但 third_party/llama.cpp 是空的。先拉子模块：\n"
            "  git submodule update --init third_party/llama.cpp")
    endif()

    # ⚠️ 这三个开关是**一组**，缺一个就没有意义（ggml 自己也会检查：
    #    ALL_VARIANTS 没有 BACKEND_DL 是 FATAL_ERROR）：
    #      GGML_NATIVE=OFF + GGML_BACKEND_DL=ON + GGML_CPU_ALL_VARIANTS=ON
    #    GGML_NATIVE 默认 ON，会按**构建机**的指令集编译，产物在老 CPU 上是
    #    SIGILL 当场崩，不是降速——而 BEAM 里一个 SIGILL 就是整个 node 没了。
    set(GGML_NATIVE            OFF CACHE BOOL "" FORCE)
    set(GGML_BACKEND_DL        ON  CACHE BOOL "" FORCE)
    set(GGML_CPU_ALL_VARIANTS  ON  CACHE BOOL "" FORCE)

    # ⚠️ BUILD_SHARED_LIBS 是**必须**的，不是偏好：GGML_BACKEND_DL 要求
    #    ggml-base 是共享库，运行时 dlopen 进来的变体要回头解析它的注册表符号。
    set(BUILD_SHARED_LIBS      ON  CACHE BOOL "" FORCE)

    # 只要推理内核。COMMON 是 Jinja 模板那一层（chat/tool 方言），嵌入用不上；
    # 关掉省掉 arg/download/console/sampling 一整串。
    # ⚠️ 前两个默认值会破坏离线构建：LLAMA_USE_PREBUILT_UI 会在构建期从 HF
    #    Bucket **下载** Web UI，LLAMA_OPENSSL 会 find_package(OpenSSL)。
    set(LLAMA_BUILD_COMMON     OFF CACHE BOOL "" FORCE)
    set(LLAMA_BUILD_TESTS      OFF CACHE BOOL "" FORCE)
    set(LLAMA_BUILD_TOOLS      OFF CACHE BOOL "" FORCE)
    set(LLAMA_BUILD_EXAMPLES   OFF CACHE BOOL "" FORCE)
    set(LLAMA_BUILD_SERVER     OFF CACHE BOOL "" FORCE)
    set(LLAMA_BUILD_APP        OFF CACHE BOOL "" FORCE)
    set(LLAMA_BUILD_UI         OFF CACHE BOOL "" FORCE)
    set(LLAMA_USE_PREBUILT_UI  OFF CACHE BOOL "" FORCE)
    set(LLAMA_OPENSSL          OFF CACHE BOOL "" FORCE)
    set(LLAMA_CURL             OFF CACHE BOOL "" FORCE)

    # -----------------------------------------------------------------------
    # GPU 后端：CUDA（NVIDIA）
    #
    # BITCASK_LLAMA_CUDA = AUTO（默认）| ON | OFF
    #   AUTO — 找得到 CUDA Toolkit 就开，找不到就静静地只用 CPU（但会打一条
    #          STATUS 说明，别让"没用上卡"变成无声的事）。
    #   ON   — 硬要求，找不到 Toolkit 直接 FATAL_ERROR。CI / 发布构建用这个：
    #          AUTO 在缺 toolkit 的机器上会**悄悄**产出一个纯 CPU 的包，而那种
    #          包与 GPU 包长得一模一样。
    #   OFF  — 不编。
    #
    # bitcask 是跑在服务器上的产品，取舍是**性能优先，体积不是约束**，所以：
    #   * 默认 AUTO 而不是 OFF——有卡就用上；
    #   * CUDA 架构列表用 ggml 的默认值（GGML_NATIVE=OFF 时它给的是
    #     50/61/70/75/80-virtual + 86/89-real + 90-virtual + Blackwell，覆盖
    #     Maxwell 到 Blackwell 的一整条线），不收窄成 native。产物大得多，但
    #     "换一台机器就 SIGILL / 没有可用 kernel"这类事不会发生。
    #     要收窄自己设 -DCMAKE_CUDA_ARCHITECTURES=89-real 之类。
    #
    # ⚠️ **GGML_STATIC 不能用**（试过）：它在 ggml/src/CMakeLists.txt:116 加的是
    #    全局 `add_link_options(-static)`，与我们必须开的 BUILD_SHARED_LIBS=ON
    #    直接冲突。所以 libggml-cuda.so 是**动态**链 cudart / cublas /
    #    cublasLt 的，目标机上必须有这三个 .so —— 见 cpp/llama/CMakeLists.txt
    #    里把它们平铺进 priv/ 的那一段。
    # -----------------------------------------------------------------------
    set(BITCASK_LLAMA_CUDA "AUTO" CACHE STRING
        "CUDA backend for the local embedder: AUTO | ON | OFF")
    set_property(CACHE BITCASK_LLAMA_CUDA PROPERTY STRINGS AUTO ON OFF)
    string(TOUPPER "${BITCASK_LLAMA_CUDA}" _bitcask_cuda_mode)

    if(_bitcask_cuda_mode STREQUAL "AUTO" OR _bitcask_cuda_mode STREQUAL "ON")
        # 自己先找一遍，**不要**等 ggml 那边 find_package 失败——它那条路的表现
        # 是"GGML_CUDA=ON 但 ggml-cuda target 根本没建出来"，构建全绿、跑起来
        # 没有 GPU 后端，正是本文件到处在防的那种静默失败。
        find_package(CUDAToolkit QUIET)
        if(CUDAToolkit_FOUND)
            set(GGML_CUDA ON CACHE BOOL "" FORCE)
            set(BITCASK_LLAMA_CUDA_ENABLED ON)
            message(STATUS
                "bitcask_llama: CUDA backend ON (CUDA Toolkit ${CUDAToolkit_VERSION} "
                "at ${CUDAToolkit_LIBRARY_ROOT})")
        elseif(_bitcask_cuda_mode STREQUAL "ON")
            message(FATAL_ERROR
                "BITCASK_LLAMA_CUDA=ON 但找不到 CUDA Toolkit。\n"
                "装上 toolkit（nvcc + cublas 开发包），或者设 "
                "-DBITCASK_LLAMA_CUDA=OFF / AUTO。\n"
                "先跑 scripts/detect-llama-backends.sh 看这台机器缺什么。")
        else()
            message(STATUS
                "bitcask_llama: CUDA backend OFF (AUTO: no CUDA Toolkit found). "
                "CPU only -- run scripts/detect-llama-backends.sh to see why.")
        endif()
    endif()

    # -----------------------------------------------------------------------
    # GPU 后端：Vulkan（非 NVIDIA 卡的路，AMD / Intel / 以及 NVIDIA 也能跑）
    #
    # BITCASK_LLAMA_VULKAN = AUTO（默认）| ON | OFF，语义与 CUDA 那组一致。
    #
    # ⚠️ **AUTO 必须把两个依赖都确认到位再开。** ggml-vulkan 的 CMakeLists 里
    #    那两句都是 REQUIRED：
    #        find_package(Vulkan COMPONENTS glslc REQUIRED)
    #        find_package(SPIRV-Headers CONFIG REQUIRED)
    #    只探到其中一个就把 GGML_VULKAN 打开的话，AUTO 会**直接把构建炸掉**
    #    ——而 AUTO 的全部意义就是"没有就安静地不编"。
    #
    # 与 CUDA 同时开是允许的，而且是有意义的（一台机器可能既有 N 卡又有核显）。
    # ⚠️ 但两个后端会**各自枚举同一张物理卡**，运行期必须显式选设备，不能让
    #    llama 按 devices=NULL 把同一张卡当成两张去切分 —— 见
    #    cpp/llama/nif_llama.cpp 的 select_devices()。
    # -----------------------------------------------------------------------
    set(BITCASK_LLAMA_VULKAN "AUTO" CACHE STRING
        "Vulkan backend for the local embedder: AUTO | ON | OFF")
    set_property(CACHE BITCASK_LLAMA_VULKAN PROPERTY STRINGS AUTO ON OFF)
    string(TOUPPER "${BITCASK_LLAMA_VULKAN}" _bitcask_vk_mode)

    if(_bitcask_vk_mode STREQUAL "AUTO" OR _bitcask_vk_mode STREQUAL "ON")
        if(DEFINED ENV{VULKAN_SDK})
            list(APPEND CMAKE_PREFIX_PATH "$ENV{VULKAN_SDK}")
        endif()
        find_package(Vulkan QUIET COMPONENTS glslc)
        find_package(SPIRV-Headers QUIET CONFIG)

        set(_vk_missing "")
        if(NOT Vulkan_FOUND)
            list(APPEND _vk_missing "Vulkan loader/headers")
        endif()
        if(NOT Vulkan_glslc_FOUND)
            list(APPEND _vk_missing "glslc (shaderc)")
        endif()
        if(NOT SPIRV-Headers_FOUND)
            list(APPEND _vk_missing "SPIRV-Headers")
        endif()

        if(NOT _vk_missing)
            set(GGML_VULKAN ON CACHE BOOL "" FORCE)
            set(BITCASK_LLAMA_VULKAN_ENABLED ON)
            message(STATUS "bitcask_llama: Vulkan backend ON (glslc at ${Vulkan_GLSLC_EXECUTABLE})")
        elseif(_bitcask_vk_mode STREQUAL "ON")
            string(REPLACE ";" ", " _vk_missing_str "${_vk_missing}")
            message(FATAL_ERROR
                "BITCASK_LLAMA_VULKAN=ON 但缺：${_vk_missing_str}\n"
                "装 Vulkan SDK（或发行版的 vulkan-headers / shaderc /"
                " spirv-headers 开发包），或设 -DBITCASK_LLAMA_VULKAN=OFF / AUTO。\n"
                "先跑 scripts/detect-llama-backends.sh 看这台机器缺什么。")
        else()
            string(REPLACE ";" ", " _vk_missing_str "${_vk_missing}")
            message(STATUS
                "bitcask_llama: Vulkan backend OFF (AUTO: missing ${_vk_missing_str})")
        endif()
    endif()

    if(NOT BITCASK_LLAMA_CUDA_ENABLED AND NOT BITCASK_LLAMA_VULKAN_ENABLED)
        message(STATUS
            "bitcask_llama: no GPU backend will be built -- CPU only. "
            "Run scripts/detect-llama-backends.sh to see what this machine is missing.")
    endif()

    # ⚠️ llama.cpp 的 CMakeLists **没有** set(CMAKE_CXX_STANDARD ...)——它把这件
    #    事留给 LLAMA_STANDALONE 那条路。所以 add_subdirectory 进来时它一声不响
    #    地继承本仓库的 C++23，而它的源码是按 C++17 写的（`u8"..."` 字面量在
    #    C++20 起是 char8_t，一路 error）。收窄到 17，出来再还回去。
    set(CMAKE_CXX_STANDARD 17)
    add_subdirectory("${CMAKE_SOURCE_DIR}/third_party/llama.cpp"
                     "${CMAKE_BINARY_DIR}/llama-build" EXCLUDE_FROM_ALL)
    set(CMAKE_CXX_STANDARD 23)

    # ⚠️ BUILD_SHARED_LIBS 是**目录作用域会继承的全局变量**，上面那个 FORCE 会被
    #    后面每一个 add_subdirectory 看见——不收回去的话 cpp/ 下的 target 以及
    #    将来新增的依赖会跟着从静态变成共享。这里 libbitcask 已经在上面加完了
    #    （它的 add_library 全部显式 STATIC，本来就不受影响），但别指望这一点。
    set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
endif()

enable_testing()
add_subdirectory(cpp)

message(STATUS "bitcask: C++${CMAKE_CXX_STANDARD}, ERTS ${Erlang_ERTS_VERSION}, headers at ${Erlang_INCLUDE_DIR}")
