%% -------------------------------------------------------------------
%% bitcask_sag_memory — 内存参考后端：实现 bitcask_sag_corpus 的全部回调，给核的测试、两个真后端的对照、宿主的单元测试用。
%% 移植自 Keelson `im.ttalk.sag.memory`。⛔ 不是给生产用的（全在一个进程的堆里、没有持久化）。
%%
%% 状态放在一个 gen_server 里（start_link 到调用方）：写在服务进程里做，读把状态取回调用方再算。
%% 切词：写入与查询都用同一个 bitcask_sag_segment 分词器（new/1 时给）；单元的 title / heading / body 各切一份。
%% BM25：每个字段各算各的 tf / 字段长 / 平均字段长，分 = Σ_字段 权重 · Σ_词 idf(t) · tf·(k1+1)/(tf + k1·(1 − b + b·dl/avgdl))；
%%   idf 用**单元级** df（任一字段含 t 就算）：ln(1 + (N − df + 0.5)/(df + 0.5))，与 term_stats 回的同一份数。
%%   k1 = 1.2、b = 0.75，字段权重缺省 title 2 / heading 2 / body 1。同分按 id 升序。
%% 图：边 = {Src, Etype, Dst, Props}，(Src, Etype, Dst) 唯一。
%%
%% S2 选项（缺省 = S2 之前的行为）：
%%   name_mode => token | phrase   phrase = 名字的各个词单独入索引（分词器去掉名字表），多词名字按短语匹配（词序列连续出现），
%%                                 能力里多 phrase_names（同 bitcask 后端，设计稿 §5.2）；
%%   df_field => default | body    term_stats 的 df 只数正文（论文口径，§5.3）；N 仍是单元数；
%%   能力 titles：name_aliases/2（去重音别名）、title_phrases/2（是不是某个单元的标题），名字修复用（§5.4）。
%% -------------------------------------------------------------------
-module(bitcask_sag_memory).
-behaviour(bitcask_sag_corpus).
-behaviour(gen_server).

-export([new/0, new/1, close/1, add_edge/4, add_edge/5, remove_edge/4]).
-export([capabilities/1, version/1, search/3, search_batch/3, term_stats/2, fetch/2,
         put_units/4, remove_doc/2, doc_hash/2, name_aliases/2, title_phrases/2,
         neighbors/3, put_edges/2, remove_edges/2, remove_node_edges/2]).
-export([init/1, handle_call/3, handle_cast/2]).

