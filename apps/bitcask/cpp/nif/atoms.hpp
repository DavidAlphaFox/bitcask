// 缓存的 atom 集合，跨多个 NIF 翻译文件复用。on_load 时一次性 enif_make_atom
// 全部建好，避免每次 NIF 调用都重新创建 atom。
//
// === 线程模型 ===
// atoms() 返回静态单例，仅在 on_load 阶段被 init() 写入；之后所有 NIF
// 入口仅读取——「单写多读」且写入早于任何读取，是 race-free 的常见模式。
//   - atoms().init(env)：仅 on_load 单线程调用一次。
//   - atoms() / errno_*: 可重入、线程安全、无锁。

#pragma once

#include <erl_nif.h>

namespace bitcask::nif {

// 所有 NIF 入口可能用到的 atom 都集中在这里。新增 atom 时记得：
//   1. 在结构体里加字段；
//   2. 在 atoms.cpp 的 init() 里赋值；
//   3. 在 Erlang 侧确认这个 atom 的拼写一致。
struct Atoms {
    ERL_NIF_TERM ok;
    ERL_NIF_TERM error;
    ERL_NIF_TERM allocation_error;

    // 当前 cask_* / collection_* NIF 使用的 atom
    ERL_NIF_TERM o_sync;
    ERL_NIF_TERM puts;       // {sync_strategy, {puts, N}} 组提交
    ERL_NIF_TERM not_found;
    ERL_NIF_TERM already_exists;
    ERL_NIF_TERM out_of_date;
    ERL_NIF_TERM atom_true;
    ERL_NIF_TERM atom_false;
    ERL_NIF_TERM undefined;
    ERL_NIF_TERM done;
    ERL_NIF_TERM read_write;
    ERL_NIF_TERM merge_only;
    ERL_NIF_TERM max_file_size;
    ERL_NIF_TERM max_read_handles;  // P9：read 句柄缓存上限
    ERL_NIF_TERM unlimited;         // v3.1.0：{max_read_handles, unlimited} 哨兵
    ERL_NIF_TERM expiry_secs;
    ERL_NIF_TERM sync_strategy;
    ERL_NIF_TERM tombstone_version;
    ERL_NIF_TERM key_too_large;
    ERL_NIF_TERM value_too_large;
    ERL_NIF_TERM read_only;
    ERL_NIF_TERM write_locked;
    ERL_NIF_TERM bad_crc;
    ERL_NIF_TERM no_index;
    // v6.1.0：`CaskError::kIndexRebuildFailed` —— OKI **试建而败**（可写 open
    // 时重建撞 IO/环境问题），与 `no_index` 的「本就不建」区分：前者要先修
    // 环境再重开，后者读写方式重开即建。
    ERL_NIF_TERM index_rebuild_failed;
    // v6.9.0：`CaskError::kIndexCorrupt` —— OKI 定位行读回时 key/ord 不一致。
    // 这是索引损坏/陈旧的硬证据；绝不当作 NotFound，也不返回别的 key 的值。
    ERL_NIF_TERM index_corrupt;
    ERL_NIF_TERM mode_mismatch;
    ERL_NIF_TERM closed;  // v3.1.0：CaskError::kClosed —— 对已 close 的 handle 调用
    ERL_NIF_TERM invalid_option;
    ERL_NIF_TERM analyzer_mismatch;  // CaskError::kAnalyzerMismatch（以前塌成 {error, error}）
    ERL_NIF_TERM txn_committed;      // 提交令牌析构通知的消息标签  // v6.0.0：CaskError::kInvalidOption 的带 detail 形态
    ERL_NIF_TERM io_error;        // v6.0.0：kIo 但无 errno（纪元门禁等）的带 detail 形态

    // 合并策略阈值
    ERL_NIF_TERM frag_merge_trigger;
    ERL_NIF_TERM dead_bytes_merge_trigger;
    ERL_NIF_TERM frag_threshold;
    ERL_NIF_TERM dead_bytes_threshold;
    ERL_NIF_TERM small_file_threshold;
    ERL_NIF_TERM expiry_grace_time;
    ERL_NIF_TERM max_merge_size;

