// libbitcask 13.2.0（S80）能力接入：分词与词统计（M31）。
//
//   cask_analyze(Ref, Text, Side)
//     Text :: binary()；Side :: index | query。
//     index = 索引侧（写文档时的切法）；query = 查询侧，再加 search_text 对查询串做的
//     同义词展开（展开词 Kind = synonym，位置与偏移沿用源词）。
//     → {ok, #{normalized => binary(),
//              tokens => [{Term :: binary(), Position, StartByte, EndByte,
//                          Kind :: original | synonym}]}}
//       偏移 [StartByte, EndByte) 落在 normalized（NFKC + 小写后的 Text）上；tokens 按
//       (position, start, end, 原词先于同义词, term) 排。
//     | {error, no_index}（非检索库）| {error, _}。
//     只读分析器、不碰索引数据，不过读屏障。
//
//   cask_term_stats(Ref, Field, Terms)
//     Field :: undefined | binary()（undefined / <<>> = 默认字段，同 search_text；
//     否则该命名字段，同 search_fields 的 field:term）；Terms :: [binary()]（已切好的词，
//     逐字节精确查、不再过分析器）。
//     → {ok, #{doc_count => N, sum_doc_len => SumDl, df => [non_neg_integer()]}}
//       df 与 Terms 同序；三者与此刻 BM25 打分所用的逐位一致（先过读屏障，再一次段视图
//       收集）。删除后按段收敛，封口 / 段合并前可能高估。没有的字段 ⇒ 全 0。
//     | {error, no_index} | {error, _}。

#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "atoms.hpp"
#include "bitcask/cask.hpp"
#include "nif_helpers.hpp"
#include "resources.hpp"
#include "term_conv.hpp"

namespace bitcask::nif {
using namespace detail;

namespace {

ERL_NIF_TERM str_term(ErlNifEnv* env, std::string_view s) {
    return make_binary_checked(env, std::as_bytes(std::span<const char>(s.data(), s.size())));
}

ERL_NIF_TERM make_map2(ErlNifEnv* env, ERL_NIF_TERM k1, ERL_NIF_TERM v1,
                       ERL_NIF_TERM k2, ERL_NIF_TERM v2) {
    ERL_NIF_TERM keys[] = {k1, k2};
    ERL_NIF_TERM vals[] = {v1, v2};
    ERL_NIF_TERM m;
    return enif_make_map_from_arrays(env, keys, vals, 2, &m) ? m : 0;
}

}  // namespace

ERL_NIF_TERM nif_cask_analyze(ErlNifEnv* env, int /*argc*/, const ERL_NIF_TERM argv[]) {
    auto h = lock_cask_checked(env, argv[0]);
    ErlNifBinary text{};
    if (!h || !enif_inspect_binary(env, argv[1], &text)) return enif_make_badarg(env);
    bool query_side;
    if (enif_is_identical(argv[2], atoms().side_index)) {
        query_side = false;
    } else if (enif_is_identical(argv[2], atoms().side_query)) {
        query_side = true;
    } else {
        return enif_make_badarg(env);
    }
    if (!h->cask->has_search()) return make_error(env, atoms().no_index);
    auto r = h->cask->analyze_text(as_string_view(text), query_side);
    if (!r) return fault_to_term(env, r.error());

    std::vector<ERL_NIF_TERM> toks;
    toks.reserve(r->tokens.size());
    for (const auto& t : r->tokens) {
        ERL_NIF_TERM term = str_term(env, t.term);
        if (!term) return make_error(env, atoms().allocation_error);
        toks.push_back(enif_make_tuple5(
            env, term, enif_make_uint(env, t.info.position),
            enif_make_uint(env, t.info.start_byte), enif_make_uint(env, t.info.end_byte),
            t.synonym ? atoms().synonym : atoms().original));
    }
    ERL_NIF_TERM norm = str_term(env, r->normalized);
    if (!norm) return make_error(env, atoms().allocation_error);
    ERL_NIF_TERM list = enif_make_list_from_array(env, toks.data(),
                                                  static_cast<unsigned>(toks.size()));
    ERL_NIF_TERM m = make_map2(env, atoms().normalized, norm, atoms().tokens, list);
    if (!m) return make_error(env, atoms().allocation_error);
    return make_ok(env, m);
}

ERL_NIF_TERM nif_cask_term_stats(ErlNifEnv* env, int /*argc*/, const ERL_NIF_TERM argv[]) {
    auto h = lock_cask_checked(env, argv[0]);
    if (!h) return enif_make_badarg(env);

    std::optional<std::string_view> field;
    ErlNifBinary fbin{};
    if (enif_is_identical(argv[1], atoms().undefined)) {
        field = std::nullopt;
    } else if (enif_inspect_binary(env, argv[1], &fbin)) {
        field = as_string_view(fbin);   // <<>> 由上游当默认字段
    } else {
        return enif_make_badarg(env);
    }

    // Terms：binary 的 proper list。binary 数据由 env 持有，string_view 在本次调用内有效。
    unsigned len = 0;
    if (!enif_get_list_length(env, argv[2], &len)) return enif_make_badarg(env);
    std::vector<std::string_view> terms;
    terms.reserve(len);
    ERL_NIF_TERM head, tail = argv[2];
    while (enif_get_list_cell(env, tail, &head, &tail)) {
        ErlNifBinary b{};
        if (!enif_inspect_binary(env, head, &b)) return enif_make_badarg(env);
        terms.push_back(as_string_view(b));
    }

    if (!h->cask->has_search()) return make_error(env, atoms().no_index);
    auto r = h->cask->term_stats(field, terms);
    if (!r) return fault_to_term(env, r.error());

    std::vector<ERL_NIF_TERM> df;
    df.reserve(r->df.size());
    for (auto v : r->df) df.push_back(enif_make_uint64(env, v));
    ERL_NIF_TERM keys[] = {atoms().doc_count, atoms().sum_doc_len, atoms().df};
    ERL_NIF_TERM vals[] = {
        enif_make_uint64(env, r->doc_count), enif_make_uint64(env, r->sum_doc_len),
        enif_make_list_from_array(env, df.data(), static_cast<unsigned>(df.size()))};
    ERL_NIF_TERM m;
    if (!enif_make_map_from_arrays(env, keys, vals, 3, &m)) {
        return make_error(env, atoms().allocation_error);
    }
    return make_ok(env, m);
}

}  // namespace bitcask::nif
