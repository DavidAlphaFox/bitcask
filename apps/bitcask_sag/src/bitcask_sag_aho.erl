%% -------------------------------------------------------------------
%% bitcask_sag_aho — 多模式子串匹配（Aho–Corasick）：一趟扫完文本，回每个模式的出现位置。
%% 移植自 Keelson `im.ttalk.text.aho-corasick`（designs/sag-retrieval.md §2.1）。
%%
%% 口径：按 Unicode 码点比，大小写敏感，不做任何归一化（要折大小写由调用方先折）。
%% 位置都是**码点下标**（从 0 起）。空模式不收；重复的模式各占一个下标（下标 = 在
%% 输入列表里的位置，从 0 起）。文本可以是 UTF-8 binary 或码点列表。
%%
%% 用途：切词前「先认整名」（bitcask_sag_segment 的名字表）。
%% -------------------------------------------------------------------
-module(bitcask_sag_aho).

-export([build/1, first_positions/2, all_starts/2, leftmost_longest/2]).

-record(aho, {goto :: #{non_neg_integer() => #{char() => non_neg_integer()}},
              fail :: #{non_neg_integer() => non_neg_integer()},
              out  :: #{non_neg_integer() => [non_neg_integer()]},
              lens :: tuple()}).

-opaque automaton() :: #aho{}.
-export_type([automaton/0]).

%% 模式（UTF-8 binary 或码点列表）⇒ 自动机。
-spec build([unicode:chardata()]) -> automaton().
build(Patterns) ->
    Pats = [to_cps(P) || P <- Patterns],
    {Goto, Out, _} =
        lists:foldl(fun({_P, []}, Acc) -> Acc;
                       ({P, Cs}, {G, O, N}) -> insert(G, O, N, Cs, P)
                    end,
                    {#{0 => #{}}, #{0 => []}, 1},
                    lists:zip(lists:seq(0, length(Pats) - 1), Pats)),
    {Fail, Out2} = link_fails(Goto, Out),
    #aho{goto = Goto, fail = Fail, out = Out2, lens = list_to_tuple([length(P) || P <- Pats])}.

%% ① 字典树
insert(G, O, N, Cs, P) -> insert(G, O, N, Cs, P, 0).

insert(G, O, N, [], P, Node) ->
    {G, O#{Node => maps:get(Node, O) ++ [P]}, N};
insert(G, O, N, [C | Rest], P, Node) ->
    Kids = maps:get(Node, G),
    case Kids of
        #{C := Child} -> insert(G, O, N, Rest, P, Child);
        _ -> insert(G#{Node := Kids#{C => N}, N => #{}}, O#{N => []}, N + 1, Rest, P, N)
    end.

%% ② 失败指针（BFS；输出沿失败链并进来）
link_fails(Goto, Out) ->
    Roots = maps:values(maps:get(0, Goto)),
    Fail0 = maps:from_list([{R, 0} || R <- Roots]),
    bfs(queue:from_list(Roots), Goto, Fail0#{0 => 0}, Out).

bfs(Q, Goto, Fail, Out) ->
    case queue:out(Q) of
        {empty, _} -> {Fail, Out};
        {{value, R}, Q1} ->
            {Q2, Fail2, Out2} =
                maps:fold(fun(C, S, {Qa, Fa, Oa}) ->
                                  F = fail_target(Goto, Fa, maps:get(R, Fa), C),
                                  F1 = case F of S -> 0; _ -> F end,
                                  {queue:in(S, Qa), Fa#{S => F1},
                                   Oa#{S => maps:get(S, Oa) ++ maps:get(F1, Oa)}}
                          end, {Q1, Fail, Out}, sorted_kids(Goto, R)),
            bfs(Q2, Goto, Fail2, Out2)
    end.

%% maps:fold 的顺序不固定；按字符排序让失败链与输出顺序确定。
sorted_kids(Goto, R) -> maps:iterator(maps:get(R, Goto), ordered).

fail_target(Goto, Fail, F, C) ->
    case maps:get(F, Goto) of
        #{C := Nxt} -> Nxt;
        _ when F =:= 0 -> 0;
        _ -> fail_target(Goto, Fail, maps:get(F, Fail), C)
    end.

%% ③ 扫描
step(Goto, Fail, Node, C) ->
    case maps:get(Node, Goto) of
        #{C := Nxt} -> Nxt;
        _ when Node =:= 0 -> 0;
        _ -> step(Goto, Fail, maps:get(Node, Fail), C)
    end.

%% 逐字符走一遍，每碰到一个模式的出现就 Fun(模式下标, 起点, Acc)。
scan(#aho{goto = G, fail = F, out = O, lens = L}, Text, Fun, Acc0) ->
    {_, _, Acc} =
        lists:foldl(fun(C, {I, Node, Acc}) ->
                            N2 = step(G, F, Node, C),
                            Acc2 = lists:foldl(fun(P, A) -> Fun(P, I + 1 - element(P + 1, L), A) end,
                                               Acc, maps:get(N2, O)),
                            {I + 1, N2, Acc2}
                    end, {0, 0, Acc0}, to_cps(Text)),
    Acc.

%% 文本 ⇒ #{模式下标 => 第一次出现的起点}；没出现的不在里面。
-spec first_positions(automaton(), unicode:chardata()) -> #{non_neg_integer() => non_neg_integer()}.
first_positions(A, Text) ->
    scan(A, Text, fun(P, At, M) -> case M of #{P := _} -> M; _ -> M#{P => At} end end, #{}).

%% 文本 ⇒ #{模式下标 => [起点 …]}（全部出现，可重叠，升序）。
-spec all_starts(automaton(), unicode:chardata()) -> #{non_neg_integer() => [non_neg_integer()]}.
all_starts(A, Text) ->
    R = scan(A, Text, fun(P, At, M) -> maps:update_with(P, fun(L) -> [At | L] end, [At], M) end, #{}),
    maps:map(fun(_, L) -> lists:reverse(L) end, R).

%% 文本 ⇒ 不重叠的 [{起, 止, 模式下标}]（最左优先、同起点取最长），按起点升序。
-spec leftmost_longest(automaton(), unicode:chardata()) -> [{non_neg_integer(), non_neg_integer(), non_neg_integer()}].
leftmost_longest(#aho{lens = L} = A, Text) ->
    Cands = lists:sort(fun({S1, E1, _}, {S2, E2, _}) -> {S1, -E1} =< {S2, -E2} end,
                       [{S, S + element(P + 1, L), P} || {P, Ss} <- maps:to_list(all_starts(A, Text)), S <- Ss]),
    {Acc, _} = lists:foldl(fun({S, E, _} = C, {Acc, End}) ->
                                   case S < End of
                                       true -> {Acc, End};
                                       false -> {[C | Acc], E}
                                   end
                           end, {[], 0}, Cands),
    lists:reverse(Acc).

to_cps(B) when is_binary(B) -> unicode:characters_to_list(B);
to_cps(L) when is_list(L) ->
    case unicode:characters_to_list(L) of
        R when is_list(R) -> R;
        _ -> erlang:error(badarg, [L])
    end.
