%% -------------------------------------------------------------------
%% bitcask_sag_terms — 桥接词（designs/sag-retrieval.md §3.6；SAG2 算法 1 的「桥接词激活」）：种子里哪些词值得各自再搜一次。
%% 移植自 Keelson `im.ttalk.sag.terms`（照 SAG-Wiki retrieval.rs 与观澜 index.terms）。
%%
%% 打分：a(t) = max_种子 w · (1 + ln tf(t, 种子)) · idf(t) · (1 + ctx(t, 种子))
%%   - w = 种子权重（流水线给 0.5 + 0.5·σ(logit)/max σ；没打分器 ⇒ 1）；
%%   - idf：调用方给 idf_fn（[词] ⇒ #{词 => idf}）。存储后端有真实 df 时是 bm25_idf/2（SAG-Wiki 与 libbitcask 同式），
%%     否则是词典近似（bitcask_sag_segment:dict_idf/2）；
%%   - ctx：含 t 的句子里**问题词 idf 之和**取最大（逐句、问题词去重）。ctx_mode
%%     normalized（缺省）= 再除以问题词 idf 总和（0–1，免得压过 idf）；sum = 不归一（SAG-Wiki 原样）。
%% 剔除：问题里的词（多字整名：每个组成词都在问题里也算）、停用词、短于 min_chars 的、纯数字 / 下划线、
%%   idf < min_idf（给了才剔；词典近似口径用 7.5）、df = 0（idf_fn 不给分的）。整名（名字表里的）不受 min_idf 与停用词限制。
%% 句子：SAG-Wiki 的断句（[.!?] 后跟空白且前面不是单个大写字母、。！？、换行）+ ；;。
%% 同分：按词的字节序。
%% name_words（S2-7）：true ⇒ ctx 的句子词集里多词名字的组成词也算（论文 tok(·) 含名字里的词）。
%% -------------------------------------------------------------------
-module(bitcask_sag_terms).

-export([bm25_idf/2, sentences/1, sentence_spans/1, latin_names/1, defaults/0, bridge_terms/3]).

%% 真实 df 的 idf：ln(1 + (N − df + 0.5)/(df + 0.5))。
-spec bm25_idf(number(), number()) -> float().
bm25_idf(N, Df) -> math:log(1.0 + (N - Df + 0.5) / (Df + 0.5)).

-define(SENTENCE_RE, <<"(?<!\\b[A-Z])[.!?]\\s+|[。！？]+\\s*|[；;]+\\s*|\\n+"/utf8>>).

%% 文本 ⇒ 句子（去掉空白句）。
-spec sentences(unicode:chardata() | undefined) -> [binary()].
sentences(undefined) -> [];
sentences(Text) ->
    B = unicode:characters_to_binary(Text),
    [S || S <- re:split(B, ?SENTENCE_RE, [unicode, {return, binary}]), string:trim(S) =/= <<>>].

%% 文本 ⇒ 句子的字节区间 [{Start, End}]（含句末标点与其后的空白；去掉空白句）。与 sentences/1 同一套切分，切块辅助用。
-spec sentence_spans(unicode:chardata()) -> [{non_neg_integer(), non_neg_integer()}].
sentence_spans(Text) ->
    B = unicode:characters_to_binary(Text),
    Seps = case re:run(B, ?SENTENCE_RE, [global, unicode, {capture, first, index}]) of
               nomatch -> [];
               {match, Ms} -> [P || [P] <- Ms]
           end,
    {Spans, Last} = lists:mapfoldl(fun({P, L}, From) -> {{From, P + L}, P + L} end, 0, Seps),
    [{S, E} || {S, E} <- Spans ++ [{Last, byte_size(B)}], E > S, string:trim(binary:part(B, S, E - S)) =/= <<>>].

%% SAG-Wiki 的 NAMES：两个以上首字母大写的词连写 = 一个人名 / 地名。
-define(NAME_WORD, "(?:\\p{Lu}\\.|\\p{Lu}[\\p{L}\\p{M}]*(?:[-’']\\p{Lu}[\\p{L}\\p{M}]*)*)").
-define(NAMES_RE, "(?<![\\p{L}\\p{N}])" ?NAME_WORD "(?:[ \\t]+" ?NAME_WORD ")+(?![\\p{L}\\p{N}])").

%% 拉丁文本里的「首字母大写连写」名字 ⇒ [名字 …]（去重保序）。中文的名字由宿主的名字表给；这个只是英文语料的替身，
%% 喂给 bitcask_sag_segment:segmenter/1 的 names。
-spec latin_names(unicode:chardata() | undefined) -> [binary()].
latin_names(undefined) -> [];
latin_names(Text) ->
    case re:run(unicode:characters_to_binary(Text), unicode:characters_to_binary(?NAMES_RE),
                [global, unicode, ucp, {capture, first, binary}]) of
        nomatch -> [];
        {match, Ms} -> bitcask_sag_fuse:dedupe([M || [M] <- Ms])
    end.

-spec defaults() -> map().
defaults() -> #{n => 10, ctx_mode => normalized, min_chars => 2, min_idf => undefined, name_words => false}.

is_numeric(T) -> re:run(T, <<"^[\\p{N}_.]+$">>, [unicode, ucp]) =/= nomatch.

