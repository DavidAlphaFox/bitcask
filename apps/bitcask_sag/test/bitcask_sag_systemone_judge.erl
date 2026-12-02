%% -------------------------------------------------------------------
%% bitcask_sag_systemone_judge — 评估用打分器：TypeSafe System One 协议（POST <url>/v1/systemone）。
%% ⛔ 不进产物：放在 test/，只给 scripts/musique_eval.escript（启动时编进内存）与测试用。本应用的产物只有打分器接口。
%%
%% 请求形状照论文参考实现记下的 Jev 请求（test/data/sag2_v10_oracle.json 的 requests）：
%%   state = #{original_question, previously_retrieved_evidence => [#{title, passage[, previous_jev_score]}][, evidence_score_note]}
%%   questions = #{<<"candidate_N">> => #{type => noul, instructions => #{question => 判据, candidate_title, candidate_passage},
%%                                         criteria => #{true, false}}}
%% 回答 answers.candidate_N.noul = 「是」的概率 ⇒ logit（bitcask_sag_judge:prob_to_logit/1）。
%% ⚠ 键序有意义：Laya 按收到的 JSON 顺序拼提示，instructions 里 candidate_passage 排在 question 前面时判断明显变差
%% （OTP json:encode 按键名排序就是这样）。encode/1 按参考实现的键序写：model, state, questions；original_question,
%% previously_retrieved_evidence, evidence_score_note；title, passage, previous_jev_score；type, instructions, criteria；
%% question, candidate_title, candidate_passage；true, false；候选按编号。
%% 本地 Laya（ggmlc laya serve）与云上的决策模型（如百炼 decision-model-preview）都说这个协议。
%%
%% judge(Opts) Opts：
%%   url            缺省 http://127.0.0.1:4011（加 /v1/systemone）
%%   model          缺省 undefined（不发；Laya 收到不认得的 model 会报错）
%%   api_key        缺省 undefined；给了 ⇒ Authorization: Bearer
%%   timeout_ms     缺省 600000
%%   corpus         bitcask_sag_corpus 句柄；给了 ⇒ 上下文按请求里的 context_ids 取单元，拆成 title / passage（流水线的
%%                  上下文是去掉换行的串，拆不出标题）；不给 ⇒ 用 Req 的 context 串，title 为空
%%   context        all（缺省）| none | N —— 上下文最多几条（Laya 每题只看 1024 个 token，上下文一长候选就被截掉）
%%   context_chars  每条上下文正文最多几个字（缺省 infinity）
%%   passage_chars  候选正文最多几个字（缺省 infinity）
%% 出错（HTTP 非 200、回答缺题、不是 JSON）⇒ error，流水线的 safe_score 把这一批当没判。
%% -------------------------------------------------------------------
-module(bitcask_sag_systemone_judge).

-export([judge/1, request/3, encode/1, parse/2]).

judge(Opts) ->
    {ok, _} = application:ensure_all_started(inets),
    #{name => iolist_to_binary([<<"systemone">>, case maps:get(model, Opts, undefined) of undefined -> []; M -> [$:, M] end]),
      score => fun(Req, Texts) -> score(Opts, Req, Texts) end}.

score(Opts, Req, Texts) ->
    Body = encode(request(Opts, Req, Texts)),
    Url = binary_to_list(iolist_to_binary([maps:get(url, Opts, <<"http://127.0.0.1:4011">>), <<"/v1/systemone">>])),
    Headers = [{"accept", "application/json"}
               | case maps:get(api_key, Opts, undefined) of
                     undefined -> [];
                     K -> [{"authorization", "Bearer " ++ unicode:characters_to_list(K)}]
                 end],
    case httpc:request(post, {Url, Headers, "application/json", Body},
                       [{timeout, maps:get(timeout_ms, Opts, 600000)}], [{body_format, binary}]) of
        {ok, {{_, 200, _}, _, Resp}} -> parse(json:decode(Resp), length(Texts));
        {ok, {{_, Code, _}, _, Resp}} -> erlang:error({systemone_http, Code, Resp});
        {error, R} -> erlang:error({systemone_http, R})
    end.

