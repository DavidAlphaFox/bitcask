%% -------------------------------------------------------------------
%% bitcask_sag_query — 问题 ⇒ 查询词（designs/sag-retrieval.md §3.6；照 SAG-Wiki text.rs）。
%% 移植自 Keelson `im.ttalk.sag.query`。
%%
%% NFKC → 小写 → 切词（bitcask_sag_segment，名字表里的整名先整个认出）→ 去停用词 / 不含字母数字的词 → 去重 →
%% 至多 max_terms/0 个。后端各自把 #{any => 词} 转成自己的查询串。
%% -------------------------------------------------------------------
-module(bitcask_sag_query).

-export([max_terms/0, normalize/1, terms/2, terms/3, query/2, query/3, is_wordish/1,
         title_norm/1, fold/1, term_tokens/2, sub_phrases/1]).

-define(MAX_TERMS, 80).

%% 一条查询至多几个词（SAG-Wiki 同）。
max_terms() -> ?MAX_TERMS.

%% NFKC + 小写。undefined ⇒ <<>>。
-spec normalize(unicode:chardata() | undefined) -> binary().
normalize(undefined) -> <<>>;
normalize(S) ->
    case unicode:characters_to_nfkc_binary(S) of
        B when is_binary(B) -> string:lowercase(B);
        _ -> erlang:error(badarg, [S])
    end.

%% 含字母或数字？
-spec is_wordish(binary()) -> boolean().
is_wordish(T) -> re:run(T, <<"[\\p{L}\\p{N}]">>, [unicode, ucp]) =/= nomatch.

%% 问题 ⇒ [词 …]（去重保序）。Opts：limit（缺省 80）。
-spec terms(bitcask_sag_segment:segmenter(), unicode:chardata()) -> [binary()].
terms(Seg, Question) -> terms(Seg, Question, #{}).

-spec terms(bitcask_sag_segment:segmenter(), unicode:chardata(), map()) -> [binary()].
terms(Seg, Question, Opts) ->
    Limit = maps:get(limit, Opts, ?MAX_TERMS),
    Ts = [T || T <- bitcask_sag_segment:segment(Seg, normalize(Question)),
               is_wordish(T), not bitcask_sag_segment:is_stop(Seg, T)],
    lists:sublist(bitcask_sag_fuse:dedupe(Ts), Limit).

%% 问题 ⇒ 后端查询 #{any => [词 …], text => 原串}。
-spec query(bitcask_sag_segment:segmenter(), unicode:chardata()) -> map().
query(Seg, Question) -> query(Seg, Question, #{}).

query(Seg, Question, Opts) ->
    #{any => terms(Seg, Question, Opts), text => unicode:characters_to_binary(Question)}.

%% ---- S2-7 / S2-8 ----

%% 标题规范化：NFKC + 小写 + 空白归一、去首尾空白（标题表的键、名字修复的比对口径）。
-spec title_norm(unicode:chardata() | undefined) -> binary().
title_norm(undefined) -> <<>>;
title_norm(T) ->
    string:trim(re:replace(normalize(T), <<"\\s+">>, <<" ">>, [global, unicode, ucp, {return, binary}])).

%% 去重音折叠（René ⇒ rene）：规范化后 NFD、去掉组合附加符（\p{Mn}）。
-spec fold(unicode:chardata() | undefined) -> binary().
fold(T) ->
    D = unicode:characters_to_nfd_binary(title_norm(T)),
    unicode:characters_to_nfc_binary(re:replace(D, <<"\\p{Mn}">>, <<>>, [global, unicode, ucp, {return, binary}])).

%% 词 ⇒ 入索引的样子（S2-7 短语口径）：用索引的分词器切，切出来就是它本身（或含它本身，如搜索模式的「图书馆」）⇒ {word, T}；
%% 否则（多词名字、未登录的中文名字）⇒ {phrase, 词序列}，存储后端按位置索引做短语匹配。
-spec term_tokens(bitcask_sag_segment:segmenter(), binary()) -> {word, binary()} | {phrase, [binary()]}.
term_tokens(IndexSeg, T) ->
    case bitcask_sag_segment:segment(IndexSeg, normalize(T)) of
        [] -> {word, T};
        [T] -> {word, T};
        Toks ->
            case lists:member(T, Toks) of
                true -> {word, T};
                false -> {phrase, Toks}
            end
    end.

%% 多词短语 ⇒ 它的连续子短语（按空白分词），从长到短、同长从左到右，不含整句本身（S2-8 名字修复第 2 条）。
-spec sub_phrases(binary()) -> [binary()].
sub_phrases(P) ->
    Ws = [W || W <- re:split(P, <<"\\s+">>, [unicode, {return, binary}]), W =/= <<>>],
    N = length(Ws),
    [iolist_to_binary(lists:join(<<" ">>, lists:sublist(Ws, I, L)))
     || L <- lists:seq(N - 1, 1, -1), I <- lists:seq(1, N - L + 1)].
