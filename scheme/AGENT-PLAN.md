# Rev Emacs 日常体验与重型工作流计划

基线为 2026-12-23 的 `qcf/evolution-31`，提交 `a0224010603` 已包含 org-capture 标尺修复和 UI 测试。接手先查 `git status`、`git diff`、`AGENTS.md`。从独立 worktree 开工时先确认是否包含修复，保留原工作区。每份报告标注实测 SHA、工作区差异及构建参数。

目标是让 macOS 上的中文写作、Org 和代码开发在重负载下仍然流畅。以 GNU Emacs 干净配置作为编辑行为参照，另用明确列出包、版本和配置的 GNU 环境作为工作流参照。第三方包名仅说明期望体验。继续用 Chez Scheme 写扩展，保留 Cocoa 和终端共用的编辑语义。无需引入 Elisp 运行时。

## 分派方式

每个 agent 领取一个编号。先提交可复现的差距清单，再实施该编号的第一个小闭环。每项写明现有入口、最小输入、实际和期望结果、严重度、测试及未验证项。已满足就加缺失的回归用例或标为完成。把有意保留的差异单列，避免按命令名数量打分。

首批并行 A、B、C、D。A 负责公共测量代码，B 负责 Cocoa 和 Metal，C 负责编辑语义，D 先做独立扩展示例。A 与 B 先约定输入和帧编号接口，由单人合入共享文件。后续 E–H 先做调查，按依赖逐个合入。共享的 gui.scm、registry.scm、profile.scm 和 UI 测试由集成人协调。每项独立提交，报告复现命令、前后数据、回退办法和 Scheme 配置迁移。只用临时资料和临时仓库做写入测试。

## P0 先保住现有手感

### A　为什么快，何时开始卡

