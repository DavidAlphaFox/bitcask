%% =========================================================================
%% bitcask 模块
%%
%%   bitcask 数据库的对外门面（facade）。统一架构后所有 API 通过单一引擎
%%   提供：open 时传入 {analyzer, ...} 选项即可启用全文索引模式，之后
%%   put 写入的数据自动生成 BM25 索引，search_text/search_phrase 直接
%%   在同一个 Ref 上调用。
%%
%%   Erlang 层只做三件事：
%%     1. 选项归一化（opt_value/2 处理 Opts > app env > undefined 的优先级）；
%%     2. 把 bitcask_cpp_nifs:cask_fold_* 返回的元组重新组装成历史外部接口里
%%        出现的 #bitcask_entry 记录，保持调用方的兼容性（遍历一律走 fold 家族
%%        与 stream/1；legacy 的状态化 iterator/3 NIF 已下线）；
%%     3. 把 fold/6、fold_keys/6 里历史遗留的 µs/ms 单位换算成 cask_cpp 期望
%%        的「秒」（cask_max_age/1）和「次数」（cask_max_put/1）。
%%
%%   open/2 返回 {Ref, EmbedderCtx}：Ref 是 cask_cpp 资源句柄，EmbedderCtx
%%   是 open 时配置的 embedder context（undefined | map()）。BEAM 持有 Ref 的
%%   强引用；GC 时由 cask_resource_dtor 析构。close/1 会立刻释放底层 Cask（不等 GC）。
%%
%%   KV 模式（默认）：put(Ref, Key, BinaryValue)，不支持 search_*。
%%   索引模式：open 时带 {analyzer, ngram|whitespace|jieba}，put 可传
%%     binary 或 #{text => binary(), meta => binary()}，支持 search_text/phrase。
%%
%% Copyright (c) 2010 Basho Technologies, Inc. — Apache License 2.0.
%% =========================================================================
-module(bitcask).

-export([open/1, open/2,
         close/1,
         close_write_file/1,
         get/2,
         get_with_ord/2,
         get_doc/2,
         put/3,
         update_doc/3,
         put_docs/2,
         delete/2,
         sync/1,
         list_keys/1,
         fold_keys/3, fold_keys/6,
         fold/3, fold/6,
         stream_fold/3, stream_fold/4,
         stream/1, next/1, stop/1, with_stream/2,
         merge/1, merge/2, merge/3,
         range/2, range/3, range_fold/5, prefix_succ/1,
         put_batch_atomic/2, put_batch_atomic/3,
         checkpoint/1,
         txn_commit/2, txn_commit/3, txn_commit/4,
         needs_merge/1,
         needs_merge/2,
         is_frozen/1,
         is_empty_estimate/1,
         status/1,
         index_errors/1,
         index_stale_dropped/1,
         set_thread_limits/2, thread_limits/0,
           search_text/2, search_text/3, search_text/4,
           search_phrase/2, search_phrase/3, search_phrase/4,
           search_bool/2, search_bool/3, search_bool/4,
           search_fields/2, search_fields/3, search_fields/4,
           search_fields_bm25f/3, search_fields_bm25f/4, search_fields_bm25f/5,
           search_fields_attributed/2, search_fields_attributed/3,
           search_fields_attributed/4,
           search_fields_highlight/2, search_fields_highlight/3,
           search_fields_highlight/4, search_fields_highlight/5,
           search_text_highlight/2, search_text_highlight/3, search_text_highlight/4,
           analyze/2, analyze/3, term_stats/2, term_stats/3,
           search_near/3, search_near/4, search_near/5,
           search_fuzzy/3, search_fuzzy/4, search_fuzzy/5,
           search_wildcard/2, search_wildcard/3, search_wildcard/4,
           search_vector/2, search_vector/3, search_vector/4, search_vector/5,
           vector_rank/3, vector_rank/4,
           search_hybrid/2, search_hybrid/3, search_hybrid/4, search_hybrid/5,
           embed/2,
           encode_meta/1, decode_meta/1]).

-include("bitcask.hrl").

%% 批量迭代的每批条数（NIF 上限 1024）。fold 一批 128：一次往返摊薄跨界成本，
%% 又不至于一批把 128 个 value 全堆进一个 term 才回调；range 一批 256（老值）。
-define(FOLD_BATCH, 128).
-define(RANGE_BATCH, 256).

%% cask_cpp NIF 能识别的选项白名单。Opts 里其它键会被静默丢弃
%% （legacy 时代就是这个语义，新代码沿用以免破坏现有调用方）。
-define(CASK_PASSTHROUGH_OPTS, [
    expiry_secs, max_file_size, max_read_handles,
    sync_strategy,
    tombstone_version,
    frag_merge_trigger, dead_bytes_merge_trigger,
    frag_threshold, dead_bytes_threshold,
    small_file_threshold, expiry_grace_time,
    max_merge_size,
    analyzer, dict_path, enable_stop_words,
    min_n, max_n, min_token_length, enable_stemming, synonym_file,
    auto_compact_dead_ratio, auto_checkpoint_min_docs,
    vector_dim, vector_metric, vector_quantized, vector_inmem_int8,
    vector_engine,
    hnsw_m, hnsw_ef_construction, hnsw_build_nav_int8,
    vector_rebase_min_docs, vector_ivf_nlist, vector_ivf_nprobe,
    vector_diskann_r, vector_diskann_l_build,
    keydir_cache_entries,
    segment_verify_crc
]).

%% =========================================================================
%% open / close
%% =========================================================================

%% 默认无选项打开（只读模式）。
open(Dirname) -> open(Dirname, []).

%% 在 Dirname 目录上开一个 Cask；返回的 Ref 是 cask_cpp 资源句柄。
%%
%%   Opts 关键项：
%%     read_write           — 写权限；竞争 bitcask.write.lock
%%     {expiry_secs, N}     — N 秒前的 entry 视作过期
%%     {max_file_size, N}   — 写满 N 字节切下一个 active data file
%%     {max_read_handles, N | unlimited} — read 句柄缓存上限；超额按近似 LRU
%%                            淘汰空闲只读句柄，控 fd / mmap 数（大库防撞 ulimit；P9）。
%%                            v3.1.0 语义变更：默认 0 = 按 RLIMIT_NOFILE 自动推导
%%                            （约软上限一半、下限 64；不再是「不限」）；atom
%%                            `unlimited` = 显式不限（旧默认行为，caller 自负 fd 预算）
%%     {sync_strategy, X}   — none（默认，靠 OS 刷盘）| o_sync（每条写 durable）
%%                            | {puts, N}（单写者组提交：每 N 次写 fsync 一次）
%%     {tombstone_version, V} — 1 或 2，控制墓碑编码（默认 2）
%%
%%   索引模式选项（传入即启用全文搜索）：
%%     {analyzer, Type}     — ngram | whitespace | jieba（必填）
%%     {dict_path, Path}    — jieba 分词词典目录（binary 或字符串；不给则用
%%                            priv/dict；open 与 merge/2,3 同一套缺省）
%%     {enable_stop_words, true} — 启用停用词过滤
%%     {synonym_file, Path} — 同义词词典文件路径（v3.0.0：open-time 不可变
%%                            配置，取代已删除的运行期 set_synonym_map/2；
%%                            查询时自动展开同义词。文件打不开 → 静默不展开）
%%     {auto_compact_dead_ratio, R} — v3.1.0：reducer 线程内自动 compaction 的
%%                            per-list 死占比阈值。0.0（默认）= 关（索引流水线零
%%                            开销）；R ∈ (0.0, 1.0] = 开，posting list 内存随
%%                            churn 有界，不再依赖 merge 才回收（S12-2）。仅索引
%%                            模式生效（须同时带 {analyzer, _}）
%%     {auto_checkpoint_min_docs, N} — v4.0.0：自上次 checkpoint 的文档增量 ≥ N
%%                            即异步落 keydir 快照 + search ckpt，崩溃恢复重放
%%                            窗口恒 ≤ N（分词重放是恢复主成本）。默认 65536；
%%                            0 = 关。仅索引模式生效
%%     {segment_verify_crc, B} — 6.6.0：开库时 BM25 段逐节 CRC 校验（默认 true；
%%                            6.6.0 起改分块定位读，不再把整段扫进工作集）。
%%                            false = 只验页脚 / 目录、信任盘上节内容，省掉开库
%%                            整读段目录的 I/O（大库冷启动用）。仅索引模式生效
%%
%%   向量模式选项：
%%     ⚠️ 向量拆分后，openai / anthropic、本地 llama 与 embedder 进程（ServerRef
%%        那一形）的实现都在 **bitcask_vector** 应用里——要用它们须把 bitcask_vector
%%        加进依赖；没加时 open 返回 {error, {provider_unavailable, Provider, Mod}}。
%%        {custom, Mod}（自己实现 bitcask_embedder 回调）不需要 bitcask_vector。
%%     {embedder, {Provider, Cfg}} — 推荐。Provider = openai | anthropic |
%%                            {custom, Mod}；Cfg 同 bitcask_embedder:new/2
%%                            （url/model/dim/vector_dim/max_input_bytes/
%%                            timeout_ms/...）。open 内部建 ctx，并自动把集合
%%                            维度设为 embedder 的 vector_dim（MRL 落库维度），
%%                            无需再写 {vector_dim,N}。配置后：put #{text=>...}
%%                            自动 embed；search_vector({text,_}) /
%%                            search_hybrid(.,auto,.) 自动 embed 查询；
%%                            bitcask:embed/2 直接编码。embedder 在场时
%%                            {vector_dim,N} 由 embedder 接管（用户值被忽略）。
%%     {embedder, ServerRef} — 一个 bitcask_embedder_server 进程（pid / 注册名 /
%%                            {global,_} / {via,_,_}）。行为与上面完全一致，
%%                            区别是 provider 状态归那个进程：**多个 cask 共用
%%                            一份**，生命周期跟着进程走（supervisor 关停时
%%                            terminate/2 释放）。
%%                            进程归 bitcask_vector：open 会先确保 bitcask_vector
%%                            应用已启动（env 里配的 embedder 挂在它下面），
%%                            起不来 → {error, {bitcask_vector_app_start_failed, _}}。
%%                            ⚠️ 本地模型（bitcask_embedder_llama）应当走这条。
%%                               {Provider,Cfg} 那条是每 open 一次装一份权重，
%%                               而 bitcask:close/1 **不会**释放 embedder。
%%     {vector_dim, N}      — 仅手动向量路径（不配 embedder）时需要：向量维度。
%%     {vector_metric, M}   — cosine | l2 | dot（默认 cosine）
%%     {vector_quantized, true} — 向量落盘 int8 量化（4× 磁盘，有损精度；P3b）。
%%                            创建即固定，重开须一致，否则 mode_mismatch。
%%     {vector_inmem_int8, true} — HNSW int8-only 内存模式（向量内存 −80%/~5×，
%%                            recall@10 约 −3%；仅 cosine/dot，l2 拒绝；P5b）。
%%                            与 vector_quantized 正交（盘/内存可分别开）。面向
%%                            内存受限/大规模；创建即固定，重开须一致。
%%     {vector_engine, E}   — v4.0.0：向量引擎。hnsw（默认，内存图，≤ 数 M
%%                            向量档）| ivfrq（IVF-RaBitQ 磁盘档，10M-100M 推荐，
%%                            要求 cosine/dot）| diskann（Vamana 图，实验性，
%%                            真实语料验证前不建议生产）。建库一次性选定并持久化
%%                            进 bitcask.meta；重开不符 → mode_mismatch；运行期
%%                            不可切换（离线工具 vec_engine_migrate 只改 meta，
%%                            首次 open 全量重建，可回滚）。
%%
%%   向量引擎调优选项（v4.0.0；0 = 各自动默认，一般无需设置）：
%%     {hnsw_m, N}                 — HNSW 图出度（0 = 库默认）
%%     {hnsw_ef_construction, N}   — HNSW 建图 ef（0 = 库默认）
%%     {hnsw_build_nav_int8, B}    — HNSW 混合精度建图导航（默认 true，插入
%%                                   +29%~75%、recall@10 零损失；false = 全 f32 回退闸）
%%     {vector_rebase_min_docs, N} — 向量 base rebase 窗口门（崩溃恢复重放上界，
%%                                   全引擎；默认 262144；0 = 关，仅链长门）
%%     {vector_ivf_nlist, N}       — ivfrq：簇数（0 = 自动 4·√N）
%%     {vector_ivf_nprobe, N}      — ivfrq：查询探簇数（0 = 自动；search_vector
%%                                   的 ef 参数非 0 时按 nprobe 解释）
%%     {vector_diskann_r, N}       — diskann：邻接容量（0 = 32）
%%     {vector_diskann_l_build, N} — diskann：建图 beam 宽（0 = max(64, 2R)；
%%                                   查询 beam 宽走 search_vector 的 ef 参数）
%%
%%   MRL：embedder Cfg 里 dim = 模型原生维度，vector_dim = 截断落库维度
%%   （≤ dim，缺省 = dim）；二者不一致时 embed 请求自动带 dimensions。
%%
%%   索引模式的 put 可接受 binary 或 #{text=>binary(), fields=>#{Name=>Text},
%%   vector=>binary(), meta=>binary()}（fields 是 map，非 map → badarg）。
%%   配 embedder 后 put #{text=>...} 自动 embed（显式 vector 跳过）。
%%   索引模式下调 search_text/search_phrase 进行 BM25 检索。
%%
%%   返回:
%%     {reference(), term()} — 成功：{CaskRef, EmbedderCtx}
%%     {error, Reason}      — 通常是 write_locked / enoent / mode_mismatch
-spec open(Dirname::string(), Opts::[_]) -> {reference(), term()} | {error, term()}.
open(Dirname, Opts) ->
    case ensure_app_started() of
        {error, _} = E -> E;
        ok             -> open_1(Dirname, Opts)
    end.

