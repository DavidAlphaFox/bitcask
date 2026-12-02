%% -------------------------------------------------------------------
%% bitcask_bm25f_tests:
%%   M33 — libbitcask 15.0.0（S83）接入：bitcask:search_fields_bm25f/3,4,5。
%%     * 两字段手算（标题 ×2 时 BM25F 让「正文两次」排在「标题偶然一次」前面，search_fields 反过来）；
%%     * 单个默认字段、权重 1 ⇒ 与 search_text 同分同序；
%%     * 每字段 b、^boost、K 截断是全量的前缀；
%%     * 取值不合法 ⇒ {error, _}；形态错 ⇒ badarg。
%% -------------------------------------------------------------------
-module(bitcask_bm25f_tests).

-include_lib("eunit/include/eunit.hrl").

-define(IDX, [read_write, {analyzer, whitespace}]).

with_dir(Fun) -> bitcask_test_util:with_dir("bitcask_bm25f_", Fun).

put_tb(R, K, Title, Body) ->
    ok = bitcask:put(R, K, #{text => <<>>, fields => #{<<"title">> => Title, <<"body">> => Body}}).

%% 三篇：A 标题含 paris、正文 6 词不含；B 正文 "paris paris"；C 都不含。
abc(R) ->
    put_tb(R, <<"A">>, <<"paris">>, <<"w1 w2 w3 w4 w5 w6">>),
    put_tb(R, <<"B">>, <<"other">>, <<"paris paris">>),
    put_tb(R, <<"C">>, <<"x">>, <<"y">>).

-define(TB, [{<<"title">>, 2.0}, {<<"body">>, 1}]).

k1() -> 1.2000000476837158.          %% Bm25Params::k1 = 1.2F（float）
sat(Tf) -> Tf * (k1() + 1) / (k1() + Tf).

near(A, B) -> abs(A - B) < 1.0e-9.

hand_computed_test() ->
    with_dir(fun(D) ->
        R = bitcask:open(D, ?IDX),
        abc(R),
        ok = bitcask:checkpoint(R),
        %% N = 3；avgdl_title = 1、avgdl_body = 3；df(paris) = 2（A 的标题、B 的正文）
        Idf = math:log(1 + (3 - 2 + 0.5) / (2 + 0.5)),
        TfA = 2 * 1 / (0.25 + 0.75 * 1 / 1),
        TfB = 1 * 2 / (0.25 + 0.75 * 2 / 3),
        {ok, [{<<"B">>, _, SB}, {<<"A">>, _, SA}]} = bitcask:search_fields_bm25f(R, <<"paris">>, ?TB),
        ?assert(near(SB, Idf * sat(TfB))),
        ?assert(near(SA, Idf * sat(TfA))),
        %% 对照：逐字段相加把 A 排前面
        {ok, [{<<"A">>, _, _} | _]} = bitcask:search_fields(R, <<"title:paris^2 body:paris">>),
        %% 每字段 b：正文不归一 ⇒ tf~_B = 2
        {ok, Hs} = bitcask:search_fields_bm25f(R, <<"paris">>, [{<<"title">>, 2.0}, {<<"body">>, 1.0, 0}]),
        ?assert(near(element(3, lists:keyfind(<<"B">>, 1, Hs)), Idf * sat(2.0))),
        ok = bitcask:close(R)
    end).

single_default_field_equals_search_text_test() ->
    with_dir(fun(D) ->
        R = bitcask:open(D, ?IDX),
        [ok = bitcask:put(R, K, #{text => T}) || {K, T} <- [{<<"a">>, <<"alpha beta beta gamma">>}, {<<"b">>, <<"alpha delta">>},
                                                            {<<"c">>, <<"beta gamma gamma gamma epsilon">>}, {<<"d">>, <<"omega">>}]],
        {ok, T} = bitcask:search_text(R, <<"beta gamma alpha">>, 10),
        {ok, F} = bitcask:search_fields_bm25f(R, <<"beta gamma alpha">>, [{<<>>, 1}], 10),
        ?assertEqual([K || {K, _, _} <- T], [K || {K, _, _} <- F]),
        [?assert(abs(S1 - S2) < 1.0e-5 * max(1.0, S1)) || {{_, _, S1}, {_, _, S2}} <- lists:zip(T, F)],
        ok = bitcask:close(R)
    end).

boost_and_prefix_test() ->
    with_dir(fun(D) ->
        R = bitcask:open(D, ?IDX),
        [put_tb(R, integer_to_binary(I), case I rem 5 of 0 -> <<"alpha">>; _ -> <<"t">> end,
                iolist_to_binary([lists:duplicate(I rem 6 + 1, <<"alpha ">>), <<"f">>, integer_to_binary(I)]))
         || I <- lists:seq(1, 30)],
        {ok, All} = bitcask:search_fields_bm25f(R, <<"alpha">>, ?TB, 100),
        {ok, Top3} = bitcask:search_fields_bm25f(R, <<"alpha">>, ?TB, 3),
        ?assertEqual(lists:sublist(All, 3), Top3),
        {ok, Boosted} = bitcask:search_fields_bm25f(R, <<"alpha^2">>, ?TB, 100),
        [?assert(near(S2, 2 * S1)) || {{K, _, S1}, {K, _, S2}} <- lists:zip(All, Boosted)],
        %% Filter = undefined 与 /4 相同
        ?assertEqual({ok, All}, bitcask:search_fields_bm25f(R, <<"alpha">>, ?TB, 100, undefined)),
        ok = bitcask:close(R)
    end).

errors_test() ->
    with_dir(fun(D) ->
        R = bitcask:open(D, ?IDX),
        abc(R),
        ?assertMatch({error, _}, bitcask:search_fields_bm25f(R, <<"paris">>, [])),
        ?assertMatch({error, _}, bitcask:search_fields_bm25f(R, <<"paris">>, [{<<"title">>, 0}])),
        ?assertMatch({error, _}, bitcask:search_fields_bm25f(R, <<"paris">>, [{<<"title">>, 1, 1.5}])),
        ?assertMatch({error, _}, bitcask:search_fields_bm25f(R, <<"paris">>, [{<<"title">>, 1}, {<<"title">>, 2}])),
        ?assertMatch({error, _}, bitcask:search_fields_bm25f(R, <<"+paris">>, ?TB)),
        ?assertMatch({error, _}, bitcask:search_fields_bm25f(R, <<"title:paris">>, ?TB)),
        ?assertError(badarg, bitcask:search_fields_bm25f(R, <<"paris">>, [{title, 1}])),
        ?assertError(badarg, bitcask:search_fields_bm25f(R, <<"paris">>, [{<<"title">>, one}])),
        ?assertError(badarg, bitcask:search_fields_bm25f(R, <<"paris">>, not_a_list)),
        ?assertEqual({ok, []}, bitcask:search_fields_bm25f(R, <<"paris">>, [{<<"nosuch">>, 1}])),
        ok = bitcask:close(R)
    end).
