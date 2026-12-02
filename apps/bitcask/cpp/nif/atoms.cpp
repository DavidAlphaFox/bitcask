#include "atoms.hpp"

#include <erl_driver.h>  // erl_errno_id

namespace bitcask::nif {

namespace {
// 模块内单例。BEAM 加载 .so 时调用 on_load → atoms().init(env)
// 把所有 atom term 一次性建好；运行期间纯读，无锁。
Atoms g_atoms;
}

void Atoms::init(ErlNifEnv* env) noexcept {
    auto a = [env](const char* s) { return enif_make_atom(env, s); };
    ok                = a("ok");
    error             = a("error");
    allocation_error  = a("allocation_error");

    o_sync            = a("o_sync");
    puts              = a("puts");
    not_found             = a("not_found");
    already_exists        = a("already_exists");
    out_of_date           = a("out_of_date");
    atom_true             = a("true");
    atom_false            = a("false");
    undefined             = a("undefined");

    done            = a("done");
    read_write      = a("read_write");
    merge_only      = a("merge_only");
    max_file_size   = a("max_file_size");
    max_read_handles = a("max_read_handles");
    unlimited       = a("unlimited");
    sync_strategy   = a("sync_strategy");
    expiry_secs     = a("expiry_secs");
    tombstone_version = a("tombstone_version");
    key_too_large   = a("key_too_large");
    value_too_large = a("value_too_large");
    read_only       = a("read_only");
    write_locked    = a("write_locked");
    bad_crc         = a("bad_crc");
    no_index        = a("no_index");
    index_rebuild_failed = a("index_rebuild_failed");
    index_corrupt    = a("index_corrupt");
    mode_mismatch   = a("mode_mismatch");
    closed          = a("closed");
    invalid_option  = a("invalid_option");
    analyzer_mismatch = a("analyzer_mismatch");
    txn_committed   = a("txn_committed");
    io_error        = a("io_error");

    frag_merge_trigger       = a("frag_merge_trigger");
    dead_bytes_merge_trigger = a("dead_bytes_merge_trigger");
    frag_threshold           = a("frag_threshold");
    dead_bytes_threshold     = a("dead_bytes_threshold");
    small_file_threshold     = a("small_file_threshold");
    expiry_grace_time        = a("expiry_grace_time");
    max_merge_size           = a("max_merge_size");

    analyzer           = a("analyzer");
    jieba              = a("jieba");
    ngram              = a("ngram");
    whitespace         = a("whitespace");
    dict_path          = a("dict_path");
    enable_stop_words  = a("enable_stop_words");
    min_n              = a("min_n");
    max_n              = a("max_n");
    min_token_length   = a("min_token_length");
    enable_stemming    = a("enable_stemming");
    synonym_file       = a("synonym_file");
    auto_compact_dead_ratio = a("auto_compact_dead_ratio");

    text               = a("text");
    meta               = a("meta");
    fields             = a("fields");

    vector             = a("vector");
    vector_dim         = a("vector_dim");
    vector_metric      = a("vector_metric");
    vector_quantized   = a("vector_quantized");
    vector_inmem_int8  = a("vector_inmem_int8");
    cosine             = a("cosine");
    l2                 = a("l2");
    dot                = a("dot");

    vector_engine      = a("vector_engine");
    hnsw               = a("hnsw");
    ivfrq              = a("ivfrq");
    diskann            = a("diskann");
    hnsw_m             = a("hnsw_m");
    hnsw_ef_construction   = a("hnsw_ef_construction");
    hnsw_build_nav_int8    = a("hnsw_build_nav_int8");
    vector_rebase_min_docs = a("vector_rebase_min_docs");
    vector_ivf_nlist       = a("vector_ivf_nlist");
    vector_ivf_nprobe      = a("vector_ivf_nprobe");
    vector_diskann_r       = a("vector_diskann_r");
    vector_diskann_l_build = a("vector_diskann_l_build");
    segment_verify_crc     = a("segment_verify_crc");
    thread_limits_frozen   = a("thread_limits_frozen");
    auto_checkpoint_min_docs = a("auto_checkpoint_min_docs");
    keydir_cache_entries     = a("keydir_cache_entries");

    lo                 = a("lo");
    hi                 = a("hi");
    prefetch           = a("prefetch");
    prefetch_threads   = a("prefetch_threads");
    want_meta          = a("want_meta");
    filter             = a("filter");

    put                = a("put");
    remove             = a("remove");
    sync_on_commit     = a("sync_on_commit");
    no_sync            = a("no_sync");
    check              = a("check");
    absent             = a("absent");
    ord                = a("ord");
    conflict           = a("conflict");
    condition_failed   = a("condition_failed");
    return_ords        = a("return_ords");

    key                = a("key");
    op                 = a("op");
    value              = a("value");
    values             = a("values");
    logic              = a("logic");
    and_op             = a("and");
    or_op              = a("or");
    conditions         = a("conditions");
    children           = a("children");
    eq                 = a("eq");
    neq                = a("neq");
    gt                 = a("gt");
    gte                = a("gte");
    lt                 = a("lt");
    lte                = a("lte");
    in_op              = a("in");
    exists             = a("exists");
    contains           = a("contains");
    contains_any       = a("contains_any");
    atom_delete        = a("delete");
    pre_tag            = a("pre_tag");
    post_tag           = a("post_tag");
    fragment_size      = a("fragment_size");
    max_fragments      = a("max_fragments");
    cold               = a("cold");
    load               = a("load");
    skip               = a("skip");
    side_index         = a("index");
    side_query         = a("query");
    normalized         = a("normalized");
    tokens             = a("tokens");
    original           = a("original");
    synonym            = a("synonym");
    doc_count          = a("doc_count");
    sum_doc_len        = a("sum_doc_len");
    df                 = a("df");
}

Atoms& atoms() noexcept { return g_atoms; }

// errno → atom：直接借用 erts 内置的 erl_errno_id，结果跟 Erlang
// file:read_file_info 等接口看到的 atom 完全一致。
ERL_NIF_TERM errno_atom(ErlNifEnv* env, int errnum) noexcept {
    return enif_make_atom(env, ::erl_errno_id(errnum));
}

}  // namespace bitcask::nif
