#!/usr/bin/env escript
%% -*- erlang -*-
%%! -noshell
%% -------------------------------------------------------------------
%% 论文档的规模与成本基准（S2-9；设计稿 §10-7）。⛔ 不进产物、不进 eunit。先 `rebar3 compile`，在仓库根运行：
%%
%%   escript apps/bitcask_sag/scripts/scale_bench.escript [--sizes 10000,100000] [--questions 50] [--concurrency 1,8]
%%
%% 合成语料：词表 50,000 个假词、按 Zipf(1) 抽；每个单元一个两词大写名字作标题，正文 ~150 词并点名 2 个别的单元的名字（桥接名字），
%% 后端用论文口径（name_mode phrase、正文 df、jieba 搜索模式 + 拉丁连写词）。问题 = 某个单元正文里的几个词 + 它点名的一个名字。
%% 打分器是零开销的确定性假打分器（按文字哈希给 logit），所以测的是**检索与编排**的耗时；判定次数与真打分器无关、可直接读。
%% 报告：入库耗时；每个 search_concurrency 下每问 p50 / p90 毫秒、平均 / 最多判定次数（论文档应 ≤ 约 340）。
%% 库建在 /tmp/sagbench<数字>，跑完删掉（--keep 保留）。
%% -------------------------------------------------------------------

-define(VOCAB, 50000).