    // 索引模式选项
    ERL_NIF_TERM analyzer;
    ERL_NIF_TERM jieba;
    ERL_NIF_TERM ngram;
    ERL_NIF_TERM whitespace;
    ERL_NIF_TERM dict_path;
    ERL_NIF_TERM enable_stop_words;
    ERL_NIF_TERM min_n;
    ERL_NIF_TERM max_n;
    ERL_NIF_TERM min_token_length;
    ERL_NIF_TERM enable_stemming;
    ERL_NIF_TERM synonym_file;  // v3.0.0：同义词词典 open-time 选项 {synonym_file, Path}
    ERL_NIF_TERM auto_compact_dead_ratio;  // v3.1.0：reducer 线程内自动 compaction 阈值

    // 索引模式 get/put 的 doc map 键（O2：热路径避免每次重建 atom）
    ERL_NIF_TERM text;
    ERL_NIF_TERM meta;
    ERL_NIF_TERM fields;

    // V3.6:向量选项 / doc map 键。vector = put_doc 的 f32 LE 二进制段;
    // vector_dim/vector_metric = open 选项;cosine/l2/dot = metric 值。
    ERL_NIF_TERM vector;
    ERL_NIF_TERM vector_dim;
    ERL_NIF_TERM vector_metric;
    ERL_NIF_TERM vector_quantized;  // P3b：{vector_quantized, true}
    ERL_NIF_TERM vector_inmem_int8; // P5b：{vector_inmem_int8, true}
    ERL_NIF_TERM cosine;
    ERL_NIF_TERM l2;
    ERL_NIF_TERM dot;

    // v4.0.0 S32：向量双引擎。{vector_engine, hnsw|ivfrq|diskann}，建库一次性
    // 选定并持久化进 bitcask.meta，重开不符 → mode_mismatch。
    ERL_NIF_TERM vector_engine;
    ERL_NIF_TERM hnsw;
    ERL_NIF_TERM ivfrq;
    ERL_NIF_TERM diskann;

    // v4.0.0 向量引擎调优（SearchLayerConfig 字段；0 = 各自动默认）。
    ERL_NIF_TERM hnsw_m;
    ERL_NIF_TERM hnsw_ef_construction;
    ERL_NIF_TERM hnsw_build_nav_int8;     // S29-11-②：默认 true，false = 全 f32 回退闸
    ERL_NIF_TERM vector_rebase_min_docs;  // S32-M1：崩溃恢复重放窗口门
    ERL_NIF_TERM vector_ivf_nlist;        // S32-M3：IVFRQ 簇数
    ERL_NIF_TERM vector_ivf_nprobe;       // S32-M3：IVFRQ 查询探簇数
    ERL_NIF_TERM vector_diskann_r;        // S32-M5：DiskANN 邻接容量
    ERL_NIF_TERM vector_diskann_l_build;  // S32-M5：DiskANN 建图 beam 宽

    // libbitcask 6.6.0：开库调优 {segment_verify_crc, false}（BM25 段只验页脚 /
    // 目录，省开库整读段的 I/O）；进程级线程上限的 already_set 错误形态。
    ERL_NIF_TERM segment_verify_crc;
    ERL_NIF_TERM thread_limits_frozen;

    // v4.0.0 S14-1/S31.5：自动 checkpoint 的 ord 增量锚点（0 = 关）。
    ERL_NIF_TERM auto_checkpoint_min_docs;

    // v6.0.0 S36-4：keydir 磁盘驻留 Level B 的热点缓存条目预算
    // （0 = 不限 = 全内存，默认）。
    ERL_NIF_TERM keydir_cache_entries;

    // v5.1.0 S33-5：range 迭代器（OKI 有序范围查询）的选项键。
    // lo/hi = 区间边界二进制（空 = 无界）；prefetch/prefetch_threads = 值预取。
    ERL_NIF_TERM lo;
    ERL_NIF_TERM hi;
    ERL_NIF_TERM prefetch;
    ERL_NIF_TERM prefetch_threads;
    // libbitcask 6.6.1：range 条目带 meta / 按 meta 筛选。
    ERL_NIF_TERM want_meta;
    ERL_NIF_TERM filter;

