# Rev Emacs 长期演进：一个模型，多个写入者

基线 `qcf/evolution-31`（`80f26064be2`，2026-12-24）。本文是方向性设计，不描述已交付能力；
已交付行为以 [ROADMAP](../ROADMAP.md)、[DAILY](DAILY.md)、[EXTENSIONS](EXTENSIONS.md) 为准，
近期执行项见 [AGENT-PLAN](AGENT-PLAN.md)。

## 现状判断

C 语言 Elisp 宿主已删除。当前编辑器 = C++23 持久化文本内核（`src/core`，rope 快照、
markers、regions、PCRE2、diff、vt、Metal）+ 嵌入式 Chez 策略层（`scheme/cf`，约 235 个库）。
“基于 Scheme、不考虑兼容的 Emacs”在结构上已经成立。缺的不是功能数量，而是统一模型：

| 已有零件 | 位置 |
| --- | --- |
| 不可变视图 + 修订号，旧修订回复判为过期 | `cf/peer.scm` |
| 异步命令按修订和选区校验后发布 | EXTENSIONS“Asynchronous extension commands” |
| 位置跨修订换算 | `cf_text_relocate` |
| 预检、回滚、合并撤销的事务 | Chez buffer transactions、LSP rename 审阅 |
| 基准版本 + 差异 + 摘要校验的远端保存 | REMOTE.md ER3 |

这些机制各自为政。目标是把它们收敛为唯一的编辑语义。

## 核心原则

1. **文档是带版本的值，写入是基于某修订的事务。** 人、Scheme 命令、后台任务、远端、agent
   都只是写入者。事务携带基准修订；能经 relocate 无冲突重放就重放，否则进入审阅。
2. **一切可见内容都是 buffer。** 目录、终端、帮助、补全结果、审阅页都应该是拥有名字、
   point、mark、局部键位和撤销语义的 buffer，而不是覆盖在当前文档上的“页面”。
   这是 Emacs 的身份，比任何按键兼容都重要（见“近期”一节的 Dired 与终端）。
3. **数据结构、并行、协议分帧和平台集成放 native；策略全部放 Scheme。**
4. **UI 线程永不等待用户代码或网络。**

## 扩展接口

现状有两层：隐式当前 buffer 的 `insert!`、`region-string`，和符号分发的
`(ctx 'view 'read from to)`。后者无类型、难以文档化。

- 引入记录类型：`document`、`view`（不可变快照）、`selection`、`transaction`、`scope`。
  当前 buffer 用 `parameterize` 表达。
- `define-interactive` 的处理函数接收显式 view 与 transaction；`ctx` 符号分发保留一个过渡版本后删除。
- 不实现 advice。提供显式扩展点和命令拦截器（before/after/around，带作用域归属）。
- 通用文本属性以 native 区间（decorations）实现，随 splice 迁移，不做 Elisp 式字符串属性。

迁移影响：`(ctx 'view 'read a b)` → `(view-read v a b)`；`(ctx 'view 'visible)` →
`(view-string v)`；直接 `submit` 改为 `(transaction-commit! tx)`。每一步都会在
EXTENSIONS.md 给出对照表。

## Chez 独有能力

代码中目前没有 `make-engine`、线程，`call/cc` 只用于提前返回；EXTENSIONS.md 明言长循环会卡 UI。

| 能力 | 用途 |
| --- | --- |
| Engines（时间片） | 每个命令、钩子、`M-:` 求值有预算；超时挂起，`C-g` 可打断 |
| 单次 continuation | 把回调式异步改写成直线 `await`，用于 LSP、远端、agent |
| `environment` | 只导入白名单库的沙箱求值，给 agent 和不可信片段用 |
| 作用域（custodian） | 键位、钩子、定时器、进程、overlay 归属一个 scope，卸载即关闭；解决重载残留 |
| 宏 | 模式、键位表、高亮规则、Org 结构的声明式 DSL |

第一步最小闭环：交互命令和钩子跑在 engine 中，预算 50 ms，超时后挂到 idle 继续，并在
mode line 显示；`C-g` 终止 engine 并回滚未提交事务。

## Native 待补

| 能力 | 现状 | 方向 |
| --- | --- | --- |
| 增量解析 | Tree-sitter 可选，>512 KiB 回退 | 工作线程对快照增量解析，Scheme 只取查询结果 |
| 模糊匹配、文件索引 | Orderless 为 Scheme | SIMD 打分、gitignore 遍历、FSEvents 监听 |
| JSON | `cf/json.scm` | LSP 大响应原生解析 |
| 虚拟文本 | 有显示区间 | 场景图原生 inlay、ghost text、内嵌图片和控件 |
| 并发合并 | relocate + diff | 编辑集合跨修订 rebase |
| 持久历史 | 草稿式恢复 | 编辑日志落盘，撤销树和来源跨重启 |
| 进程沙箱 | `yes` 确认 | macOS sandbox profile 启动 agent/不可信构建 |
| 远端分帧 | 单请求、16 MiB | 多路复用，按需分页视图 |

## Agent

1. **编辑器作为 MCP 服务端**：按修订读快照、搜索、符号、诊断、跑测试、提交多文件补丁集。
   可选支持 Agent Client Protocol，让外部 agent 在编辑器 UI 内运行。
2. **agent 在工作区分支上写**：补丁 → hunk 级审阅 buffer → 原子多文件提交、一步撤销 → 冲突用 relocate 重放。
3. **提交 Scheme 程序而非文本补丁**：如 `(rename-symbol ...)`，在受限 environment 中事务式执行，失败回滚。
4. **来源追踪**：每个区间记录写入者，用于审阅、blame、回滚。
5. **能力令牌**：可读写路径、可否起进程、可否联网，取代零散确认。

