%% -------------------------------------------------------------------
%% bitcask_sag_segment — 最小分词器：jieba 词典 DAG + 最大概率路径（没有 HMM），给**查询与桥接词**用。
%% 移植自 Keelson `im.ttalk.text.segment`（designs/sag-retrieval.md §3.6）。
%%
%% 为什么不只用库的分析器（bitcask:analyze/3）：名字表（卡名 / 别名 / 标题）要整个认出来（「柳青岚」不被切成
%% 「柳青 + 岚」），桥接词也要在库外切种子正文；检索库自己的分析器是存储后端的事，与这里可以不同。
%%
%% 规则：
%%   - 词典：<Dir>/jieba.dict.utf8（「词 频 词性」）+ 可选 <Dir>/stop_words.utf8。缺省目录 = bitcask 应用自带的
%%     priv/dict（default_dict_dir/0）。同目录只加载一次，放进 persistent_term（约 35 万词）；分词器里只存键，
%%     分词器在进程之间传递不拷贝词典。
%%   - 汉字串：DAG 最大概率路径（词长 ≤ 16 个字）；连续 2–4 个非停用的单字并成一个词（未登录词 / 人名的替身）。
%%   - 非汉字的字母数字串：整串一词、转小写。
%%   - 名字表：切词前先用 Aho–Corasick 整个认出来（最左优先、同起点最长），比对按小写，整名本身一个词。
%%   - 没有词典（dict => undefined）：汉字全按单字、再按上面的规则并词。
%% IDF（词典近似）：idf(t) = ln(总频 / 频(t))；未登录词 oov_idf/0。真实 df 由存储后端给（流水线优先用它）。
%%
%% S2-5（论文附录 D）两个开关，缺省都是 S2 之前的行为：
%%   mode => precise | search   search = jieba 搜索模式（cut_for_search）：DAG 切出的词长 > 2 时先补词典里有的 2 字子词，
%%                              长 > 3 时再补 3 字子词，然后才是词本身。需要词典；没有词典时同 precise。
%%   latin => split | keep_connected   keep_connected = 用 - 或 . 连起来的拉丁串（half-ounce、A.H.G.、3.14）整个保留，并在它前面补上
%%                              各段里长度 ≥ 2、含字母的部分（half ounce half-ounce）；C++ 这类「字母 + ++」整个保留。
%% 换了这两个开关（或名字表）入库的词就变了，存储后端用 fingerprint/1 记下切词器（bitcask_sag_bitcask）。
%%
%% 英文口径（贴近 SQLite FTS5 unicode61 + 短停用词表；论文的 BM25 基线就是它）两个开关，缺省都是之前的行为：
%%   stop_words => dict | english | none   dict（缺省）= 词典自带的停用词表（jieba 的 stop_words.utf8，英文部分 618 个，含 first / name /
%%                              major / found / one … 这类实词，英文查询会丢词）；english = 内置的英文虚词短表（english_stop_words/0，
%%                              替换词典的）；none = 不用词典的。追加的 stop 三种都照加。
%%   fold => false | true       true = 去重音（NFD 后去掉组合附加符：café ⇒ cafe），入库与查询两侧都做（同 unicode61 的 remove_diacritics）。
%% 英文语料推荐 segmenter(#{stop_words => english, fold => true})（不带词典）：MuSiQue 上 BM25F 初召 R@10 52.83 ⇒ 55.16。
%%
%% 文本都是 UTF-8 binary；切出来的词也是 binary。长度按码点计。
%% -------------------------------------------------------------------
-module(bitcask_sag_segment).

-export([max_word/0, oov_idf/0, default_dict_dir/0,
         load_dict/1, load_dict/2, dict/0, dict/1, forget_dict/1, english_stop_words/0,
         segmenter/1, segment/2, is_stop/2, is_name/2, dict_idf/2,
         names/1, with_names/2, without_names/1, fingerprint/1]).

-define(MAX_WORD, 16).
-define(OOV_IDF, 12.0).
-define(NAME_MIN, 2).
-define(NAME_MAX, 32).
-define(PT(K), {?MODULE, dict, K}).

-type dict() :: #{freq := #{binary() => pos_integer()}, stop := #{binary() => true}, logt := float()}.
-type dict_ref() :: {sag_dict, binary()} | dict() | undefined.
-type segmenter() :: #{dict := dict_ref(), stop := #{binary() => true},
                       names := undefined | #{auto := bitcask_sag_aho:automaton(), set := #{binary() => true}},
                       mode => precise | search, latin => split | keep_connected, names_list => [binary()],
                       stop_words => dict | english | none, fold => boolean()}.
