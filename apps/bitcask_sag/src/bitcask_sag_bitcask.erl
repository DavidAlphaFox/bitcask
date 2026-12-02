%% -------------------------------------------------------------------
%% bitcask_sag_bitcask — SAG 存储协议的 bitcask 实现（designs/sag-retrieval.md §4.2）：实现 bitcask_sag_corpus 的
%% 读、写、图回调。移植自 Keelson `clj-sag-bitcask`（im.ttalk.sag.bitcask / .corpus / .stats）。
%%
%% === 两种用法 ===
%% - open/2：后端自己的目录，两棵库 —— <Dir>/sag.idx 检索库（单元）+ <Dir>/sag.graph 纯 KV（图层、登记表、版本号）。
%%   图键与登记表键 ⛔ 进检索库（会被当正文进全文索引）。能力 [df, fields]：df / N 是检索库自己的 BM25 统计
%%   （bitcask:term_stats/3，libbitcask 13.2.0），删除后按段收敛（见下）。
%% - attach/1：**只读**接到宿主已有的检索库（+ 可选的图库）上，键前缀 / 字段名 / 单元怎么拼都可配；没有写入。
%%   df => true ⇒ 也给 df：查询词过宿主库分析器的查询侧（bitcask:analyze/3），恰好切出一个词的给它的统计。
%%
%% === 切词（关键）=== 写入用 open/2 时给的 segmenter（bitcask_sag_segment），**必须与检索时交给 bitcask_sag:run/3
%%   的是同一个**：查询词是它切出来的词（多字整名、带空格的名字都是一个词）。库里存的是切好、编码过的词
%%   （bitcask_sag_bitcask_text），库用 whitespace 分析器 ⇒ 索引词 == 切词器的词 == term_stats 查的词。
%%   名字表变了 ⇒ 宿主要重写受影响的 doc。
%% === 检索 === 只有 any ⇒ 字段加权 BM25（title 2 / heading 2 / body 1，可由 Opts 的 fields 改）；有 must ⇒ 布尔
%%   (+must any…)，打在合并字段上（libbitcask 的字段检索不认 +/-，桥接词那一路没有字段权重；它们按名次交织）。
%%   一定带括号走树形解析（扁平的 +beta alpha 会把只含 alpha 的文档也放进来）。同分按 id 升序（取回后重排）。
%%   search_batch 逐条跑（没有布尔 / 字段的批接口 ⇒ 能力里没有 batch）。filter = bitcask 的 meta 过滤（同
%%   bitcask:search_text/4），meta 键 <<"doc">> / <<"hash">>。
%%
%% === 盘上布局（open/2）===
%%   检索库 sag.idx（whitespace 分析器）：文档键 <<"u:", Id/binary>>，字段 title / heading / body = 切好、编码过的词，
%%     正文 text 空（库的 catch-all 把三个字段合进缺省字段），meta #{<<"doc">>, <<"hash">>}。
%%   纯 KV 库 sag.graph（与图层同库，键都不以 0x01 开头 ⇒ 与图键互不干扰）：
%%     d/<doc> 登记 #{hash, ids}；p/<doc> 写到一半的 id（崩溃收尾用）；u/<id> 单元原样；ud/<id> 所属 doc；
%%     sag/version 版本号；sag/schema 布局版本（本版 <<"erl-2">>；值都是 term_to_binary，与 Keelson 的 EDN 不通用）；
%%     sag/seg 切词器记录（S2：索引切词器指纹 + name_mode）；tt/<标题> 计数、ta/<去重音折叠> → 标题写法计数（S2-8 名字修复）。
%% === 写入顺序与崩溃 === 一个 doc 三步，每步一个原子批：
%%   ① KV：p/<doc> 记下新 id（并上之前没收尾的），写 u/ ud/；
%%   ② 检索库：删旧单元（登记的 + p/ 里的）、写新单元；这一步删了 / 盖了旧单元 ⇒ 检索库 checkpoint 一次；
%%   ③ KV：登记表 d/<doc>（新 hash）、版本号 +1、删 p/<doc> 与旧单元的 u/ ud/。
%%   崩在 ① 后 / ② 后：登记表里还是旧 hash ⇒ 宿主比对 doc_hash 不同、会重写；重写（或 remove_doc）时把 p/ 里记的 id 一并
%%   从检索库删掉 ⇒ 不留孤儿。图写入后另写一次版本号。
%% === df / N 与删除 === libbitcask 的统计按段收敛：删除只翻段内存活位，building 段到 checkpoint 封口、封口段到段合并
%%   （死占比 ≥ 1/2）才扣掉已删的；全死段立即扣掉。② 删了东西就 checkpoint ⇒ 删在 building 段里的、删光整段的立即精确；
%%   删在较老的、已经合并过的封口段里、又不到一半 ⇒ 高估到段合并为止。
%% === 进程 === open/2 起一个 gen_server（link 到调用方）持有两棵库：写（put_units / remove_doc / put_edges / …）
%%   在它里面串行；读（search / fetch / term_stats / neighbors / version）在调用方直接做、随便并发。调用方退出 ⇒ 服务进程
%%   关库退出。一个目录同时只能被一个句柄打开（bitcask 的文件锁）。需要 bitcask 应用已启动（图层的边类型注册走事务层）。
%% -------------------------------------------------------------------
-module(bitcask_sag_bitcask).
-behaviour(bitcask_sag_corpus).
-behaviour(gen_server).

