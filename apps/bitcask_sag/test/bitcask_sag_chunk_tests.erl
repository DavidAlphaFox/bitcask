%% bitcask_sag_chunk（S2-9 切块辅助）。
-module(bitcask_sag_chunk_tests).

-include_lib("eunit/include/eunit.hrl").

u(S) -> unicode:characters_to_binary(S).

%% N 句、每句 L 个字（含句号与空格）
sents(N, L) ->
    iolist_to_binary([[lists:duplicate(L - 2, $a + (I rem 26)), ". "] || I <- lists:seq(1, N)]).

empty_and_short_test() ->
    ?assertEqual([], bitcask_sag_chunk:split(<<>>)),
    ?assertEqual([], bitcask_sag_chunk:split(<<"  \n ">>)),
    ?assertMatch([#{index := 0, body := <<"One. Two.">>, start_byte := 0, end_byte := 9, chars := 9}],
                 bitcask_sag_chunk:split(<<"One. Two.\n">>)).

target_max_overlap_test() ->
    %% 30 句 × 100 字：每块攒到 ≥ 1000 字收（10 句），下一块从上一块最后一句开始
    Text = sents(30, 100),
    Cs = bitcask_sag_chunk:split(Text),
    [?assert(C >= 999 andalso C =< 1200) || #{chars := C} <- lists:droplast(Cs)],
    %% 每块是原文切片
    [?assertEqual(B, binary:part(Text, S, E - S)) || #{body := B, start_byte := S, end_byte := E} <- Cs],
    %% 相邻块重叠恰好一整句
    lists:foreach(fun({#{body := A}, #{body := B}}) ->
                          [Last | _] = lists:reverse(bitcask_sag_terms:sentences(A)),
                          [First | _] = bitcask_sag_terms:sentences(B),
                          ?assertEqual(string:trim(Last, trailing, "."), First)   %% 块尾那句后面没空白，句号留在句里
                  end, lists:zip(lists:droplast(Cs), tl(Cs))),
    %% 覆盖全文：最后一块到文末
    ?assertEqual(byte_size(string:trim(Text, trailing)), maps:get(end_byte, lists:last(Cs))),
    %% 不重叠
    Cs0 = bitcask_sag_chunk:split(Text, #{overlap_sentences => 0}),
    ?assertEqual(3, length(Cs0)).

long_sentence_kept_whole_test() ->
    Long = iolist_to_binary([lists:duplicate(1500, $x), ". "]),
    Text = <<"Short one. ", Long/binary, "Tail here.">>,
    Cs = bitcask_sag_chunk:split(Text),
    ?assert(lists:any(fun(#{chars := C}) -> C > 1200 end, Cs)),
    %% 每块都推进，最后到文末
    #{body := LastBody} = lists:last(Cs),
    ?assertEqual(<<"Tail here.">>, binary:part(LastBody, byte_size(LastBody) - 10, 10)),
    Ends = [E || #{end_byte := E} <- Cs],
    ?assertEqual(Ends, lists:usort(Ends)).

overlap_dropped_when_it_would_stall_test() ->
    %% 第二句 1100 字：上一块最后一句（900 字）+ 它 > max ⇒ 这次不重叠，照样推进
    A = iolist_to_binary([lists:duplicate(898, $a), ". "]),
    B = iolist_to_binary([lists:duplicate(1098, $b), ". "]),
    Cs = bitcask_sag_chunk:split(<<A/binary, B/binary>>),
    ?assertEqual(2, length(Cs)),
    ?assertEqual([898 + 1, 1098 + 1], [C || #{chars := C} <- Cs]).

codepoints_and_cjk_test() ->
    %% 中文句号切句；字数按码点
    S = u(lists:duplicate(300, $中) ++ "。"),
    Text = iolist_to_binary(lists:duplicate(5, S)),
    Cs = bitcask_sag_chunk:split(Text, #{target => 600, max => 700}),
    %% 5 句 × 301 字，两句一块、重叠一句 ⇒ 4 块
    ?assertEqual([602, 602, 602, 602], [C || #{chars := C} <- Cs]),
    [?assertEqual(B, binary:part(Text, St, E - St)) || #{body := B, start_byte := St, end_byte := E} <- Cs].

units_test() ->
    Us = bitcask_sag_chunk:units(<<"doc">>, <<"T">>, sents(30, 100), #{}),
    ?assertMatch([#{id := <<"doc#0">>, doc := <<"doc">>, title := <<"T">>, meta := #{start_byte := 0}} | _], Us),
    ?assertEqual(<<"doc#2">>, maps:get(id, lists:nth(3, Us))),
    ?assertNot(maps:is_key(title, hd(bitcask_sag_chunk:units(<<"d">>, undefined, <<"A b.">>, #{})))).