-export_type([segmenter/0, dict_ref/0]).

max_word() -> ?MAX_WORD.
oov_idf() -> ?OOV_IDF.

%% bitcask 应用自带的 jieba 词典目录（priv/dict）。
-spec default_dict_dir() -> file:filename().
default_dict_dir() ->
    case code:priv_dir(bitcask) of
        {error, _} -> erlang:error({no_priv_dir, bitcask});
        P -> filename:join(P, "dict")
    end.

%% 词典目录 ⇒ dict()（不缓存）；jieba.dict.utf8 不在 ⇒ undefined。ExtraStop = 追加的停用词。
-spec load_dict(file:filename()) -> dict() | undefined.
load_dict(Dir) -> load_dict(Dir, []).

-spec load_dict(file:filename(), [binary()]) -> dict() | undefined.
load_dict(Dir, ExtraStop) ->
    case file:read_file(filename:join(Dir, "jieba.dict.utf8")) of
        {ok, Bin} ->
            {Freq, Total} = lists:foldl(fun parse_dict_line/2, {#{}, 0.0}, binary:split(Bin, [<<"\n">>, <<"\r\n">>], [global])),
            Stop0 = case file:read_file(filename:join(Dir, "stop_words.utf8")) of
                        {ok, SB} -> [string:trim(W) || W <- binary:split(SB, [<<"\n">>, <<"\r\n">>], [global])];
                        _ -> []
                    end,
            Stop = maps:from_list([{W, true} || W <- Stop0 ++ [iolist_to_binary(E) || E <- ExtraStop], W =/= <<>>]),
            #{freq => Freq, stop => Stop, logt => math:log(max(1.0, Total))};
        {error, _} ->
            undefined
    end.

parse_dict_line(Line, {M, T} = Acc) ->
    case binary:split(Line, <<" ">>, [global]) of
        [W, F | _] when W =/= <<>> ->
            case catch binary_to_integer(F) of
                N when is_integer(N), N > 0 -> {M#{W => N}, T + N};
                _ -> Acc
            end;
        _ -> Acc
    end.

%% 缺省目录（bitcask priv/dict）的词典引用，按目录缓存（见 dict/1）。
-spec dict() -> dict_ref().
dict() -> dict(default_dict_dir()).

%% 同 load_dict/1，但按规范化的目录缓存进 persistent_term：同目录只加载一次。⇒ 引用（交给 segmenter/1 的 dict）；
%% 词典文件不在 ⇒ undefined。
-spec dict(file:filename() | undefined) -> dict_ref().
dict(undefined) -> undefined;
dict(Dir) ->
    Key = unicode:characters_to_binary(filename:absname(Dir)),
    case persistent_term:get(?PT(Key), undefined) of
        undefined ->
            case load_dict(Dir) of
                undefined -> undefined;
                D -> persistent_term:put(?PT(Key), D), {sag_dict, Key}
            end;
        _ ->
            {sag_dict, Key}
    end.

%% 丢掉缓存的词典（persistent_term 删除会触发全局 GC，少用）。
-spec forget_dict(file:filename()) -> ok.
forget_dict(Dir) ->
    _ = persistent_term:erase(?PT(unicode:characters_to_binary(filename:absname(Dir)))),
    ok.

resolve(undefined) -> undefined;
resolve({sag_dict, Key}) -> persistent_term:get(?PT(Key), undefined);
resolve(#{freq := _} = D) -> D.

%% 英文虚词短表（stop_words => english）：冠词、介词、连词、代词、be / do / have 的屈折、疑问词。只放没有检索意义的词。
-spec english_stop_words() -> [binary()].
english_stop_words() ->
    [<<"a">>, <<"an">>, <<"and">>, <<"are">>, <<"as">>, <<"at">>, <<"be">>, <<"been">>, <<"being">>, <<"but">>, <<"by">>,
     <<"did">>, <<"do">>, <<"does">>, <<"for">>, <<"from">>, <<"had">>, <<"has">>, <<"have">>, <<"he">>, <<"her">>, <<"his">>,
     <<"how">>, <<"i">>, <<"in">>, <<"into">>, <<"is">>, <<"it">>, <<"its">>, <<"of">>, <<"on">>, <<"or">>, <<"she">>, <<"that">>,
     <<"the">>, <<"their">>, <<"them">>, <<"they">>, <<"this">>, <<"to">>, <<"was">>, <<"were">>, <<"what">>, <<"when">>,
     <<"where">>, <<"which">>, <<"who">>, <<"whom">>, <<"whose">>, <<"why">>, <<"will">>, <<"with">>, <<"would">>].

%% ⇒ 分词器。Opts：dict（dict/1 的引用、load_dict/1 的结果或 undefined）、names（名字表，[binary()]）、
%% stop（追加停用词，会转小写）、mode、latin、stop_words、fold（见模块头）。
-spec segmenter(map()) -> segmenter().
segmenter(Opts) ->
    Fold = maps:get(fold, Opts, false) =:= true,
    Names = [N || N0 <- maps:get(names, Opts, []), is_binary(N0) orelse is_list(N0),
                  N1 <- [string:lowercase(string:trim(unicode:characters_to_binary(N0)))],
                  N <- [case Fold of true -> fold_text(N1); false -> N1 end],
                  cp_len(N) >= ?NAME_MIN, cp_len(N) =< ?NAME_MAX],
    Uniq = dedupe(Names),
    StopWords = case maps:get(stop_words, Opts, dict) of
                    W when W =:= dict; W =:= english; W =:= none -> W;
                    Bad -> erlang:error({badarg, {stop_words, Bad}})
                end,
    #{dict => maps:get(dict, Opts, undefined),
      stop_words => StopWords,
      fold => Fold,
      stop => maps:from_list([{string:lowercase(unicode:characters_to_binary(S)), true} || S <- maps:get(stop, Opts, [])]),
      mode => maps:get(mode, Opts, precise),
      latin => maps:get(latin, Opts, split),
      names_list => Uniq,
      names => case Uniq of
                   [] -> undefined;
                   _ -> #{auto => bitcask_sag_aho:build(Uniq), set => maps:from_list([{N, true} || N <- Uniq])}
               end}.

%% 名字表（小写、去重，构造时的顺序）。
-spec names(segmenter()) -> [binary()].
names(Seg) -> maps:get(names_list, Seg, []).

%% 同一个分词器、名字表追加 Extra（S2-7：查询期从种子原文识别出的名字）。
-spec with_names(segmenter(), [unicode:chardata()]) -> segmenter().
with_names(Seg, []) -> Seg;
with_names(Seg, Extra) -> rebuild(Seg, names(Seg) ++ Extra).

%% 同一个分词器、不认**多词**名字（S2-7 短语口径：多词名字的各个词单独入索引，按短语匹配）。
%% 不含空白的名字（中文名、单词名）照旧整个认：中文的单字合并随上下文变（「林舟」单独是一个词、在长句里是两个单字），
%% 拆开就没法稳定地按短语对上，所以中文名字两侧都整词。
-spec without_names(segmenter()) -> segmenter().
without_names(Seg) ->
    rebuild(Seg, [N || N <- names(Seg), re:run(N, <<"\\s">>, [unicode, ucp]) =:= nomatch]).

rebuild(Seg, Names) ->
    segmenter(#{dict => maps:get(dict, Seg), names => Names, stop => maps:keys(maps:get(stop, Seg)),
                mode => maps:get(mode, Seg, precise), latin => maps:get(latin, Seg, split),
                stop_words => maps:get(stop_words, Seg, dict), fold => maps:get(fold, Seg, false)}).

%% 去重音：NFD 后去掉组合附加符（\p{Mn}），再 NFC。
fold_text(S) ->
    unicode:characters_to_nfc_binary(
      re:replace(unicode:characters_to_nfd_binary(S), <<"\\p{Mn}">>, <<>>, [global, unicode, ucp, {return, binary}])).

%% 切词器的指纹（十六进制 SHA-256）：mode、latin、追加停用词、词典的身份（词数 + 总频的对数；没有词典 = none）；
%% stop_words / fold 取非缺省值时另记（缺省时指纹与加这两个开关之前逐位相同，已有目录照常打开）。
%% 词典按内容认、不按路径，搬目录 / 换机器不算变。名字表不算：它由宿主随语料增删（存储后端的切词器记录用这个指纹）。
-spec fingerprint(segmenter()) -> binary().
fingerprint(Seg) ->
    DictId = case resolve(maps:get(dict, Seg)) of
                 undefined -> none;
                 #{freq := F, logt := L} -> {map_size(F), L}
             end,
    Base = {sag_segmenter, 1, maps:get(mode, Seg, precise), maps:get(latin, Seg, split),
            lists:sort(maps:keys(maps:get(stop, Seg))), DictId},
    Extra = [{stop_words, W} || W <- [maps:get(stop_words, Seg, dict)], W =/= dict]
        ++ [{fold, true} || maps:get(fold, Seg, false) =:= true],
    Term = case Extra of
               [] -> Base;
               _ -> erlang:append_element(Base, Extra)
           end,
    binary:encode_hex(crypto:hash(sha256, term_to_binary(Term)), lowercase).

%% 停用词？（追加的 + stop_words 选的那张表：词典的 / 内置英文短表 / 无）
-spec is_stop(segmenter(), binary()) -> boolean().
is_stop(#{stop := S} = Seg, W) ->
    maps:is_key(W, S) orelse
        case maps:get(stop_words, Seg, dict) of
            dict ->
                case resolve(maps:get(dict, Seg)) of
                    #{stop := DS} -> maps:is_key(W, DS);
                    undefined -> false
                end;
            english -> lists:member(W, english_stop_words());
            none -> false
        end.

%% 名字表里的整名？（小写比）
-spec is_name(segmenter(), binary()) -> boolean().
is_name(#{names := undefined}, _) -> false;
is_name(#{names := #{set := S}}, T) -> maps:is_key(T, S).

%% 文本 ⇒ 词序列（拉丁转小写；名字表里的整名以小写整名出现）。
-spec segment(segmenter(), unicode:chardata() | undefined) -> [binary()].
segment(Seg, undefined) -> segment(Seg, <<>>);
segment(Seg, Text) ->
    S = case maps:get(fold, Seg, false) of
            true -> fold_text(unicode:characters_to_binary(Text));
            false -> unicode:characters_to_binary(Text)
        end,
    D = resolve(maps:get(dict, Seg)),
    case maps:get(names, Seg) of
        undefined -> plain(Seg, D, S);
        #{auto := Auto} ->
            Ls = string:lowercase(S),
            Cs = unicode:characters_to_list(S),
            LCs = unicode:characters_to_list(Ls),
            %% 折小写改了长度（极少数字符）⇒ 下标对不回原文，不认整名
            case length(Cs) =:= length(LCs) of
                false -> plain(Seg, D, S);
                true -> with_names(Seg, D, Cs, LCs, bitcask_sag_aho:leftmost_longest(Auto, LCs), 0, [])
            end
    end.

with_names(Seg, D, Cs, _LCs, [], From, Acc) ->
    lists:append(lists:reverse([plain(Seg, D, slice(Cs, From, length(Cs))) | Acc]));
with_names(Seg, D, Cs, LCs, [{A, B, _} | More], From, Acc) ->
    Name = slice(LCs, A, B),
    with_names(Seg, D, Cs, LCs, More, B, [[Name], plain(Seg, D, slice(Cs, From, A)) | Acc]).

slice(Cs, From, To) -> unicode:characters_to_binary(lists:sublist(Cs, From + 1, To - From)).

-define(RUN_RE, <<"\\p{Han}+|(?:(?!\\p{Han})[\\p{L}\\p{N}_])+">>).
%% keep_connected：汉字串 | 字母 + ++ | 用 - . 连起来的拉丁段
-define(RUN_RE_CONNECTED,
        <<"\\p{Han}+|\\p{L}+\\+\\+|(?:(?!\\p{Han})[\\p{L}\\p{N}_])+(?:[-.](?:(?!\\p{Han})[\\p{L}\\p{N}_])+)*">>).

plain(_Seg, _D, <<>>) -> [];
plain(Seg, D, S) ->
    Re = case maps:get(latin, Seg, split) of keep_connected -> ?RUN_RE_CONNECTED; split -> ?RUN_RE end,
    case re:run(S, Re, [global, unicode, ucp, {capture, first, binary}]) of
        nomatch -> [];
        {match, Runs} ->
            lists:flatmap(fun([R]) ->
                                  case is_han(R) of
                                      true -> search_expand(Seg, D, merge_singles(Seg, cut_han(D, unicode:characters_to_list(R))));
                                      false -> latin_tokens(string:lowercase(R))
                                  end
                          end, Runs)
    end.

%% 连写拉丁串 ⇒ 长度 ≥ 2、含字母的各段 + 整串；没有连接符 ⇒ 原样。
latin_tokens(R) ->
    case binary:match(R, [<<"-">>, <<".">>]) of
        nomatch -> [R];
        _ ->
            Parts = [P || P <- binary:split(R, [<<"-">>, <<".">>], [global]),
                          cp_len(P) >= 2, re:run(P, <<"\\p{L}">>, [unicode, ucp]) =/= nomatch],
            Parts ++ [R]
    end.

%% jieba 搜索模式：长 > 2 的词先补词典里有的 2 字子词，长 > 3 的再补 3 字子词，然后是词本身。
search_expand(#{mode := search}, D, Toks) when D =/= undefined ->
    lists:flatmap(fun(T) ->
                          Cs = unicode:characters_to_list(T),
                          N = length(Cs),
                          G2 = case N > 2 of true -> grams(D, Cs, 2); false -> [] end,
                          G3 = case N > 3 of true -> grams(D, Cs, 3); false -> [] end,
                          G2 ++ G3 ++ [T]
                  end, Toks);
search_expand(_Seg, _D, Toks) -> Toks.

grams(D, Cs, K) ->
    [G || I <- lists:seq(1, length(Cs) - K + 1),
          G <- [unicode:characters_to_binary(lists:sublist(Cs, I, K))],
          freq_of(D, G) =/= undefined].

is_han(R) -> re:run(R, <<"^\\p{Han}">>, [unicode]) =/= nomatch.

freq_of(undefined, _) -> undefined;
freq_of(#{freq := F}, W) -> maps:get(W, F, undefined).

%% 一段纯汉字：从尾往前，best(i) = 从 i 到尾的最大对数概率，nxt(i) = 第一个词的终点（jieba 的 calc，不带 HMM）。
%% 同分取较短的词（先遇到的 j）。
cut_han(D, Cs) ->
    N = length(Cs),
    T = list_to_tuple(Cs),
    LogT = case D of #{logt := L} -> L; undefined -> 0.0 end,
    Best = lists:foldl(fun(I, B) ->
                               {Sc, J} = best_at(D, LogT, T, N, I, B),
                               B#{I => {Sc, J}}
                       end, #{N => {0.0, N}}, lists:seq(N - 1, 0, -1)),
    walk(Best, T, 0, N, []).

best_at(D, LogT, T, N, I, Best) ->
    Max = min(N, I + ?MAX_WORD),
    {_, Pick} =
        lists:foldl(fun(J, {W, Acc}) ->
                            W2 = <<W/binary, (element(J, T))/utf8>>,
                            F = freq_of(D, W2),
                            case F =/= undefined orelse J =:= I + 1 of
                                false -> {W2, Acc};
                                true ->
                                    {BJ, _} = maps:get(J, Best),
                                    Sc = math:log(case F of undefined -> 1; _ -> F end) - LogT + BJ,
                                    case Acc of
                                        {S0, _} when S0 >= Sc -> {W2, Acc};
                                        _ -> {W2, {Sc, J}}
                                    end
                            end
                    end, {<<>>, none}, lists:seq(I + 1, Max)),
    Pick.

walk(_Best, _T, I, N, Acc) when I >= N -> lists:reverse(Acc);
walk(Best, T, I, N, Acc) ->
    {_, J} = maps:get(I, Best),
    W = unicode:characters_to_binary([element(K, T) || K <- lists:seq(I + 1, J)]),
    walk(Best, T, J, N, [W | Acc]).

%% 连续 2–4 个非停用的单字 ⇒ 并成一个词；别的原样。
merge_singles(Seg, Toks) -> merge_singles(Seg, Toks, [], []).

merge_singles(_Seg, [], Run, Acc) -> lists:reverse(flush(Run, Acc));
merge_singles(Seg, [T | Rest], Run, Acc) ->
    case cp_len(T) =:= 1 andalso not is_stop(Seg, T) of
        true -> merge_singles(Seg, Rest, [T | Run], Acc);
        false -> merge_singles(Seg, Rest, [], [T | flush(Run, Acc)])
    end.

flush(Run, Acc) when length(Run) >= 2, length(Run) =< 4 -> [iolist_to_binary(lists:reverse(Run)) | Acc];
flush(Run, Acc) -> Run ++ Acc.                %% Run 是倒序的，Acc 也是倒序 ⇒ 直接接上

%% 词典近似 idf：ln(总频 / 频(t))；未登录 ⇒ oov_idf；名字表里的整名至少 oov_idf；没有词典 ⇒ oov_idf。
-spec dict_idf(segmenter(), binary()) -> float().
dict_idf(Seg, T) ->
    Base = case resolve(maps:get(dict, Seg)) of
               undefined -> ?OOV_IDF;
               #{logt := L} = D ->
                   case freq_of(D, T) of
                       undefined -> ?OOV_IDF;
                       F -> max(0.0, L - math:log(F))
                   end
           end,
    case is_name(Seg, T) of
        true -> max(?OOV_IDF, Base);
        false -> Base
    end.

cp_len(B) -> length(unicode:characters_to_list(B)).

dedupe(L) -> dedupe(L, #{}, []).
dedupe([], _, Acc) -> lists:reverse(Acc);
dedupe([X | R], Seen, Acc) ->
    case Seen of
        #{X := _} -> dedupe(R, Seen, Acc);
        _ -> dedupe(R, Seen#{X => true}, [X | Acc])
    end.