入口为 [Metal](METAL.md)、[终端基准](EXTENSIONS.md#local-performance-record)、scheme/gui.scm、src/core/chez-cocoa.m 和 chez-metal.m。ROADMAP.md 后半段的旧宿主 profiler 不能直接当作当前可用能力。

1. 用 Release 固定机器、电源、刷新率、缩放、字体、窗口面积和可见行数。先核对实际 renderer 和解析器。Rev 的 `-Q` 加载内置 profile。另建最小 profile，列出启用的钩子、服务、定时器和实际命中次数。GNU 的 `-Q` 单独列组。
2. 先在同一 Rev 上逐项切换。最小配置 → 内置配置 → 逐项开启语法、Org 装饰、补全、LSP 诊断、Git 刷新 → 全开。再从全开逐项关闭。比较装载但空闲、每次输入执行、后台结果密集返回。用同一批文件和可回放的服务响应。独立做 Metal 与 AppKit 交叉实验。
3. 覆盖空白、10 万行源码、单行 1 MiB、万标题 Org、100 个 buffer、三分屏。回放连续输入与删除、快速滚动、粘贴撤销、切 buffer、搜索和取消。先做普通输入与后台诊断争用，再扩展。冷启动与预热分开，交替顺序，至少 5 轮，每个交互场景累计 1000 次有效输入，列出样本量。
4. 关联事件入队、主线程分派、Scheme 命令和钩子、分配与 GC、语法与布局、GPU 提交和实际呈现。记录被合并、跳过、未呈现的事件，并测量探针自身开销。没有呈现时间的路径只报共同可测阶段。跨编辑器可用高速摄影抽验。不要把 PTY 回包、离屏绘制或 GPU 完成时间当作按键到屏幕延迟。
5. 输出原始数据、复跑脚本、p50/p95/p99、超过 16/33/100 ms 的次数、空闲 CPU、峰值内存与 30 分钟后增量。建议初始回归线为相同负载下 p95 连续三轮增加超过 10% 且超过 1 ms，或新增可复现的 100 ms 停顿。先根据测量噪声校准。仅记录时间与匿名编号。

结论分别说明配置、绘制和 Scheme 热点的边际成本。若要比较语言实现，另做等算法、等输入、等结果的纯计算及分配实验，不能从两个整机结果推断语言胜负。

### B　文本、输入法与滚动

TextKit 负责排版和输入，Metal 默认绘制。先用同一文档切换 `M-x metal-mode`，用 `M-x renderer-status` 核对实际路径。对照 [现有 GPU 测试](METAL.md) 和 test/core/chez-ui.m。

- 首项复现截图场景。空模板和 TODO 模板、窄窗两行提示、分屏、字号切换、行号开关、退出 capture。测标题实际高度、首行和光标可见性、点击命中。分别保留完整窗口和正文截图，Metal 正文读回看不到 AppKit 兄弟控件。
- 实机验证简繁中文拼音候选窗、组合中滚动和换窗、确认或取消、撤销。覆盖正文、minibuffer、搜索和 capture。自动化 marked text 与实机结果分列。检查重复提交、丢字、候选窗位置和焦点。
- 建立中英混排、emoji ZWJ、变体选择符、组合音标、阿拉伯文与数字、连字、Tab、Org 表格与折叠夹具。测 1×/2×、跨屏、字体回退、基线、下划线、选区、换行与点击往返。区分 GNU 字符命令和可见字形边界。
- 滚动长行与大文件时记录每帧重排范围、字形缓存失效和主线程时间。只有定位热点后才改局部失效、预排版或缓存。验收要求无丢字、遮挡、残影或光标漂移，切换 renderer 保持内容、选区、折叠和撤销历史。

### C　编辑行为与数据可靠性

复用本机 [12 月 21 日差异记录](file:///Users/qcf/.codex/visualizations/2026/12/21/01a298d7-a467-7683-a1c2-ef5015c31a6a/Rev-Emacs-verification/differences.md) 和同目录 replay/。历史 1857 次含重复，54 次差异仅作线索。将去重的最小输入固化到仓库测试，避免 CI 依赖个人路径。资料不可用时从下列操作生成新夹具。

1. 首批复测 C/C++ 缩进、配对、数字分隔符、单词边界、Org 子树折叠和 RET。比较正文、point、mark、隐藏范围、活动窗口和一次撤销后的状态。分别记录模式默认值和真实编辑错误。
2. 再测连续 kill/yank-pop、区域替换、前缀参数、宏中断、递归 minibuffer、isearch 退出、窗口历史、indirect buffer、narrow/widen。覆盖 TTY 和 Cocoa，键盘编码差异单列。
3. 单独跑外部文件变化、保存失败、崩溃恢复、编码与换行、跨文件 refile 中途失败。优先处理静默覆盖和撤销丢失。保留可恢复副本并验证重启后的文件内容。

## P1 优先补可复用的扩展能力

### D　Scheme 扩展能否独立交付

阅读 [扩展接口](EXTENSIONS.md)。已有命令、键位、局部变量、hooks、faces、overlays、异步命令和在线求值。通用文本属性、advice、递归编辑仍有差距。

首项用公开 API 写一个独立扩展，提供次要模式、局部键位、异步标注、可点击结果页和帮助。启停及重载 100 次，检查残留键位、回调、进程、内存和过期结果。按具体阻塞点补资源归属、卸载与重载失败回退。随后设计本地包清单、依赖版本、按需加载和离线复现。用第二个独立包验证接口。对常见 use-package 配置给出 init.scm 示例，注明不支持的语义。暂缓公共包仓库。

### E　补全、搜索和动作

对照 Vertico、Orderless、Consult、Embark、Corfu、Cape、YASnippet。先复用 cf/minibuffer、orderless、consult、completion 和 lsp-*。当前 LSP 补全主要插入标识符后缀。

首项统一两个来源的候选，支持替换区间、注释、文档、异步取消和一次撤销。随后补候选动作、可逆预览、导出结果、snippet 占位符。验证中文组合输入、UTF-16 范围、慢响应覆盖、空结果和 2 万候选。服务端返回的命令不自动执行。依赖 D 的资源清理接口。

### F　代码开发和大型项目

对照 major modes、Tree-sitter、Eglot、Flymake、Xref、project.el、编译与调试。现有解析器可选，src/core/chez-syntax.cpp 对超过 512 KiB 的输入回退。先验证实际加载的 grammar，比较阈值上下的高亮、缩进和单键成本。

首项用真实 C++ 项目跑打开、输入、定义、引用、诊断、重命名预览、编译、跳错和撤销。再用 Ruby、Swift、Scheme 复测。检查多 buffer 解析缓存、服务重启、旧诊断、跨文件修改冲突。按 A 的数据决定是否做增量解析和可见区更新，避免直接放宽限制。

## P2 按实际使用频率推进

| 编号 | 工作流与参照 | 首个验收场景 |
| --- | --- | --- |
| G1 | Org、Org-roam、org-super-agenda、Babel | 临时多文件库 capture → refile → agenda → clock → archive → 重开，核对 ID、链接、时间和重复项。再评估反链索引、导出和公式。已有模块见 [Org](ORG.md) |
| G2 | Magit、Transient、Ediff、Dired、WDired | 已有状态、hunk、分支与 stash。用临时仓库测试同文件部分暂存、外部变动、冲突解决、交互式 rebase 和批量改名失败恢复。先补最易误写的一项 |
| H | TRAMP、vterm、Eshell、daemon/client | 复用 [原生 SSH](REMOTE.md)，在授权测试机验证高延迟、断线重连、远端冲突、中文终端与多客户端。先确保断线不丢未保存内容。无测试机时报告模拟覆盖范围 |

邮件、RSS、PDF、笔记数据库、多光标及模态编辑可分别评估 mu4e/Gnus、Elfeed、PDF Tools、Denote、multiple-cursors、Evil 的工作流。只有明确日常需求后才进入实施队列。

## 集成检查

从仓库根目录执行，GUI 目标需要 macOS 图形会话。需要截图时给每次运行指定全新空目录。

```sh
cmake --preset daily
cmake --build --preset daily
ctest --preset daily --output-on-failure
cmake --build --preset daily --target check-chez-metal
cmake --build --preset daily --target check-emacs-ui
cmake --build --preset daily --target check-emacs-gui
cmake --build --preset daily --target check-emacs-metal
```

每个功能先跑针对性用例，集成时跑全套。性能采样关闭截图、GPU 验证和调试层。最终交付按已验证、部分支持、缺失、有意差异、尚未验证分类，并给出当前最慢的三个操作及证据。