-define(K1, 1.2).
-define(B, 0.75).
-define(FIELDS, [title, heading, body]).
-define(DEFAULT_WEIGHTS, #{title => 2.0, heading => 2.0, body => 1.0}).

%% ⇒ 空的内存后端 {bitcask_sag_memory, Pid}。Opts：segmenter（缺省 = 没有词典、没有名字表的分词器）。
-spec new() -> bitcask_sag_corpus:corpus().
new() -> new(#{}).

-spec new(map()) -> bitcask_sag_corpus:corpus().
new(Opts) ->
    Seg = case maps:get(segmenter, Opts, undefined) of
              undefined -> bitcask_sag_segment:segmenter(#{});
              S -> S
          end,
    Cfg = #{name_mode => maps:get(name_mode, Opts, token), df_field => maps:get(df_field, Opts, default)},
    {ok, Pid} = gen_server:start_link(?MODULE, {Seg, Cfg}, []),
    {?MODULE, Pid}.

-spec close(bitcask_sag_corpus:corpus()) -> ok.
close({?MODULE, Pid}) -> gen_server:stop(Pid).

%% 加一条边（= put_edges 一条）；回 C。
add_edge(C, Src, Et, Dst) -> add_edge(C, Src, Et, Dst, undefined).
add_edge({?MODULE, Pid} = C, Src, Et, Dst, Props) -> _ = put_edges(Pid, [{Src, Et, Dst, Props}]), C.

remove_edge({?MODULE, Pid} = C, Src, Et, Dst) -> _ = remove_edges(Pid, [{Src, Et, Dst}]), C.

%% ---- gen_server ----

init({Seg, #{name_mode := NM} = Cfg}) ->
    ISeg = case NM of phrase -> bitcask_sag_segment:without_names(Seg); token -> Seg end,
    {ok, #{seg => ISeg, cfg => Cfg, version => 0, units => #{}, docs => #{}, postings => #{}, out => #{}, in => #{}}}.

handle_call(get, _From, St) -> {reply, St, St};
handle_call({put_units, DocId, Units, Hash}, _From, #{docs := Docs} = St) ->
    case Hash =/= undefined andalso Hash =:= maps:get(hash, maps:get(DocId, Docs, #{}), undefined) of
        true -> {reply, false, St};
        false ->
            St2 = add_doc(drop_doc(St, DocId), DocId, Units, Hash),
            {reply, true, bump(St2)}
    end;
handle_call({remove_doc, DocId}, _From, #{docs := Docs} = St) ->
    case maps:is_key(DocId, Docs) of
        true -> {reply, true, bump(drop_doc(St, DocId))};
        false -> {reply, false, St}
    end;
handle_call({put_edges, Edges}, _From, St) ->
    St2 = lists:foldl(fun({S, Et, D, P}, #{out := O, in := I} = A) ->
                              A#{out := nested_put(O, S, {Et, D}, P), in := nested_put(I, D, {Et, S}, P)}
                      end, St, Edges),
    {reply, true, bump(St2)};
handle_call({remove_edges, Edges}, _From, #{out := O0} = St) ->
    Hit = [E || {S, Et, D} = E <- Edges, maps:is_key({Et, D}, maps:get(S, O0, #{}))],
    case Hit of
        [] -> {reply, false, St};
        _ ->
            St2 = lists:foldl(fun({S, Et, D}, #{out := O, in := I} = A) ->
                                      A#{out := nested_del(O, S, {Et, D}), in := nested_del(I, D, {Et, S})}
                              end, St, Hit),
            {reply, true, bump(St2)}
    end.

handle_cast(_Msg, St) -> {noreply, St}.

bump(#{version := V} = St) -> St#{version := V + 1}.

nested_put(M, K1, K2, V) -> M#{K1 => (maps:get(K1, M, #{}))#{K2 => V}}.
nested_del(M, K1, K2) ->
    case maps:remove(K2, maps:get(K1, M, #{})) of
        E when map_size(E) =:= 0 -> maps:remove(K1, M);
        E -> M#{K1 => E}
    end.

tokenize(Seg, U) ->
    maps:from_list([{F, bitcask_sag_segment:segment(Seg, bitcask_sag_query:normalize(maps:get(F, U, <<>>)))} || F <- ?FIELDS]).

freq(L) -> lists:foldl(fun(X, M) -> maps:update_with(X, fun(C) -> C + 1 end, 1, M) end, #{}, L).

index_unit(Seg, U) ->
    Toks = tokenize(Seg, U),
    U#{'$tf' => maps:map(fun(_, Ts) -> freq(Ts) end, Toks),
       '$dl' => maps:map(fun(_, Ts) -> length(Ts) end, Toks),
       '$seq' => Toks,
       '$terms' => lists:usort(lists:append(maps:values(Toks)))}.

strip(U) -> maps:without(['$tf', '$dl', '$terms', '$seq'], U).

drop_doc(#{docs := Docs} = St, DocId) ->
    Ids = maps:get(ids, maps:get(DocId, Docs, #{}), []),
    St2 = lists:foldl(fun(Id, #{units := Us, postings := Ps} = A) ->
                              U = maps:get(Id, Us),
                              Ps2 = lists:foldl(fun(T, P) ->
                                                        case maps:remove(Id, maps:get(T, P)) of
                                                            E when map_size(E) =:= 0 -> maps:remove(T, P);
                                                            E -> P#{T => E}
                                                        end
                                                end, Ps, maps:get('$terms', U)),
                              A#{units := maps:remove(Id, Us), postings := Ps2}
                      end, St, Ids),
    St2#{docs := maps:remove(DocId, maps:get(docs, St2))}.

add_doc(#{seg := Seg} = St, DocId, Units, Hash) ->
    St1 = St#{docs := (maps:get(docs, St))#{DocId => #{hash => Hash, ids => []}}},
    lists:foldl(fun(U0, #{units := Us, postings := Ps, docs := Ds} = A) ->
                        U = index_unit(Seg, U0#{doc => DocId}),
                        Id = maps:get(id, U),
                        Ps2 = lists:foldl(fun(T, P) -> nested_put(P, T, Id, true) end, Ps, maps:get('$terms', U)),
                        D = maps:get(DocId, Ds),
                        A#{units := Us#{Id => U}, postings := Ps2,
                           docs := Ds#{DocId := D#{ids := maps:get(ids, D) ++ [Id]}}}
                end, St1, Units).

%% ---- 读（在调用方算）----

state(Pid) -> gen_server:call(Pid, get).

df_of(#{postings := Ps} = St, T) ->
    case classify(St, T) of
        {word, W} -> map_size(maps:get(W, Ps, #{}));
        {phrase, Toks} -> length([x || U <- maps:values(maps:get(units, St)), unit_has_phrase(U, Toks, ?FIELDS)])
    end.

%% 词的分类：短语口径才把多词名字当短语（token 口径恒为词，S2 之前的行为）。
classify(#{cfg := #{name_mode := phrase}, seg := ISeg}, T) -> bitcask_sag_query:term_tokens(ISeg, T);
classify(_St, T) -> {word, T}.

unit_has_phrase(U, Toks, Fields) -> lists:any(fun(F) -> occurrences(maps:get(F, maps:get('$seq', U), []), Toks) > 0 end, Fields).

%% 词序列 Seq 里子序列 Toks 连续出现的次数。
occurrences(Seq, Toks) -> occurrences(Seq, Toks, length(Toks), 0).
occurrences(Seq, Toks, N, Acc) when length(Seq) >= N ->
    Acc2 = case lists:prefix(Toks, Seq) of true -> Acc + 1; false -> Acc end,
    occurrences(tl(Seq), Toks, N, Acc2);
occurrences(_, _, _, Acc) -> Acc.

tf_in(St, U, F, T) ->
    case classify(St, T) of
        {word, W} -> maps:get(W, maps:get(F, maps:get('$tf', U), #{}), 0);
        {phrase, Toks} -> occurrences(maps:get(F, maps:get('$seq', U), []), Toks)
    end.

%% df_field 口径的 df（term_stats 用）：default = 任一字段；body = 只看正文。
stat_df(#{cfg := #{df_field := body}} = St, T) ->
    case classify(St, T) of
        {word, W} -> length([x || U <- maps:values(maps:get(units, St)), maps:get(W, maps:get(body, maps:get('$tf', U)), 0) > 0]);
        {phrase, Toks} -> length([x || U <- maps:values(maps:get(units, St)), unit_has_phrase(U, Toks, [body])])
    end;
stat_df(St, T) -> df_of(St, T).

avgdl(#{units := Us}, F) ->
    case map_size(Us) of
        0 -> 1.0;
        N -> max(1.0e-9, lists:sum([maps:get(F, maps:get('$dl', U), 0) || U <- maps:values(Us)]) / N)
    end.

score_unit(St, U, Terms, Fields) ->
    N = map_size(maps:get(units, St)),
    lists:sum([W * bitcask_sag_terms:bm25_idf(N, df_of(St, T)) * (Tf * (?K1 + 1.0)) / (Tf + ?K1 * (1.0 - ?B + ?B * (Dl / Avg)))
               || {F, W} <- maps:to_list(Fields),
                  Dl <- [maps:get(F, maps:get('$dl', U), 0)],
                  Avg <- [avgdl(St, F)],
                  T <- Terms,
                  Tf <- [tf_in(St, U, F, T)], Tf > 0]) * 1.0.

%% must 给了 ⇒ 候选 = 含它的全部单元（any 只影响排序）；否则 = 至少含一个 any 词的
candidates(#{postings := Ps} = St, Q) ->
    Of = fun(T) ->
                 case classify(St, T) of
                     {word, W} -> maps:keys(maps:get(W, Ps, #{}));
                     {phrase, Toks} -> [Id || {Id, U} <- maps:to_list(maps:get(units, St)), unit_has_phrase(U, Toks, ?FIELDS)]
                 end
         end,
    case maps:get(must, Q, undefined) of
        undefined -> lists:usort(lists:append([Of(T) || T <- maps:get(any, Q, [])]));
        M -> Of(M)
    end.

do_search(St, Q, Opts) ->
    Fields = maps:get(fields, Opts, ?DEFAULT_WEIGHTS),
    Must = case maps:get(must, Q, undefined) of undefined -> []; M -> [M] end,
    Terms = bitcask_sag_fuse:dedupe(maps:get(any, Q, []) ++ Must),
    Ex = maps:from_list([{I, true} || I <- maps:get(exclude, Opts, [])]),
    Us = maps:get(units, St),
    Hits = [#{id => Id, doc => maps:get(doc, U), score => score_unit(St, U, Terms, Fields)}
            || Id <- candidates(St, Q), not maps:is_key(Id, Ex), U <- [maps:get(Id, Us)]],
    lists:sublist(lists:sort(fun(A, B) -> {-maps:get(score, A), maps:get(id, A)} =< {-maps:get(score, B), maps:get(id, B)} end, Hits),
                  maps:get(k, Opts, 10)).

capabilities(Pid) ->
    case maps:get(cfg, state(Pid)) of
        #{name_mode := phrase} -> [df, fields, phrase_names, titles];
        _ -> [df, fields, titles]
    end.
version(Pid) -> maps:get(version, state(Pid)).
search(Pid, Q, Opts) -> do_search(state(Pid), Q, Opts).
search_batch(Pid, Qs, Opts) -> St = state(Pid), [do_search(St, Q, Opts) || Q <- Qs].
term_stats(Pid, Ts) ->
    St = state(Pid),
    #{n => map_size(maps:get(units, St)), df => maps:from_list([{T, stat_df(St, T)} || T <- Ts])}.
fetch(Pid, Ids) ->
    Us = maps:get(units, state(Pid)),
    maps:from_list([{Id, strip(maps:get(Id, Us))} || Id <- Ids, maps:is_key(Id, Us)]).

put_units(Pid, DocId, Units, Hash) -> gen_server:call(Pid, {put_units, DocId, Units, Hash}).
remove_doc(Pid, DocId) -> gen_server:call(Pid, {remove_doc, DocId}).
doc_hash(Pid, DocId) -> maps:get(hash, maps:get(DocId, maps:get(docs, state(Pid)), #{}), undefined).

neighbors(Pid, Ids, Opts) ->
    St = state(Pid),
    Etypes = maps:get(etypes, Opts, undefined),
    Dir = maps:get(direction, Opts, both),
    Limit = maps:get(limit, Opts, infinity),
    Ok = fun(Et) -> Etypes =:= undefined orelse lists:member(Et, Etypes) end,
    Side = fun(Key, Id, D) ->
                   [#{from => Id, id => Other, etype => Et, dir => D, props => P}
                    || {{Et, Other}, P} <- lists:sort(maps:to_list(maps:get(Id, maps:get(Key, St), #{}))), Ok(Et)]
           end,
    lists:append([take(Limit, (case Dir of in -> []; _ -> Side(out, Id, out) end) ++
                                  (case Dir of out -> []; _ -> Side(in, Id, in) end))
                  || Id <- Ids]).

take(infinity, L) -> L;
take(N, L) -> lists:sublist(L, N).

put_edges(Pid, Edges) -> gen_server:call(Pid, {put_edges, Edges}).
remove_edges(Pid, Edges) -> gen_server:call(Pid, {remove_edges, Edges}).
remove_node_edges(Pid, Id) ->
    St = state(Pid),
    Es = [{Id, Et, D} || {Et, D} <- maps:keys(maps:get(Id, maps:get(out, St), #{}))] ++
         [{S, Et, Id} || {Et, S} <- maps:keys(maps:get(Id, maps:get(in, St), #{}))],
    remove_edges(Pid, Es).

%% ---- S2-8：名字修复用的标题能力 ----

titles(St) -> lists:usort([bitcask_sag_query:title_norm(maps:get(title, U)) || U <- maps:values(maps:get(units, St)),
                                                                              is_binary(maps:get(title, U, undefined))]).

%% 去重音别名：Terms 里**没有词面命中**（df = 0）的，若有标题与它折叠后相同且有命中 ⇒ #{Term => 标题}。
name_aliases(Pid, Terms) ->
    St = state(Pid),
    Ts = titles(St),
    maps:from_list([{T, A} || T <- Terms, df_of(St, T) =:= 0,
                              A <- [first_alias(St, T, Ts)], A =/= undefined]).

first_alias(St, T, Titles) ->
    F = bitcask_sag_query:fold(T),
    case [A || A <- Titles, A =/= T, bitcask_sag_query:fold(A) =:= F, df_of(St, A) > 0] of
        [A | _] -> A;
        [] -> undefined
    end.

%% 哪些短语是某个单元的标题（规范化后比；没有就按去重音折叠比，同 bitcask 后端）。
title_phrases(Pid, Phrases) ->
    Titles = titles(state(Pid)),
    Ts = maps:from_list([{T, true} || T <- Titles]),
    Fs = maps:from_list([{bitcask_sag_query:fold(T), true} || T <- Titles]),
    [P || P <- Phrases, maps:is_key(bitcask_sag_query:title_norm(P), Ts) orelse maps:is_key(bitcask_sag_query:fold(P), Fs)].