%% ⚠️ **不再吞掉 application:start 的失败。**
%%
%% 从前这里是一句 `catch application:start(bitcask)`，返回值直接丢掉。
%% （application:start 在未加载时自己会 load，所以前面也不需要单独的
%% application:load。）加了
%% 可选的 embedder child 之后那样做是危险的：application env 里配了嵌入模型
%% 但路径写错时，sup 起不来 → application 起不来 → 而 open 照常返回一个句柄。
%% 之后所有 put #{text=>...} 都不会有向量，症状要等到检索结果不对才浮现，那时
%% 候库已经写脏了。（向量拆分后 embedder child 挪到了 bitcask_vector_sup，同一条
%% 判断由 bitcask_embedder_proxy:init/1 的 ensure_all_started(bitcask_vector) 守着。）
%%
%% 这里守的是"bitcask_sup 因为别的原因没起来"——那种情况下 merge 调度器与事务
%% locker 是缺的，从前一样被吞掉。
ensure_app_started() ->
    case application:start(bitcask) of
        ok                              -> ok;
        {error, {already_started, _}}   -> ok;
        {error, Reason}                 -> {error, {bitcask_app_start_failed, Reason}}
    end.

open_1(Dirname, Opts) ->
    case resolve_embedder(Opts) of
        {error, _} = E -> E;
        {ok, EmbedderCtx, EmbVecDim} ->
            Base = case proplists:get_bool(read_write, Opts) of
                       true  -> [read_write];
                       false -> []
                   end,
            %% vector_dim 单独处理：配了 embedder → 由 embedder 推出（MRL 落库
            %% 维度，权威，覆盖用户显式值）；否则取用户显式 {vector_dim,N}（手动
            %% 向量路径）。
            PassNoVDim = ?CASK_PASSTHROUGH_OPTS -- [vector_dim],
            Extra0 = [{K, V} || K <- PassNoVDim,
                                (V = opt_value(K, Opts)) =/= undefined],
            VDim = case EmbVecDim of
                       undefined -> opt_value(vector_dim, Opts);
                       _         -> EmbVecDim
                   end,
            Extra1 = case VDim of
                         undefined -> Extra0;
                         _         -> [{vector_dim, VDim} | Extra0]
                     end,
            case normalize_text_opts(Extra1) of
                {error, _} = E0 -> E0;
                {ok, Extra} ->
                    case bitcask_cpp_nifs:cask_open(Dirname, Base ++ Extra) of
                        {ok, CaskRef}  -> {CaskRef, EmbedderCtx};
                        {error, _} = E -> E;
                        %% 某些故障（如 mode_mismatch）NIF 以裸 atom 返回——归一成
                        %% {error, Reason}，与 open 的契约一致，避免 caller case_clause。
                        Reason         -> {error, Reason}
                    end
            end
    end.

