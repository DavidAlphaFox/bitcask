#!/usr/bin/env escript
%% -*- erlang -*-
%%! -noshell
%% -------------------------------------------------------------------
%% MuSiQue 效果评估（S2-9；论文 §4 的设置：HippoRAG 的 1000 题开发子集 + 11,656 段语料，每段一个单元）。
%% ⛔ 不进产物：只在仓库里跑。先 `rebar3 compile`，在仓库根运行：
%%
%%   escript apps/bitcask_sag/scripts/musique_eval.escript --data ~/.cache/bitcask-sag-eval [选项]
%%
%% 数据：HippoRAG 仓库 reproduce/dataset/ 下的 musique.json 与 musique_corpus.json（--fetch 自动下载到 --data）。
%% 金标准 = 每题 is_supporting 的段落（按 标题 + 正文 对到语料，全部唯一）。
%%
%% 选项：
%%   --data DIR        数据目录（缺省 ~/.cache/bitcask-sag-eval）；--fetch 缺文件时从 GitHub 下载
%%   --n N             只跑前 N 题（缺省全部 1000）
%%   --methods L       逗号分隔：bm25（只用初召）、sag2（流水线）（缺省 bm25,sag2）
%%   --preset P        paper | tool | compact（缺省 paper）
%%   --style S         paper（name_mode phrase、正文 df、BM25F 字段合分、英文口径切词：英文虚词短表 + 去重音 + 拉丁连写词）| compact（token、缺省 df、名字表 = 语料大写名字）
%%   --judge J         none（不判分，退成检索序）| gold（合成打分器：支持段落 0.95、其余 0.02——只核机制，量的是上限）|
%%                     mod:M（宿主模块 M:judge() -> 打分器 map，真打分器从这里接）|
%%                     s1（System One 协议的决策模型：本地 Laya 或云上的决策模型；test/bitcask_sag_systemone_judge.erl）（缺省 none）
%%   --s1-url U        s1 的服务地址（缺省 http://127.0.0.1:4011）；--s1-model M（缺省不发）；--s1-key-env VAR（从环境变量取 Bearer 密钥）
%%   --s1-context C    s1 的上下文条数：all（缺省，论文）| none | N；--s1-context-chars N / --s1-passage-chars N 截短（Laya 每题只看 1024 token）
%%   --s1-batch N      s1 每个请求至多几个候选（缺省 16）
%%   --max-judgments N 每问判定上限（缺省不限，论文约 331）
%%   --budget-ms N     每问墙钟预算（缺省不限，同论文；预设自带的 20000 是给快打分器的，真打分器一问要几分钟）
%%   --judge-concurrency N   mod: 打分器的批并发（with_concurrency，缺省 10，同论文）
%%   --concurrency N   每词检索并发 search_concurrency（缺省取预设）
%%   --ks L            截断点（缺省 1,2,5,10）
%%   --dir DIR         索引目录：已有 ⇒ 复用（不重建）；不给 ⇒ /tmp/sagmusique<数字>，跑完删掉（--keep 保留）
%%   --out DIR         存档目录（缺省 <data>/results）
%% 输出：markdown 汇总表打到标准输出，逐题存档写进 --out（file:consult/1 读回）。
%% 参照（论文表 1，Jev 打分器）：BM25 R@10 54.50；SAG2 R@1/2/5/10 = 34.30 / 62.18 / 80.68 / 86.62，AE@10 69.50。
%% 没有 Jev 时 sag2 的数字不会与论文相同；bm25 与切词 / BM25 实现有关，也只作参照。
%% -------------------------------------------------------------------