## RPC

现有四套协议：LSP/DAP Content-Length 流（`cf/rpc.scm`）、emacsclient 兼容 server（禁止求值，保留）、
peer、远端 ER3。收敛为一套带版本、能力协商的编辑器协议：消息 = 方法 + 修订守卫 + 参数；
外部 JSON，Scheme 间 fasl；传输为 Unix socket、SSH、WebSocket。emacsclient、helper、MCP
均为薄翻译层。下一步是无界面内核，Cocoa、TTY、未来的 Linux/Web 前端都是客户端。

## Remote

- 短期：helper 自动部署与签名校验；通道多路复用；远端未保存内容本地加密草稿；远端多文件重命名。
- 中期：helper 升级为远端工作区服务（远端跑完整 Chez 内核）；本地输入即时生效，按修订同步，断网可编辑、重连对账。
- 长期：一个内核挂多个前端；agent 跑在离代码最近的远端，与人共用协议。

## 不做清单

- 不逐包复刻 GNU 生态。日常编辑按键对齐 GNU `-Q`；工作流按本模型重新设计。
- 不引入 Elisp 运行时、advice、动态作用域变量。
- 不为兼容保留“页面覆盖文档”的显示方式。

## 推进顺序

### 阶段 0 现状（2026-12-24）

- **Dired 已改为 buffer（含内联 Wdired）**：`cf/dired.scm`，每个目录一个只读 auxiliary buffer，`dired` major mode，
  buffer-local 键位，就地 `refresh-output`。`C-s`、`C-x 2`、`C-x b`、`M-w` 直接可用；
  `W` / `C-x C-q` 直接在同一 Dired buffer 内切换可写（不再创建 `*Wdired*`），`C-c C-c` / `C-c C-k` 原地恢复只读。
- **`*Help*` 已改为真正只读 buffer**：`cf/extensions.scm`，`special` major mode，复用同一 `*Help*` buffer 就地刷新（`g`），
  `q` 返回原 buffer；`C-s`、`C-x 2`、`C-x b`、`M-w` 直接可用。Workbench 与部分 `*Special*` 页面待后续迁移。
- **终端已支持 buffer 模式**（`M-x term` / `ansi-term` / `vterm`）：`cf/term.scm` + `chez-terminal.cpp`
  按 ID 管理的 PTY，`term` major mode，char mode 直接转发按键（保留 `C-x`/`C-c`/`M-x`），
  `C-c C-j` 切只读 line mode（支持 `C-s` 搜索、`M-w` 复制），`C-c C-k` 切回 char mode，
  `C-u M-x term` 同目录多开，非焦点 `replace-output-slot` 实时更新。
  旧全屏终端（`C-x p s` / `⌘4`）暂保留。已把 ANSI 颜色与粗体/下划线/反显属性同步到 decorations。

终端 buffer 化计划（类似 eat/vterm）：

1. native：按 id 的 API（`send`、`resize`、`scroll`），`cf_term_pump` 返回变更的 id；新增
   `cf_term_text(id)` 导出历史 + 屏幕 UTF-8 文本和光标行列，以及按行的颜色区间。
2. Scheme：`term` major mode 的 auxiliary buffer，request 为会话记录；输出经一个可在非焦点 buffer
   上发布的 `replace-output` 更新（需要 workspace 级接口，现在只支持焦点 buffer）。颜色用 decorations。
3. 前端：焦点为 term buffer 时，普通按键编码发往 PTY（char mode），`C-c` 前缀、`C-x`、`M-x` 留给
   编辑器；`C-c C-j` 切到只读浏览（line/copy mode）。pane 尺寸变化时 resize PTY。
4. 验收：`C-x 2` 上方文件、下方 shell，`C-x o` 切换；两个终端同时可见；`C-s` 搜索历史；vim/htop
   全屏程序在 pane 内正常；现有全屏终端保留到新路径稳定。

### 后续阶段
| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| 0 | Dired、终端成为真正 buffer | 可 `C-x b` 切换、多实例并存、窗口分屏各自独立 |
| 1 | engine 预算（已完成 `(cf budget)`） | `(let loop () (loop))` 经 `M-:` 或交互命令超时终止并回滚，不冻结 UI |
| 2 | 作用域（`define-extension!`）+ 类型化接口（`(cf model)`） | 已完成：D 项扩展启停/重载 100 次无残留、失败回滚；`document`/`view`/`selection`/`transaction` + `define-editor-command` |
| 3 | MCP 服务端 + 交互式多文件 hunk 审阅 | 已完成：`revemacs --mcp`（stdio JSON-RPC 读/搜/符号/修订守卫多文件编辑/一步撤销/沙箱 Scheme 求值）+ `*Proposal*`（`M-x review-proposal-file`、`review-proposal!`，逐 hunk `SPC` 切换、`C-c C-c` 原子提交一步撤销） |
| 4 | 统一协议 + 无界面内核 | 已完成：`rev-emacs/1` JSON-RPC 2.0（本地 Unix socket，与 emacsclient 共存，`--rpc` / `--rpc-stdio` 瘦客户端、`buffer/save`、`proposal/open`）+ `revemacs --attach` 协议驱动 TTY 瘦客户端（编辑/保存/撤销/外部修改自动刷新/`C-x C-c` 仅断开客户端） |
| 5 | 远端工作区服务与预测编辑 | 已完成：`revemacs --attach --transport=CMD`（SSH/管道传输）、150 ms RTT 下 <100 ms 预测性本地回显、256 色语法高亮、`C-s`/`C-r` 搜索、客户端分屏（`C-x 2`/`1`/`o`）、`C-x n`/`C-x k`、受限远端 `M-x` 及 `session/subscribe` → `session/changed` 多路异步推送（idle 零轮询） |
