# NeumeCore：可执行的数学内核

这是 Neume 语言无关语义内核的 Lean 4 参考实现。目标是让另一个 Agent **只读 Lean
源码**即可复现确定性的编辑语义，而不是翻译整个 Equinox，也不要求逐比特复刻 Elixir。

当前完成第一阶段时间语义内核：`Coord / Warp / Op / Space / Anchor / Transport`。
工程没有 Mathlib 或其他外部 Lean 依赖。

## 运行

需要 Lean 4.36.0 与 Lake（可用 Elan 安装）：

```powershell
lake build
lake exe neume_core
```

可执行程序运行 **141 项检查**：46 项 Coord/Warp 检查与 95 项时间运输检查。
任何 fixture 构造或语义比较失败都会以非零退出码报告期望值与实际值。

冷启动验收中，新 Agent 只读取 `.lean` 源码，用 Python 标准库独立复现了本阶段内核并
运行 113 项自测；主代理另写的 22 个隐藏场景也全部通过。该实验位于忽略的 `tmp/neume_cold`，不是第二份
生产实现，也不构成一般语义等价证明。

## 模块与当前范围

- `Coord.lean`：`Rat` 精确坐标、带零分母错误的分数构造、统一文本形式。
  `wire` 是文本表示，不是 Tamale JSON 的整数/字符串联合编码。
- `Warp.lean`：分段严格线性映射、点传输、偏复合、形式逆、段装配和区间
  `Ok / Clip / Undefined`；`Warp.Valid` 描述合法布局，并提供公开 `Decidable` 实例。
- `Op.lean`：`Insert / Delete / Split / Merge / Move / Retime` 六种编辑意图。
- `Space.lean`：有序活动 ID、永久 `seen` 墓碑、原子批次、线性版本日志、日志读取与截断。
- `Anchor.lean`：封闭 `Ordinal / Metric / Relative` 代数，以及 Relative 到 Metric 的投影。
- `Transport.lean`：三类锚的日志运输、head adjacency、WarpProvider、oldest-first
  `foldWarp`、完整/部分/消失结果及封闭错误类型。
- `Theorems.lean` 与 `TemporalLaws.lean`：恒等律、段端点、安全构造、日志读取、
  projection、折叠顺序等机器检查定理。
- `Main.lean` 与 `TemporalChecks.lean`：可直接执行的边界场景矩阵。

当前共 **23 条定理**。其中 `Warp.fromSegments_valid` 证明装配成功即得到合法 Warp；
`Transport.foldWarp_two_entries` 是任意两条日志、任意两个 Warp 的一般折叠顺序定理。
具体相切案例使用 `native_decide`；运行算法不依赖它。

## 不可省略的语义

1. `compose outer inner` 是 **inner 先执行**。
2. 复合只保留严格非零长度的定义域交集，孤立相切点会消失，因此它不是普通
   `Option` 函数复合。
3. 点传输在共享端点由第一段获胜；非点区间在跳跃边界使用实际贡献正长度覆盖的段。
4. `Clip.covered` 使用新坐标，`Clip.lost` 使用旧坐标。
5. `invert` 不填补原像之间的空隙。
6. 空批次不增加版本；非空批次原子生效并追加一个原始 Op 列表日志项。
7. ID 永不复用；Split 首子继承父 ID，Merge 的 into 必须是首项。
8. Ordinal refs 合取存活；晚生 Insert/Split child 和 head 查无引用是 error，不是
   正常的 undefined。
9. adjacency 只看 fold 后的 head；普通 Merge 可以去重存活，相邻边界被合并则消失。
10. Relative 只运输宿主身份，偏移不重投影、不缩放；倒置偏移到 `project` 才报错。
11. Metric 的 Warp 按日志从旧到新折叠；provider error 中止整个运输。
12. `ambiguous` 是策略层预留结果，当前确定性 Transport 不产生它。

`Piece` 与 `Warp` 不携带合法性证明字段；`Valid`、装配门禁和定理分别存在。
这是有意的施工选择：原始数据可解析，数学定律则显式要求合法状态。

## 边界与未覆盖范围

- Lean 类型层只接受规范化数学值；浮点、动态 struct、异常和 JSON 解码不是本内核语义。
- `Space` 的原始构造器仍可见；通过 `new/applyBatch` 产生的日志满足正常不变量。
  手工伪造日志不会被完整重放验证，`invalidLog` 只覆盖运输中能识别的部分畸形。
- 原始 `Warp` 和 provider 返回值由调用方保证 `Valid`；只有 `fromSegments` 主动执行
  完整装配门禁。内核不是任意非法数学值的运行时验证器。
- 当前不包含 Coconut 的 tick/frame WarpProvider；从音符/span/tempo 构造 Warp 是下一切片。
- 当前不包含 `Patch / Digest / Resolve / Workspace / History`、pin 裁决或输出合并。
- 不包含 Neumu 并发、Oi 调度、音频合成、缓存实现或持久化字节格式。
- 检查是 Lean 场景及 Elixir 抽样对照，不是直接执行 Tamale 包中未随 Hex 发布的
  `test/conformance` 文件。

## 下一阶段

1. 实现非 ripple tick/native-frame WarpProvider，再处理 frame-over-tick 与 tempo。
2. 证明合法 Warp 上的一般求逆、复合求值和区间覆盖规律，明确端点条件。
3. 进入 `Workspace / ResolvedCommand / History`，最后才是 pin 裁决和输出合并。
4. 需要自动差分时再抽共享 JSON；它不是 Lean-only 规范的前置依赖。
5. 并发协议另用 TLA+ 描述，不混入这个纯函数包。

文章式论述与施工记录见 `ARTICLE.md`。
