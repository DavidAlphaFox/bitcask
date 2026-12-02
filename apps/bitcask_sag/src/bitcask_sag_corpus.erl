%% -------------------------------------------------------------------
%% bitcask_sag_corpus — SAG 的存储协议（designs/sag-retrieval.md §3.2），Keelson `im.ttalk.sag.protocols` 的 Erlang 形态：
%% 一个 behaviour + 分发函数。核（流水线、图通道）只认这里的函数；后端（bitcask_sag_bitcask、内存参考实现
%% bitcask_sag_memory）各自实现，宿主也可以只读接到自己已有的索引上（只实现读的回调）。
%%
%% 后端句柄 = {Module, State}；分发函数把 State 交给 Module 的回调。
%%
%% === 单元（unit）=== 检索与判定的最小粒度，由宿主定（一张卡 / 一块正文）：
%%   #{id := binary(), doc => binary(), title => binary(), heading => binary(), body => binary(),
%%     meta => term(), hash => binary()}
%%   id 是宿主的稳定串；后端内部可以映射成整数，但不外露。doc = 所属的上层对象（块所属的文件；卡就是它自己）。
%%
%% === 查询 Q === #{any => [词], must => 词 | undefined, text => 原串, vector => binary()}
%%   - any 至少中一个（OR）；must 必须中（桥接词那一路：must t AND any(问题词 ∪ 桥接词)，SAG-Wiki 同法）；
%%   - 词是**已经切好的词**（bitcask_sag_query / bitcask_sag_terms 给出），后端只做精确词匹配（多字整名也是一个词）；
%%   - text / vector 只给声明了 hybrid / vector 能力的后端，别的后端忽略。
%% === Opts === #{k => 条数（缺省 10）, exclude => [id], filter => 后端自定, fields => #{title => 2.0, heading => 2.0, body => 1.0}}
%% === 命中 === [#{id, doc, score}]，分降序；同分按 id 升序（确定性）。
%%
%% === 图 === 一跳邻居：[#{from := 起点, id := 另一头, etype := binary(), dir := out | in, props := term()}]。
%%   同一个起点的边按 (etype, 另一头 id) 升序，先出边后入边。Opts #{etypes => [binary()] | undefined（全部），
%%   direction => out | in | both（缺省 both），limit => 每个起点至多几条}。
%%   边 = {Src, Etype, Dst, Props}（Props 任意项或 undefined；同 Src/Etype/Dst 覆盖）。点不必先存在。
%% -------------------------------------------------------------------
-module(bitcask_sag_corpus).

-export([capabilities/1, has_capability/2, version/1, search/3, search_batch/3, term_stats/2, fetch/2,
         put_units/4, remove_doc/2, doc_hash/2, name_aliases/2, title_phrases/2,
         neighbors/3, put_edges/2, remove_edges/2, remove_node_edges/2]).

-type corpus() :: {module(), term()}.
-type unit() :: #{id := binary(), atom() => term()}.
-type hit() :: #{id := binary(), doc => binary() | undefined, score := number(), atom() => term()}.
-type edge_row() :: #{from := binary(), id := binary(), etype := binary(), dir := out | in, props := term()}.
-export_type([corpus/0, unit/0, hit/0, edge_row/0]).

%% ---- 读（Corpus）----
%% 能力：[df（term_stats 给真实 df）| batch（search_batch 是一次调用）| fields（字段加权）| vector | hybrid]。
-callback capabilities(State :: term()) -> [atom()].
%% 全局版本号：任何写入都 +1。检索每轮核对，变了 ⇒ 重跑或中止；判定缓存也按它失效。
-callback version(State :: term()) -> integer().
-callback search(State :: term(), Q :: map(), Opts :: map()) -> [hit()].
%% 多条查询 ⇒ 命中列表的列表（与 Qs 对齐）。不支持批量的后端顺序跑。
-callback search_batch(State :: term(), Qs :: [map()], Opts :: map()) -> [[hit()]].
%% 已切好的词 ⇒ #{n := 单元数, df := #{词 => 含它的单元数}}；不支持（能力里没有 df）⇒ undefined。
-callback term_stats(State :: term(), Terms :: [binary()]) -> #{n := non_neg_integer(), df := map()} | undefined.
%% ⇒ #{id => 单元}。不在的、hash 对不上的（正文由宿主给、已经改过）不在结果里 —— 调用方当作没有，⛔ 报错。
-callback fetch(State :: term(), Ids :: [binary()]) -> #{binary() => unit()}.

%% ---- 写（CorpusWriter）----
%% 整个 doc 原子替换为 Units（每个单元带 id，doc 由这里补成 DocId）；DocHash 与已存的相同 ⇒ 不动、回 false。
%% 成功 ⇒ 版本号 +1、回 true。
-callback put_units(State :: term(), DocId :: binary(), Units :: [unit()], DocHash :: term()) -> boolean().
-callback remove_doc(State :: term(), DocId :: binary()) -> boolean().
-callback doc_hash(State :: term(), DocId :: binary()) -> term() | undefined.

%% ---- 图（Graph / GraphWriter）----
-callback neighbors(State :: term(), Ids :: [binary()], Opts :: map()) -> [edge_row()].
-callback put_edges(State :: term(), Edges :: [{binary(), binary(), binary(), term()}]) -> boolean().
-callback remove_edges(State :: term(), Edges :: [{binary(), binary(), binary()}]) -> boolean().
-callback remove_node_edges(State :: term(), Id :: binary()) -> boolean().

%% ---- 名字（S2-7 / S2-8；能力 phrase_names / titles）----
%% phrase_names：多词名字（含空格的词、或按索引切词切成多个词的）在 search / term_stats 里按**短语**（词序列连续出现）处理。
%% titles：名字修复——
%%   name_aliases：Terms 里没有词面命中的，若有标题与它去重音折叠后相同且有命中 ⇒ #{Term => 标题写法}；
%%   title_phrases：给定短语里哪些是语料里某个单元的标题（规范化后比，不分重音）。
-callback name_aliases(State :: term(), Terms :: [binary()]) -> #{binary() => binary()}.
-callback title_phrases(State :: term(), Phrases :: [binary()]) -> [binary()].

-optional_callbacks([put_units/4, remove_doc/2, doc_hash/2,
                     neighbors/3, put_edges/2, remove_edges/2, remove_node_edges/2,
                     name_aliases/2, title_phrases/2]).

-spec capabilities(corpus()) -> [atom()].
capabilities({M, S}) -> M:capabilities(S).

-spec has_capability(corpus(), atom()) -> boolean().
has_capability(C, Cap) -> lists:member(Cap, capabilities(C)).

-spec version(corpus()) -> integer().
version({M, S}) -> M:version(S).

-spec search(corpus(), map(), map()) -> [hit()].
search({M, S}, Q, Opts) -> M:search(S, Q, Opts).

-spec search_batch(corpus(), [map()], map()) -> [[hit()]].
search_batch({M, S}, Qs, Opts) -> M:search_batch(S, Qs, Opts).

-spec term_stats(corpus(), [binary()]) -> #{n := non_neg_integer(), df := map()} | undefined.
term_stats({M, S}, Terms) -> M:term_stats(S, Terms).

-spec fetch(corpus(), [binary()]) -> #{binary() => unit()}.
fetch({M, S}, Ids) -> M:fetch(S, Ids).

-spec put_units(corpus(), binary(), [unit()], term()) -> boolean().
put_units({M, S}, DocId, Units, DocHash) -> M:put_units(S, DocId, Units, DocHash).

-spec remove_doc(corpus(), binary()) -> boolean().
remove_doc({M, S}, DocId) -> M:remove_doc(S, DocId).

-spec doc_hash(corpus(), binary()) -> term() | undefined.
doc_hash({M, S}, DocId) -> M:doc_hash(S, DocId).

-spec neighbors(corpus(), [binary()], map()) -> [edge_row()].
neighbors({M, S}, Ids, Opts) -> M:neighbors(S, Ids, Opts).

-spec put_edges(corpus(), [{binary(), binary(), binary(), term()}]) -> boolean().
put_edges({M, S}, Edges) -> M:put_edges(S, Edges).

-spec remove_edges(corpus(), [{binary(), binary(), binary()}]) -> boolean().
remove_edges({M, S}, Edges) -> M:remove_edges(S, Edges).

-spec remove_node_edges(corpus(), binary()) -> boolean().
remove_node_edges({M, S}, Id) -> M:remove_node_edges(S, Id).

-spec name_aliases(corpus(), [binary()]) -> #{binary() => binary()}.
name_aliases({M, S}, Terms) -> M:name_aliases(S, Terms).

-spec title_phrases(corpus(), [binary()]) -> [binary()].
title_phrases({M, S}, Phrases) -> M:title_phrases(S, Phrases).