-export([open/1, open/2, attach/1, close/1, directory/1, vid/1, schema/0]).
-export([capabilities/1, version/1, search/3, search_batch/3, term_stats/2, fetch/2,
         put_units/4, remove_doc/2, doc_hash/2, name_aliases/2, title_phrases/2,
         neighbors/3, put_edges/2, remove_edges/2, remove_node_edges/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(SCHEMA, <<"erl-2">>).
-define(SCHEMA_V1, <<"erl-1">>).
-define(SEG_KEY, <<"sag/seg">>).
-define(PHRASE_DF_CAP, 10000).
-define(VERSION_KEY, <<"sag/version">>).
-define(SCHEMA_KEY, <<"sag/schema">>).
-define(DEFAULT_WEIGHTS, [{title, 2.0}, {heading, 2.0}, {body, 1.0}]).

%% KV 库里 sag/schema 的值（布局改了就换）。
schema() -> ?SCHEMA.

%% 宿主的串 id ⇒ 图层 vid（SHA-256 前 63 位）。
-spec vid(binary()) -> pos_integer().
vid(Id) -> bitcask_sag_bitcask_graph:vid(Id).

%% =========================================================================
%% open / close
%% =========================================================================

-spec open(file:filename()) -> {ok, bitcask_sag_corpus:corpus()} | {error, term()}.
open(Dir) -> open(Dir, #{}).

%% 打开（不存在则创建）后端目录 Dir ⇒ {ok, {bitcask_sag_bitcask, State}}。Opts：
%%   segmenter     写入用的分词器（缺省 = 没有词典、没有名字表）；⚠ 必须与检索时交给 bitcask_sag:run/3 的同一个；
%%   store_body    缺省 true；false ⇒ 单元的 body 只进索引、不存原样，fetch 的 body 由 text_fn 给
%%                 （fun(单元-无-body) -> 正文 | undefined；undefined ⇒ 当没有这个单元，例如宿主核 hash 对不上）；
%%   batch_vids    批写边每批的顶点上限（缺省 65536）；
%%   vid_fn        顶点 id ⇒ vid（缺省 vid/1，SHA-256 前 63 位）；只在测试撞车或迁移别的方案时换，同一个目录要一直用同一个；
%%   crash_hook    测试用：每一步提交之后调 fun(staged | indexed)，抛异常 = 模拟崩在那里；
%%   name_mode     token（缺省，名字表里的名字切词时并成一个词）| phrase（论文口径：名字的各个词单独入索引，多词名字按短语——
%%                 位置索引上连续出现——匹配、df 按短语命中数，上限 phrase_df_cap 缺省 10000）。两种口径的目录不能互开；
%%   df_field      default（缺省，任一字段）| body（term_stats 的 df 只数正文，论文口径；N 仍是单元数）；
%%   field_scoring bm25f（缺省，search_fields_bm25f，libbitcask 15.0.0：先按文档合成各字段词频、一次饱和，标题加权不被放大；
%%                 论文 / FTS5 口径）| per_field（search_fields：逐字段各算 BM25 再乘权重相加，M33 之前的行为）。attach/1 也收；
%%   allow_segmenter_change  缺省 false：目录里记的切词器（mode / latin / 停用词 / 词典，不含名字表）或 name_mode 与本次不同 ⇒
%%                 {error, {segmenter_mismatch, 已存, 本次}}；true ⇒ 覆盖记录（入库的词与查询的词可能对不上，宿主自担）。
%% 布局版本不认得 ⇒ {error, {schema_mismatch, Have}}；erl-1 目录打开时一次性升到 erl-2（补建标题表）。
-spec open(file:filename(), map()) -> {ok, bitcask_sag_corpus:corpus()} | {error, term()}.
open(Dir, Opts) ->
    _ = field_scoring(Opts),          %% 取值不对在打开库之前就报（badarg）
    %% 不用 start_link：init 失败时 start_link 还会给调用方发退出信号。成功后服务进程自己 link 调用方。
    case gen_server:start(?MODULE, {Dir, Opts, self()}, []) of
        {ok, Pid} -> {ok, {?MODULE, gen_server:call(Pid, state)}};
        {error, _} = E -> E
    end.

%% 关闭（attach 的什么都不做）。
-spec close(bitcask_sag_corpus:corpus()) -> ok.
close({?MODULE, #{mode := own, pid := Pid}}) ->
    try gen_server:stop(Pid) catch exit:noproc -> ok end,
    ok;
close({?MODULE, #{mode := attached}}) -> ok.

%% open 的后端目录；attach ⇒ undefined。
directory({?MODULE, #{mode := own, dir := D}}) -> D;
directory({?MODULE, _}) -> undefined.

init({Dir0, Opts, Caller}) ->
    process_flag(trap_exit, true),
    Dir = unicode:characters_to_list(Dir0),
    ok = filelib:ensure_path(Dir),
    case bitcask:open(filename:join(Dir, "sag.idx"), [read_write, {analyzer, whitespace}]) of
        {error, R} -> {error, {index_open, R}};
        Idx ->
            case graphdb:open(filename:join(Dir, "sag.graph"), [read_write]) of
                {error, R} -> _ = bitcask:close(Idx), {error, {graph_open, R}};
                Kv ->
                    Seg = case maps:get(segmenter, Opts, undefined) of
                              undefined -> bitcask_sag_segment:segmenter(#{});
                              S -> S
                          end,
                    NameMode = maps:get(name_mode, Opts, token),
                    case open_layout(Kv, Seg, NameMode, Opts) of
                        ok ->
                            Ver = atomics:new(1, []),
                            atomics:put(Ver, 1, read_version(Kv)),
                            ISeg = case NameMode of
                                       phrase -> bitcask_sag_segment:without_names(Seg);
                                       token -> Seg
                                   end,
                            true = link(Caller),          %% 只在打开成功后 link：失败的 init 不连累调用方
                            {ok, #{mode => own, pid => self(), dir => Dir, idx => Idx, kv => Kv, seg => Seg, iseg => ISeg,
                                   name_mode => NameMode, df_field => maps:get(df_field, Opts, default),
                                   field_scoring => field_scoring(Opts),
                                   phrase_df_cap => maps:get(phrase_df_cap, Opts, ?PHRASE_DF_CAP),
                                   store_body => maps:get(store_body, Opts, true),
                                   text_fn => maps:get(text_fn, Opts, undefined),
                                   crash_hook => maps:get(crash_hook, Opts, undefined),
                                   version => Ver,
                                   graph => bitcask_sag_bitcask_graph:store(Kv, maps:with([batch_vids, vid_fn], Opts))}};
                        {error, _} = E ->
                            _ = bitcask:close(Idx), _ = graphdb:close(Kv),
                            E
                    end
            end
    end.

%% 布局（S2-7 / S2-8）：
%%   新目录 ⇒ 写 erl-2 + 切词器记录；
%%   erl-1 ⇒ 一次性升级：从各 doc 的单元补建标题表（tt/ ta/）与登记表里的 titles，写切词器记录，改 erl-2（一个原子批）；
%%   erl-2 ⇒ 核对切词器记录（索引用的切词器指纹——不含名字表，名字表由宿主管理——与 name_mode）：不符 ⇒
%%           {error, {segmenter_mismatch, 已存, 本次}}，除非 allow_segmenter_change => true（覆盖记录，宿主自担）。
open_layout(Kv, Seg, NameMode, Opts) ->
    Rec = seg_record(Seg, NameMode),
    case bitcask:get(Kv, ?SCHEMA_KEY) of
        not_found ->
            ok = check(bitcask:put_batch_atomic(Kv, [{put, ?SCHEMA_KEY, ?SCHEMA}, {put, ?SEG_KEY, term_to_binary(Rec)}]));
        {ok, ?SCHEMA_V1} -> upgrade_v1(Kv, Rec);
        {ok, ?SCHEMA} ->
            case read_term(Kv, ?SEG_KEY) of
                Rec -> ok;
                Stored ->
                    case maps:get(allow_segmenter_change, Opts, false) of
                        true -> ok = check(bitcask:put(Kv, ?SEG_KEY, term_to_binary(Rec)));
                        false -> {error, {segmenter_mismatch, Stored, Rec}}
                    end
            end;
        {ok, Have} -> {error, {schema_mismatch, Have}};
        {error, _} = E -> E
    end.

seg_record(Seg, NameMode) ->
    #{segmenter => bitcask_sag_segment:fingerprint(Seg), name_mode => NameMode}.

upgrade_v1(Kv, Rec) ->
    Docs = bitcask:range_fold(Kv, {<<"d/">>, bitcask:prefix_succ(<<"d/">>)}, [],
                              fun(K, V, _T, _O, Acc) -> [{K, binary_to_term(V)} | Acc] end, []),
    case Docs of
        {error, R} -> {error, {upgrade, R}};
        _ ->
            {RegOps, Titles} =
                lists:foldl(fun({K, Reg}, {Ops, Ts}) ->
                                    Tl = [T || Id <- reg_ids(Reg), U <- [read_term(Kv, ukey(Id))], is_map(U),
                                               T <- [unit_title(U)], T =/= <<>>],
                                    {[{put, K, term_to_binary(Reg#{titles => Tl})} | Ops], Ts ++ Tl}
                            end, {[], []}, Docs),
            check(bitcask:put_batch_atomic(Kv, RegOps ++ title_ops(Kv, [], Titles)
                                           ++ [{put, ?SEG_KEY, term_to_binary(Rec)}, {put, ?SCHEMA_KEY, ?SCHEMA}]))
    end.

handle_call(state, _From, St) -> {reply, St, St};
handle_call(Req, _From, St) ->
    try {reply, write(St, Req), St}
    catch C:R:Stk -> {reply, {'$sag_raise', C, R, Stk}, St}
    end.

handle_cast(_Msg, St) -> {noreply, St}.

%% 调用方（link 着）退出 ⇒ 关库退出。
handle_info({'EXIT', _From, _Reason}, St) -> {stop, normal, St};
handle_info(_Msg, St) -> {noreply, St}.

terminate(_Reason, #{idx := Idx, kv := Kv}) ->
    catch bitcask:close(Idx),
    catch graphdb:close(Kv),
    ok.

%% 写在服务进程里串行；异常带回调用方再抛。
call(#{pid := Pid}, Req) ->
    case gen_server:call(Pid, Req, infinity) of
        {'$sag_raise', C, R, Stk} -> erlang:raise(C, R, Stk);
        V -> V
    end.

%% =========================================================================
%% attach：只读接到宿主已有的库
%% =========================================================================

%% 只读接到宿主**已有**的检索库上 ⇒ {bitcask_sag_bitcask, State}（只实现读与图回调）。库由宿主打开、关闭。Opts：
%%   index（必给）宿主的检索库句柄；prefix 单元键的前缀（缺省 <<>>；别的键的命中跳过）；
%%   fields 协议字段 ⇒ 库里的字段名（缺省 #{body => <<>>}，<<>> = 正文 text）；weights（缺省 title 2 / heading 2 / body 1）；
%%   unit_of fun(Id, 文档) -> 单元 | undefined，文档 = bitcask:get_doc/2 的结果（缺省：按 fields 取字段，meta 里的 doc / hash）；
%%   doc_of fun(Id) -> 所属 doc（缺省：取 unit_of 的 doc，每条命中一次点查）；
%%   version_fn fun() -> integer() 宿主的版本号（缺省恒 0 —— 宿主改库时最好给）；
%%   graph 宿主的图库（纯 KV，可省）+ vid_fn（缺省 vid/1）id_of（fun(Db, Vid) -> 原 id；缺省读顶点内容）；
%%   over_fetch 多取几倍（缺省 3：前缀不对的命中会被丢掉）；
%%   title_aliases fun(名字) -> [标题写法]、title_phrase fun(短语) -> boolean()（S2-8 名字修复；给了任一个 ⇒ 能力加 titles）；
%%   df（缺省 false）true ⇒ 能力加 df：每个词先过宿主分析器的查询侧，恰好切出一个词 ⇒ 给它在缺省字段上的 df；
%%     切成多个 / 零个 ⇒ 不在 df 里（流水线当 df = 0 剔掉）。N = 宿主库缺省字段的文档数（含前缀不是 prefix 的文档）。
-spec attach(map()) -> bitcask_sag_corpus:corpus().
attach(#{index := Index} = Opts) ->
    Fields = maps:get(fields, Opts, #{body => <<>>}),
    St0 = #{mode => attached, index => Index, prefix => maps:get(prefix, Opts, <<>>), fields => Fields,
            weights => maps:get(weights, Opts, maps:from_list(?DEFAULT_WEIGHTS)),
            unit_of => maps:get(unit_of, Opts, default_unit_of(Fields)),
            version_fn => maps:get(version_fn, Opts, fun() -> 0 end),
            over_fetch => maps:get(over_fetch, Opts, 3),
            df => maps:get(df, Opts, false),
            field_scoring => field_scoring(Opts),
            title_aliases => maps:get(title_aliases, Opts, undefined),
            title_phrase => maps:get(title_phrase, Opts, undefined),
            graph => case maps:get(graph, Opts, undefined) of
                         undefined -> undefined;
                         G -> bitcask_sag_bitcask_graph:store(G, maps:with([vid_fn, id_of], Opts))
                     end},
    DocOf = case maps:get(doc_of, Opts, undefined) of
                undefined -> fun(Id) -> maps:get(doc, maps:get(Id, attach_fetch(St0, [Id]), #{}), undefined) end;
                F -> F
            end,
    {?MODULE, St0#{doc_of => DocOf}}.

default_unit_of(Fields) ->
    fun(Id, Doc) ->
            M = case maps:get(meta, Doc, undefined) of
                    B when is_binary(B), B =/= <<>> -> try bitcask:decode_meta(B) catch _:_ -> #{} end;
                    _ -> #{}
                end,
            Fs = maps:get(fields, Doc, #{}),
            Field = fun(F) ->
                            case maps:get(F, Fields, undefined) of
                                undefined -> undefined;
                                <<>> -> maps:get(text, Doc, undefined);
                                Nm -> maps:get(Nm, Fs, undefined)
                            end
                    end,
            U0 = #{id => Id, doc => case maps:get(<<"doc">>, M, undefined) of undefined -> Id; D -> D end},
            U1 = lists:foldl(fun(F, U) -> case Field(F) of undefined -> U; V -> U#{F => V} end end, U0, [title, heading, body]),
            case maps:get(<<"hash">>, M, undefined) of
                undefined -> U1;
                H -> U1#{hash => H}
            end
    end.

%% 宿主库的分析器会再切：带空白的词拆开、去掉查询语法字符。
attach_terms(Terms) ->
    bitcask_sag_fuse:dedupe(
      [P2 || T <- Terms,
             P <- re:split(re:replace(T, <<"[\"()]">>, <<" ">>, [global, unicode, {return, binary}]), <<"\\s+">>,
                           [unicode, {return, binary}]),
             P2 <- [re:replace(P, <<"^[+-]+">>, <<>>, [unicode, {return, binary}])],
             P2 =/= <<>>]).

attach_search(#{index := Index, prefix := Prefix, fields := Fields, weights := Weights, doc_of := DocOf,
                over_fetch := Over} = St, Q, Opts) ->
    K = maps:get(k, Opts, 10),
    Ex = maps:get(exclude, Opts, []),
    Filter = maps:get(filter, Opts, undefined),
    MustTs = case maps:get(must, Q, undefined) of undefined -> []; M -> attach_terms([M]) end,
    AnyTs = attach_terms(maps:get(any, Q, [])),
    N = Over * K + length(Ex),
    case K =< 0 orelse (MustTs =:= [] andalso AnyTs =:= []) of
        true -> [];
        false ->
            Res = case MustTs of
                      [_ | _] ->
                          %% 布尔的普通叶子不过分析器 ⇒ 用短语叶子（宿主库的分析器切），打在合并字段上
                          Qs = iolist_to_binary(lists:join(<<" ">>, [[<<"+\"">>, lists:join(<<" ">>, MustTs), <<"\"">>]
                                                                     | [[$", T, $"] || T <- AnyTs]])),
                          bitcask:search_bool(Index, Qs, N, Filter);
                      [] when map_get(field_scoring, St) =:= bm25f ->
                          FWs = [{Fn, float(W)} || {F, Fn} <- lists:sort(maps:to_list(Fields)),
                                                   W <- [maps:get(F, Weights, 1.0)], W > 0],
                          bitcask:search_fields_bm25f(Index, iolist_to_binary(lists:join(<<" ">>, AnyTs)), FWs, N, Filter);
                      [] ->
                          Qs = iolist_to_binary(lists:join(<<" ">>,
                                  [[case Fn of <<>> -> []; _ -> [Fn, $:] end, T, weight_suffix(W)]
                                   || T <- AnyTs, {F, Fn} <- lists:sort(maps:to_list(Fields)),
                                      W <- [maps:get(F, Weights, 1.0)], W > 0])),
                          bitcask:search_fields(Index, Qs, N, Filter)
                  end,
            IdOf = fun(Key) -> case Key of <<Prefix:(byte_size(Prefix))/binary, Id/binary>> -> Id; _ -> undefined end end,
            [H#{doc => D} || H <- rank(ok_hits(Res), IdOf, Ex, K), D <- [DocOf(maps:get(id, H))], D =/= undefined]
    end.

attach_fetch(#{index := Index, prefix := Prefix, unit_of := UnitOf}, Ids) ->
    maps:from_list([{Id, U} || Id <- bitcask_sag_fuse:dedupe(Ids),
                               {ok, Doc} <- [bitcask:get_doc(Index, <<Prefix/binary, Id/binary>>)],
                               U <- [UnitOf(Id, Doc)], U =/= undefined]).

%% 宿主库的分析器（查询侧）把 T 切成恰好一个词 ⇒ 那个词；否则 undefined。
single_token(Index, T) ->
    case bitcask:analyze(Index, T, query) of
        {ok, #{tokens := Toks}} ->
            case lists:usort([Term || {Term, _, _, _, _} <- Toks]) of
                [One] -> One;
                _ -> undefined
            end;
        _ -> undefined
    end.

attach_stats(#{df := false}, _Terms) -> undefined;
attach_stats(#{index := Index}, Terms) ->
    Pairs = [{T, Tok} || T <- bitcask_sag_fuse:dedupe(Terms), Tok <- [single_token(Index, T)], Tok =/= undefined],
    case bitcask:term_stats(Index, undefined, [Tok || {_, Tok} <- Pairs]) of
        {ok, #{doc_count := N, df := Df}} -> #{n => N, df => maps:from_list(lists:zip([T || {T, _} <- Pairs], Df))};
        {error, R} -> erlang:error({term_stats, R})
    end.

%% =========================================================================
%% 检索（open 的库）
%% =========================================================================

ikey(Id) -> <<"u:", Id/binary>>.
dkey(Doc) -> <<"d/", Doc/binary>>.
pkey(Doc) -> <<"p/", Doc/binary>>.
ukey(Id) -> <<"u/", Id/binary>>.
udkey(Id) -> <<"ud/", Id/binary>>.

%% 查询词 ⇒ 库里的词（先规整，同入库）。
q_term(T) -> bitcask_sag_bitcask_text:encode_token(bitcask_sag_query:normalize(T)).

weight_suffix(W) when W == 1.0 -> [];
weight_suffix(W) when W == trunc(W) -> [$^, integer_to_binary(trunc(W))];
weight_suffix(W) -> [$^, float_to_binary(float(W), [short])].

%% 选项 field_scoring：bm25f（缺省，bitcask:search_fields_bm25f，libbitcask 15.0.0：先按文档合成各字段词频、一次饱和，
%% 短字段加权不被放大；论文 / FTS5 口径）| per_field（bitcask:search_fields——逐字段各算 BM25 再乘权重相加，M33 之前的行为）。
field_scoring(Opts) ->
    case maps:get(field_scoring, Opts, bm25f) of
        F when F =:= per_field; F =:= bm25f -> F;
        Bad -> erlang:error({badarg, {field_scoring, Bad}})
    end.

%% 只有 any 词的字段检索（两种合分方式）。Terms 是已编码的词。
field_search(#{field_scoring := bm25f}, Idx, Terms, Weights0, N, Filter) ->
    bitcask:search_fields_bm25f(Idx, iolist_to_binary(lists:join(<<" ">>, Terms)),
                                [{atom_to_binary(F), float(W)} || {F, W} <- positive_weights(Weights0)], N, Filter);
field_search(_St, Idx, Terms, Weights0, N, Filter) ->
    bitcask:search_fields(Idx, fields_query(Terms, Weights0), N, Filter).

positive_weights(Weights0) ->
    case [{F, W} || {F, W} <- Weights0, is_number(W), W > 0] of
        [] -> ?DEFAULT_WEIGHTS;
        Ws -> Ws
    end.

fields_query(Terms, Weights0) ->
    Ws = [{F, W} || {F, W} <- Weights0, is_number(W), W > 0],
    Ws2 = case Ws of [] -> ?DEFAULT_WEIGHTS; _ -> Ws end,
    iolist_to_binary(lists:join(<<" ">>, [[atom_to_binary(F), $:, T, weight_suffix(W)] || T <- Terms, {F, W} <- Ws2])).

ok_hits({ok, Hits}) -> Hits;
ok_hits({error, R}) -> erlang:error({search_failed, R}).

%% 库的命中 ⇒ 协议的序：去掉 exclude，(分降序, id 升序)，取 K。IdOf = 键 ⇒ id（不是本后端的键 ⇒ undefined）。
rank(Hits, IdOf, Exclude, K) ->
    Ex = maps:from_list([{I, true} || I <- Exclude]),
    Rows = [#{id => Id, score => float(S)} || {Key, _Ord, S} <- Hits, Id <- [IdOf(Key)], Id =/= undefined,
                                              not maps:is_key(Id, Ex)],
    lists:sublist(lists:sort(fun(A, B) -> {-maps:get(score, A), maps:get(id, A)} =< {-maps:get(score, B), maps:get(id, B)} end,
                             Rows), K).

%% S2-7 短语口径：多词名字 ⇒ 布尔短语叶子 "w1 w2"（位置索引上连续出现）；有短语时 any 查询也走布尔（没有字段权重）。
own_search(#{name_mode := phrase} = St, Q, Opts) -> phrase_search(St, Q, Opts);
own_search(#{idx := Idx, kv := Kv} = St, Q, Opts) ->
    K = maps:get(k, Opts, 10),
    Must = case maps:get(must, Q, undefined) of undefined -> undefined; M -> q_term(M) end,
    Any = bitcask_sag_fuse:dedupe([T || T <- [q_term(A) || A <- maps:get(any, Q, [])], T =/= Must]),
    Ex = maps:get(exclude, Opts, []),
    Filter = maps:get(filter, Opts, undefined),
    N = 2 * K + length(Ex),
    case K =< 0 orelse (Must =:= undefined andalso Any =:= []) of
        true -> [];
        false ->
            Res = case Must of
                      undefined ->
                          Ws = case maps:get(fields, Opts, undefined) of
                                   undefined -> ?DEFAULT_WEIGHTS;
                                   FM -> lists:sort(maps:to_list(FM))
                               end,
                          field_search(St, Idx, Any, Ws, N, Filter);
                      _ ->
                          bitcask:search_bool(Idx, iolist_to_binary(["(", lists:join(<<" ">>, [[$+, Must] | Any]), ")"]), N, Filter)
                  end,
            IdOf = fun(<<"u:", Id/binary>>) -> Id; (_) -> undefined end,
            [H#{doc => D} || H <- rank(ok_hits(Res), IdOf, Ex, K), {ok, D} <- [bitcask:get(Kv, udkey(maps:get(id, H)))]]
    end.

%% 词 ⇒ 布尔叶子：{word, 编码后的词} | {phrase, "编码词 编码词"}。
leaf(#{iseg := ISeg}, T) ->
    case bitcask_sag_query:term_tokens(ISeg, T) of
        {word, W} -> {word, q_term(W)};
        {phrase, Toks} ->
            {phrase, iolist_to_binary(lists:join(<<" ">>, [bitcask_sag_bitcask_text:encode_token(X) || X <- Toks]))}
    end.

leaf_text({word, W}) -> W;
leaf_text({phrase, P}) -> [$", P, $"].

phrase_search(#{idx := Idx, kv := Kv} = St, Q, Opts) ->
    K = maps:get(k, Opts, 10),
    Must = case maps:get(must, Q, undefined) of undefined -> undefined; M -> leaf(St, M) end,
    Any = bitcask_sag_fuse:dedupe([L || L <- [leaf(St, A) || A <- maps:get(any, Q, [])], L =/= Must]),
    Ex = maps:get(exclude, Opts, []),
    Filter = maps:get(filter, Opts, undefined),
    N = 2 * K + length(Ex),
    HasPhrase = lists:any(fun({phrase, _}) -> true; (_) -> false end, [Must | Any]),
    case K =< 0 orelse (Must =:= undefined andalso Any =:= []) of
        true -> [];
        false ->
            Res = case {Must, HasPhrase} of
                      {undefined, false} ->
                          Ws = case maps:get(fields, Opts, undefined) of
                                   undefined -> ?DEFAULT_WEIGHTS;
                                   FM -> lists:sort(maps:to_list(FM))
                               end,
                          field_search(St, Idx, [W || {word, W} <- Any], Ws, N, Filter);
                      {undefined, true} ->
                          bitcask:search_bool(Idx, iolist_to_binary(["(", lists:join(<<" ">>, [leaf_text(L) || L <- Any]), ")"]), N, Filter);
                      _ ->
                          bitcask:search_bool(Idx, iolist_to_binary(["(", lists:join(<<" ">>, [[$+, leaf_text(Must)] | [leaf_text(L) || L <- Any]]), ")"]),
                                              N, Filter)
                  end,
            IdOf = fun(<<"u:", Id/binary>>) -> Id; (_) -> undefined end,
            [H#{doc => D} || H <- rank(ok_hits(Res), IdOf, Ex, K), {ok, D} <- [bitcask:get(Kv, udkey(maps:get(id, H)))]]
    end.

read_term(Kv, K) ->
    case bitcask:get(Kv, K) of
        {ok, B} -> binary_to_term(B);
        not_found -> undefined;
        {error, R} -> erlang:error({kv_read, R})
    end.

own_fetch(#{kv := Kv, text_fn := TextFn}, Ids) ->
    maps:from_list(
      [{Id, U} || Id <- bitcask_sag_fuse:dedupe(Ids),
                  U0 <- [read_term(Kv, ukey(Id))], U0 =/= undefined,
                  U <- [case TextFn of
                            undefined -> U0;
                            F -> case F(U0) of undefined -> undefined; Body -> U0#{body => Body} end
                        end], U =/= undefined]).

own_stats(#{name_mode := token, df_field := default, idx := Idx}, Terms) ->
    Ts = bitcask_sag_fuse:dedupe(Terms),
    case bitcask:term_stats(Idx, undefined, [q_term(T) || T <- Ts]) of
        {ok, #{doc_count := N, df := Df}} -> #{n => N, df => maps:from_list(lists:zip(Ts, Df))};
        {error, R} -> erlang:error({term_stats, R})
    end;
%% S2-6 / S2-7：df_field = body ⇒ 词的 df 只数正文（bitcask 的命名字段统计），N 仍取缺省字段（= 单元数）；
%% 短语口径的多词名字 ⇒ 短语命中数（search_phrase，缺省字段，上限 phrase_df_cap，到上限就按上限算）。
own_stats(#{idx := Idx, df_field := DfField} = St, Terms) ->
    Ts = bitcask_sag_fuse:dedupe(Terms),
    Leaves = [{T, case St of #{name_mode := phrase} -> leaf(St, T); _ -> {word, q_term(T)} end} || T <- Ts],
    Words = [{T, W} || {T, {word, W}} <- Leaves],
    Field = case DfField of body -> <<"body">>; default -> undefined end,
    WordDf = case bitcask:term_stats(Idx, Field, [W || {_, W} <- Words]) of
                 {ok, #{df := Df}} -> lists:zip([T || {T, _} <- Words], Df);
                 {error, R} -> erlang:error({term_stats, R})
             end,
    N = case bitcask:term_stats(Idx, undefined, []) of
            {ok, #{doc_count := N0}} -> N0;
            {error, R2} -> erlang:error({term_stats, R2})
        end,
    PhraseDf = [{T, phrase_df(St, P)} || {T, {phrase, P}} <- Leaves],
    #{n => N, df => maps:from_list(WordDf ++ PhraseDf)}.

phrase_df(#{idx := Idx, phrase_df_cap := Cap}, P) ->
    case bitcask:search_phrase(Idx, P, Cap) of
        {ok, Hits} -> length(Hits);
        {error, R} -> erlang:error({phrase_df, R})
    end.

%% ---- S2-8：标题表 ----
%%   tt/<规范化标题> → 单元数（文本整数）；ta/<去重音折叠> → term_to_binary(#{规范化标题 => 单元数})。
%%   登记表 d/<doc> 记这个 doc 的单元标题（titles），put_units / remove_doc 的第 ③ 步按「旧标题 −1、新标题 +1」同批改。

unit_title(U) -> bitcask_sag_query:title_norm(maps:get(title, U, undefined)).

ttkey(T) -> <<"tt/", T/binary>>.
takey(F) -> <<"ta/", F/binary>>.

%% 旧标题列表 ⇒ 新标题列表 的增量 ops（读当前计数，算完写回；计数到 0 就删）。
title_ops(Kv, Old, New) ->
    Delta = lists:foldl(fun(T, M) -> maps:update_with(T, fun(C) -> C - 1 end, -1, M) end,
                        lists:foldl(fun(T, M) -> maps:update_with(T, fun(C) -> C + 1 end, 1, M) end, #{}, New), Old),
    Changed = maps:filter(fun(_, D) -> D =/= 0 end, Delta),
    TT = [case max(0, read_count(Kv, ttkey(T)) + D) of
              0 -> {remove, ttkey(T)};
              C -> {put, ttkey(T), integer_to_binary(C)}
          end || {T, D} <- maps:to_list(Changed)],
    ByFold = lists:foldl(fun({T, D}, M) -> maps:update_with(bitcask_sag_query:fold(T), fun(L) -> [{T, D} | L] end, [{T, D}], M) end,
                         #{}, maps:to_list(Changed)),
    TA = [begin
              Cur = case read_term(Kv, takey(F)) of undefined -> #{}; Mp -> Mp end,
              Next = maps:filter(fun(_, C) -> C > 0 end,
                                 lists:foldl(fun({T, D}, A) -> A#{T => maps:get(T, A, 0) + D} end, Cur, Ds)),
              case map_size(Next) of
                  0 -> {remove, takey(F)};
                  _ -> {put, takey(F), term_to_binary(Next)}
              end
          end || {F, Ds} <- maps:to_list(ByFold)],
    TT ++ TA.

read_count(Kv, K) ->
    case bitcask:get(Kv, K) of
        {ok, B} -> binary_to_integer(B);
        _ -> 0
    end.

own_df0(St, T) ->
    #{df := Df} = own_stats(St#{df_field => default}, [T]),
    maps:get(T, Df, 0).

own_aliases(#{kv := Kv} = St, Terms) ->
    maps:from_list(
      [{T, A} || T <- bitcask_sag_fuse:dedupe(Terms), own_df0(St, T) =:= 0,
                 Map <- [read_term(Kv, takey(bitcask_sag_query:fold(T)))], is_map(Map),
                 A <- [first_alias(St, T, Map)], A =/= undefined]).

first_alias(St, T, Map) ->
    Cands = [A || {A, _} <- lists:sort(fun({A1, C1}, {A2, C2}) -> {-C1, A1} =< {-C2, A2} end, maps:to_list(Map)), A =/= T],
    case [A || A <- Cands, own_df0(St, A) > 0] of
        [A | _] -> A;
        [] -> undefined
    end.

%% 规范化后有同名标题；没有就按去重音折叠比（切词器 fold => true 时桥接词已去重音，标题表里还带着）。
own_title_phrases(#{kv := Kv}, Phrases) ->
    [P || P <- Phrases, read_count(Kv, ttkey(bitcask_sag_query:title_norm(P))) > 0
                            orelse is_map(read_term(Kv, takey(bitcask_sag_query:fold(P))))].

read_version(Kv) ->
    case bitcask:get(Kv, ?VERSION_KEY) of
        {ok, B} -> binary_to_integer(B);
        _ -> 0
    end.

%% =========================================================================
%% 写（服务进程里）
%% =========================================================================

write(#{kv := Kv} = St, {put_units, DocId, Units, DocHash}) ->
    Reg = read_term(Kv, dkey(DocId)),
    Pend = read_term(Kv, pkey(DocId)),
    case DocHash =/= undefined andalso Pend =:= undefined andalso is_map(Reg) andalso DocHash =:= maps:get(hash, Reg) of
        true -> false;
        false -> do_put_units(St, DocId, Units, DocHash, Reg, Pend)
    end;
write(#{kv := Kv} = St, {remove_doc, DocId}) ->
    Reg = read_term(Kv, dkey(DocId)),
    Pend = read_term(Kv, pkey(DocId)),
    case Reg =:= undefined andalso Pend =:= undefined of
        true -> false;
        false ->
            Ids = bitcask_sag_fuse:dedupe(reg_ids(Reg) ++ list_or_empty(Pend)),
            index_write(St, [{remove, ikey(Id)} || Id <- Ids], Ids =/= []),
            hook(St, indexed),
            V = read_version(Kv) + 1,
            commit_kv(Kv, [{remove, dkey(DocId)}, {remove, pkey(DocId)}, {put, ?VERSION_KEY, integer_to_binary(V)}]
                          ++ lists:append([[{remove, ukey(Id)}, {remove, udkey(Id)}] || Id <- Ids])
                          ++ title_ops(Kv, reg_titles(Reg), [])),
            set_version(St, V),
            true
    end;
write(#{graph := G} = St, {put_edges, Edges}) -> bump_if(St, bitcask_sag_bitcask_graph:put_edges(G, Edges) > 0);
write(#{graph := G} = St, {remove_edges, Edges}) -> bump_if(St, bitcask_sag_bitcask_graph:remove_edges(G, Edges) > 0);
write(#{graph := G} = St, {remove_node_edges, Id}) -> bump_if(St, bitcask_sag_bitcask_graph:remove_node_edges(G, Id)).

bump_if(_St, false) -> false;
bump_if(#{kv := Kv} = St, true) ->
    V = read_version(Kv) + 1,
    ok = check(bitcask:put(Kv, ?VERSION_KEY, integer_to_binary(V))),
    set_version(St, V),
    true.

set_version(#{version := Ref}, V) -> atomics:put(Ref, 1, V).

reg_ids(undefined) -> [];
reg_ids(#{ids := Ids}) -> Ids.

reg_titles(#{titles := T}) -> T;
reg_titles(_) -> [].

list_or_empty(undefined) -> [];
list_or_empty(L) -> L.

hook(#{crash_hook := undefined}, _) -> ok;
hook(#{crash_hook := F}, Phase) -> F(Phase).

check(ok) -> ok;
check({ok, _}) -> ok;
check({error, R}) -> erlang:error({write_failed, R}).

commit_kv(Kv, Ops) -> ok = check(bitcask:put_batch_atomic(Kv, Ops)).

%% ② 检索库一个原子批；删了 / 盖了旧单元（Retired）⇒ 再 checkpoint，让 df / N 这一刻就扣掉它们。
index_write(#{idx := Idx}, Ops, Retired) ->
    ok = check(bitcask:put_batch_atomic(Idx, Ops)),
    case Retired of
        true -> ok = check(bitcask:checkpoint(Idx));
        false -> ok
    end.

meta_hash(H) when is_binary(H) -> H;
meta_hash(undefined) -> undefined;
meta_hash(H) -> iolist_to_binary(io_lib:format("~0p", [H])).

index_doc(U, Fields) ->
    #{text => <<>>,
      fields => maps:from_list([{atom_to_binary(F), bitcask_sag_bitcask_text:field_text(Ts)}
                                || F <- bitcask_sag_bitcask_text:field_keys(), Ts <- [maps:get(F, Fields, [])], Ts =/= []]),
      meta => bitcask:encode_meta(#{<<"doc">> => maps:get(doc, U), <<"hash">> => meta_hash(maps:get(hash, U, undefined))})}.

do_put_units(#{kv := Kv, iseg := Seg, store_body := StoreBody} = St, DocId, Units0, DocHash, Reg, Pend0) ->
    Pend = list_or_empty(Pend0),
    %% 同 id 后者覆盖前者，按 id 排序
    ById = lists:foldl(fun(#{id := Id} = U, M) -> M#{Id => U#{doc => DocId}} end, #{}, Units0),
    Units = [maps:get(Id, ById) || Id <- lists:sort(maps:keys(ById))],
    NewIds = [maps:get(id, U) || U <- Units],
    OldIds = reg_ids(Reg),
    Gone = [Id || Id <- bitcask_sag_fuse:dedupe(OldIds ++ Pend), not maps:is_key(Id, ById)],
    Analyzed = [bitcask_sag_bitcask_text:unit_terms(Seg, U) || U <- Units],
    V = read_version(Kv) + 1,
    %% ①
    commit_kv(Kv, [{put, pkey(DocId), term_to_binary(bitcask_sag_fuse:dedupe(Pend ++ NewIds))}]
                  ++ lists:append([[{put, ukey(maps:get(id, U)),
                                     term_to_binary(case StoreBody of true -> U; false -> maps:remove(body, U) end)},
                                    {put, udkey(maps:get(id, U)), DocId}] || U <- Units])),
    hook(St, staged),
    %% ②
    index_write(St, [{remove, ikey(Id)} || Id <- Gone]
                    ++ [{put, ikey(maps:get(id, U)), index_doc(U, A)} || {U, A} <- lists:zip(Units, Analyzed)],
                OldIds =/= [] orelse Pend =/= []),
    hook(St, indexed),
    %% ③
    Titles = [T || U <- Units, T <- [unit_title(U)], T =/= <<>>],
    commit_kv(Kv, [{put, dkey(DocId), term_to_binary(#{hash => DocHash, ids => NewIds, titles => Titles})},
                   {remove, pkey(DocId)},
                   {put, ?VERSION_KEY, integer_to_binary(V)}]
                  ++ lists:append([[{remove, ukey(Id)}, {remove, udkey(Id)}] || Id <- Gone])
                  ++ title_ops(Kv, reg_titles(Reg), Titles)),
    set_version(St, V),
    true.

%% =========================================================================
%% bitcask_sag_corpus 回调
%% =========================================================================

capabilities(#{mode := own, name_mode := phrase}) -> [df, fields, phrase_names, titles];
capabilities(#{mode := own}) -> [df, fields, titles];
capabilities(#{mode := attached, fields := F, df := Df} = St) ->
    [fields || map_size(F) > 1] ++ [df || Df =:= true]
        ++ [titles || is_function(maps:get(title_aliases, St), 1) orelse is_function(maps:get(title_phrase, St), 1)].

version(#{mode := own, version := Ref}) -> atomics:get(Ref, 1);
version(#{mode := attached, version_fn := F}) -> F().

search(#{mode := own} = St, Q, Opts) -> own_search(St, Q, Opts);
search(#{mode := attached} = St, Q, Opts) -> attach_search(St, Q, Opts).

search_batch(St, Qs, Opts) -> [search(St, Q, Opts) || Q <- Qs].

term_stats(#{mode := own} = St, Terms) -> own_stats(St, Terms);
term_stats(#{mode := attached} = St, Terms) -> attach_stats(St, Terms).

fetch(#{mode := own} = St, Ids) -> own_fetch(St, Ids);
fetch(#{mode := attached} = St, Ids) -> attach_fetch(St, Ids).

put_units(#{mode := own} = St, DocId, Units, DocHash) -> call(St, {put_units, DocId, Units, DocHash});
put_units(#{mode := attached}, _, _, _) -> erlang:error(read_only).

remove_doc(#{mode := own} = St, DocId) -> call(St, {remove_doc, DocId});
remove_doc(#{mode := attached}, _) -> erlang:error(read_only).

doc_hash(#{mode := own, kv := Kv}, DocId) ->
    case read_term(Kv, dkey(DocId)) of
        #{hash := H} -> H;
        _ -> undefined
    end;
doc_hash(#{mode := attached}, _) -> undefined.

neighbors(#{graph := undefined}, _Ids, _Opts) -> [];
neighbors(#{graph := G}, Ids, Opts) -> bitcask_sag_bitcask_graph:neighbors(G, Ids, Opts).

put_edges(#{mode := own} = St, Edges) -> call(St, {put_edges, Edges});
put_edges(#{mode := attached}, _) -> erlang:error(read_only).

remove_edges(#{mode := own} = St, Edges) -> call(St, {remove_edges, Edges});
remove_edges(#{mode := attached}, _) -> erlang:error(read_only).

remove_node_edges(#{mode := own} = St, Id) -> call(St, {remove_node_edges, Id});
remove_node_edges(#{mode := attached}, _) -> erlang:error(read_only).

name_aliases(#{mode := own} = St, Terms) -> own_aliases(St, Terms);
name_aliases(#{mode := attached, title_aliases := F}, Terms) when is_function(F, 1) ->
    maps:from_list([{T, A} || T <- Terms, A <- [first_list(F(T))], A =/= undefined]);
name_aliases(#{mode := attached}, _Terms) -> #{}.

title_phrases(#{mode := own} = St, Phrases) -> own_title_phrases(St, Phrases);
title_phrases(#{mode := attached, title_phrase := F}, Phrases) when is_function(F, 1) -> [P || P <- Phrases, F(P) =:= true];
title_phrases(#{mode := attached}, _Phrases) -> [].

first_list([A | _]) -> A;
first_list(_) -> undefined.
