%% -------------------------------------------------------------------
%% bitcask_sag_chunk — 切块辅助（S2-9；论文 §3.2 / 附录 D）：长文 ⇒ 约 1000 字的单元，相邻块至少重叠一整句。
%% 纯函数，宿主用不用随意；后端不变（单元照常 put_units）。
%%
%% split(Text, Opts) ⇒ [#{index, body, start_byte, end_byte, chars}]，Opts（缺省见 defaults/0）：
%%   target            攒到约这么多个字（码点）就收：块里的句子一句句加，长度够 target 就停；
%%   max               加下一句会超过它就不加（一整句本身超过 max ⇒ 这一句单独成块、整句保留，不从句中切）；
%%   overlap_sentences 下一块从上一块的最后几句开始（缺省 1）。重叠的句子加上下一句就超过 max ⇒ 这一次不重叠（不然推不动）。
%% 句子边界 = bitcask_sag_terms:sentence_spans/1（与桥接词的句子同一套）。body 是原文切片，去掉首尾空白；
%% start_byte / end_byte 是 body 在原文里的字节区间，chars 是 body 的码点数。
%% units(DocId, Title, Text, Opts) ⇒ 单元列表 [#{id => <<DocId, "#", 序号>>, doc, title, body, meta => #{start_byte, end_byte}}]，
%% 可以直接交给 bitcask_sag_corpus:put_units/4。
%% -------------------------------------------------------------------
-module(bitcask_sag_chunk).

-export([defaults/0, split/1, split/2, units/4]).

-spec defaults() -> map().
defaults() -> #{target => 1000, max => 1200, overlap_sentences => 1}.

-spec split(unicode:chardata()) -> [map()].
split(Text) -> split(Text, #{}).

-spec split(unicode:chardata(), map()) -> [map()].
split(Text0, Opts) ->
    O = maps:merge(defaults(), Opts),
    Text = unicode:characters_to_binary(Text0),
    Spans = bitcask_sag_terms:sentence_spans(Text),
    T = list_to_tuple([{S, E, cp_len(binary:part(Text, S, E - S))} || {S, E} <- Spans]),
    case tuple_size(T) of
        0 -> [];
        N -> go(T, N, Text, O, 1, 0, 0, [])
    end.

%% I = 本块第一句，PrevLast = 上一块最后一句（0 = 没有）。
go(T, N, Text, O, I, PrevLast, Ix, Acc) ->
    J0 = extend(T, N, O, I, chars(T, I)),
    {I2, J} = case J0 > PrevLast of
                  true -> {I, J0};
                  false -> {PrevLast + 1, extend(T, N, O, PrevLast + 1, chars(T, PrevLast + 1))}   %% 重叠推不动 ⇒ 不重叠
              end,
    Acc2 = [chunk(T, Text, I2, J, Ix) | Acc],
    case J >= N of
        true -> lists:reverse(Acc2);
        false ->
            Next = max(I2 + 1, J - maps:get(overlap_sentences, O) + 1),
            go(T, N, Text, O, Next, J, Ix + 1, Acc2)
    end.

extend(_T, N, _O, J, _Len) when J >= N -> N;
extend(T, N, O, J, Len) ->
    case Len >= maps:get(target, O) of
        true -> J;
        false ->
            Next = Len + chars(T, J + 1),
            case Next > maps:get(max, O) of
                true -> J;
                false -> extend(T, N, O, J + 1, Next)
            end
    end.

chars(T, I) -> element(3, element(I, T)).

chunk(T, Text, I, J, Ix) ->
    {S0, _, _} = element(I, T),
    {_, E0, _} = element(J, T),
    Raw = binary:part(Text, S0, E0 - S0),
    Lead = byte_size(Raw) - byte_size(string:trim(Raw, leading)),
    Body = string:trim(Raw),
    #{index => Ix, body => Body, start_byte => S0 + Lead, end_byte => S0 + Lead + byte_size(Body), chars => cp_len(Body)}.

-spec units(binary(), binary() | undefined, unicode:chardata(), map()) -> [map()].
units(DocId, Title, Text, Opts) ->
    [maps:merge(#{id => <<DocId/binary, $#, (integer_to_binary(Ix))/binary>>, doc => DocId, body => B,
                  meta => #{start_byte => S, end_byte => E}},
                case Title of undefined -> #{}; _ -> #{title => Title} end)
     || #{index := Ix, body := B, start_byte := S, end_byte := E} <- split(Text, Opts)].

cp_len(B) -> length(unicode:characters_to_list(B)).