main(Args) ->
    Root = filename:dirname(filename:dirname(filename:dirname(filename:dirname(filename:absname(escript:script_name()))))),
    [code:add_patha(D) || D <- filelib:wildcard(filename:join(Root, "_build/default/lib/*/ebin"))],
    ok = load_eval(Root),
    O = parse(Args, #{sizes => [10000], questions => 50, concurrency => [1, 8], keep => false, words => 150}),
    {ok, _} = application:ensure_all_started(bitcask_sag),
    rand:seed(exsss, {7, 11, 13}),
    Vocab = list_to_tuple([word(I) || I <- lists:seq(1, ?VOCAB)]),
    Rows = [bench(N, Vocab, O) || N <- maps:get(sizes, O)],
    io:format("~n| 单元数 | 入库 s | search_concurrency | p50 ms | p90 ms | 判定 / 问（平均） | 判定 / 问（最多） | 错 |~n"
              "|---|---|---|---|---|---|---|---|~n"),
    [io:format("| ~B | ~.1f | ~B | ~s | ~s | ~s | ~s | ~B |~n", [N, Ix, Cc, f(maps:get(p50, S)), f(maps:get(p90, S)),
                                                              f(maps:get(judgments, S)), f(maps:get(judgments_max, S)), maps:get(errors, S)])
     || {N, Ix, Res} <- Rows, {Cc, S} <- Res],
    ok.

%% 评估模块在 test/ 下（不进产物）：启动时编进内存。
load_eval(Root) ->
    Src = filename:join([Root, "apps", "bitcask_sag", "test", "bitcask_sag_eval.erl"]),
    {ok, Mod, Bin} = compile:file(Src, [binary, report_errors]),
    {module, Mod} = code:load_binary(Mod, Src, Bin),
    ok.

parse([], O) -> O;
parse(["--sizes", V | R], O) -> parse(R, O#{sizes => ints(V)});
parse(["--questions", V | R], O) -> parse(R, O#{questions => list_to_integer(V)});
parse(["--concurrency", V | R], O) -> parse(R, O#{concurrency => ints(V)});
parse(["--words", V | R], O) -> parse(R, O#{words => list_to_integer(V)});
parse(["--keep" | R], O) -> parse(R, O#{keep => true});
parse([Bad | _], _) -> io:format(standard_error, "不认得的参数：~s~n", [Bad]), halt(2).

ints(V) -> [list_to_integer(X) || X <- string:split(V, ",", all)].

f(undefined) -> "—";
f(X) when is_integer(X) -> integer_to_list(X);
f(X) -> io_lib:format("~.1f", [X]).

%% 假词：字母串（避开停用词表那些真词），不同 I 不同。
word(I) -> list_to_binary(word_chars(I + 26 * 26, [])).
word_chars(0, Acc) -> Acc;
word_chars(I, Acc) -> word_chars(I div 26, [$a + I rem 26 | Acc]).

zipf(Vocab) -> element(min(?VOCAB, trunc(math:pow(?VOCAB, rand:uniform()))), Vocab).

cap(<<C, R/binary>>) -> <<(C - 32), R/binary>>.

name(I, Vocab) -> <<(cap(element((I * 7919) rem ?VOCAB + 1, Vocab)))/binary, " ", (cap(element((I * 104729) rem ?VOCAB + 1, Vocab)))/binary>>.

unit(I, N, Vocab, Words) ->
    Links = [rand:uniform(N) - 1 || _ <- [1, 2]],
    Body = iolist_to_binary(lists:join(<<" ">>, [zipf(Vocab) || _ <- lists:seq(1, Words div 2)]
                                       ++ [<<"near ", (name(L, Vocab))/binary>> || L <- Links]
                                       ++ [zipf(Vocab) || _ <- lists:seq(1, Words div 2)])),
    {#{id => <<"u", (integer_to_binary(I))/binary>>, title => name(I, Vocab), body => <<Body/binary, ".">>}, Links}.

bench(N, Vocab, O) ->
    Dir = "/tmp/sagbench" ++ integer_to_list(erlang:unique_integer([positive])),
    Seg = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:dict(), mode => search, latin => keep_connected}),
    try
        {ok, C} = bitcask_sag_bitcask:open(Dir, #{segmenter => Seg, name_mode => phrase, df_field => body, field_scoring => bm25f}),
        T0 = erlang:monotonic_time(millisecond),
        QSrc = lists:foldl(fun(I, Acc) ->
                                   {#{id := Id} = U, Links} = unit(I, N, Vocab, maps:get(words, O)),
                                   true = bitcask_sag_corpus:put_units(C, Id, [U], Id),
                                   case (I + 1) rem 10000 of 0 -> io:format(standard_error, "~B: 入库 ~B~n", [N, I + 1]); _ -> ok end,
                                   case length(Acc) < maps:get(questions, O) andalso I rem max(1, N div maps:get(questions, O)) =:= 0 of
                                       true -> [{U, hd(Links)} | Acc];
                                       false -> Acc
                                   end
                           end, [], lists:seq(0, N - 1)),
        IndexS = (erlang:monotonic_time(millisecond) - T0) / 1000,
        Cases = [#{id => maps:get(id, U), gold => [],
                   query => iolist_to_binary([lists:join(<<" ">>, lists:sublist(binary:split(maps:get(body, U), <<" ">>, [global]), 3, 4)),
                                              <<" ">>, name(L, Vocab), <<"?">>])}
                 || {U, L} <- lists:reverse(QSrc)],
        Judge = #{name => <<"hash">>,
                  score => fun(_Req, Texts) -> [(erlang:phash2(X, 800) / 100) - 4.0 || X <- Texts] end},
        Res = [begin
                   Opts = maps:merge(bitcask_sag:paper_defaults(), #{segmenter => Seg, judge => Judge, search_concurrency => Cc}),
                   F = fun(#{query := Q}) ->
                               {ok, R} = bitcask_sag:run(C, Q, Opts),
                               #{ids => [maps:get(id, H) || H <- maps:get(hits, R)], judgments => maps:get(judged, maps:get(trace, R))}
                       end,
                   _ = F(hd(Cases)),                                                   %% 热身
                   {Cc, bitcask_sag_eval:summarize(bitcask_sag_eval:run_method(F, Cases, #{ks => [10]}))}
               end || Cc <- maps:get(concurrency, O)],
        ok = bitcask_sag_bitcask:close(C),
        io:format(standard_error, "~B 单元：入库 ~.1f s~n", [N, IndexS]),
        {N, IndexS, Res}
    after
        case maps:get(keep, O) of
            true -> io:format(standard_error, "保留 ~s~n", [Dir]);
            false -> file:del_dir_r(Dir)
        end
    end.
