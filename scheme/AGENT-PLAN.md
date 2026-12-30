# Rev Emacs 日常工作流验收计划

以默认分支 `rev` 为准。日常功能和优先级见 [路线图](../ROADMAP.md)，
架构方向见 [长期设计](VISION.md)。这里记录可以重复执行的验收场景。
下列项目需要逐平台核对，不能用某一个平台的结果代替其他平台的验证。

先记录提交、工作区差异、系统、前端、构建参数和最小复现步骤。
用临时资料、临时仓库和获准使用的测试主机进行写入测试。
复现后补回归用例，说明用户影响、验证结果、尚未覆盖的情况及配置迁移。

## 本轮优先验收

| 场景 | 操作 | 预期结果 |
| --- | --- | --- |
| Org | 切换 `org-hide-leading-stars-mode` 和 `org-indent-mode`，编辑嵌套标题和正文 | 显示缩进不写入文件，折叠和点击定位正确 |
| 终端 | 从有行号的源码切到 `M-x term`，再分屏、缩放、切换焦点 | 正文左边缘稳定，输入时光标跟随 PTY，复制模式能选取历史 |
| 缩进参考线 | `M-x indent-bars-mode` 打开后混用空格、Tab 和中文，切换空白标记、缩放和横向滚动 | 参考线跟随项目缩进。相同位置点击和撤销后内容不变。检查 `core.whitespace`、`core.desktop-rows` 和桌面端点击测试 |
| 命名布局 | `desktop-save-as` 保存源码和写作布局，重启后用 `desktop-switch` 切换，另一个进程在删除确认期间更新布局 | `core.desktops` 和 `core.pane-layout` 检查未保存编辑、撤销、分隔条比例、文件缺失和并发写入。单独的自动布局不变 |
| Dired | 混合长短文件大小，创建、复制、移动、删除、恢复，目标含中文和空格 | 日期和名称对齐，重名不误覆盖，回收文件可恢复 |
| SSH | 用 `C-x p S` 打开 Linux 项目，跳定义、编译、断开、在另一端改文件、重连 | Windows 客户端保留远端路径，未保存内容可找回，冲突需明确解决 |
| 构建 | 在同一项目和不同项目并行运行 Ninja、CMake 和普通 Make，用 `C-x p B` 选日志，再用 `C-x p K` 终止其中一个 | 任务编号、进度、错误跳转和日志独立，停止一个不影响其他任务 |
| Magit | 打开含暂存、未暂存和未跟踪文件的状态页，查看补丁后从外部修改同一文件 | 分组和摘要一致，刷新后按新内容审阅，过期操作不能覆盖新改动 |
| Magit 与工作树 | `core.git-review` 在主工作树保留暂存项，在另一个工作树审阅带中文的重命名、确认中改写索引、解决冲突 | 两种入口都展示原名和新名，拒绝过期操作，冲突不计入暂存数量，主工作树索引内容不变 |
| Magit 冲突和分支 | 在补丁确认期间重命名分支或分离 HEAD。分别从冲突两侧保留文件和接受删除 | `core.git`、`core.git-review` 拒绝在旧分支上继续操作。暂存删除前若文件重新出现，保留磁盘和索引中的版本 |
| Git 工作树 | `core.git-worktree` 在同一仓库创建两个工作树，访问含中文、空格和方括号的相对路径，在有修改、缩窄和干净状态下切换分支 | 只列出另一个工作树，分开读取索引，前两次不切换分支，最后只刷新目标工作树里的文件 |
| 并行构建 | `core.build` 在 Make 的两个并行任务中穿插 Ninja 和 CMake 的输出 | 同名文件保留多个来源供选择，命令回显中的错误示例不产生诊断 |
| 重命名冲突 | `core.git-review` 在关联工作树里让两侧分别改名，或一侧改名另一侧删除 | 展示原名与两侧结果。确认期间索引内容变化，即使状态字母相同也须重新审阅 |
| 多工具审阅 | `core.mcp`、`core.protocol` 和 `core.proposal` 检查基准修订、人的未保存输入和两个工具的重叠修改 | 颠倒工具顺序不影响结果。冲突默认保留现有文本，选一项后可以一次撤销 |
| 审阅中刷新 | `core.protocol` 在选择后通过 RPC 插入中文和 emoji，再改写冲突区。`core.proposal` 在磁盘上逐项采纳相同的建议 | 过期应用被拦截。`g` 保留位置移动后的取舍，变化的候选需重选。一次撤销保留审阅期间的输入 |
| 追加提案 | `core.protocol` 和 `core.proposal` 分批提交相同、冲突和跨文件的编辑，重发并尝试错误基准 | 更新指定审阅页，后台追加不切换缓冲区，过期 ID 和错误批次被拒绝 |
| 待审位置 | `core.proposal` 用 `TAB` 和 `S-TAB` 遍历两处冲突，按 `k` 保留第一处，选择第二处，再追加第三个工具的建议 | 每处只计一次，重发保持原选择，新版本只重新标记受影响的位置，应用后可一次撤销 |
| 编辑入门 | `core.tutorial` 练习移动、编辑、撤销、剪切、复制、搜索、命令和分窗，切换缓冲区后继续练习 | 错误有提示，可重试或跳过，退出保留原文和撤销历史，中文工作台可打开教程 |
| 内存事务 | `core.chez-native` 让第二、第三个缓冲区分别在首次写入时失败 | 读者仍看到完整旧状态，释放副本后可以重试。检查文本和选区，不推断多文件落盘的原子性 |
| Org 字段 | `core.org-field` 移动命名表格，编辑字段，计算跨表引用，再撤销和重开 | 表名引用仍有效，规范 Org 文本可重新载入 |

