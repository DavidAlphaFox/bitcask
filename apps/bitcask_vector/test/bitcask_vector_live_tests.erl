%% -------------------------------------------------------------------
%% bitcask_vector_live_tests:
%%   打真实 embedding 端点的手动用例（默认 skip，不进门禁）。向量拆分前在
%%   apps/bitcask/test/bitcask_vector_tests.erl 文末，随 openai provider 挪到这里。
%% -------------------------------------------------------------------
-module(bitcask_vector_live_tests).

-include_lib("eunit/include/eunit.hrl").

with_dir(Fun) -> bitcask_test_util:with_dir("bitcask_vector_live_", Fun).

%% ===================================================================
%% 手动用例：真实 embedding 端点（默认 skip，不进门禁）
%%
%% 开关:export BITCASK_EMBEDDER_LIVE=1 且端点可达时手动跑:
%%   BITCASK_EMBEDDER_LIVE=1 rebar3 as test eunit --module=bitcask_vector_live_tests
%% 端点配置走 bitcask_embedder:new(openai, #{...}) 构建上下文
%% (URL/Model 改成实际部署;默认值即 hnsw-design §2.1 的部署目标)。
%% ===================================================================

openai_live_test_() ->
    case os:getenv("BITCASK_EMBEDDER_LIVE") of
        "1" ->
            {timeout, 120,
             {"真实端点 embed → put → hybrid(手动)",
              fun() ->
                 Url = case os:getenv("BITCASK_EMBEDDER_URL") of
                           false -> "http://192.168.186.1:8080/v1/embeddings";
                           U -> U
                       end,
                 Model = <<"qwen3-embedding">>,
                 {ok, Ctx} = bitcask_embedder:new(openai, #{
                     url   => Url,
                     model => Model
                 }),
                 {ok, Vec} = bitcask_embedder:embed(Ctx, <<"hello world">>),
                 Dim = byte_size(Vec) div 4,
                 ?assertEqual(0, byte_size(Vec) rem 4),
                 ?assert(Dim > 0),
                 with_dir(fun(D) ->
                     R = bitcask:open(D, [read_write, {analyzer, whitespace},
                                          {vector_dim, Dim}]),
                     ok = bitcask:put(R, <<"h">>,
                                      #{text => <<"hello world">>,
                                        vector => Vec}),
                     {ok, Hits} = bitcask:search_hybrid(R, <<"hello">>, Vec, 5),
                     ?assertMatch([{<<"h">>, _, _} | _], Hits),
                     bitcask:close(R)
                 end)
              end}};
        _ ->
            []  %% 默认 skip:门禁不依赖在线端点
    end.