%% 请求体（导出给测试）。
request(Opts, Req, Texts) ->
    Ev = evidence(Opts, Req),
    State0 = #{<<"original_question">> => maps:get(question, Req),
               <<"previously_retrieved_evidence">> => Ev},
    State = case {maps:get(prior_scores, Req, undefined), maps:get(context_note, Req, undefined)} of
                {[_ | _], Note} when is_binary(Note), Ev =/= [] -> State0#{<<"evidence_score_note">> => Note};
                _ -> State0
            end,
    Crit = maps:get(criterion, Req),
    Criteria = case maps:get(criteria, Req, undefined) of
                   #{true := T, false := F} -> #{<<"criteria">> => #{<<"true">> => T, <<"false">> => F}};
                   _ -> #{}
               end,
    Qs = maps:from_list(
           [{qid(I), maps:merge(#{<<"type">> => <<"noul">>,
                                  <<"instructions">> => #{<<"question">> => Crit, <<"candidate_title">> => Title,
                                                          <<"candidate_passage">> => clip(Passage, maps:get(passage_chars, Opts, infinity))}},
                                Criteria)}
            || {I, X} <- lists:enumerate(Texts), {Title, Passage} <- [split(X)]]),
    M = #{<<"state">> => State, <<"questions">> => Qs},
    case maps:get(model, Opts, undefined) of undefined -> M; Model -> M#{<<"model">> => Model} end.

%% 请求体 ⇒ JSON（键按参考实现的顺序，见模块头）。
encode(Term) -> iolist_to_binary(json:encode(Term, fun encode_value/2)).

encode_value(M, E) when is_map(M) ->
    json:encode_key_value_list([{K, maps:get(K, M)} || K <- lists:sort(fun(A, B) -> key_rank(A) =< key_rank(B) end, maps:keys(M))], E);
encode_value(V, E) -> json:encode_value(V, E).

-define(KEY_ORDER, [<<"model">>, <<"state">>, <<"questions">>,
                    <<"original_question">>, <<"previously_retrieved_evidence">>, <<"evidence_score_note">>,
                    <<"title">>, <<"passage">>, <<"previous_jev_score">>,
                    <<"type">>, <<"instructions">>, <<"criteria">>,
                    <<"question">>, <<"candidate_title">>, <<"candidate_passage">>,
                    <<"true">>, <<"false">>]).

key_rank(<<"candidate_", N/binary>> = K) when N =/= <<>> ->
    case re:run(N, <<"^[0-9]+$">>) of
        match -> {1, binary_to_integer(N), K};
        {match, _} -> {1, binary_to_integer(N), K};
        nomatch -> key_rank_named(K)
    end;
key_rank(K) -> key_rank_named(K).

key_rank_named(K) ->
    case [I || {I, X} <- lists:enumerate(?KEY_ORDER), X =:= K] of
        [I | _] -> {0, I, K};
        [] -> {2, 0, K}
    end.

%% 回答 ⇒ [logit]（与 Texts 同序）。
parse(#{<<"answers">> := A}, N) ->
    [case A of
         #{K := #{<<"noul">> := P}} when is_number(P) -> bitcask_sag_judge:prob_to_logit(P);
         _ -> erlang:error({systemone_missing, K})
     end || I <- lists:seq(1, N), K <- [qid(I)]];
parse(Other, _N) -> erlang:error({systemone_reply, Other}).

qid(I) -> <<"candidate_", (integer_to_binary(I))/binary>>.

%% 候选文字 = 标题 \n 正文（流水线的 text_of 缺省）。没有换行 ⇒ 标题空。
split(X) ->
    case binary:split(X, <<"\n">>) of
        [T, P] -> {T, P};
        [P] -> {<<>>, P}
    end.

evidence(Opts, Req) ->
    Limit = case maps:get(context, Opts, all) of all -> infinity; none -> 0; L when is_integer(L) -> L end,
    CChars = maps:get(context_chars, Opts, infinity),
    Ids = maps:get(context_ids, Req, undefined),
    Prior = maps:get(prior_scores, Req, undefined),
    Rows = case {Ids, maps:get(corpus, Opts, undefined)} of
               {[_ | _], C} when C =/= undefined ->
                   Units = bitcask_sag_corpus:fetch(C, Ids),
                   [#{<<"title">> => maps:get(title, U, <<>>), <<"passage">> => clip(maps:get(body, U, <<>>), CChars)}
                    || Id <- Ids, U <- [maps:get(Id, Units, #{})]];
               _ ->
                   [#{<<"title">> => <<>>, <<"passage">> => clip(S, CChars)} || S <- maps:get(context, Req, [])]
           end,
    Rows2 = case Prior of
                [_ | _] when length(Prior) =:= length(Rows) ->
                    [R#{<<"previous_jev_score">> => round(bitcask_sag_judge:sigmoid(S) * 100) / 100}
                     || {R, S} <- lists:zip(Rows, Prior)];
                _ -> Rows
            end,
    case Limit of
        infinity -> Rows2;
        _ -> lists:sublist(Rows2, Limit)
    end.

clip(S, infinity) -> S;
clip(S, N) -> unicode:characters_to_binary(string:slice(S, 0, N)).