在 WSL Debian 上，`core.chez-tty` 检查默认关闭图形、显式开启 Kitty 或
Sixel、移动光标后清理图像。另在装有 tmux 的环境运行
`python3 test/core/tty-tmux.py out/daily/revemacs`。tmux 3.5a 的
`pipe-pane` 记录到四对同步输出标记，进入 shell、返回和退出时键盘模式
推入和弹出配对。两项检查都只观察输出字节。真实终端的像素、滚动和
窗口缩放仍需单独验证。

macOS 27.3.1 上直接启动 Kitty 和 Latterm 验证了八色 BMP 预览。
另用支持 Sixel 的 tmux 3.8a，给 Latterm 客户端指定 `-T sixel`，在
私有会话中设 `REV_EMACS_SYNC_OUTPUT=1 REV_EMACS_TTY_GRAPHICS=sixel`。
最初 tmux 先转发图片，再把缓冲的清行命令发给终端，屏幕上只有链接。
现将图片放在同步输出结束之后，用绝对行列定位并恢复光标。直连和经
tmux 均核对了 80×25 → 70×20 → 110×32 的窗口像素，进入链接行时
图片消失，离开后重新显示。`core.chez-tty` 另查输出顺序和不变行复用。

[真实 OpenSSH 回归](REMOTE.md#real-openssh-checks) 已覆盖 Linux 客户端和
Windows 原生客户端到 WSL Debian 的临时 C++ 工程。测试使用独立密钥和
单次连接，涵盖 clangd 跨文件定义、编译错误跳转、远端冲突、只读快照和本地副本。
在回环代理双向每次转发延迟 40 ms 时，两种客户端都通过了项目测试。
Linux 用 40 ms 和 80 ms 两档延迟另测请求未送达、写入后回复丢失、
重连、保留后续输入和撤销。
检查比较和取消没有重放写入，退出 Ediff 后光标与选区留在原处。
跨机器延迟和 macOS 到 Linux 的场景另测。

## P0 先保住现有手感

### A　为什么快，何时开始卡

入口为 [Metal](METAL.md)、[终端基准](EXTENSIONS.md#local-performance-record)、scheme/gui.scm、src/core/chez-cocoa.m 和 chez-metal.m。按当前前端选择测量点，单列 Cocoa、GTK、Win32 和终端结果。

1. 用 Release 固定机器、电源、刷新率、缩放、字体、窗口面积和可见行数。先核对实际 renderer 和解析器。Rev 的 `-Q` 加载内置 profile。另建最小 profile，列出启用的钩子、服务、定时器和实际命中次数。GNU 的 `-Q` 单独列组。
2. 先在同一 Rev 上逐项切换。最小配置 → 内置配置 → 逐项开启语法、Org 装饰、补全、LSP 诊断、Git 刷新 → 全开。再从全开逐项关闭。比较装载但空闲、每次输入执行、后台结果密集返回。用同一批文件和可回放的服务响应。独立做 Metal 与 AppKit 交叉实验。
3. 覆盖空白、10 万行源码、单行 1 MiB、万标题 Org、100 个 buffer、三分屏。回放连续输入与删除、快速滚动、粘贴撤销、切 buffer、搜索和取消。先做普通输入与后台诊断争用，再扩展。冷启动与预热分开，交替顺序，至少 5 轮，每个交互场景累计 1000 次有效输入，列出样本量。
4. 关联事件入队、主线程分派、Scheme 命令和钩子、分配与 GC、语法与布局、GPU 提交和实际呈现。记录被合并、跳过、未呈现的事件，并测量探针自身开销。没有呈现时间的路径只报共同可测阶段。跨编辑器可用高速摄影抽验。不要把 PTY 回包、离屏绘制或 GPU 完成时间当作按键到屏幕延迟。
5. 输出原始数据、复跑脚本、p50/p95/p99、超过 16/33/100 ms 的次数、空闲 CPU、峰值内存与 30 分钟后增量。建议初始回归线为相同负载下 p95 连续三轮增加超过 10% 且超过 1 ms，或新增可复现的 100 ms 停顿。先根据测量噪声校准。仅记录时间与匿名编号。

结论分别说明配置、绘制和 Scheme 热点的边际成本。若要比较语言实现，另做等算法、等输入、等结果的纯计算及分配实验，不能从两个整机结果推断语言胜负。

### B　文本、输入法与滚动

`core.windows-gutters` 和 `core.gtk-gutters` 比较两个分屏缩放前后的原生列数。
`core.term-buffer` 用 `stty size` 核对侧栏、分屏和行号留白后的实际列数，
再返回源码检查鼠标落点。`core.windows-window` 用窗口消息测试预编辑期间
切换标签、点击另一分屏、失焦，以及提交 UTF-16 代理对和单步撤销。
`core.gtk-gui` 用 GTK 的 Unicode 输入在预编辑时切换视图，再检查
`C-u 3` 后确认一次“中”只写入一个字。输入法候选窗的位置仍需在实机验证。

`core.windows-motion` 在 96、120、144、168、192 DPI 下读回 Direct2D
绘制的像素。比较同一行移动到行首、行尾和强制重绘后的画面，再核对
选区显示、取消和换行后的结果。单窗格内只有光标移动时，沿用其他行
的像素。选区、输入法预编辑、水平滚动位置变化和新提交的行会触发全绘。

Windows x64 Release 下将 `** TODO 测试 example project 😀 [#A] :tag:`
重复 3,500 行，末行不带换行。用默认配置从桌面端的 `input-key` 依次发送
`C-end`、`home`、`end`、`C-home`，每次处理到原生事件队列排空。
预热一轮后取六轮中 12 次行内移动的中位数，从 59.3 ms 降到 3.8 ms。
对照同机约 3,000 行的 `scheme/DAILY.md`，从 1.3 ms 降到 0.9 ms。
计时不含物理键盘事件和合成器呈现，也不代表跳到文件头尾的延迟。

TextKit 负责排版和输入，Metal 默认绘制。先用同一文档切换 `M-x metal-mode`，用 `M-x renderer-status` 核对实际路径。对照 [现有 GPU 测试](METAL.md) 和 test/core/chez-ui.m。

- macOS 捕获专项测试设置 `CHEZ_TEST_SNAPSHOT_DIR` 后，分别保留 AppKit 窗口内容布局图和 Metal 正文读回图。用前者检查分窗与标题，用后者检查光标。继续在窄窗、不同字号和行号设置下检查两行提示、点击命中与退出后的恢复。
- macOS 用 [捕获专项测试](METAL.md) 检查选模板后新分窗和复用原窗的输入焦点、首行、光标与中文组合输入。终端用 `core.org-capture` 核对原文、缩窄范围、重载、保存和取消。设置 `ORG_SOURCE` 指向 GNU Org 9.8.13 可对照初始窗口数、可见文本与点位。
- macOS 的 [系统双拼实测](METAL.md#chinese-input-on-macos) 已检查 Org 正文缩进、选区取消、上屏和单步撤销，另测了 `M-x`、`C-s`、Capture 分屏和复用窗口、`term` 和全屏终端。移动窗口后，Rev 和原生 NSTextView 都出现过候选条滞留。在 Rev 滚动正文后也复现了滞留。下一次继续输入字母时坐标已跟随。继续验证跨屏拖动、简繁拼音和拖动期间的连续跟随。
- 建立中英混排、emoji ZWJ、变体选择符、组合音标、阿拉伯文与数字、连字、Tab、Org 表格与折叠夹具。测 1×/2×、跨屏、字体回退、基线、下划线、选区、换行与点击往返。区分 GNU 字符命令和可见字形边界。
- 滚动长行与大文件时记录每帧重排范围、字形缓存失效和主线程时间。只有定位热点后才改局部失效、预排版或缓存。验收要求无丢字、遮挡、残影或光标漂移，切换 renderer 保持内容、选区、折叠和撤销历史。

### C　编辑行为与数据可靠性

用仓库内的测试夹具复现最小输入，区分平台键位差异和编辑错误。

1. 首批复测 C/C++ 缩进、配对、数字分隔符、单词边界、Org 子树折叠和 RET。比较正文、point、mark、隐藏范围、活动窗口和一次撤销后的状态。分别记录模式默认值和真实编辑错误。
2. 再测连续 kill/yank-pop、区域替换、前缀参数、宏中断、递归 minibuffer、isearch 退出、窗口历史、indirect buffer、narrow/widen。覆盖 TTY 和 Cocoa，键盘编码差异单列。
3. 单独跑外部文件变化、保存失败、崩溃恢复、编码与换行、跨文件 refile 中途失败。优先处理静默覆盖和撤销丢失。保留可恢复副本并验证重启后的文件内容。

`core.save-interrupt` 在保存两个文件的草稿后、发布前结束进程，启动第二个
进程恢复两份编辑，继续输入并在替换第一个文件后、清理草稿前退出。第三个
进程检查第一个文件可正常打开，另一个文件的外部修改和空草稿能分别保留。
Windows 和 Linux 的 `core.save-failures` 先替换同名同内容的文件，再改写
已有草稿，核对保存失败提示、其他草稿、重启后另存和新旧版本。
`core.staged-save` 另用独立进程改写目标和抢先创建新文件，限制测试进程
可写的文件大小，检查短写失败后不留下临时文件。

Windows 的 `core.windows-save-quota` 在单独的测试模块中编译原生保存代码，
让 Win32 写入一部分数据后返回配额错误，或在刷新、替换、另存时返回空间
耗尽错误。另测零字节写入和刷新后临时文件被截短。用真实临时目录检查
原文、未保存标记、前一份草稿、批量保存进度、重试和临时文件清理。
编辑器本身不含故障注入开关。仍需在隔离卷上分别测真实配额和整卷写满。

Linux 支持非特权用户命名空间时，可在仓库根目录运行以下附加测试。
它使用私有挂载命名空间和 64 KiB 的 tmpfs，不需要 sudo。

~~~sh
python3 test/core/save-full.py out/daily/revemacs out/daily/share/chez-emacs
~~~

WSL Debian 已分别把正文、草稿以及两者放到小盘上，复查实际空间耗尽时
的错误、原文、旧草稿、其他文件的保存状态、另存和临时文件清理。

macOS 可用以下命令复测。脚本创建两个临时 APFS 稀疏镜像，分别写满
128 MiB 容器和 2 GiB 容器中的 32 MB 配额卷。每次只填充新建的测试卷，
退出时卸载。macOS 27.3.1 arm64 上两种限制都返回 ENOSPC，正文、草稿、
两者同时写满三种布局均通过。另测正文保存失败后退出，释放占位文件，
重启从草稿恢复并保存到原路径。配额是 APFS 卷配额，未测按用户限额。

~~~sh
python3 test/core/save-apfs.py out/daily/revemacs out/daily/share/chez-emacs
~~~

## P1 优先补可复用的扩展能力

### D　Scheme 扩展能否独立交付

[扩展接口](EXTENSIONS.md) 已提供 `define-extension!`、事务、求值预算和按需加载。
`core.package-jobs` 在同一缓冲区启动两个同名进程会话，分别由两个本地包拥有。
Windows 和 Linux 均已验证重载失败后旧请求仍能完成、成功后丢弃旧请求，
连续重载 100 次不影响另一个包。`core.packages` 在两个工程中分别开启
`todo-notes-mode`，延迟输出直到切换文件，检查旧结果不会标注新文件。
重载失败要保留原有键位、标注和页面跳转，成功或卸载后两边都要清理。
用 `core.local-packages` 核对离线安装所需的依赖和最小配置。
`core.imenu` 对同名定义、缩窄范围和自定义索引验证 `imenu-list` 的预览和跳转。
`core.xml-elements` 和 `core.nxml` 覆盖 XML 嵌套同名标签、中文名称、跨行选区、
注释、CDATA、内部子集、命令取消以及缩窄视图。检查成对改名、扩展属性选区、
预览和撤销。自定义 Imenu 索引仍然优先。
在另一个项目重开大纲，按 `g` 仍然索引原缓冲区。关闭源文件后不再接受旧链接。

用 `revemacs --script test/core/profile-bench.scm <Scheme 库目录>` 单独测
加载默认配置和两次查询 Python 服务器。每个平台用同一个可执行文件，
交替运行新旧编译库各四次，每次五轮。对比 `9f449c5`，在另一棵工程
并行跑回归时，Windows x64 的配置加载中位数由 239 ms 降到 52 ms，
首次查询 61 ms。WSL Debian 的 PATH 共 42 项，30 项在挂载盘上，
配置加载中位数由 2.14 s 降到 48 ms，首次查询 707 ms。两边再次查询
都小于 0.02 ms。可选服务器的发现成本转移到相关语言的首次查询，
安装工具后用 `C-c , R` 重载配置。计时不包含启动进程和语言服务器。
`core.project-tools` 和 `core.language` 检查覆盖优先级、重载后重新选择
以及连接一个项目时不会为另一个项目的 Racket 文件提前选择服务器。

### E　补全、搜索和动作

`project-find-file` 在一次选择期间复用最近的候选集，退格时可直接恢复原有顺序。
运行 `revemacs --script test/core/project-picker-bench.scm <Scheme 库目录>`
生成十万条路径。再传一个项目绝对路径即可单独计时实际枚举。用十万条路径分别测量首次枚举、
逐字输入、退格、改写中间字符、切换过滤条件和取消。每次与全量匹配结果核对顺序。
分别记录 CPU 时间、内存和用户实际等待时间。另测中文组合输入、UTF-16 替换范围、
旧 LSP 回复、空结果和 snippet 占位符的一次撤销。

Windows x64 的 `windows` 预设下，新旧版本交替运行四组，每组五轮。
对比 `7f9a53e`，十万条合成路径的候选准备中位数由 297 ms 降至 28 ms，
累计分配量由 277 MB 降至 9.7 MB。输入 `network` 的七次筛选合计由
49 ms 降至 28 ms，沿原路退格七次由 287 ms 降至 0.012 ms。
改写和排除词的六次筛选合计由 152 ms 变为 147 ms，累计分配量由
7.9 MB 增至 10.2 MB。以上仅测筛选器，不含 Git 枚举、界面绘制和输入延迟。

对比 `8019f4c` 的筛选器，用相同的 Windows 可执行文件交替运行四组，
每组五轮。传入 `--common` 让 `src/modu` 的每个前缀都命中九万条路径。
逐字输入八次的中位数由 95 ms 降至 35 ms，累计分配量由 17.3 MB
降至 2.2 MB。退格八次由 73 ms 降至 0.02 ms，累计分配量由 13 MB
降至 3.6 KB。检查反复退格、乱序多词和排除词，包括同名文件、分解字符
和大小写折叠后变长的文件名。相同分数的路径保留遍历顺序。

单独测枚举时，用 `--script test/core/project-picker-bench.scm` 依次传入
编译后的 Scheme 库目录、Git 工程绝对路径和 `--enumerate-only`。
在 WSL Debian 的同一份十万文件工作树中，先预热文件系统缓存，
再用同一可执行文件交替启动新进程各九次。合并 Git 的有序路径段后，
重新列出并检查文件的耗时中位数由 1.63 s 降至 0.77 s，累计分配量由
121 MB 降至 93 MB。没有打开的 buffer。此次样本的相对路径与
`git ls-files --cached --others --exclude-standard -z | LC_ALL=C sort -zu`
逐字节一致。另用回归用例检查文件缺失、链接、嵌套仓库和已打开的文件。

用 `python3 test/core/project-latency.py --embedded` 依次传入编辑器、
Scheme 库目录和大型 Git 工程中的一个文件。这个手动测试只在临时 HOME
里写文件。WSL Debian 上同一棵十万文件工作树的十轮终端测量中，
从发送 `C-x p f` 到收到首屏提示的中位数为 1.26 s。输入 `s` 命中全部
路径时为 47 ms，退格为 0.37 ms。扫描提示出现后立即或再等 200 ms
发送 `C-g`，收到取消提示的中位数为 17 ms，最慢一次为 66 ms。
这些数字包括终端输出，不含真实显示器刷新。每次打开选择器都重新枚举，
文件系统缓存已预热。Win32 和 GTK 另用可控的慢 Git 进程测试取消和提前回车。

macOS 27.3.1 arm64 上，在独立 APFS 镜像创建 1,000 个目录，每个目录
100 个已跟踪的空文件，重新挂载后启动 `-nw`。进程启动至首条提示
105.77 ms，首次打开列表 1,503.79 ms，首次输入 `s` 3.47 ms。后续九轮
列表中位数 300.8 ms，十轮扫描取消中位数 8.99 ms，最慢 13.18 ms。
`--list0` 输出的 2,000,000 字节和 Git 清单完全一致。未清空系统缓存，
也没有测量重启机器后的首次读取。

Cocoa 专项用 `cmake --build --preset daily --target check-emacs-project`。
该目标单独创建临时 Git 项目，含一个 `entry.c` 和 99,999 个 `src*` 下的文件。
也可以给 `test/core/cocoa-project.py` 传入编辑器、UI 探针和 share 目录，
加 `--fixture` 重用同结构的测试项目，或加 `--renderer appkit` 对照。
计时从发送 Cocoa 事件到首次观察到对应控件状态，采样间隔 1 ms。
不包含物理按键和屏幕呈现。最后一轮另在扫描中排入 `ent`，检查只剩 `entry.c`。

macOS 27.3.1 arm64 上分别重新挂载同一 APFS 测试镜像，每种渲染器十轮。
单位为毫秒，启动指新进程到编辑视图就绪。首次列表从 `C-x p f` 到确认
十万条计数和首个文件。其余各列取中位数，重开取后九轮。过滤取消将
`C-g` 紧跟在未缓存的 `e` 后排入队列，扫描取消在显示省略号时发送。

| 渲染器 | 启动 | 首次列表 | 重开 | 首键 s | 退格 | 过滤取消 | 扫描取消 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Metal | 669.73 | 999.39 | 228.08 | 5.20 | 1.16 | 3.40 | 3.60 |
| AppKit | 248.64 | 993.70 | 228.56 | 7.25 | 1.97 | 4.14 | 3.82 |

改动前 Metal 预热五轮过滤取消中位数 8.24 ms。现在大列表每处理
8,192 个候选项检查一次队首取消键。启动时间波动较大，未清空系统缓存，
不能用单次启动数据比较两个渲染器。

对比 `613535c` 时用 WSL Debian 的十万条已跟踪路径（1,000 个目录，
每个 100 个空文件），预热文件系统缓存。用 `--list0` 替换
`--enumerate-only` 可输出以 NUL 隔开的相对路径。两版结果均与上面的
Git 清单逐字节一致。同目录的相邻文件共享父目录检查，仍逐个检查文件。
十轮，每轮交换新旧版本的先后顺序，分别启动新进程。每版每轮枚举一次，
终端测试在文件名后传 `s 2` 测两次，分别立即取消和延迟 200 ms 取消。

| WSL 热缓存中位数 | 613535c | 改动后 |
| --- | ---: | ---: |
| 枚举耗时（各 10 次） | 1.16 s | 1.07 s |
| 枚举累计分配量 | 96.6 MB | 76.3 MB |
| 首屏（各 20 次） | 1133 ms | 1099 ms |
| 扫描中取消 | 14.8 ms | 15.5 ms |
| 首键 `s` | 19.0 ms | 21.4 ms |

表中数据在 Windows 构建和测试结束后采集。20 对首屏样本中有 11 对
更快。取消最慢一次从 48.6 ms 降到 32.5 ms，中位数略有上升。此前与
Windows 构建和测试同时运行时，同样轮数的首屏中位数从 1.36 s 降到
1.21 s，首键从 20.0 ms 升到 29.2 ms。分配量下降较稳定，首屏耗时受
负载影响大。仍需测冷缓存和原生桌面，并单独排查首键延迟。

也可以在文件名后传入 `src/modu`，等待每次击键的终端输出再发下一键。
在同一工作树上单独运行新旧版本各十轮，逐字输入的耗时中位数由
203 ms 降至 95 ms，退格由 125 ms 降至 2.2 ms。每版各 80 次按键，
单键输入的第 95 百分位由 60 ms 降至 34 ms，退格由 36 ms 降至 8 ms。
两组首屏中位数分别为 0.70 s 和 1.11 s，取消为 14 ms 和 26 ms。
两步均发生在筛选前，受主机负载影响大，需单独交替测量。

在 Win32 或 GTK 下运行 `--script test/core/desktop-picker.scm <Scheme 库目录> 5`。
用空查询、`s`、`network`、`s`、空查询循环五轮。对比 `2842f54`，
从 2,500 条返回十万条时，把结果交给原生列表的耗时中位数在 Windows x64
从 84 ms 降到 1.0 ms，在 WSL Debian GTK 3 / Xvfb 从 471 ms 降到
108 ms。GTK 连续两次都返回十万条时，可沿用原模型，中位数从 541 ms
降到 0.054 ms。列表按需取可见标签，匹配顺序和可选范围不变。
这里仅统计 `publish`，不含筛选、后续事件循环和合成器显示。
另用键盘测试从末行移动、同长度替换、缩短、空列表取消和重新打开。

本轮用相同的五轮序列从 2,500 条恢复到十万条。Win32 x64 的
`publish` 和随后一次 `pump` 的中位数分别为 1.10 ms 和 3.67 ms，
WSL Debian GTK 3.24 / Xvfb 分别为 84.24 ms 和 79.95 ms。
该脚本使用已生成的候选，首次遍历磁盘和第一个结果到屏幕的时间需另测。

Windows x64 上用 `--script test/core/desktop-rows.scm --buffers` 在
1,000 个标签间每轮切换 20 次。九轮中位数从 `13404af` 的 410 ms
降到 5 ms。计时从提交已有的标签名称开始，只包括更新原生标签列表，
不含生成名称、展开菜单和绘制屏幕。用 `core.windows-window`
检查打开 Buffers 时的选中项、未保存标记、中文、& 字符和关闭后的序号。

### F　代码开发和大型项目

Windows x64 与 WSL Debian 已使用 Tree-sitter 0.25.10 和 C++ 语法库 0.23.4
运行 `core.chez-grammar` 对应的脚本。检查了含空格和中文的语法库目录、
预处理指令、增量修改后的字符位置、切换无效目录和 512 KiB 边界。
复跑时显式设置 `EMACS_TEST_GRAMMAR_DIR` 并检查日志中的 `Real cpp grammar`。

对照 major modes、Tree-sitter、Eglot、Flymake、Xref、project.el、编译与调试。现有解析器可选，src/core/chez-syntax.cpp 对超过 512 KiB 的输入回退。先验证实际加载的 grammar，比较阈值上下的高亮、缩进和单键成本。

为两个真实 C++ 项目用 `project-default!` 配置不同的缩进、构建目录和 clangd 参数。
分别在有无 C++ grammar 时检查 `#ifndef`、`#define` 和 `#endif`。重复执行 `eglot-ensure`，
在请求进行中切换项目，核对诊断、重命名预览、格式化、编译跳错和撤销。
在同一根目录同时启动两个任务。取消其中一个，再次启动并检查日志、错误跳转
和上次使用的命令。`core.build-jobs` 已覆盖同一目录的并行任务和独立取消。
`core.build` 在有对应工具时用 Make、Ninja 和 CMake 创建带空格和中文的独立构建目录，
核对同名源文件、相对行号上的错误与警告、修改、撤销和重新构建。
GNU Make 测试用 `-j2` 同时进入两个子目录，一条相对路径只有一个匹配，
另一条在两边和根目录都存在。取消后从日志重新选文件，核对只修改选中的
版本，再反向跳转。未确定来源的行不在源文件旁标记。
另用递归 Make 调用 Ninja，分别输出 1,200 行和超过 256 KiB 的单行。
根目录、子目录和编译目录都有同名文件。验证正反向跳转、退出子目录
和实际保存。Windows 和 Linux 的 `core.build-jobs` 另测逐字节输入
中文路径、转义序列、预览半行和超长行后的路径解析。
`core.clang-format` 覆盖反向选区、CRLF、相邻行预览和过期结果。若已安装
`clang-format`，再用临时的 `.clang-format` 文件运行相同的测试。

## P2 按实际使用频率推进

| 编号 | 工作流与参照 | 首个验收场景 |
| --- | --- | --- |
| G1 | Org、Org-roam、org-super-agenda、Babel | 临时多文件库 capture → refile → agenda → clock → archive → 重开，核对 ID、链接、时间和重复项。再评估反链索引、导出和公式。已有模块见 [Org](ORG.md) |
| G2 | Magit、Transient、Ediff、Dired、WDired | 已有状态、hunk、分支与 stash。用临时仓库测试同文件部分暂存、外部变动、冲突解决、交互式 rebase 和批量改名失败恢复。先补最易误写的一项 |
| H | TRAMP、vterm、Eshell、daemon/client | 复用 [原生 SSH](REMOTE.md)，在授权测试机验证高延迟、断线重连、远端冲突、中文终端与多客户端。先确保断线不丢未保存内容。无测试机时报告模拟覆盖范围 |

邮件、RSS、PDF、笔记数据库、多光标及模态编辑可分别评估 mu4e/Gnus、Elfeed、PDF Tools、Denote、multiple-cursors、Evil 的工作流。只有明确日常需求后才进入实施队列。

## 集成检查

按 [INSTALL](../INSTALL) 配置依赖。在仓库根目录选择对应平台的预设。

```powershell
# Windows x64 Developer PowerShell
cmake --preset windows
cmake --build --preset windows
ctest --preset windows --output-on-failure
```

macOS 和 Linux 使用以下命令。

```sh
cmake --preset daily
cmake --build --preset daily
ctest --preset daily --output-on-failure
```

以下附加检查需要 macOS 图形会话。真实 SSH 测试要求见 [远程开发](REMOTE.md)。

```sh
cmake --build --preset daily --target check-chez-metal
cmake --build --preset daily --target check-emacs-ui
cmake --build --preset daily --target check-emacs-gui
cmake --build --preset daily --target check-emacs-metal
cmake --build --preset daily --target check-emacs-input
```

十万路径测试单独运行 `cmake --build --preset daily --target check-emacs-project`。
该目标会创建并清理十万个临时文件。耗时分布见
[连续按键](METAL.md#repeated-jumps-and-the-scroll-timer) 和
[30 分钟 Org 回放](METAL.md#thirty-minute-org-replay)。

每个功能先跑针对性用例，集成时跑全套。性能采样关闭截图、GPU 验证和调试层。最终交付按已验证、部分支持、缺失、有意差异、尚未验证分类，并给出当前最慢的三个操作及证据。

### macOS 接手顺序

1. 在图形会话中用 `daily` 构建。先运行下面的 [Capture 专项检查](METAL.md)，
   对照分屏和复用窗口的截图。用 Solarized 再试中文输入、选择、保存与取消，
   检查标尺是否遮挡正文、光标或选区。
2. 用上文的 3,500 行 Org 样本和 `scheme/DAILY.md` 对照。分别记录物理
   Home / End 与 `C-a` / `C-e` 的实际落点和耗时，区分行内移动和整页滚动。
   关闭截图后分别用 Metal 和 AppKit 测试。Win32 的局部重绘只改了 Direct2D。
3. 在 1× 和 2× 屏幕上混排 Org、行号与终端，检查缩放过程、输入法候选窗、
   拖选与换窗后的第一键。另用隔离卷测配额耗尽，用独立 Linux 主机做
   [OpenSSH 回归](REMOTE.md#real-openssh-checks)，单独记录跨机结果。

```sh
snapshots="$(mktemp -d)"
echo "$snapshots"
CHEZ_TEST_SNAPSHOT_DIR="$snapshots" CHEZ_UI_ONLY_CAPTURE=1 \
  cmake --build --preset daily --target check-emacs-ui
```
