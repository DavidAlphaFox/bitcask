%% -------------------------------------------------------------------
%% bitcask_embed_batch_tests:
%%   核心里的自动 embed 批量路径（bitcask:put_docs/2 → bitcask_embedder:embed_batch/2），
%%   用 mock provider（{custom, bitcask_embedder_mock}），**不依赖 bitcask_vector**。
%%
%%   向量拆分前这两条在 bitcask_embedder_server_tests 里；那个文件随 embedder 进程挪到了
%%   apps/bitcask_vector，而这里测的是核心自己的行为（embed 契约的分派与「整批失败一条都
%%   不写」），留在核心。
%% -------------------------------------------------------------------
-module(bitcask_embed_batch_tests).

-include_lib("eunit/include/eunit.hrl").

-define(VOPTS, [read_write, {analyzer, whitespace}]).

with_dir(Fun) -> bitcask_test_util:with_dir("bitcask_embbatch_", Fun).

%% ===================================================================
%% 6.7.0：bitcask:put_docs/2 —— 自动 embed 走一次 embed_batch
%% ===================================================================

put_docs_batches_embed_test_() ->
    {"put_docs：5 篇里 3 篇要 embed → 恰好一次 embed_batch、零次 embed；向量写进去了",
     fun() ->
        with_dir(fun(D) ->
            H = bitcask:open(D, ?VOPTS ++ [{embedder, {{custom, bitcask_embedder_mock}, #{}}}]),
            V = bitcask_embedder_mock:vec_bin([0.0, 1.0, 0.0, 0.0]),
            Docs = [{<<"a">>, #{text => <<"x x x">>}},
                    {<<"b">>, #{text => <<"x x y">>, vector => V}},   %% 已带向量，不 embed
                    {<<"c">>, #{text => <<"x y y">>}},
                    {<<"d">>, <<"plain binary">>},                     %% 不是文档
                    {<<"e">>, #{text => <<"z z z">>}}],
            meck:new(bitcask_embedder, [passthrough]),
            try
                ?assertEqual(ok, bitcask:put_docs(H, Docs)),
                ?assertEqual(1, meck:num_calls(bitcask_embedder, embed_batch, '_')),
                ?assertEqual(0, meck:num_calls(bitcask_embedder, embed, '_')),
                %% 批里只有真正需要的三条，顺序同输入
                ?assert(meck:called(bitcask_embedder, embed_batch,
                                    ['_', [<<"x x x">>, <<"x y y">>, <<"z z z">>]]))
            after
                meck:unload(bitcask_embedder)
            end,
            [?assertMatch({ok, _}, bitcask:get(H, K)) || K <- [<<"a">>, <<"b">>, <<"c">>, <<"d">>, <<"e">>]],
            %% 向量确实按各自文本生成：查 "z z z" 的向量应命中 e
            {ok, Hits} = bitcask:search_vector(H, bitcask_embedder_mock:vec_bin([0.0, 0.0, 0.0, 1.0]), 1),
            ?assertEqual([<<"e">>], [K || {K, _, _} <- Hits]),
            ?assertEqual(ok, bitcask:put_docs(H, [])),
            bitcask:close(H)
        end)
     end}.

put_docs_embed_failure_writes_nothing_test_() ->
    {"put_docs：embed 整批失败 / 单条失败 → 一条都不写，报 embed_failed",
     fun() ->
        with_dir(fun(D) ->
            H = bitcask:open(D, ?VOPTS ++ [{embedder, {{custom, bitcask_embedder_mock}, #{}}}]),
            Docs = [{<<"a">>, #{text => <<"x">>}}, {<<"b">>, <<"bin">>}, {<<"c">>, #{text => <<"y">>}}],
            meck:new(bitcask_embedder, [passthrough]),
            try
                meck:expect(bitcask_embedder, embed_batch, fun(_, _) -> {error, boom} end),
                ?assertEqual({error, {embed_failed, boom}}, bitcask:put_docs(H, Docs)),
                meck:expect(bitcask_embedder, embed_batch,
                            fun(_, Ts) -> {ok, [case T of
                                                    <<"y">> -> {error, too_long};
                                                    _ -> {ok, bitcask_embedder_mock:vec_bin([1.0, 0.0, 0.0, 0.0])}
                                                end || T <- Ts]} end),
                ?assertEqual({error, {embed_failed, [{<<"c">>, too_long}]}}, bitcask:put_docs(H, Docs))
            after
                meck:unload(bitcask_embedder)
            end,
            [?assertEqual(not_found, bitcask:get(H, K)) || K <- [<<"a">>, <<"b">>, <<"c">>]],
            %% 没配 embedder 的句柄：文档原样逐条写，不碰 embedder
            bitcask:close(H),
            H2 = bitcask:open(D ++ "/kv", [read_write]),      %% 新目录：索引模式的目录 KV 模式打不开
            ?assertEqual(ok, bitcask:put_docs(H2, [{<<"p">>, <<"1">>}, {<<"q">>, <<"2">>}])),
            ?assertEqual({ok, <<"2">>}, bitcask:get(H2, <<"q">>)),
            bitcask:close(H2)
        end)
     end}.


%% ===================================================================
%% 拆分后的 provider 解析：openai / anthropic 是按模块名在运行期解析的别名
%% ===================================================================

custom_provider_needs_no_vector_app_test() ->
    {ok, Ctx} = bitcask_embedder:new({custom, bitcask_embedder_mock}, #{}),
    ?assertEqual(4, bitcask_embedder:vector_dim(Ctx)).

unknown_provider_is_an_error_not_a_crash_test() ->
    ?assertEqual({error, {bad_provider, nope}}, bitcask_embedder:new(nope, #{})),
    ?assertEqual({error, {provider_unavailable, {custom, no_such_provider_mod_xyz},
                          no_such_provider_mod_xyz}},
                 bitcask_embedder:new({custom, no_such_provider_mod_xyz}, #{})).

open_reports_unavailable_provider_test_() ->
    {"open 的 {embedder, {{custom, 不存在的模块}, _}} → {error, {provider_unavailable, _, _}}",
     fun() ->
        with_dir(fun(Dir) ->
            ?assertMatch({error, {provider_unavailable, _, no_such_provider_mod_xyz}},
                         bitcask:open(Dir, ?VOPTS ++ [{embedder, {{custom, no_such_provider_mod_xyz}, #{}}}]))
        end)
     end}.
