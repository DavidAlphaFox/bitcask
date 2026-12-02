%% -------------------------------------------------------------------
%% bitcask_sag — SAG 检索族的门面：判定驱动的多跳检索（SAG2）+ 作者结构的图扩展。
%% 移植自 Keelson `clj-sag` / `clj-sag-bitcask`（designs/sag-retrieval.md）。**只有能力，不带 agent、不带模型**：
%% 打分器（判定模型）由宿主实现成一个 map 交进来（见 bitcask_sag_judge），将来用 Erlang 写 Agent 时直接调这里。
%%
%% 常用：
%%   Seg = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:dict(), names => 名字表}),
%%   {ok, C} = bitcask_sag_bitcask:open("目录", #{segmenter => Seg}),
%%   true = bitcask_sag_corpus:put_units(C, <<"doc-1">>, [#{id => <<"doc-1#0">>, title => …, body => …}], DocHash),
%%   true = bitcask_sag_corpus:put_edges(C, [{<<"doc-1#0">>, <<"REL">>, <<"doc-2#0">>, #{label => <<"师徒"/utf8>>}}]),
%%   {ok, #{hits := Hits}} = bitcask_sag:run(C, <<"问题"/utf8>>,
%%                                            #{segmenter => Seg, judge => 打分器,
%%                                              lanes => [bitcask_sag_lanes:edge_lane(#{graph => C, etypes => [<<"REL">>]})]}),
%%   bitcask_sag:related(C, [种子 id], #{lanes => [...]}),
%%   ok = bitcask_sag_bitcask:close(C).
%%
%% 模块：
%%   bitcask_sag_pipeline  流水线（run / related）        bitcask_sag_corpus   存储协议（behaviour + 分发）
%%   bitcask_sag_query     查询词                         bitcask_sag_terms    桥接词
%%   bitcask_sag_lanes     图通道                         bitcask_sag_fuse     RRF / 交织
%%   bitcask_sag_judge     打分器接口与组合子             bitcask_sag_cache    判定缓存 LRU
%%   bitcask_sag_segment   jieba 词典切词 + 名字表        bitcask_sag_aho      Aho–Corasick
%%   bitcask_sag_bitcask   bitcask 存储后端（open / attach） bitcask_sag_memory 内存参考后端（测试用）
%% -------------------------------------------------------------------
-module(bitcask_sag).

-export([defaults/0, compact_defaults/0, paper_defaults/0, tool_defaults/0, paper_criterion/1, run/3, related/3]).

-spec defaults() -> map().
defaults() -> bitcask_sag_pipeline:defaults().

%% 紧凑档（= defaults/0，CPU 打分器）/ 论文档（arXiv 2610.22588v2 表 10）/ 论文 Agentic 调用 SAG2 的口径（论文档 + 一轮、20 条）。
%% 见 doc/sag2-paper-design-zh.md §8。
-spec compact_defaults() -> map().
compact_defaults() -> bitcask_sag_pipeline:compact_defaults().
-spec paper_defaults() -> map().
paper_defaults() -> bitcask_sag_pipeline:paper_defaults().
-spec tool_defaults() -> map().
tool_defaults() -> bitcask_sag_pipeline:tool_defaults().
%% 论文的判据原句（en）或中文译文（zh）。
-spec paper_criterion(en | zh) -> binary().
paper_criterion(Lang) -> bitcask_sag_pipeline:paper_criterion(Lang).

%% 判定驱动的多跳检索。见 bitcask_sag_pipeline:run/3。
-spec run(bitcask_sag_corpus:corpus(), unicode:chardata(), map()) -> {ok, map()} | {error, term()}.
run(Corpus, Question, Opts) -> bitcask_sag_pipeline:run(Corpus, Question, Opts).

%% 快档（不判分）。见 bitcask_sag_pipeline:related/3。
-spec related(bitcask_sag_corpus:corpus(), [binary()], map()) -> [map()].
related(Corpus, SeedIds, Opts) -> bitcask_sag_pipeline:related(Corpus, SeedIds, Opts).