main(Args) ->
    Root = repo_root(),
    [code:add_patha(D) || D <- filelib:wildcard(filename:join(Root, "_build/default/lib/*/ebin"))],
    ok = load_eval(Root, "bitcask_sag_eval.erl"),
    ok = load_eval(Root, "bitcask_sag_systemone_judge.erl"),
    O = parse(Args, #{data => filename:join(os:getenv("HOME"), ".cache/bitcask-sag-eval"), n => undefined,
                      methods => [bm25, sag2], preset => paper, style => paper, judge => none, judge_concurrency => 10,
                      s1_url => <<"http://127.0.0.1:4011">>, s1_model => undefined, s1_key_env => undefined, s1_context => all,
                      s1_context_chars => infinity, s1_passage_chars => infinity, s1_batch => 16, max_judgments => infinity,
                      budget_ms => 1 bsl 40,
                      concurrency => undefined, ks => [1, 2, 5, 10], dir => undefined, keep => false, fetch => false,
                      out => undefined}),
    {ok, _} = application:ensure_all_started(bitcask_sag),
    {Questions, Corpus} = load(O),
    Cases = cases(Questions, Corpus, maps:get(n, O)),
    Seg = segmenter(maps:get(style, O), Corpus),
    {Dir, Temp} = case maps:get(dir, O) of
                      undefined -> {"/tmp/sagmusique" ++ integer_to_list(erlang:unique_integer([positive])), true};
                      D0 -> {D0, false}
                  end,
    try
        C = open(Dir, Seg, maps:get(style, O), Corpus),
        Methods = [{M, method(M, C, Seg, O)} || M <- maps:get(methods, O)],
        Res = bitcask_sag_eval:evaluate(Cases, Methods,
                                        #{ks => maps:get(ks, O), on_case => progress(length(Cases)),
                                          on_method => fun(M, S) -> io:format(standard_error, "~n~s 完成：R@10 ~p~n", [M, maps:get(10, maps:get(recall, S), undefined)]) end}),
        Header = io_lib:format("# MuSiQue（HippoRAG 1000 题子集）\n\n语料 ~B 段；预设 ~s；后端口径 ~s；打分器 ~s。",
                               [length(Corpus), maps:get(preset, O), maps:get(style, O), judge_name(maps:get(judge, O))]),
        io:format("~ts~n", [bitcask_sag_eval:report_md(Res, Header)]),
        Out = case maps:get(out, O) of undefined -> filename:join(maps:get(data, O), "results"); X -> X end,
        Path = bitcask_sag_eval:write_results(
                 bitcask_sag_eval:results(Res, Cases, maps:with([preset, style, judge, ks, n], O#{judge => judge_name(maps:get(judge, O))})),
                 Out, io_lib:format("musique-~s-~s-~s", [maps:get(preset, O), maps:get(style, O), judge_name(maps:get(judge, O))])),
        io:format(standard_error, "存档：~ts~n", [Path]),
        ok = bitcask_sag_bitcask:close(C)
    after
        case Temp andalso not maps:get(keep, O) of
            true -> file:del_dir_r(Dir);
            false -> ok
        end
    end.

%% 评估模块在 test/ 下（不进产物）：启动时编进内存。
load_eval(Root, File) ->
    Src = filename:join([Root, "apps", "bitcask_sag", "test", File]),
    {ok, Mod, Bin} = compile:file(Src, [binary, report_errors]),
    {module, Mod} = code:load_binary(Mod, Src, Bin),
    ok.

repo_root() ->
    filename:dirname(filename:dirname(filename:dirname(filename:dirname(filename:absname(escript:script_name()))))).

parse([], O) -> O;
parse(["--data", V | R], O) -> parse(R, O#{data => V});
parse(["--n", V | R], O) -> parse(R, O#{n => list_to_integer(V)});
parse(["--methods", V | R], O) -> parse(R, O#{methods => [list_to_atom(M) || M <- string:split(V, ",", all)]});
parse(["--preset", V | R], O) -> parse(R, O#{preset => list_to_atom(V)});
parse(["--style", V | R], O) -> parse(R, O#{style => list_to_atom(V)});
parse(["--judge", "mod:" ++ M | R], O) -> parse(R, O#{judge => {mod, list_to_atom(M)}});
parse(["--s1-url", V | R], O) -> parse(R, O#{s1_url => list_to_binary(V)});
parse(["--s1-model", V | R], O) -> parse(R, O#{s1_model => list_to_binary(V)});
parse(["--s1-key-env", V | R], O) -> parse(R, O#{s1_key_env => V});
parse(["--s1-context", "all" | R], O) -> parse(R, O#{s1_context => all});
parse(["--s1-context", "none" | R], O) -> parse(R, O#{s1_context => none});
parse(["--s1-context", V | R], O) -> parse(R, O#{s1_context => list_to_integer(V)});
parse(["--s1-context-chars", V | R], O) -> parse(R, O#{s1_context_chars => list_to_integer(V)});
parse(["--s1-passage-chars", V | R], O) -> parse(R, O#{s1_passage_chars => list_to_integer(V)});
parse(["--s1-batch", V | R], O) -> parse(R, O#{s1_batch => list_to_integer(V)});
parse(["--max-judgments", V | R], O) -> parse(R, O#{max_judgments => list_to_integer(V)});
parse(["--budget-ms", V | R], O) -> parse(R, O#{budget_ms => list_to_integer(V)});
parse(["--judge", V | R], O) -> parse(R, O#{judge => list_to_atom(V)});  %% none | gold | s1
parse(["--judge-concurrency", V | R], O) -> parse(R, O#{judge_concurrency => list_to_integer(V)});
parse(["--concurrency", V | R], O) -> parse(R, O#{concurrency => list_to_integer(V)});
parse(["--ks", V | R], O) -> parse(R, O#{ks => [list_to_integer(K) || K <- string:split(V, ",", all)]});
parse(["--dir", V | R], O) -> parse(R, O#{dir => V});
parse(["--out", V | R], O) -> parse(R, O#{out => V});
parse(["--keep" | R], O) -> parse(R, O#{keep => true});
parse(["--fetch" | R], O) -> parse(R, O#{fetch => true});
parse([Bad | _], _) -> io:format(standard_error, "不认得的参数：~s（见脚本头注释）~n", [Bad]), halt(2).

judge_name({mod, M}) -> "mod:" ++ atom_to_list(M);
judge_name(s1) -> "s1";
judge_name(A) -> atom_to_list(A).

%% ---- 数据 ----

-define(BASE, "https://raw.githubusercontent.com/OSU-NLP-Group/HippoRAG/main/reproduce/dataset/").

load(#{data := Dir, fetch := Fetch}) ->
    [ensure_file(Dir, F, Fetch) || F <- ["musique.json", "musique_corpus.json"]],
    {ok, QB} = file:read_file(filename:join(Dir, "musique.json")),
    {ok, CB} = file:read_file(filename:join(Dir, "musique_corpus.json")),
    {json:decode(QB), json:decode(CB)}.

ensure_file(Dir, F, Fetch) ->
    Path = filename:join(Dir, F),
    case filelib:is_regular(Path) of
        true -> ok;
        false when Fetch ->
            ok = filelib:ensure_dir(Path),
            io:format(standard_error, "下载 ~s …~n", [F]),
            {ok, _} = application:ensure_all_started([inets, ssl]),
            {ok, {{_, 200, _}, _, Body}} = httpc:request(get, {?BASE ++ F, []}, [{timeout, 300000}, {ssl, [{verify, verify_none}]}],
                                                       [{body_format, binary}]),
            ok = file:write_file(Path, Body);
        false ->
            io:format(standard_error, "缺 ~ts（加 --fetch 自动下载）~n", [Path]), halt(2)
    end.

pid(I) -> <<"p", (integer_to_binary(I))/binary>>.

cases(Questions, Corpus, N) ->
    Key = maps:from_list([{{maps:get(<<"title">>, D), maps:get(<<"text">>, D)}, pid(I)}
                          || {I, D} <- lists:zip(lists:seq(0, length(Corpus) - 1), Corpus)]),
    Qs = case N of undefined -> Questions; _ -> lists:sublist(Questions, N) end,
    [#{id => maps:get(<<"id">>, Q), query => maps:get(<<"question">>, Q), src => maps:get(<<"id">>, Q),
       gold => [maps:get({maps:get(<<"title">>, P), maps:get(<<"paragraph_text">>, P)}, Key)
                || P <- maps:get(<<"paragraphs">>, Q), maps:get(<<"is_supporting">>, P) =:= true]}
     || Q <- Qs].

%% ---- 后端 ----

%% 论文口径 = 英文口径（贴近 FTS5 unicode61：内置英文虚词短表、去重音，不带 jieba 词典）+ 拉丁连写词（论文附录 D）。
segmenter(paper, _Corpus) ->
    bitcask_sag_segment:segmenter(#{stop_words => english, fold => true, latin => keep_connected});
segmenter(compact, Corpus) ->
    Names = bitcask_sag_fuse:dedupe(lists:append([bitcask_sag_terms:latin_names(<<(maps:get(<<"title">>, D))/binary, ". ",
                                                                                  (maps:get(<<"text">>, D))/binary>>)
                                                  || D <- Corpus])),
    bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:dict(), names => Names}).

open(Dir, Seg, Style, Corpus) ->
    Exists = filelib:is_dir(Dir),
    BOpts = case Style of
                paper -> #{segmenter => Seg, name_mode => phrase, df_field => body, field_scoring => bm25f};
                compact -> #{segmenter => Seg}
            end,
    {ok, C} = bitcask_sag_bitcask:open(Dir, BOpts),
    case Exists andalso bitcask_sag_corpus:term_stats(C, []) =/= #{n => 0, df => #{}} of
        true -> io:format(standard_error, "复用索引 ~ts~n", [Dir]);
        false ->
            T0 = erlang:monotonic_time(millisecond),
            N = length(Corpus),
            lists:foreach(fun({I, D}) ->
                                  Id = pid(I),
                                  true = bitcask_sag_corpus:put_units(C, Id, [#{id => Id, title => maps:get(<<"title">>, D),
                                                                                body => maps:get(<<"text">>, D)}], Id),
                                  case (I + 1) rem 2000 of 0 -> io:format(standard_error, "入库 ~B / ~B~n", [I + 1, N]); _ -> ok end
                          end, lists:zip(lists:seq(0, N - 1), Corpus)),
            io:format(standard_error, "入库 ~B 段，~.1f s~n", [N, (erlang:monotonic_time(millisecond) - T0) / 1000])
    end,
    C.

%% ---- 方法 ----

method(bm25, C, Seg, _O) ->
    %% 初召口径同流水线：问题词 OR、字段加权 BM25
    QSeg = case bitcask_sag_corpus:has_capability(C, phrase_names) of
               true -> bitcask_sag_segment:without_names(Seg);
               false -> Seg
           end,
    fun(#{query := Q}) -> bitcask_sag_eval:source_ids(bitcask_sag_corpus:search(C, bitcask_sag_query:query(QSeg, Q), #{k => 100})) end;
method(sag2, C, Seg, O) ->
    Base = case maps:get(preset, O) of
               paper -> bitcask_sag:paper_defaults();
               tool -> bitcask_sag:tool_defaults();
               compact -> bitcask_sag:compact_defaults()
           end,
    Base1 = case maps:get(concurrency, O) of undefined -> Base; N -> Base#{search_concurrency => N} end,
    Base2 = Base1#{max_judgments => maps:get(max_judgments, O), budget_ms => maps:get(budget_ms, O)},
    Fixed = case maps:get(judge, O) of
                {mod, M} -> bitcask_sag_judge:with_concurrency(M:judge(), maps:get(judge_concurrency, O));
                s1 ->
                    Key = case maps:get(s1_key_env, O) of undefined -> undefined; Var -> list_to_binary(os:getenv(Var, "")) end,
                    J = bitcask_sag_systemone_judge:judge(#{url => maps:get(s1_url, O), model => maps:get(s1_model, O), api_key => Key,
                                                            corpus => C, context => maps:get(s1_context, O),
                                                            context_chars => maps:get(s1_context_chars, O),
                                                            passage_chars => maps:get(s1_passage_chars, O)}),
                    bitcask_sag_judge:with_batching(J, #{max_batch => maps:get(s1_batch, O), max_tokens => 1 bsl 30,
                                                         concurrency => maps:get(judge_concurrency, O)});
                _ -> undefined
            end,
    TextOf = fun(U) -> <<(maps:get(id, U))/binary, "\n", (unit_text(U))/binary>> end,
    fun(#{query := Q} = Case) ->
            {Judge, Opts} = case maps:get(judge, O) of
                                none -> {undefined, #{}};
                                gold -> {gold_judge(Case), #{text_of => TextOf}};
                                {mod, _} -> {Fixed, #{}};
                                s1 -> {Fixed, #{}}
                            end,
            {ok, R} = bitcask_sag:run(C, Q, maps:merge(Base2, Opts#{segmenter => Seg, judge => Judge})),
            T = maps:get(trace, R),
            #{ids => bitcask_sag_eval:source_ids(maps:get(hits, R)), judgments => maps:get(judged, T),
              cut => not lists:member(maps:get(cut, T, undefined), [undefined, false])}
    end.

unit_text(U) ->
    iolist_to_binary(lists:join(<<"\n">>, [V || K <- [title, body], V <- [maps:get(K, U, undefined)], is_binary(V)])).

%% 合成打分器：送判文字第一行是段落 id（text_of 加的），支持段落 0.95、其余 0.02。只核机制（能否把整条证据链够进来）。
gold_judge(#{gold := Gold}) ->
    G = maps:from_list([{X, true} || X <- Gold]),
    #{name => <<"gold">>,
      score => fun(_Req, Texts) ->
                       [bitcask_sag_judge:prob_to_logit(case maps:is_key(hd(binary:split(X, <<"\n">>)), G) of true -> 0.95; false -> 0.02 end)
                        || X <- Texts]
               end}.

progress(N) ->
    fun(I, _Row) ->
            case I rem 50 =:= 0 orelse I =:= N of
                true -> io:format(standard_error, "\r  ~B / ~B", [I, N]);
                false -> ok
            end
    end.