%% 解析 embedder 选项。两种形态，都从建好的 ctx 里推出 vector_dim（= MRL 落库
%% 维度）作为集合维度，免去外部先 new、再单独写 {vector_dim,N}：
%%
%%   {Provider, ConfigMap} — 内部调 bitcask_embedder:new 建 ctx，**本句柄独占**。
%%
%%   ServerRef             — 一个 bitcask_embedder_server 进程（pid / 注册名 /
%%                           {global,_} / {via,_,_}）。ctx 只是一层代理，真正的
%%                           provider 状态归那个进程。
%%                           ⚠️ 本地模型（llama）应该走这条：{Provider,Cfg} 是
%%                              每 open 一次装一份权重，而且 close/1 不会释放它。
%%
%% 无 embedder → {ok, undefined, undefined}。返回 {ok, Ctx, VectorDim} | {error,_}。
resolve_embedder(Opts) ->
    case proplists:get_value(embedder, Opts) of
        undefined ->
            {ok, undefined, undefined};
        {Provider, Cfg} when is_map(Cfg) ->
            new_embedder(Provider, Cfg);
        Ref when is_pid(Ref); is_atom(Ref) ->
            new_embedder({custom, bitcask_embedder_proxy}, #{server => Ref});
        {global, _} = Ref ->
            new_embedder({custom, bitcask_embedder_proxy}, #{server => Ref});
        {via, M, _} = Ref when is_atom(M) ->
            new_embedder({custom, bitcask_embedder_proxy}, #{server => Ref});
        _Other ->
            {error, {bad_embedder, expected_provider_config_tuple_or_server_ref}}
    end.

new_embedder(Provider, Cfg) ->
    case bitcask_embedder:new(Provider, Cfg) of
        {ok, Ctx}      -> {ok, Ctx, bitcask_embedder:vector_dim(Ctx)};
        {error, _} = E -> E
    end.

%% 分词相关选项的门面归一——open/2 与 merge/2,3 的临时 merge_only 打开**共用**
%% （下游反馈 2026-11-19 jieba-missing-dict：merge 漏了这一步，带 {analyzer, jieba}
%% 合并时 dict_path 为空，libbitcask 11.0.0 及以前直接 abort 进程）：
%%   1. dict_path 收 binary / 字符串（chardata，按 UTF-8 转 binary）；别的类型
%%      报 {error, {invalid_option, Msg}}——NIF 侧只认 binary，从前静默忽略，
%%      于是退到「没给」；
%%   2. jieba 且没给 dict_path ⇒ 补 priv/dict；
%%   3. synonym_file 字符串转 binary（原样保留既有语义）。
normalize_text_opts(Opts) ->
    case binarize_dict_path(Opts) of
        {error, _} = E -> E;
        {ok, O1}       -> {ok, maybe_binarize_synonym_file(maybe_default_dict_path(O1))}
    end.

binarize_dict_path(Opts) ->
    case proplists:get_value(dict_path, Opts) of
        undefined -> {ok, Opts};
        Bin when is_binary(Bin) -> {ok, Opts};
        Path when is_list(Path) ->
            case unicode:characters_to_binary(Path) of
                B when is_binary(B) ->
                    {ok, lists:keyreplace(dict_path, 1, Opts, {dict_path, B})};
                _ ->
                    {error, {invalid_option, <<"dict_path: not a valid UTF-8 string">>}}
            end;
        _Other ->
            {error, {invalid_option, <<"dict_path must be a binary or a string">>}}
    end.

%% analyzer=jieba 且未显式指定 dict_path 时，默认指向 priv/dict
%% （构建时由 CMake 把 cppjieba 词典拷到此处）。其它分词器或已显式
%% 给了 dict_path 时原样返回。
maybe_default_dict_path(Opts) ->
    case proplists:get_value(analyzer, Opts) of
        jieba ->
            case proplists:is_defined(dict_path, Opts) of
                true  -> Opts;
                false ->
                    case code:priv_dir(bitcask) of
                        {error, _} -> Opts;
                        Dir ->
                            %% NIF 侧 dict_path 走 enif_inspect_binary，必须是 binary。
                            Path = filename:join(Dir, "dict"),
                            [{dict_path, unicode:characters_to_binary(Path)} | Opts]
                    end
            end;
        _ -> Opts
    end.

%% v3.0.0：{synonym_file, Path} 是 open-time 同义词词典选项。NIF 侧走
%% enif_inspect_binary，路径必须是 binary——给个 string（iolist）就替调用方转一下。
maybe_binarize_synonym_file(Opts) ->
    case proplists:get_value(synonym_file, Opts) of
        Path when is_list(Path) ->
            lists:keyreplace(synonym_file, 1, Opts,
                             {synonym_file, list_to_binary(Path)});
        _ -> Opts
    end.

%% 选项查询的统一入口：显式 Opts > application env > undefined。
opt_value(Key, Opts) ->
    case proplists:get_value(Key, Opts) of
        undefined ->
            case application:get_env(bitcask, Key) of
                {ok, V} -> V;
                _       -> undefined
            end;
        V -> V
    end.

%% 从 handle tuple 提取原始 NIF reference。
ref({R, _Ctx}) -> R.

%% 关闭 Cask：刷盘、释放 write.lock、清空 keydir。Handle 之后不可再用。
close(Handle) ->
    bitcask_cpp_nifs:cask_close(ref(Handle)).

%% 把当前 active 数据文件的 hint trailer 写完整、释放 bitcask.write.lock，
%% 但 Ref 仍然可用：下一次 put/delete 会自动重新拿锁、新建 active file。
%% 这中间的窗口里别的进程可能抢占 writer 角色——这是 legacy 历史行为，
%% 调用方需要清楚后果。
close_write_file(Handle) ->
    bitcask_cpp_nifs:cask_close_write_file(ref(Handle)).

%% =========================================================================
%% 单 key 读写
%% =========================================================================

%% 读 Key。返回 {ok, Value} | not_found | {error, Reason}。
%% 过期或被墓碑覆盖的 entry 等同于 not_found。
get(Handle, Key) ->
    bitcask_cpp_nifs:cask_get(ref(Handle), Key).

%% 读 Key 并带回它当前记录的 LSN（libbitcask 8.0.0）。
%% 返回 {ok, Value, Ord} | not_found | {error, Reason}；Value 形态同 get/2。
%% Ord 只在 key 被写入时改变——merge 搬迁、重开、索引重建都原样保留——所以
%% 可以当版本号用：put_batch_atomic/2,3 / txn_commit 的 op 带 {ord, Ord} 前置
%% 条件，提交时若有人改过这个 key 就整批不写、返回 {error, {conflict, I}}。
%% 文档部分更新（libbitcask 11.2.0 / S61）：只改命名字段与 meta 的若干键，正文、向量、
%% 过期时刻原样保留。引擎内原子读-改-写（条件写回，被并发写打断就重读重试，至多 16 次），
%% 不必外部加锁。
%%
%%   Patch = #{fields => #{Name :: binary() => Text :: binary() | delete},
%%             meta   => #{Key :: binary() => Value | delete}}
%%   Value 同 encode_meta/1（integer / float / binary / boolean / undefined = null /
%%   [binary()] 字符串数组）；其它 atom → badarg（防止拼错的 delete 被写成 null）。
%%   两个键都可省；字段 / meta 键本来没有时 delete 忽略；新字段追加在原字段之后。
%%
%%   → {ok, Lsn}               新版本的 LSN（同 get_with_ord/2 的 Ord）
%%   | {error, not_found}      key 不存在 / 已删 / 已过期
%%   | {error, conflict}       16 次重试仍被并发写打断，调用方可再试
%%   | {error, {invalid_option, Msg}}  如字段名为空、字段值不是 UTF-8
%%   | {error, _}              只读句柄等
%% ⚠️ 不省盘：新版本仍是整条记录、整篇重建索引。绕过 bitcask_query:put，若改动了
%% 建过二级索引的 meta 字段，旧索引项由读校验挡掉、新值查不到（drop/create_index 修）。
-spec update_doc(term(), binary(), map()) ->
          {ok, non_neg_integer()} | {error, term()}.
update_doc(Handle, Key, Patch) when is_binary(Key), is_map(Patch) ->
    case bitcask_cpp_nifs:cask_update_doc(ref(Handle), Key, Patch) of
        {ok, _Lsn} = Ok -> Ok;
        Other           -> normalize_error(Other)
    end.

get_with_ord(Handle, Key) ->
    case bitcask_cpp_nifs:cask_get_ord(ref(Handle), Key) of
        {ok, _V, _O} = Ok -> Ok;
        not_found         -> not_found;
        Other             -> normalize_error(Other)
    end.

%% 读结构化文档并取回命名字段（libbitcask 6.8.0）。与 get/2 不同，这条是
%% 显式读文档入口；fields 是 #{FieldName => Value}，向量 / meta 缺省为
%% undefined。覆盖写仍是全量 fields 替换。
%%
%% 返回 {ok, #{text := binary(), meta := binary() | undefined,
%%             vector := binary() | undefined,
%%             fields := #{binary() => binary()}}}
%%      | not_found | {error, Reason}。
get_doc(Handle, Key) ->
    bitcask_cpp_nifs:cask_get_doc(ref(Handle), Key).

%% 写 Key。put(_, _, tombstone) 是历史接口，等价于 delete。
%%
%% 自动 embed：当 open 时配置了 {embedder, Ctx}，且 put 的 Value 是
%% #{text => Text}（有 text 无 vector），会自动调用 embedder 生成向量，
%% 然后以 #{text => Text, vector => Vec} 写入。显式提供 vector 时跳过。
put(Handle, Key, tombstone) ->
    bitcask_cpp_nifs:cask_delete(ref(Handle), Key);
put({Ref, Ctx}, Key, #{text := Text} = Doc) when is_binary(Text) ->
    case Ctx of
        undefined ->
            bitcask_cpp_nifs:cask_put(Ref, Key, Doc);
        _ when not is_map_key(vector, Doc) ->
            case bitcask_embedder:embed(Ctx, Text) of
                {ok, Vec} ->
                    bitcask_cpp_nifs:cask_put(Ref, Key, Doc#{vector => Vec});
                {error, _} = E ->
                    E
            end;
        _ ->
            bitcask_cpp_nifs:cask_put(Ref, Key, Doc)
    end;
put(Handle, Key, Value) ->
    bitcask_cpp_nifs:cask_put(ref(Handle), Key, Value).

%% 批量写文档：[{Key, Value}]，Value 与 put/3 相同（binary / #{text,...} /
%% tombstone）。与逐条 put/3 的唯一区别是**自动 embed 走一次 embed_batch**：
%% 所有"有 text 无 vector"的文档收成一批，一次 bitcask_embedder:embed_batch/2
%% （llama 后端一次 decode 喂多条、HTTP 档一个数组一次往返、池化时拆到各卡）——
%% 这是索引侧的吞吐杠杆（设计稿 §3.5，短文本实测 7×），此前公开 API 里没有
%% 任何入口用到它。
%%
%% 语义：
%%   * embed 失败（整批 {error, R}，或任一条 {error, R}）→ **一条都不写**，返回
%%     {error, {embed_failed, R}} / {error, {embed_failed, [{Key, R}, ...]}}。
%%   * embed 都成功后按列表顺序逐条 put；某条 put 失败 → 停下，返回
%%     {error, {Key, Reason}}。⚠️ **不原子**：前面已写入的保留（要原子用
%%     put_batch_atomic——libbitcask 6.6.2 起它也收 doc map，并同样做 embed）。
%%   * 无 embedder（open 时没配）或文档已带 vector / 不是 #{text := _} → 原样
%%     逐条 put，不碰 embedder。
%%   * 空列表 → ok。
put_docs(_Handle, []) ->
    ok;
put_docs(Handle, Docs) when is_list(Docs) ->
    Keys = [K || {K, _} <- Docs],
    case fill_vectors(Handle, Keys, [V || {_, V} <- Docs]) of
        {ok, Filled}   -> put_docs_seq(Handle, lists:zip(Keys, Filled));
        {error, _} = E -> E
    end.

%% 自动 embed 的批量版（put_docs / put_batch_atomic / txn_commit 共用）：
%% Values 里「#{text := binary()} 且没有 vector」的文档收成一批，一次
%% embed_batch 补上 vector；其余原样。按位置配对——同一个 key 在批里出现
%% 多次、文本不同时也各拿各的向量。Keys 与 Values 等长，只用于报错。
%%   无 embedder / 不需要 embed → {ok, Values}
%%   整批失败 → {error, {embed_failed, R}}
%%   有条目失败 → {error, {embed_failed, [{Key, R}]}}，一条都不补
fill_vectors({_Ref, undefined}, _Keys, Values) ->
    {ok, Values};
fill_vectors({_Ref, Ctx}, Keys, Values) ->
    Indexed = lists:zip(lists:seq(1, length(Values)), Values),
    Need = [{I, T} || {I, #{text := T} = D} <- Indexed,
                      is_binary(T), not is_map_key(vector, D)],
    case Need of
        [] -> {ok, Values};
        _ ->
            case bitcask_embedder:embed_batch(Ctx, [T || {_, T} <- Need]) of
                {error, R} ->
                    {error, {embed_failed, R}};
                {ok, Results} ->
                    Paired = lists:zip([I || {I, _} <- Need], Results),
                    case [{lists:nth(I, Keys), R} || {I, {error, R}} <- Paired] of
                        [] ->
                            Vecs = maps:from_list([{I, V} || {I, {ok, V}} <- Paired]),
                            {ok, [case Vecs of
                                      #{I := V} -> D#{vector => V};
                                      _         -> D
                                  end || {I, D} <- Indexed]};
                        Failed ->
                            {error, {embed_failed, Failed}}
                    end
            end
    end.

%% 批 ops 里 {put, K, DocMap} 的自动 embed：只动 doc map，顺序与形态不变。
fill_batch_vectors(Handle, Ops) ->
    Puts = [{K, V} || Op <- Ops, {put, K, V} <- [put_kv(Op)], is_map(V)],
    case Puts of
        [] -> {ok, Ops};
        _ ->
            case fill_vectors(Handle, [K || {K, _} <- Puts], [V || {_, V} <- Puts]) of
                {ok, Filled}   -> {ok, refill(Ops, Filled)};
                {error, _} = E -> E
            end
    end.

refill([{put, K, V} | Ops], [F | Fs]) when is_map(V) -> [{put, K, F} | refill(Ops, Fs)];
refill([{put, K, V, C} | Ops], [F | Fs]) when is_map(V) -> [{put, K, F, C} | refill(Ops, Fs)];
refill([Op | Ops], Fs)                               -> [Op | refill(Ops, Fs)];
refill([], [])                                       -> [].

%% 批里的写 op（带不带前置条件都算）→ {put, K, V}；别的形态 → none。
put_kv({put, K, V})     -> {put, K, V};
put_kv({put, K, V, _C}) -> {put, K, V};
put_kv(_)               -> none.

%% 逐条 put；到这里的 #{text} 文档要么已带 vector、要么没有 embedder，put/3
%% 都不会再去 embed。
put_docs_seq(_Handle, []) ->
    ok;
put_docs_seq(Handle, [{K, V} | Rest]) ->
    case put(Handle, K, V) of
        ok             -> put_docs_seq(Handle, Rest);
        {error, R}     -> {error, {K, R}};
        Other          -> {error, {K, Other}}
    end.

%% 软删除：写一个墓碑 entry。空间在下一次 merge 时回收。
delete(Handle, Key) ->
    bitcask_cpp_nifs:cask_delete(ref(Handle), Key).

%% 手动 checkpoint（libbitcask Cask::checkpoint）：先等本调用之前的写入全部应用进索引，再把
%% keydir 快照与检索 checkpoint 落盘，把崩溃恢复的重放窗口收到「自本次调用以来」。检索库的
%% building 段随之封口：删除 / 覆盖让 term_stats 的 N / df 暂时高估的，building 段里的这一刻归正。
%% 大库可能要秒级；两段等待各 30 s 上界，超时 {error, _}。只读 / merge_only 句柄 → {error, read_only}。
checkpoint(Handle) ->
    bitcask_cpp_nifs:cask_checkpoint(ref(Handle)).

%% fsync 当前 active data file（hintfile 不强制 fsync——hint 丢了
%% 可以从 data file 重建）。{sync_strategy, o_sync} 模式下 put 已经
%% O_SYNC 写入，sync 退化为 no-op。
sync(Handle) ->
    bitcask_cpp_nifs:cask_sync(ref(Handle)).

%% =========================================================================
%% 折叠 / 列举
%%
%% 这一族函数全部建立在 cask_fold_* 迭代器之上：
%%   cask_fold_start           — 开始迭代（拿快照）
%%   cask_fold_next_batch      — 批量取 [{K, V}]（fold/3、list_keys、stream_fold）
%%   cask_fold_next_keys_batch — 批量取 [{K, FileId, Offset, Sz, Tstamp, IsTomb}]，
%%                               不拷 value（fold_keys/3,6）
%%   cask_fold_next_full       — 单条 {K, V, FileId, Offset, Sz, Tstamp, IsTomb}（fold/6）
%%   cask_fold_release         — 释放迭代器
%% 批量入口每次 NIF 往返带回 ?FOLD_BATCH 条——逐条 next 在百万 key 上是
%% 百万次跨界往返 + dirty 线程切换。
%%
%% 迭代是基于 keydir 的快照，不会看见迭代开始之后的写入；底层用 epoch
%% 实现，参见 cpp/src/keydir/keydir.cpp。
%% =========================================================================

%% 列出全部活跃 key，顺序未定义。墓碑被过滤。只要 key，走不拷 value 的批。
list_keys(Handle) ->
    cask_fold_keys_collect(ref(Handle), fun(#bitcask_entry{key = K}, Acc) -> [K | Acc] end, []).

%% fold_keys/3：回调签名 fun(#bitcask_entry{}, Acc) -> Acc'
fold_keys(Handle, Fun, Acc0) ->
    cask_fold_keys_collect(ref(Handle), Fun, Acc0).

%% fold_keys/6：兼容 legacy 6 参版本。
%%   MaxAge          — 微秒；负数表示无上限
%%   MaxPut          — 这次 fold 期间允许的写入次数上限；超了则拒绝
%%   SeeTombstonesP  — true 时墓碑以 {tombstone, BCEntry} 的形式上交回调
fold_keys(Handle, Fun, Acc0, MaxAge, MaxPut, SeeTombstonesP) ->
    cask_fold_keys6_collect(ref(Handle), Fun, Acc0,
                            cask_max_age(MaxAge), cask_max_put(MaxPut),
                            SeeTombstonesP).

%% fold/3：回调签名 fun(K, V, Acc) -> Acc'。与 stream_fold/3 同一条批量路径。
fold(Handle, Fun, Acc0) ->
    stream_fold(Handle, Fun, Acc0, ?FOLD_BATCH).

%% fold/6：MaxAge / MaxPut 含义同 fold_keys/6；SeeTombstones=true 时墓碑
%% 以 {tombstone, K} 的 key 形态上交，V 是墓碑值（通常是空 binary）。
fold(Handle, Fun, Acc0, MaxAge, MaxPut, SeeTombstonesP) ->
    cask_fold6_collect(ref(Handle), Fun, Acc0,
                       cask_max_age(MaxAge), cask_max_put(MaxPut),
                       SeeTombstonesP).

%% =========================================================================
%% 流式迭代（替代旧的 iterator/3 + iterator_next/1 + iterator_release/1）
%%
%%   stream(Ref)         开一个 producer 进程，返回 StreamRef
%%   next(StreamRef)     拉一条；{ok, K, V} | done | {error, _}
%%   stop(StreamRef)     显式结束；幂等
%%   with_stream(Ref, F) 作用域包装，自动 stop
%%
%% 同 Ref 上可以同时开多个 stream（每个 producer 持独立 IterRef）。
%% Producer 在消费者崩溃时通过 monitor 自动清理 cask_fold_release。
%% 实现细节见 bitcask_stream 模块。
%% =========================================================================

stream(Handle) -> bitcask_stream:stream(ref(Handle)).

next(S) -> bitcask_stream:next(S).

stop(S) -> bitcask_stream:stop(S).

with_stream(Handle, Fun) -> bitcask_stream:with_stream(ref(Handle), Fun).

%% =========================================================================
%% v5.1.0：有序 range 查询（OKI 索引）
%%
%% 按 key 字典序遍历 [Lo, Hi)。代价 O(range)，不是 O(全表) 过滤——上游实测
%% （10 万 key、选择性 1/256）8.0ms → 0.53ms。
%%
%% 一致性：**快照**（libbitcask 13.1.0 起，与 fold 相同）——key 集合与值都是
%% range / range_fold 开始那一刻的版本，迭代期间的并发写（含删除）不可见；例外是
%% merge 把某个 key 的快照版本合并掉了（之后又改写过），这一个 key 交出当前值。
%% 12.x 及更早是 per-key 弱一致（被删的跳过、被改的交新值）。
%%
%% Lo 含、Hi 不含；两端都可以传 undefined 表示无界。
%%
%% Opts:
%%   {prefetch, N}          N>1 时一次归并 N 个 key 并发取值。只改取值时机，
%%                          输出序与内容不变。大窗口 + 冷值形态收益明显，
%%                          小窗口反而可能被线程创建成本吃掉，故默认关。
%%   {prefetch_threads, N}  0（默认）= min(在线核数, 4)。
%%   {want_meta, true}      Value 改为 #{text => Bin, meta => Bin | undefined}
%%                          （与 get 的索引模式同形；meta 与 text 同一次读）。
%%   {filter, F}            meta filter（形态同 search_text/4），在 C++ 侧逐条
%%                          求值，不通过的条目不交出；无 meta 的不通过。
%%   {batch, N}             每次 NIF 往返最多取 N 条（1..1024，默认 256）。只想要
%%                          开头几条、随后从 Fun 里 throw 出来的调用方用小批，
%%                          免得一次多读几百条；结果不变。
%%
%% OKI 不可用时按成因分两个码（6.1.0）——补救方式不同：
%%   {error, no_index}             索引在本句柄上**本就不建**（只读 / merge_only
%%                                 打开一个从未建过 OKI 的目录）。读写方式重开即
%%                                 自动建，或回落到 fold + 前缀过滤。
%%   {error, index_rebuild_failed} 可写 open 时**试建而败**（IO/环境问题，见 log）。
%%                                 ⚠️ 库里**有数据**，只是索引没建起来——别当成
%%                                 空库。修完环境重开重试。
%% 两种情况下 get/put/fold 全部照常，只有 range 不可用（OKI 只是派生缓存）。
%% =========================================================================

%% 收集 [Lo, Hi) 的全部 {Key, Value}，按 key 字典序。
range(Handle, {Lo, Hi}) -> range(Handle, {Lo, Hi}, []).

%% 前缀扫描的上界：字典序后继——去尾部连续 0xFF、末字节 +1；空 / 全 0xFF →
%% undefined（无上界）。range(H, {P, prefix_succ(P)}) = 以 P 开头的全部 key。
%% 例：<<"ab">> → <<"ac">>，<<"a",255>> → <<"b">>。bitcask_txn 与 graphdb 共用
%% 这一份（以前各有一份，graphdb 那份走 list 往返）。
-spec prefix_succ(binary()) -> binary() | undefined.
prefix_succ(<<>>) -> undefined;
prefix_succ(Bin) when is_binary(Bin) ->
    case binary:last(Bin) of
        16#FF -> prefix_succ(binary_part(Bin, 0, byte_size(Bin) - 1));
        B     -> <<(binary_part(Bin, 0, byte_size(Bin) - 1))/binary, (B + 1)>>
    end.

range(Handle, {Lo, Hi}, Opts) ->
    Fun = fun(K, V, _T, _O, Acc) -> [{K, V} | Acc] end,
    case range_fold(Handle, {Lo, Hi}, Opts, Fun, []) of
        {error, _} = E -> E;
        Acc            -> lists:reverse(Acc)
    end.

%% 流式版本：Fun 是 fun(Key, Value, Tstamp, Ord, Acc) -> Acc'。
%% 迭代器一定会被释放（after 兜底），NIF 错误原样返回、不抛异常——与
%% with_fold_iter 的契约一致。
range_fold(Handle, {Lo, Hi}, Opts, Fun, Acc0) ->
    RangeOpts = range_opts(Lo, Hi, Opts),
    Batch = range_batch(Opts),
    case bitcask_cpp_nifs:cask_range_start(ref(Handle), RangeOpts) of
        {ok, IterRef} ->
            try range_loop(IterRef, Fun, Acc0, Batch)
            after bitcask_cpp_nifs:cask_range_release(IterRef)
            end;
        Other -> normalize_error(Other)
    end.

%% NIF 的错误形态不统一：`fault_to_term` 对若干故障（`no_index`、`closed`、
%% `mode_mismatch`、`not_found`、`already_exists`）返回**裸 atom**，这是 legacy
%% 契约，改它会波及现有匹配点。门面这一层统一归一成 `{error, Reason}`——
%% `open_1` 早就这么做了（那里的注释同源）。
%%
%% 踩过：`range` 在「只读打开一个从未写过的目录」上会拿到裸 `no_index`
%%（那种目录没有 OKI），漏了这层归一就是 case_clause 崩在门面里。
normalize_error({error, _} = E) -> E;
normalize_error(Reason)         -> {error, Reason}.

%% undefined 边界不进 proplist —— NIF 侧「键不存在」即无界，和空 binary
%% 等价，但显式不传更省一次 binary 检查。
range_opts(Lo, Hi, Opts) ->
    Bounds = [{lo, Lo} || is_binary(Lo)] ++ [{hi, Hi} || is_binary(Hi)],
    Tuning = [{K, V} || K <- [prefetch, prefetch_threads, want_meta, filter],
                        (V = proplists:get_value(K, Opts)) =/= undefined],
    Bounds ++ Tuning.

%% 批量拉 —— 每次 NIF 往返最多带回 ?RANGE_BATCH 条，长范围下比逐条 next 少两个
%% 数量级的往返。**批未满即到尾**（NIF 契约：C++ 侧只在 next() 没值时提前
%% break），所以短批之后不必再打一次拿 done——graphdb 的小度数邻居 range
%% 正是"一批 + 一次白打的 done"，那一次是 dirty 调度器上的往返。
range_batch(Opts) ->
    case proplists:get_value(batch, Opts, ?RANGE_BATCH) of
        %% NIF 一批最多 1024 条（再大会被它夹小，「批未满即到尾」就判错了）。
        N when is_integer(N), N >= 1, N =< 1024 -> N;
        Bad -> erlang:error(badarg, [{batch, Bad}])
    end.

range_loop(IterRef, Fun, Acc, Batch) ->
    case bitcask_cpp_nifs:cask_range_next_batch(IterRef, Batch) of
        done -> Acc;
        {ok, Entries} ->
            {Acc1, N} = lists:foldl(fun({K, V, T, O}, {A, C}) ->
                                            {Fun(K, V, T, O, A), C + 1};
                                       ({K, V, T, O, M}, {A, C}) ->  % want_meta
                                            {Fun(K, #{text => V, meta => M}, T, O, A),
                                             C + 1}
                                    end, {Acc, 0}, Entries),
            case N < Batch of
                true  -> Acc1;
                false -> range_loop(IterRef, Fun, Acc1, Batch)
            end;
        Other -> normalize_error(Other)
    end.

%% =========================================================================
%% v5.1.0：跨崩溃原子批 / 多键事务
%%
%% Ops :: [{put, Key, Value} | {remove, Key}]，Key 是 binary；Value 是 binary，
%% 或 doc map（与 put/3 同形：text / meta / vector / fields，libbitcask 6.6.2
%% kPutDoc）——文档与它的二级索引项可以同批落盘。配了 embedder 时，doc map
%% 的自动 embed 与 put_docs/2 相同（一次 embed_batch；失败则整批不写）。
%%
%% 崩溃/掉电后**整批要么全生效要么全不生效**——盘上批头声明区间，恢复时
%% 区间不完整即整批截断。原子性与持久性正交：没 fsync 就掉电仍可能整批
%% 丢失，但绝不半批。
%%
%% ⚠️ **首次调用把目录 bitcask.meta 懒升级为 v6**，此后不能被早于 5.1.0 的
%% 读端打开。从不调这两个入口的目录停留在 v5，与旧读端双向互开。
%%
%% 自 libbitcask 12.0.1 起，整批对并发读者原子发布：读者要么看到整批，
%% 要么一行都看不到。这仍不是快照隔离：整批提交之间可能交错，不带条件的
%% 键集重叠提交仍是后写覆盖。
%%
%% 前置条件（libbitcask 8.0.0，乐观并发）——op 可以多带一个 Cond：
%%   {put, Key, Value, Cond} | {remove, Key, Cond} | {check, Key, Cond}
%%   Cond :: absent          —— 期望 key 不存在（从未写过 / 已删 / 已过期）
%%         | {ord, N}        —— 期望 key 当前 LSN = N（N 来自 get_with_ord/2）
%% check 只校验不写。全部条件在引擎写锁内、任何字节落盘前对照**批开始前**
%% 的状态判断（批内同 key 多次也一样）；任一不成立 → 整批零副作用，返回
%% {error, {conflict, OpIndex}}（OpIndex 从 1 起，是 Ops 里的位置），调用方
%% 重读重试即可。不带条件的 op 行为不变：键集重叠的并发提交仍是后写覆盖。
%% =========================================================================

%% 裸原子批：允许批内同 key 多次（依序 apply = 批内 LWW），空批是 no-op。
put_batch_atomic(Handle, Ops0) ->
    with_vectors(Handle, Ops0, fun(Ops) ->
        case bitcask_cpp_nifs:cask_put_batch_atomic(ref(Handle), Ops) of
            ok    -> ok;
            Other -> normalize_error(Other)   % 裸 atom 故障归一，同 range_fold
        end
    end).

%% 同 /2，Opts：
%%   return_ords —— 成功时返回 {ok, [Ord]}：每个 op 落盘记录的 LSN（与 Ops
%%                  等长，check op 为 0），可直接当下一轮 {ord, N} 条件，不必
%%                  重读。不带这个选项时成功返回 ok。
put_batch_atomic(Handle, Ops0, Opts) when is_list(Opts) ->
    with_vectors(Handle, Ops0, fun(Ops) ->
        case bitcask_cpp_nifs:cask_put_batch_atomic(ref(Handle), Ops, Opts) of
            ok             -> ok;
            {ok, _} = Ok   -> Ok;
            Other          -> normalize_error(Other)
        end
    end).

with_vectors(Handle, Ops0, Fun) ->
    case is_proper_list(Ops0) of
        true ->
            case fill_batch_vectors(Handle, Ops0) of
                {ok, Ops}      -> Fun(Ops);
                {error, _} = E -> E
            end;
        false ->
            Fun(Ops0)             % 不是真列表：原样交给 NIF 报 badarg
    end.

is_proper_list([_ | T]) -> is_proper_list(T);
is_proper_list([])      -> true;
is_proper_list(_)       -> false.

%% 事务提交：比 put_batch_atomic 多一层校验——批非空、key 非空、key 互不
%% 重复、不占用 "_txn:" 保留前缀。违反任一条返回
%% {error, {invalid_option, Msg}} 且**零副作用**。
txn_commit(Handle, Ops) -> txn_commit(Handle, Ops, sync_on_commit).

%% Sync :: sync_on_commit（默认，提交点显式 fsync，防掉电）
%%       | no_sync（依赖 {sync_strategy, ...}，只防进程崩溃）
txn_commit(Handle, Ops0, Sync) when Sync =:= sync_on_commit;
                                    Sync =:= no_sync ->
    with_vectors(Handle, Ops0, fun(Ops) ->
        case bitcask_cpp_nifs:cask_txn_commit(ref(Handle), Ops, Sync) of
            ok    -> ok;
            Other -> normalize_error(Other)
        end
    end).

%% 同 /3，执行期间 pin 住提交令牌（bitcask_cpp_nifs:txn_commit_token/2）。
%% bitcask_txn 的 locker 靠令牌的析构通知判断"这批不会再动盘"再放锁；一般
%% 应用用不上。
txn_commit(Handle, Ops0, Sync, Token)
  when Sync =:= sync_on_commit; Sync =:= no_sync ->
    with_vectors(Handle, Ops0, fun(Ops) ->
        case bitcask_cpp_nifs:cask_txn_commit(ref(Handle), Ops, Sync, Token) of
            ok    -> ok;
            Other -> normalize_error(Other)
        end
    end).

%% =========================================================================
%% 目录级 merge
%%
%% bitcask:merge/N 在 Dirname 上临时打开一个 read_write Cask，跑一次合并
%% 然后关闭。关键参数 {merge_only, true}：让合并器去拿 bitcask.merge.lock
%% 而不是 bitcask.write.lock，于是「正在写」的 writer 不会被合并阻塞。
%% 但如果有别的 merger 已经持有 merge.lock，会返回
%%   {error, {merge_locked, Reason, Dirname}}.
%%
%% 注：如果调用方手里已经有一个 writer Ref，绕开这个临时 open 更高效——
%% 直接调底层 NIF：
%%
%%     {true, {Files, _}} = bitcask:needs_merge(R),
%%     bitcask_cpp_nifs:cask_merge(R, Files).
%% =========================================================================

merge(Dirname) -> merge(Dirname, []).

%% merge/2：扫描整个目录，由 cask 自己根据阈值挑要合并的文件。
merge(Dirname, Opts) ->
    cask_merge_dir(Dirname, Opts, all).

%% merge/3：调用方给定要合并的文件列表（绝对路径）。
%% Files 也支持 legacy 形态 {Files, Expired} 二元组——expired 部分忽略。
merge(Dirname, Opts, FilesToMerge) ->
    cask_merge_dir(Dirname, Opts, FilesToMerge).

cask_merge_dir(Dirname, Opts, FilesArg) ->
    case cask_open_opts(Opts) of
        {error, _} = E -> E;
        {ok, OpenOpts0} -> cask_merge_dir_1(Dirname, [merge_only | OpenOpts0], FilesArg)
    end.

cask_merge_dir_1(Dirname, OpenOpts, FilesArg) ->
    case bitcask_cpp_nifs:cask_open(Dirname, OpenOpts) of
        {ok, R} ->
            try cask_merge_run(R, FilesArg)
            after bitcask_cpp_nifs:cask_close(R)
            end;
        {error, write_locked} ->
            %% 这条路径目前用 write_locked 作为「拿不到 merge.lock」的
            %% 信号——legacy 沿用的 atom 名，没改是为了不破坏现有匹配。
            {error, {merge_locked,
                     "another merger is already running on this dir",
                     Dirname}};
        Other ->
            normalize_error(Other)    % 裸 atom（mode_mismatch 等）也归一
    end.

%% all：让 cask_needs_merge 决定该并哪些文件
%% {Files, _Expired}：legacy 形态二元组，第二个元素被丢弃
%% [Files]：调用方指定的文件名列表
cask_merge_run(R, all) ->
    case bitcask_cpp_nifs:cask_needs_merge(R) of
        false                   -> ok;
        {true, Files, _Expired} -> cask_merge_call(R, Files)
    end;
cask_merge_run(R, {Files, _Expired}) when is_list(Files) ->
    cask_merge_call(R, Files);
cask_merge_run(R, Files) when is_list(Files) ->
    cask_merge_call(R, Files).

%% 空列表早退；非空才进 NIF。
cask_merge_call(_R, []) -> ok;
cask_merge_call(R, Files) ->
    case bitcask_cpp_nifs:cask_merge(R, Files) of
        {ok, _Stats} -> ok;
        Other        -> normalize_error(Other)
    end.

%% 给「临时 merge open」用的选项构造：强制 read_write，再带上调用方给的
%% 阈值（frag_threshold 之类，用来决定要并什么）。分词选项与 open/2 走同一个
%% normalize_text_opts/1（缺省词典目录、路径转 binary）——合并要与建库时分词
%% 一致，调用方带 {analyzer, jieba} 不必再自己补 dict_path。
cask_open_opts(Opts) ->
    Extra = [{K, V} || K <- ?CASK_PASSTHROUGH_OPTS,
                       (V = opt_value(K, Opts)) =/= undefined],
    case normalize_text_opts(Extra) of
        {error, _} = E -> E;
        {ok, Extra1}   -> {ok, [read_write | Extra1]}
    end.

%% =========================================================================
%% 杂项查询
%% =========================================================================

needs_merge(Handle) -> needs_merge(Handle, []).

%% Opts 在新接口里没有任何作用——保留参数仅为兼容旧调用点。返回值跟
%% legacy 一样保留 {true, {Files, Expired}} 的二元组，方便 needs_merge 的
%% 结果直接喂给 merge/3。
needs_merge(Handle, _Opts) ->
    case bitcask_cpp_nifs:cask_needs_merge(ref(Handle)) of
        false                  -> false;
        {true, Files, Expired} -> {true, {Files, Expired}}
    end.

%% keydir 是否处于 frozen 状态（fold 在跑）。
is_frozen(Handle) ->
    bitcask_cpp_nifs:cask_is_frozen(ref(Handle)).

%% O(1) 估算：keydir 是否为空。打开过空目录之后会返回 true；写过任何 key
%% 之后立刻 false（即使 key 又被删，估算仍认为非空——这是可以接受的近似）。
is_empty_estimate(Handle) ->
    bitcask_cpp_nifs:cask_is_empty(ref(Handle)).

%% 返回 {KeyCount, FilesInfo}，跟 legacy 形状一致。底层 NIF 还会返回
%% KBytes、Epoch、IndexErrors 和 IndexStaleDropped，这几个值 facade 层不外露——
%% 历史接口就只有 2 元组。诊断项另由 index_errors/1、index_stale_dropped/1 透出。
status(Handle) ->
    {KCount, _KBytes, _Epoch, Files, _IndexErrors, _IndexStaleDropped} =
        bitcask_cpp_nifs:cask_status(ref(Handle)),
    {KCount, Files}.

%% v1.1.0：异步索引 worker 吞异常计数器。非零 = 索引可能漂移、搜索结果可能陈旧。
index_errors(Handle) ->
    {_KCount, _KBytes, _Epoch, _Files, IndexErrors, _IndexStaleDropped} =
        bitcask_cpp_nifs:cask_status(ref(Handle)),
    IndexErrors.

%% v7.0.3：key + LSN 裁决丢弃的过期索引任务数。正常并发覆盖写下非零是预期；
%% 若伴随 index_errors 增长，才说明索引应用路径出现实际错误。
index_stale_dropped(Handle) ->
    {_KCount, _KBytes, _Epoch, _Files, _IndexErrors, IndexStaleDropped} =
        bitcask_cpp_nifs:cask_status(ref(Handle)),
    IndexStaleDropped.

%% libbitcask 6.6.0：进程级线程数上限（整个 VM 所有 cask 共享两处池）。
%%   IndexWorkers — 索引池 map worker 数（首个索引模式库 open 时建池）
%%   SearchSlots  — 批量查询 task_arena 槽数；非 0 时顺带把本库经 TBB 跑的
%%                  并行段封到 SearchSlots - 1 条 worker
%% 0 = 缺省 max(hardware_concurrency, 2)，即旧行为。⚠️ hardware_concurrency 在
%% 容器 / 亲和性受限的机器上可能报宿主机核数——这种环境请显式设置。
%%
%% 「首个索引模式库 open 定终身」：须在那之前调（或用 application env
%% `{thread_limits, {IW, SS}}`，bitcask_app 启动时自动应用）；之后再调且值不同
%% → {error, {thread_limits_frozen, {生效IW, 生效SS}}}，值相同 → ok。
-spec set_thread_limits(non_neg_integer(), non_neg_integer()) ->
    ok | {error, {thread_limits_frozen, {non_neg_integer(), non_neg_integer()}}}.
set_thread_limits(IndexWorkers, SearchSlots) ->
    bitcask_cpp_nifs:set_thread_limits(IndexWorkers, SearchSlots).

%% 当前登记值 {IndexWorkers, SearchSlots}（原样，0 = 缺省未解析）。
-spec thread_limits() -> {non_neg_integer(), non_neg_integer()}.
thread_limits() ->
    bitcask_cpp_nifs:thread_limits().

%% =========================================================================
%% 内部：cask 迭代器收集器 + 单位换算
%% =========================================================================

%% 通用「打开迭代器 → 循环收集 → 兜底释放」骨架：全部 fold 变体都从这里
%% 走。Loop 是 fun(IterRef) -> Acc' | {error, _}。
%% ⚠️ 启动失败不只有 {error, _}：NIF 对 out_of_date（另一个 fold 在跑且
%% pending 表比 MaxAge/MaxPut 允许的旧）、closed、mode_mismatch 返回的是
%% **裸 atom**——以前每个收集器各自只匹配 {ok,_}/{error,_}，撞上就
%% case_clause。app 默认 max_fold_puts = 0 恰好是最容易撞上 out_of_date 的
%% 配置。统一归一成 {error, Reason} 返回给调用方，不抛异常。
with_fold_iter(Ref, MaxAge, MaxPut, SeeTombstonesP, Loop) ->
    case bitcask_cpp_nifs:cask_fold_start(Ref, MaxAge, MaxPut, SeeTombstonesP) of
        {ok, IterRef} ->
            try Loop(IterRef)
            after bitcask_cpp_nifs:cask_fold_release(IterRef)
            end;
        Other ->
            normalize_error(Other)
    end.

%% fold_keys/3、list_keys/1 用：see_tombstones=false，墓碑在 NIF 那边就过滤
%% 掉了。走只要 key 的批（value 不跨界拷贝）。
cask_fold_keys_collect(Ref, Fun, Acc0) ->
    cask_fold_keys6_collect(Ref, Fun, Acc0, -1, -1, false).

%% fold_keys/6：把 see_tombstones 标志传给 NIF，遍历时 NIF 也会把墓碑送上来。
%% 每条记录组装一个 #bitcask_entry，file_id / offset / total_sz / tstamp 全部
%% 是真实值。SeeTombstonesP=true 时墓碑包成 {tombstone, BCEntry} 给回调；
%% false 时 NIF 已过滤，IsTomb 恒 false，留空兜底。
cask_fold_keys6_collect(Ref, Fun, Acc0, MaxAge, MaxPut, SeeTombstonesP) ->
    with_fold_iter(Ref, MaxAge, MaxPut, SeeTombstonesP,
                   fun(IterRef) ->
                           cask_fold_keys6_loop(IterRef, Fun, Acc0, SeeTombstonesP)
                   end).

cask_fold_keys6_loop(IterRef, Fun, Acc, SeeTombstonesP) ->
    case bitcask_cpp_nifs:cask_fold_next_keys_batch(IterRef, ?FOLD_BATCH) of
        done -> Acc;
        {ok, Items} ->
            Acc2 = lists:foldl(
                     fun({K, FileId, Offset, TotalSz, Tstamp, IsTomb}, A) ->
                             E = #bitcask_entry{key = K, file_id = FileId,
                                                total_sz = TotalSz, offset = Offset,
                                                tstamp = Tstamp},
                             case IsTomb of
                                 true when SeeTombstonesP -> Fun({tombstone, E}, A);
                                 true                     -> A;
                                 false                    -> Fun(E, A)
                             end
                     end, Acc, Items),
            cask_fold_keys6_loop(IterRef, Fun, Acc2, SeeTombstonesP);
        Other -> normalize_error(Other)
    end.

%% fold/6 的回调形态有点特殊：
%%   普通 entry：Fun(K, V, Acc)
%%   墓碑（仅当 SeeTombstones=true）：Fun({tombstone, K}, V, Acc)
%% 这是 legacy 留下来的契约，不要改——下游可能在模式匹配 {tombstone, _}。
cask_fold6_collect(Ref, Fun, Acc0, MaxAge, MaxPut, SeeTombstonesP) ->
    with_fold_iter(Ref, MaxAge, MaxPut, SeeTombstonesP,
                   fun(IterRef) ->
                           cask_fold6_loop(IterRef, Fun, Acc0, SeeTombstonesP)
                   end).

cask_fold6_loop(IterRef, Fun, Acc, SeeTombstonesP) ->
    case bitcask_cpp_nifs:cask_fold_next_full(IterRef) of
        done -> Acc;
        {ok, K, V, _Fid, _Off, _Sz, _Ts, IsTomb} ->
            Acc2 = case IsTomb of
                       true when SeeTombstonesP -> Fun({tombstone, K}, V, Acc);
                       true                     -> Acc;
                       false                    -> Fun(K, V, Acc)
                   end,
            cask_fold6_loop(IterRef, Fun, Acc2, SeeTombstonesP);
        Other -> normalize_error(Other)
    end.

%% stream_fold/3,4 — 批量迭代版 fold，每批 N 条减少 NIF 调用开销。
%% 默认批量大小 = ?FOLD_BATCH。回调签名 fun(K, V, Acc) -> Acc'。fold/3 就是它。
stream_fold(Handle, Fun, Acc0) ->
    stream_fold(Handle, Fun, Acc0, ?FOLD_BATCH).

stream_fold(Handle, Fun, Acc0, BatchSize) when is_integer(BatchSize), BatchSize > 0 ->
    with_fold_iter(ref(Handle), -1, -1, false,
                   fun(IterRef) -> stream_fold_loop(IterRef, Fun, Acc0, BatchSize) end).

stream_fold_loop(IterRef, Fun, Acc, BatchSize) ->
    case bitcask_cpp_nifs:cask_fold_next_batch(IterRef, BatchSize) of
        done -> Acc;
        {ok, Pairs} ->
            Acc2 = lists:foldl(fun({K, V}, A) -> Fun(K, V, A) end, Acc, Pairs),
            stream_fold_loop(IterRef, Fun, Acc2, BatchSize);
        Other -> normalize_error(Other)
    end.

%% 单位换算：legacy fold/6 接收的 MaxAge 是「微秒」（来自 bitcask.app.src
%% 里 max_fold_age 配置项乘以 1000 之后的结果），cask 迭代器要的是「秒」，
%% -1 表示不限。MaxPut 没有单位变化，只把 undefined / 负数归一到 -1。
cask_max_age(undefined) -> -1;
cask_max_age(N) when is_integer(N), N < 0 -> -1;
cask_max_age(N) when is_integer(N) -> N div 1000000.

cask_max_put(undefined) -> -1;
cask_max_put(N) when is_integer(N), N < 0 -> -1;
cask_max_put(N) when is_integer(N) -> N.

%% =========================================================================
%% 全文搜索（BM25）
%%
%% 必须在索引模式（open 时带 {analyzer, ...} 选项）打开的 Ref 上调用。
%% KV 模式下调这些接口会返回 {error, no_index}。
%%
%% 每个入口都有一个末位多 Filter 的版本（meta filter，形态见 doc/api-zh.md；
%% undefined = 不过滤）。libbitcask 6.6.1 起带 filter 时引擎会补取到 K：
%% 返回少于 K 条即「满足条件的就这么多」。同分命中按 (段次序, 段内写入序)
%% 稳定排序，小 K 结果是大 K 结果的前缀。
%% =========================================================================

%% 词袋模式搜索，默认返回前 10 条。
search_text(Handle, Query) ->
    search_text(Handle, Query, 10).

search_text(Handle, Query, K) ->
    bitcask_cpp_nifs:cask_search_text(ref(Handle), Query, K).

search_text(Handle, Query, K, Filter) ->
    bitcask_cpp_nifs:cask_search_text(ref(Handle), Query, K, Filter).

%% 短语模式搜索，默认返回前 10 条。
search_phrase(Handle, Query) ->
    search_phrase(Handle, Query, 10).

search_phrase(Handle, Query, K) ->
    bitcask_cpp_nifs:cask_search_phrase(ref(Handle), Query, K).

search_phrase(Handle, Query, K, Filter) ->
    bitcask_cpp_nifs:cask_search_phrase(ref(Handle), Query, K, Filter).

%% 布尔检索（libbitcask bool_search）：`+t` 必须、`-t` 排除、裸词可选、括号分组、`"…"` 短语（短语叶子过分析器）。
%% ⚠️ 没有 AND / OR / NOT 关键字：它们会被当成普通词（libbitcask 文档标题写了 AND/OR/NOT，与解析器不符）。
%% 打分与 search_text 同口径（全局 N / avgdl / df；libbitcask 14.0.0 起，此前封口前按各 building 段的统计打分、排序会错）。
%% 返回同 search_text：{ok, [{Key, Ord, Score}]}。⚠️ 叶子**不过分析器**（原样逐字节比对），
%% 词要与入库后的形态一致（小写、NFKC 后）。带 `+` 的混合查询请加括号走树形解析：
%% `(+beta alpha)` = 含 beta 的文档、alpha 只加分。
search_bool(Handle, Query) ->
    search_bool(Handle, Query, 10).

search_bool(Handle, Query, K) ->
    bitcask_cpp_nifs:cask_search_bool(ref(Handle), Query, K).

search_bool(Handle, Query, K, Filter) ->
    bitcask_cpp_nifs:cask_search_bool(ref(Handle), Query, K, Filter).

%% 多字段搜索（S8.6）：支持 `field:term^boost` 语法，跨字段加权合并。
%% 无字段限定的词等价于默认字段词袋搜索。
search_fields(Handle, Query) ->
    search_fields(Handle, Query, 10).

search_fields(Handle, Query, K) ->
    bitcask_cpp_nifs:cask_search_fields(ref(Handle), Query, K).

search_fields(Handle, Query, K, Filter) ->
    bitcask_cpp_nifs:cask_search_fields(ref(Handle), Query, K, Filter).

%% BM25F 多字段检索（libbitcask 15.0.0 / S83）。与 search_fields 的「逐字段各算 BM25 再乘权重相加」不同：先按文档合成
%%   tf~ = Σ_f Weight_f · tf_f / (1 − B_f + B_f · dl_f / avgdl_f)
%% 每个词饱和一次；df = 在任一参与字段含该词的文档数，N = 默认字段的文档数（全局统计，封口前后同分）。给标题这类短字段加权时
%% 不会被放大；穷举打分，没有逐字段先截 top-k 的近似。单字段、权重 1 时与该字段的 BM25 同分（<<>> 即 search_text）。
%%   Query  词袋，词可带 `^boost`；`+` / `-` / `field:` ⇒ {error, _}（字段由 Fields 给）。词过本库的分析器。
%%   Fields [{Field, Weight} | {Field, Weight, B}]：Field 是 binary（<<>> = 默认字段），Weight > 0，B ∈ [0, 1]（不给 = 0.75）。
%%          空列表 / 重名 / 越界 ⇒ {error, _}；形态错 ⇒ badarg。
%% 返回同 search_text：{ok, [{Key, Ord, Score}]}。
search_fields_bm25f(Handle, Query, Fields) ->
    search_fields_bm25f(Handle, Query, Fields, 10).

search_fields_bm25f(Handle, Query, Fields, K) ->
    search_fields_bm25f(Handle, Query, Fields, K, undefined).

search_fields_bm25f(Handle, Query, Fields, K, Filter) ->
    bitcask_cpp_nifs:cask_search_fields_bm25f(ref(Handle), Query, Fields, K, Filter).

%% search_fields 的命中归属版（libbitcask 6.8.0）。每条命中附实际命中的
%% 字段名列表，跨字段加权合并的分数与排序同 search_fields；默认字段记 <<>>。
search_fields_attributed(Handle, Query) ->
    search_fields_attributed(Handle, Query, 10).

search_fields_attributed(Handle, Query, K) ->
    bitcask_cpp_nifs:cask_search_fields_attributed(ref(Handle), Query, K).

search_fields_attributed(Handle, Query, K, Filter) ->
    bitcask_cpp_nifs:cask_search_fields_attributed(ref(Handle), Query, K,
                                                   Filter).

%% 带高亮片段的全文检索（词袋，同 search_text 的命中与排序）。
%%
%%   HlOpts = #{pre_tag, post_tag, fragment_size, max_fragments}（同 search_fields_highlight）
%%            外加 cold => load | skip：
%%              load（缺省）—— 原文 LRU 里没有的「冷」命中（重开后、只读快照、超出
%%                             原文缓存容量（缺省 1024 篇））从存储读回正文再切，每条冷命中一次点查；
%%                             读回版本 ≠ 命中版本的不补；
%%              skip       —— 只用原文 LRU，冷命中片段为空（最省）。
%%   → {ok, [{Key, Ord, Score, [Snippet :: binary()]}]}
%% 取哪段文字：正文非空取正文，否则取第一个命名字段。上游不收 meta filter。
search_text_highlight(Handle, Query) ->
    search_text_highlight(Handle, Query, 10).

search_text_highlight(Handle, Query, K) ->
    search_text_highlight(Handle, Query, K, #{}).

search_text_highlight(Handle, Query, K, HlOpts) when is_map(HlOpts) ->
    bitcask_cpp_nifs:cask_search_text_highlight(ref(Handle), Query, K, HlOpts).

%% 用这棵库建库时定的分析器切词（libbitcask 13.2.0 / S80）。与写文档时同一个分析器
%% （ngram / whitespace / jieba，连同停用词、最短词长、词干配置）。给要自己挑词、自己算
%% IDF 的调用方（如多跳检索挑桥接词），配合 term_stats/2,3 用。
%%
%%   Side = index（缺省，写文档时的切法）
%%        | query（查询侧：再做 search_text 对查询串做的同义词展开，展开出来的词
%%                 Kind = synonym、位置与偏移沿用源词；去重后的 Term 集就是 search_text
%%                 实际去查的词集）
%%   → {ok, #{normalized => binary(),
%%            tokens => [{Term :: binary(), Position :: non_neg_integer(),
%%                        StartByte :: non_neg_integer(), EndByte :: non_neg_integer(),
%%                        Kind :: original | synonym}]}}
%%   | {error, no_index}（非检索库）| {error, _}
%% 偏移 [StartByte, EndByte) 落在 normalized（NFKC + 小写后的 Text）上；输入本已规范时
%% normalized =:= Text。词干开着时 Term 是词干、切片是原词形。只读分析器、不等索引追平。
analyze(Handle, Text) ->
    analyze(Handle, Text, index).

analyze(Handle, Text, Side) when Side =:= index; Side =:= query ->
    bitcask_cpp_nifs:cask_analyze(ref(Handle), Text, Side).

%% 一组已切好的词（通常取 analyze/2,3 给的 Term）的 BM25 统计（libbitcask 13.2.0 / S80）。
%% Term 逐字节精确查，不再过分析器。
%%
%%   Field = undefined | <<>>（默认字段，同 search_text）| binary()（命名字段，同
%%           search_fields 的 field:term；没有的字段 ⇒ 全 0）
%%   → {ok, #{doc_count => N, sum_doc_len => SumDl, df => [non_neg_integer()]}}
%%   | {error, no_index} | {error, _}
%% df 与 Terms 同序。先过读屏障（之前完成的写入都已计入），再一次段视图收集取齐三者，
%% 与此刻 BM25 打分用的数逐位一致：idf = ln(1 + (N - df + 0.5) / (df + 0.5))，
%% avgdl = SumDl / N。删除只翻存活位，三者按段收敛（整段全死立即扣掉，其余到封口 / 段
%% 合并才归正），之前可能高估、df 可能大于活文档数。持续写入时同一次调用里 N 与 df
%% 不保证同一瞬间。
term_stats(Handle, Terms) ->
    term_stats(Handle, undefined, Terms).

term_stats(Handle, Field, Terms) when is_list(Terms) ->
    bitcask_cpp_nifs:cask_term_stats(ref(Handle), Field, Terms).

%% search_fields_attributed + 逐字段高亮片段（libbitcask 11.2.0 / S60）。命中、排序、
%% 命中字段同 search_fields_attributed；每个命中字段一组片段，原文从存储读回（冷热
%% 一样），每个字段只用查询里属于该字段的词切（`title:rust body:memory` 的 title
%% 片段只标 rust），同义词展开后的词也标。读回版本 ≠ 命中版本（已被覆盖 / 删除）
%% 的命中照常返回、不给片段。代价：每条命中一次点查。
%%
%%   Filter = undefined | meta filter（同 search_text/4）
%%   HlOpts = #{pre_tag => binary(), post_tag => binary(),        % 默认 <<"<em>">> / <<"</em>">>
%%              fragment_size => pos_integer(),                    % 默认 120（字节）
%%              max_fragments => pos_integer()}                    % 每个字段默认 3 段
%%   → {ok, [{Key, Ord, Score, [Field], [{Field, [Snippet :: binary()]}]}]}
%% Field = <<>> 表示默认字段；片段组与 [Field] 同序，只列切出了片段的字段。
search_fields_highlight(Handle, Query) ->
    search_fields_highlight(Handle, Query, 10).

search_fields_highlight(Handle, Query, K) ->
    search_fields_highlight(Handle, Query, K, undefined).

search_fields_highlight(Handle, Query, K, Filter) ->
    search_fields_highlight(Handle, Query, K, Filter, #{}).

search_fields_highlight(Handle, Query, K, Filter, HlOpts) when is_map(HlOpts) ->
    bitcask_cpp_nifs:cask_search_fields_highlight(ref(Handle), Query, K, Filter, HlOpts).

%% 近邻搜索（S8.7）：term 按 Query 词序出现且相邻间隙 ≤ Slop。Slop=0 即短语。
search_near(Handle, Query, Slop) ->
    search_near(Handle, Query, Slop, 10).

search_near(Handle, Query, Slop, K) ->
    bitcask_cpp_nifs:cask_search_near(ref(Handle), Query, Slop, K).

search_near(Handle, Query, Slop, K, Filter) ->
    bitcask_cpp_nifs:cask_search_near(ref(Handle), Query, Slop, K, Filter).

%% 模糊搜索（S8.3）：Levenshtein 编辑距离匹配。
search_fuzzy(Handle, Query, MaxEdit) ->
    search_fuzzy(Handle, Query, MaxEdit, 10).

search_fuzzy(Handle, Query, MaxEdit, K) ->
    bitcask_cpp_nifs:cask_search_fuzzy(ref(Handle), Query, MaxEdit, K).

search_fuzzy(Handle, Query, MaxEdit, K, Filter) ->
    bitcask_cpp_nifs:cask_search_fuzzy(ref(Handle), Query, MaxEdit, K, Filter).

%% 通配符搜索（S8.4）：支持 * 和 ? 通配符。
search_wildcard(Handle, Pattern) ->
    search_wildcard(Handle, Pattern, 10).

search_wildcard(Handle, Pattern, K) ->
    bitcask_cpp_nifs:cask_search_wildcard(ref(Handle), Pattern, K).

search_wildcard(Handle, Pattern, K, Filter) ->
    bitcask_cpp_nifs:cask_search_wildcard(ref(Handle), Pattern, K, Filter).

%% 用句柄里 open 时配置的 embedder 把文本编码成向量。无 embedder → 报错。
%% 配合 search_vector/search_hybrid 的自动 embed 与 put #{text} 自动 embed。
-spec embed(Handle::term(), Text::binary()) -> {ok, binary()} | {error, term()}.
embed({_Ref, undefined}, _Text) ->
    {error, no_embedder};
embed({_Ref, Ctx}, Text) when is_binary(Text) ->
    bitcask_embedder:embed(Ctx, Text).

%% =========================================================================
%% 向量 / 混合检索（V3.6）
%%
%% 必须在向量集合（open 时配 embedder 或带 {vector_dim, N}，且为索引模式）调用。
%% VecBin = f32 LE 二进制（Dim×4 字节），与 put 的 doc map vector 键同格式：
%%   << <<X:32/float-little>> || X <- Floats >>
%% 自动 embed：search_vector 传 {text, Bin} 作为查询、search_hybrid 向量位传
%% 原子 auto，引擎用句柄的 embedder 把文本编码成查询向量（需 open 配 embedder）。
%% =========================================================================

%% HNSW 近邻检索。Ef=0 → 引擎默认 max(K, 64)。
%% 查询可传 VecBin（f32 二进制）或 {text, Bin}（自动 embed）。
search_vector(Handle, Query) ->
    search_vector(Handle, Query, 10).

search_vector(Handle, Query, K) ->
    search_vector(Handle, Query, K, 0).

search_vector(Handle, {text, Text}, K, Ef) ->
    case embed(Handle, Text) of
        {ok, V}        -> search_vector(Handle, V, K, Ef);
        {error, _} = E -> E
    end;
search_vector(Handle, VecBin, K, Ef) ->
    bitcask_cpp_nifs:cask_search_vector(ref(Handle), VecBin, K, Ef).

search_vector(Handle, {text, Text}, K, Ef, Filter) ->
    case embed(Handle, Text) of
        {ok, V}        -> search_vector(Handle, V, K, Ef, Filter);
        {error, _} = E -> E
    end;
search_vector(Handle, VecBin, K, Ef, Filter) ->
    bitcask_cpp_nifs:cask_search_vector(ref(Handle), VecBin, K, Ef, Filter).

%% 在给定的一组 key 里按向量相似度**精确**排序，取最好的 K 个（缺省 10）。
%% 候选已经由别处给出时用它——图上某个顶点的邻居、一次全文检索的命中、range
%% 扫出来的一批 key——不必把候选条件翻译成 meta filter 去走 search_vector，也
%% 不必把每个候选的向量读回来自己算。
%%   - 不经向量索引：逐个点读候选、用它存的向量算分。结果不受 HNSW 召回影响，
%%     也不依赖索引是否已 flush（读到的就是 get 读到的）。
%%   - 分数口径同 search_vector（cosine / dot：内积；L2：负的平方距离），降序；
%%     同分按候选在 Keys 里的先后。返回 {ok, [{Key, Ord, Score}]}。
%%   - 不存在 / 已删 / 已过期的 key、没有向量的文档跳过；重复的 key 只算一次。
%%   - 代价与候选数成正比（每个候选一次点读）。
%% Query 同 search_vector：VecBin 或 {text, Bin}（自动 embed）。Keys 必须是
%% binary 的列表，否则 badarg。集合没有向量配置 / 维度不符 → {error, _}。
%% 需要 libbitcask ≥ 12.1.0。
vector_rank(Handle, Query, Keys) ->
    vector_rank(Handle, Query, Keys, 10).

vector_rank(Handle, {text, Text}, Keys, K) ->
    case embed(Handle, Text) of
        {ok, V}        -> vector_rank(Handle, V, Keys, K);
        {error, _} = E -> E
    end;
vector_rank(Handle, VecBin, Keys, K) ->
    bitcask_cpp_nifs:cask_vector_rank(ref(Handle), VecBin, Keys, K).

%% RRF 混合检索：BM25 与向量两路各取 K'=max(K×4,64)，按 1/(60+rank) 融合，
%% 平局 ord 小者在前。TextQuery/VecBin 允许其一为 <<>>（单路退化），
%% 两路都空 → {error, _}。返回 {ok, [{Key, Ord, RrfScore}]}。
%%
%% 自动 embed：/2 (默认 K) 或向量位传原子 auto（/4、/5 带 K/Filter）→ 用句柄
%% embedder 把 TextQuery 编码成查询向量，文本同时用于 BM25 两路。需 open 配了
%% embedder。（无 auto/3：search_hybrid(H,Text) 已覆盖默认 K 的自动 embed。）
search_hybrid(Handle, TextQuery) ->
    search_hybrid(Handle, TextQuery, auto, 10).

search_hybrid(Handle, TextQuery, VecBin) when is_binary(VecBin) ->
    search_hybrid(Handle, TextQuery, VecBin, 10).

search_hybrid(Handle, TextQuery, auto, K) ->
    case embed(Handle, TextQuery) of
        {ok, V}        -> search_hybrid(Handle, TextQuery, V, K);
        {error, _} = E -> E
    end;
search_hybrid(Handle, TextQuery, VecBin, K) when is_binary(VecBin) ->
    bitcask_cpp_nifs:cask_search_hybrid(ref(Handle), TextQuery, VecBin, K).

search_hybrid(Handle, TextQuery, auto, K, Filter) ->
    case embed(Handle, TextQuery) of
        {ok, V}        -> search_hybrid(Handle, TextQuery, V, K, Filter);
        {error, _} = E -> E
    end;
search_hybrid(Handle, TextQuery, VecBin, K, Filter) when is_binary(VecBin) ->
    bitcask_cpp_nifs:cask_search_hybrid(ref(Handle), TextQuery, VecBin, K, Filter).

%% V5:把 map 或 proplist 编码成 put_doc 可用的 meta 二进制 blob。给
%% 业务方 / 测试一个轻量入口,生产路径下通常自己编码更高效。Value 类型:
%% integer -> int64, float -> double, binary -> string, true|false -> bool,
%% undefined -> null，[binary()] -> 字符串数组（libbitcask 12.0.0 起；[] 是空
%% 数组，元素必须全是 binary）。失败 → badarg。
%% ⚠️ 含数组的 meta 一经 put_doc，目录的 bitcask.meta 懒升 v7，libbitcask ≤ 11.2
%% （本库 ≤ 11.x）从此打不开该目录；不写数组的目录不受影响。
%% 数组配合 filter 的 `contains` / `contains_any` 用（见 doc/api-zh.md）。
encode_meta(Entries) ->
    bitcask_cpp_nifs:cask_encode_meta(Entries).

%% encode_meta 的反方向：blob → map。null 解回 undefined，其余类型原样对应
%% （int64 → integer、double → float、string → binary、bool → true|false、
%% 字符串数组 → [binary()]，保持写入顺序）。
%% 非法 blob → badarg。get 在无 meta 时给 undefined，调用方自己分支。
-spec decode_meta(binary()) -> #{binary() => term()}.
decode_meta(Bin) ->
    bitcask_cpp_nifs:cask_decode_meta(Bin).
