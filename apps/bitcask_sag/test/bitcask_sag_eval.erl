%% -------------------------------------------------------------------
%% bitcask_sag_eval — 效果评估的指标与跑法（S2-9；论文 §4）。移植 Keelson `im.ttalk.sag.eval` 的跑法，指标按论文口径。
%% ⛔ 不进产物：放在 test/ 下，只在测试档编译；scripts/ 下的数据集脚本（musique_eval）与规模基准（scale_bench）启动时把它编进内存。
%% 纯函数 + 计时，不碰存储。
%%
%% === 用例 === #{id := term(), query := binary(), gold := [Id]（支持段落 / 文档）, src => term()（同源抽样用，可选）}
%% === 方法 === {名字, fun(用例) -> [Id]（名次序） | #{ids := [Id], judgments => N, cut => boolean(), error => term()}}
%%   Id 应当已是**来源**（段落 / 文档）的 id：命中是块时先用 source_ids/1,3 映射、去重。
%% === 指标（论文 §4）===
%%   R@k  = 前 k 个不同来源里支持段落的比例，按题宏平均；
%%   AE@k = AllEvidence@k：支持段落**全部**在前 k 里的题的比例（HippoRAG 的 AR@k）；
%%   另有 MRR（第一个命中的倒数名次）、每问判定次数、p50 / p90 毫秒、被切（预算 / 墙钟）与出错的题数。
%%   出错的题不进平均（单列）。论文报 R@1 / 2 / 5 / 10 与 AE@10。
%% -------------------------------------------------------------------
-module(bitcask_sag_eval).

-export([default_ks/0, source_ids/1, source_ids/3, recall_at/3, all_evidence_at/3, score_case/2, score_case/3,
         run_method/3, summarize/1, evaluate/3, report_md/1, report_md/2, results/3, write_results/3, sample/3]).

-type id() :: term().

-spec default_ks() -> [pos_integer()].
default_ks() -> [1, 2, 5, 10].

%% 命中 ⇒ 按名次去重的来源序。F = 命中 ⇒ 来源 id（缺省 doc，没有就 id）；Exclude = 要去掉的来源。命中也可以直接是 id。
-spec source_ids([map() | id()]) -> [id()].
source_ids(Hits) -> source_ids(Hits, undefined, []).

-spec source_ids([map() | id()], fun((map()) -> id()) | undefined, [id()]) -> [id()].
source_ids(Hits, F0, Exclude) ->
    F = case F0 of
            undefined -> fun(H) -> case maps:get(doc, H, undefined) of undefined -> maps:get(id, H); D -> D end end;
            _ -> F0
        end,
    Ex = maps:from_list([{X, true} || X <- Exclude]),
    bitcask_sag_fuse:dedupe([S || H <- Hits, S <- [case is_map(H) of true -> F(H); false -> H end], not maps:is_key(S, Ex)]).

-spec recall_at([id()], [id()], pos_integer()) -> float() | undefined.
recall_at(_Ids, [], _K) -> undefined;
recall_at(Ids, Gold, K) ->
    Top = maps:from_list([{I, true} || I <- lists:sublist(Ids, K)]),
    length([G || G <- Gold, maps:is_key(G, Top)]) / length(Gold).

-spec all_evidence_at([id()], [id()], pos_integer()) -> float() | undefined.
all_evidence_at(_Ids, [], _K) -> undefined;
all_evidence_at(Ids, Gold, K) ->
    case recall_at(Ids, Gold, K) == 1.0 of true -> 1.0; false -> 0.0 end.

-spec score_case([id()], map()) -> map().
score_case(Ids, Case) -> score_case(Ids, Case, default_ks()).

%% ⇒ #{recall => #{K => R}, all_evidence => #{K => 0.0 | 1.0}, rr => float()}。
-spec score_case([id()], map(), [pos_integer()]) -> map().
score_case(Ids0, #{gold := Gold0}, Ks) ->
    Ids = bitcask_sag_fuse:dedupe(Ids0),
    Gold = bitcask_sag_fuse:dedupe(Gold0),
    GoldSet = maps:from_list([{G, true} || G <- Gold]),
    Rr = case [I || {I, Id} <- lists:zip(lists:seq(1, length(Ids)), Ids), maps:is_key(Id, GoldSet)] of
             [First | _] -> 1.0 / First;
             [] -> 0.0
         end,
    #{recall => maps:from_list([{K, recall_at(Ids, Gold, K)} || K <- Ks]),
      all_evidence => maps:from_list([{K, all_evidence_at(Ids, Gold, K)} || K <- Ks]),
      rr => Rr}.

%% 一个方法跑全部用例 ⇒ 逐题 [#{id, ids（前 max_ids 个）, score, ms, judgments?, cut?} | #{id, error, ms}]。
%% 方法抛错 ⇒ 这一题记 error，不中断整轮。Opts：ks（缺省 [1,2,5,10]）、max_ids（缺省 20）、on_case（fun(序号, 行) 每题回调）。
-spec run_method(fun((map()) -> [id()] | map()), [map()], map()) -> [map()].
run_method(F, Cases, Opts) ->
    Ks = maps:get(ks, Opts, default_ks()),
    MaxIds = maps:get(max_ids, Opts, 20),
    OnCase = maps:get(on_case, Opts, undefined),
    {Rows, _} =
        lists:mapfoldl(
          fun(C, N) ->
                  T0 = erlang:monotonic_time(),
                  R0 = try F(C) catch Class:Why -> #{error => {Class, Why}} end,
                  Ms = erlang:convert_time_unit(erlang:monotonic_time() - T0, native, microsecond) / 1000,
                  R = case is_map(R0) of true -> R0; false -> #{ids => R0} end,
                  Row = case R of
                            #{error := E} -> #{id => maps:get(id, C), error => E, ms => Ms};
                            #{ids := Ids0} ->
                                Ids = bitcask_sag_fuse:dedupe(Ids0),
                                maps:merge(#{id => maps:get(id, C), ids => lists:sublist(Ids, MaxIds),
                                             score => score_case(Ids, C, Ks), ms => Ms},
                                           maps:with([judgments, cut], R))
                        end,
                  case OnCase of undefined -> ok; _ -> OnCase(N, Row) end,
                  {Row, N + 1}
          end, 1, Cases),
    Rows.

mean(Xs) ->
    case [X || X <- Xs, is_number(X)] of
        [] -> undefined;
        L -> lists:sum(L) / length(L)
    end.

pct([], _Q) -> undefined;
pct(Xs, Q) ->
    V = lists:sort(Xs),
    lists:nth(min(length(V), floor(Q * length(V)) + 1), V).

%% 逐题 ⇒ #{n, recall => #{K => 平均}, all_evidence => #{K => 平均}, mrr, judgments（平均 / undefined）, judgments_max,
%%          p50, p90（毫秒）, cut, errors}。
-spec summarize([map()]) -> map().
summarize(Rows) ->
    Ok = [R || R <- Rows, not maps:is_key(error, R)],
    Ks = case Ok of
             [] -> [];
             [#{score := #{recall := RM}} | _] -> lists:sort(maps:keys(RM))
         end,
    Js = [J || #{judgments := J} <- Ok, is_integer(J)],
    #{n => length(Rows),
      recall => maps:from_list([{K, mean([maps:get(K, maps:get(recall, S)) || #{score := S} <- Ok])} || K <- Ks]),
      all_evidence => maps:from_list([{K, mean([maps:get(K, maps:get(all_evidence, S)) || #{score := S} <- Ok])} || K <- Ks]),
      mrr => mean([maps:get(rr, S) || #{score := S} <- Ok]),
      judgments => mean(Js),
      judgments_max => case Js of [] -> undefined; _ -> lists:max(Js) end,
      p50 => pct([maps:get(ms, R) || R <- Ok], 0.5),
      p90 => pct([maps:get(ms, R) || R <- Ok], 0.9),
      cut => length([R || R <- Rows, maps:get(cut, R, false) =:= true]),
      errors => length(Rows) - length(Ok)}.

%% Methods = [{名字, 方法}] ⇒ #{summary => [{名字, 汇总}]（给的顺序）, per_case => #{名字 => 逐题}, ks, n_cases}。
%% Opts 同 run_method/3，另有 on_method（fun(名字, 汇总) 每个方法跑完回调一次——整轮慢时半路停了也留得下数）。
-spec evaluate([map()], [{term(), fun()}], map()) -> map().
evaluate(Cases, Methods, Opts) ->
    OnMethod = maps:get(on_method, Opts, undefined),
    {Summary, PerCase} =
        lists:foldl(fun({Name, F}, {S, P}) ->
                            Rows = run_method(F, Cases, Opts),
                            Sum = summarize(Rows),
                            case OnMethod of undefined -> ok; _ -> OnMethod(Name, Sum) end,
                            {S ++ [{Name, Sum}], P#{Name => Rows}}
                    end, {[], #{}}, Methods),
    #{summary => Summary, per_case => PerCase, ks => maps:get(ks, Opts, default_ks()), n_cases => length(Cases)}.

%% 评估结果 ⇒ markdown 汇总表（百分数，同论文表 1）。Header = 表前的说明（语料、打分器、注意事项）。
-spec report_md(map()) -> binary().
report_md(Res) -> report_md(Res, undefined).

-spec report_md(map(), iodata() | undefined) -> binary().
report_md(#{summary := Summary, ks := Ks, n_cases := N}, Header) ->
    Cols = [["R@", integer_to_list(K)] || K <- Ks] ++ [["AE@", integer_to_list(K)] || K <- Ks],
    Row = fun({Name, S}) ->
                  Vals = [fmt_pct(maps:get(K, maps:get(recall, S), undefined)) || K <- Ks]
                      ++ [fmt_pct(maps:get(K, maps:get(all_evidence, S), undefined)) || K <- Ks],
                  ["| ", name(Name), " | ", lists:join(" | ", Vals), " | ", fmt(maps:get(mrr, S), 3), " | ",
                   fmt(maps:get(judgments, S), 1), " | ", fmt(maps:get(p50, S), 1), " | ", fmt(maps:get(p90, S), 1), " | ",
                   integer_to_list(maps:get(cut, S)), " | ", integer_to_list(maps:get(errors, S)), " |\n"]
          end,
    unicode:characters_to_binary(
      [case Header of undefined -> []; _ -> [Header, "\n\n"] end,
       "用例 ", integer_to_list(N), " 题；R@k / AE@k 为百分数。⚠ 毫秒只当相对读数（共享机器）。\n\n",
       "| 方法 | ", lists:join(" | ", Cols), " | MRR | 判定 / 问 | p50 ms | p90 ms | 切 | 错 |\n",
       "|---|", lists:duplicate(length(Cols) + 6, "---|"), "\n",
       [Row(E) || E <- Summary]]).

name(N) when is_binary(N) -> N;
name(N) when is_atom(N) -> atom_to_binary(N);
name(N) when is_list(N) -> N;
name(N) -> io_lib:format("~tp", [N]).

fmt_pct(undefined) -> "—";
fmt_pct(X) -> io_lib:format("~.2f", [X * 100]).

fmt(undefined, _) -> "—";
fmt(X, D) when is_integer(X) -> fmt(float(X), D);
fmt(X, D) -> io_lib:format("~.*f", [D, X]).

%% 存档数据：设置 + 汇总 + 用例 + 逐题（只留 /tmp 的报告会随清理丢——观澜的教训）。
-spec results(map(), [map()], map()) -> map().
results(Res, Cases, Settings) ->
    Settings#{summary => maps:get(summary, Res), ks => maps:get(ks, Res),
              cases => [maps:with([id, src, query, gold], C) || C <- Cases],
              per_case => maps:get(per_case, Res)}.

%% 存档写进 Dir/<yyyy-mm-dd-HHMMSS>-<Tag>.eterm（file:consult/1 读回）⇒ 路径。
-spec write_results(map(), file:filename_all(), iodata()) -> file:filename_all().
write_results(Data, Dir, Tag) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:local_time(),
    Stamp = io_lib:format("~4..0B-~2..0B-~2..0B-~2..0B~2..0B~2..0B", [Y, Mo, D, H, Mi, S]),
    SafeTag = re:replace(unicode:characters_to_binary(Tag), <<"[^\\p{L}\\p{N}._-]+">>, <<"_">>, [global, unicode, ucp, {return, binary}]),
    Path = filename:join(Dir, unicode:characters_to_list([Stamp, "-", SafeTag, ".eterm"])),
    ok = filelib:ensure_dir(Path),
    ok = file:write_file(Path, unicode:characters_to_binary(io_lib:format("~tp.~n", [Data]))),
    Path.

%% 确定性抽样：同一 src 至多 PerSrc 题（undefined = 不限），再按 (src, query) 的哈希排序取前 N（undefined = 全要）。
-spec sample([map()], pos_integer() | undefined, pos_integer() | undefined) -> [map()].
sample(Cases, N, PerSrc) ->
    Key = fun(C) -> {erlang:phash2({maps:get(src, C, undefined), maps:get(query, C)}), maps:get(src, C, undefined), maps:get(query, C)} end,
    Groups = maps:groups_from_list(fun(C) -> maps:get(src, C, undefined) end, Cases),
    Capped = lists:append([case PerSrc of
                               undefined -> G;
                               _ -> lists:sublist(lists:sort(fun(A, B) -> Key(A) =< Key(B) end, G), PerSrc)
                           end || G <- maps:values(Groups)]),
    Ordered = lists:sort(fun(A, B) -> Key(A) =< Key(B) end, Capped),
    case N of undefined -> Ordered; _ -> lists:sublist(Ordered, N) end.
