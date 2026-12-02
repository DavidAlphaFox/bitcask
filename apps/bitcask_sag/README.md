# bitcask_sag

SAG 检索族（判定驱动的多跳检索 SAG2 + 作者结构的图扩展），建在 bitcask 的公开接口上。移植自 Keelson 的 `clj-sag` / `clj-sag-bitcask`。
与 bitcask 在同一仓库，是独立的 OTP 库应用（依赖 `kernel`、`stdlib`、`crypto`、`bitcask`，没有进程树）；bitcask 本身不依赖它。

**只有能力，没有 agent、没有模型**：判定模型由宿主写成一个打分器 map 交进来（`bitcask_sag_judge`），以后用 Erlang 写 Agent 时直接调这里。

- 使用说明：[`doc/sag-zh.md`](doc/sag-zh.md) / [`doc/sag-en.md`](doc/sag-en.md)
- 任务与更新日志：[`TASK.md`](TASK.md)、[`CHANGELOG.md`](CHANGELOG.md) / [`CHANGELOG_EN.md`](CHANGELOG_EN.md)
- 测试夹具出处与许可（SAG-Wiki oracle，MIT）：[`test/data/NOTICE`](test/data/NOTICE)

```erlang
{ok, _} = application:ensure_all_started(bitcask_sag),
Seg = bitcask_sag_segment:segmenter(#{dict => bitcask_sag_segment:dict(), names => [<<"林舟"/utf8>>]}),
{ok, C} = bitcask_sag_bitcask:open("/tmp/sag", #{segmenter => Seg}),
true = bitcask_sag_corpus:put_units(C, <<"d1">>, [#{id => <<"d1#0">>, body => <<"林舟拜陈伯为师"/utf8>>}], <<"h1">>),
{ok, #{hits := Hits}} = bitcask_sag:run(C, <<"林舟的师父是谁"/utf8>>, #{segmenter => Seg, judge => MyJudge}),
ok = bitcask_sag_bitcask:close(C).
```

## 构建与测试（仓库根目录）

```sh
rebar3 compile                                                   # 编译全部应用
rebar3 eunit --app bitcask_sag                                   # 后端与流水线的测试
rebar3 eunit --module=bitcask_sag_core_tests,bitcask_sag_text_tests   # 算法单元判据、切词器（不和源模块同名，--app 不带它们）
escript apps/bitcask_sag/scripts/musique_eval.escript --fetch --judge gold   # MuSiQue 效果评估（S2-9，见 doc/sag-zh.md §9）
escript apps/bitcask_sag/scripts/scale_bench.escript --sizes 10000,100000  # 论文档规模与成本基准
```

`rebar3 eunit`（不带参数）跑全部应用的全部测试。