in_question(Q, T) ->
    maps:is_key(T, Q) orelse
        (binary:match(T, <<" ">>) =/= nomatch andalso
         lists:all(fun(P) -> maps:is_key(P, Q) end, [P || P <- re:split(T, <<"\\s+">>, [unicode, {return, binary}]), P =/= <<>>])).

keep_term(Seg, Q, #{min_chars := MinChars}, T) ->
    not in_question(Q, T)
        andalso length(unicode:characters_to_list(T)) >= MinChars
        andalso bitcask_sag_query:is_wordish(T)
        andalso (bitcask_sag_segment:is_name(Seg, T)
                 orelse (not bitcask_sag_segment:is_stop(Seg, T) andalso not is_numeric(T))).

seg_text(Seg, Text) -> [bitcask_sag_segment:segment(Seg, bitcask_sag_query:normalize(S)) || S <- sentences(Text)].

%% 一个种子 ⇒ #{词 => 行}
seed_scores(Seg, Q, QIdf, QSum, Idf, O, #{id := Id} = Seed) ->
    Toks = seg_text(Seg, maps:get(text, Seed, <<>>)),
    Tf = lists:foldl(fun(T, M) -> maps:update_with(T, fun(C) -> C + 1 end, 1, M) end, #{}, lists:append(Toks)),
    NameWords = maps:get(name_words, O, false),
    CtxOf = fun(Ts0) ->
                    %% name_words：多词名字的组成词也算进句子的词集（论文 tok(·) 含名字里的词；S2-7 短语口径用）
                    Ts = case NameWords of
                             true -> Ts0 ++ lists:append([[W || W <- binary:split(T, <<" ">>, [global]), W =/= <<>>]
                                                          || T <- Ts0, binary:match(T, <<" ">>) =/= nomatch]);
                             false -> Ts0
                         end,
                    S = lists:sum([maps:get(T, QIdf) || T <- bitcask_sag_fuse:dedupe(Ts), maps:is_key(T, QIdf)]) * 1.0,
                    case maps:get(ctx_mode, O) of
                        sum -> S;
                        _ when QSum > 0 -> S / QSum;
                        _ -> 0.0
                    end
            end,
    Ctx = lists:foldl(fun(Ts, Acc) ->
                              C = CtxOf(Ts),
                              lists:foldl(fun(T, A) -> maps:update_with(T, fun(V) -> max(V, C) end, C, A) end,
                                          Acc, bitcask_sag_fuse:dedupe(Ts))
                      end, #{}, Toks),
    W = case maps:get(w, Seed, undefined) of undefined -> 1.0; W0 -> float(W0) end,
    MinIdf = maps:get(min_idf, O),
    maps:from_list(
      [{T, #{term => T, seed => Id, tf => C, idf => float(I), ctx => float(Cx), w => W,
             score => W * (1.0 + math:log(C)) * I * (1.0 + Cx)}}
       || {T, C} <- maps:to_list(Tf),
          I <- [maps:get(T, Idf, undefined)], I =/= undefined,
          keep_term(Seg, Q, O, T),
          MinIdf =:= undefined orelse bitcask_sag_segment:is_name(Seg, T) orelse I >= MinIdf,
          Cx <- [maps:get(T, Ctx, 0.0)]]).

%% Question = 原问题；Seeds = [#{id, text, w}]；Opts：segmenter（必给）idf_fn（[词] ⇒ #{词 => idf}，必给）
%% question_terms（不给 ⇒ 按 bitcask_sag_query:terms/2 切）n ctx_mode min_chars min_idf。
%% ⇒ [#{term, score, tf, idf, ctx, w, seed}]（高分在前，至多 n 个）。没种子 ⇒ []。
-spec bridge_terms(unicode:chardata(), [map()], map()) -> [map()].
bridge_terms(Question, Seeds, Opts) ->
    O = maps:merge(defaults(), Opts),
    Seg = maps:get(segmenter, O, undefined),
    IdfFn = maps:get(idf_fn, O, undefined),
    case Seeds =:= [] orelse Seg =:= undefined orelse IdfFn =:= undefined of
        true -> [];
        false ->
            QTerms = case maps:get(question_terms, O, undefined) of
                         undefined -> bitcask_sag_query:terms(Seg, Question);
                         QT -> QT
                     end,
            Q = maps:from_list([{T, true} || T <- QTerms]),
            SeedToks = lists:append([lists:append(seg_text(Seg, maps:get(text, S, <<>>))) || S <- Seeds]),
            Idf = IdfFn(bitcask_sag_fuse:dedupe(QTerms ++ SeedToks)),
            QIdf = maps:from_list([{T, float(maps:get(T, Idf))} || T <- maps:keys(Q), maps:is_key(T, Idf)]),
            QSum = lists:sum(maps:values(QIdf)) * 1.0,
            Best = lists:foldl(
                     fun(S, Acc) ->
                             maps:merge_with(fun(_, A, B) -> case maps:get(score, B) > maps:get(score, A) of
                                                                 true -> B; false -> A end end,
                                             Acc, seed_scores(Seg, Q, QIdf, QSum, Idf, O, S))
                     end, #{}, Seeds),
            Rows = lists:sort(fun(A, B) -> {-maps:get(score, A), maps:get(term, A)} =< {-maps:get(score, B), maps:get(term, B)} end,
                              maps:values(Best)),
            lists:sublist(Rows, maps:get(n, O))
    end.
