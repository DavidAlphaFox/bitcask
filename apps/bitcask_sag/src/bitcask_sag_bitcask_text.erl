%% -------------------------------------------------------------------
%% bitcask_sag_bitcask_text — 内部：切词文本的编码（bitcask 后端用）。移植自 Keelson `im.ttalk.sag.bitcask.text`。
%%
%% 为什么要编码：查询词是 bitcask_sag_segment 切出来的词（名字表里的「alice paul」是**一个**词），检索库要做到
%% 索引词 == 切词器的词（df / N 也直接问检索库要这个词）。做法同 SAG-Wiki 的 FTS5：入库前切好、空格拼接，库用
%% whitespace 分析器。libbitcask 的 whitespace 分析器只按 Unicode 空白切、标点留在词里；入库与 search_fields 的叶子
%% 都过 NFKC + 完整 case fold（ß ⇒ ss）；search_bool 的叶子不过分析器（原样比对）；查询串里 field: 前缀、^数字后缀、
%% 开头的 + / -、( 与 " 是语法。
%% ⇒ 把每个词编码成分析器**一定不改**、查询语法**一定不认**的样子：保留 a-z 0-9 与 CJK 统一表意文字（U+3400–4DBF、
%% U+4E00–9FFF，NFKC 与 case fold 下不变），别的每个 UTF-16 码元写成 _ + 4 位小写十六进制（「alice paul」⇒
%% alice_0020paul，「_」本身 ⇒ _005f）。编码是单射，两边用同一个函数 ⇒ 一致性不依赖分析器的折叠表。
%% 与 Keelson 同一种编码（库里的词逐字节相同）。
%% -------------------------------------------------------------------
-module(bitcask_sag_bitcask_text).

-export([encode_token/1, field_text/1, tokens/2, unit_terms/2, field_keys/0]).

safe(C) -> (C >= $a andalso C =< $z) orelse (C >= $0 andalso C =< $9)
               orelse (C >= 16#3400 andalso C =< 16#4DBF) orelse (C >= 16#4E00 andalso C =< 16#9FFF).

%% 切词器的一个词 ⇒ 库里的词。
-spec encode_token(binary()) -> binary().
encode_token(T) ->
    Cs = unicode:characters_to_list(T),
    case lists:all(fun safe/1, Cs) of
        true -> T;
        false -> iolist_to_binary([enc(C) || C <- Cs])
    end.

enc(C) ->
    case safe(C) of
        true -> <<C/utf8>>;
        false when C > 16#FFFF ->
            V = C - 16#10000,
            [hex4(16#D800 + (V bsr 10)), hex4(16#DC00 + (V band 16#3FF))];
        false -> hex4(C)
    end.

hex4(U) -> [$_ | string:lowercase(io_lib:format("~4.16.0B", [U]))].

%% 一段文本 ⇒ 切词器的词（先 NFKC + 小写，同内存参考后端与 bitcask_sag_query）。
-spec tokens(bitcask_sag_segment:segmenter(), binary() | undefined) -> [binary()].
tokens(_Seg, undefined) -> [];
tokens(Seg, S) ->
    case string:trim(S) of
        <<>> -> [];
        _ -> bitcask_sag_segment:segment(Seg, bitcask_sag_query:normalize(S))
    end.

%% 词序列 ⇒ 入库的字段文本（编码后空格拼接）。
-spec field_text([binary()]) -> binary().
field_text(Toks) -> iolist_to_binary(lists:join(<<" ">>, [encode_token(T) || T <- Toks])).

%% 单元里参与检索的字段。
field_keys() -> [title, heading, body].

%% 单元 ⇒ #{字段 => 词序列}。
-spec unit_terms(bitcask_sag_segment:segmenter(), map()) -> #{atom() => [binary()]}.
unit_terms(Seg, U) -> maps:from_list([{F, tokens(Seg, maps:get(F, U, undefined))} || F <- field_keys()]).