    // v5.1.0 S34/S35：原子批 / 多键事务。
    //   put/remove = 批内操作标签（{put,K,V} / {remove,K}）；
    //   sync_on_commit/no_sync = TxnSyncPolicy 取值。
    ERL_NIF_TERM put;
    ERL_NIF_TERM remove;
    ERL_NIF_TERM sync_on_commit;
    ERL_NIF_TERM no_sync;
    // libbitcask 8.0.0 S46：批内前置条件。
    //   check = 只校验不写的 op（{check, K, Cond}）；
    //   absent / ord = Cond 取值（absent | {ord, N}）；
    //   conflict = 条件不成立时的错误标签 {error, {conflict, OpIndex}}；
    //   condition_failed = 拿不到 op 下标时的兜底（fault_to_term 直译）；
    //   return_ords = put_batch_atomic/3 的选项：成功时带回各 op 的 LSN。
    ERL_NIF_TERM check;
    ERL_NIF_TERM absent;
    ERL_NIF_TERM ord;
    ERL_NIF_TERM conflict;
    ERL_NIF_TERM condition_failed;
    ERL_NIF_TERM return_ords;

    // V5:metadata filter 解析所需的 atom。
    //   conditions/children = 嵌套 MetaFilter 的 map 字段;
    //   key/op/value/values = 单条 MetaCondition 的字段;
    //   logic + and_op/or_op = MetaFilter::Logic 取值;
    //   eq/neq/gt/gte/lt/lte/in_op/exists/contains/contains_any = MetaOp 取值
    //   （contains / contains_any 自 libbitcask 12.0.0）。
    // in_op/and_op/or_op 加 _op 后缀以避开 Erlang `in`/`and`/`or` 是
    // 关键字/保留字在 atom 字面量里写起来不直观——但 NIF 侧用字符串
    // 走 enif_make_atom 不受限制,这里只是 C++ 端字段名要避开关键字。
    ERL_NIF_TERM key;
    ERL_NIF_TERM op;
    ERL_NIF_TERM value;
    ERL_NIF_TERM values;
    ERL_NIF_TERM logic;
    ERL_NIF_TERM and_op;
    ERL_NIF_TERM or_op;
    ERL_NIF_TERM conditions;
    ERL_NIF_TERM children;
    ERL_NIF_TERM eq;
    ERL_NIF_TERM neq;
    ERL_NIF_TERM gt;
    ERL_NIF_TERM gte;
    ERL_NIF_TERM lt;
    ERL_NIF_TERM lte;
    ERL_NIF_TERM in_op;
    ERL_NIF_TERM exists;
    ERL_NIF_TERM contains;
    ERL_NIF_TERM contains_any;
    // libbitcask 12.0.0 接入：update_doc 补丁的删除标记、高亮选项键。
    ERL_NIF_TERM atom_delete;
    ERL_NIF_TERM pre_tag;
    ERL_NIF_TERM post_tag;
    ERL_NIF_TERM fragment_size;
    ERL_NIF_TERM max_fragments;
    ERL_NIF_TERM cold;
    ERL_NIF_TERM load;
    ERL_NIF_TERM skip;
    // libbitcask 13.2.0（S80）接入：cask_analyze 的侧别（index | query）、结果键与词的
    // 来源标记，cask_term_stats 的结果键。side_ 前缀只为避开 C 的 index()。
    ERL_NIF_TERM side_index;
    ERL_NIF_TERM side_query;
    ERL_NIF_TERM normalized;
    ERL_NIF_TERM tokens;
    ERL_NIF_TERM original;
    ERL_NIF_TERM synonym;
    ERL_NIF_TERM doc_count;
    ERL_NIF_TERM sum_doc_len;
    ERL_NIF_TERM df;

    // 线程安全: 否（写入静态状态）；仅 on_load 调用一次。
    void init(ErlNifEnv* env) noexcept;
};

// NIF 实例级别的 atom 单例（每个 .so 加载一次）。
// 线程安全: 是（仅读静态对象）。
Atoms& atoms() noexcept;

// 把 errno 翻译成对应的 Erlang atom（enoent / eaccess / ...），
// 直接复用 erts 提供的 erl_errno_id 表，与 Erlang 侧 file 模块的错误形态一致。
// 线程安全: 是；不需任何锁。
ERL_NIF_TERM errno_atom(ErlNifEnv* env, int errnum) noexcept;

}  // namespace bitcask::nif
