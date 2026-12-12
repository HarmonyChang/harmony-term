# ROADMAP

## 当前状态

- **阶段**：M0–M5（全部本地开发与全局审查修复）已完成并验证通过，已就绪面向 GitHub（`https://github.com/HarmonyChang/harmony-term.git`）开源发布；下一步等待 **M6（真实服务器验收）**。
- **详细计划**：[docs/development-plan.md](docs/development-plan.md) 
- **决策依据**：[docs/decisions.md](docs/decisions.md) 

## 里程碑

| 阶段 | 内容 | 状态 |
| --- | --- | --- |
| M0 | 项目骨架：Xcode 工程、Core 包、SwiftTerm `1.99.4` 依赖、构建入口 | 已完成 |
| M1a | 最小可用终端：极光青主题、主窗口骨架、会话读写与编辑表单、本地 Shell 与 SSH 标签 | 已完成 |
| M1b | 完整终端体验：4 套主题、WindTerm / ssh config 导入、保活重连、`⌘K`、设置、矢量图标 | 已完成 |
| M2 | 凭据保险库 + 主密码 + 锁屏 + askpass 认证桥 | 已完成 |
| M3 | SFTP 客户端 + 文件面板（样式 A）+ 独立双栏窗口（样式 B）+ 传输队列 | 已完成 |
| M4 | 内置文本编辑器 | 已完成 |
| M5 | 打磨：Touch ID、ProxyJump、端口转发、分屏、会话日志、快捷命令 | 已完成 |
| M6 | 真实服务器验收 | 待开始 |

## 进行中

（无）

## 下一步：M6

- [ ] 在真实测试服务器逐项验收 M1–M5 全部功能（写入类测试仅在 `/tmp/harmony-term-test/` 下进行）
- [x] 发布首个 GitHub Release（`v0.1.0`）
- [ ] 根据实际服务器使用反馈持续完善交互与稳定性

## 待确认

- Touch ID（已验证结论）：当前采用 ad-hoc Sign to Run Locally 本地签名，因此通过 `LAContext` 生物识别结合仅驻留内存的 `CredentialVault.SealedSessionSecret`（随机 256-bit AES-GCM 密钥密封临时副本，绝不落盘；冷启动仍需主密码，锁屏期间保险库原始密钥已从内存清零）。
- SwiftTerm 与真实服务器体验：中文输入法与宽字符表现、4 套主题实际观感及真实主机联调，待 M6 真实服务器环境验收确认。

## 最近完成

- 2026-12-12 11:57 完成源码 Review 四项安全与交互细节修复及 `v0.1.4`（Build `5`）版本升级、文档同步与 GitHub Release 产物打包：在 [LockScreenView.swift](App/Views/LockScreenView.swift) 补充恢复密钥导出报错展示、以 `0600` 原子属性创建导出文件并在解锁/改密后清空 `@State` 密码；在 [DualPaneFileWindowView.swift](App/Views/DualPaneFileWindowView.swift) 为锁屏底层视图增加 `.disabled` 并接入当前窗口恢复密钥回调；在 [VaultSecuritySheets.swift](App/Views/VaultSecuritySheets.swift) 支持重置方式双向切换并在重置/恢复完成后清空密码与确认文本；在 [CredentialVault.swift](Packages/HarmonyTermCore/Sources/HarmonyTermCore/Vault/CredentialVault.swift) 确保写库目录收紧至 `0700`；升级工程与兜底版本号至 `0.1.4`（Build `5`），同步中英文 `README` 与 `ROADMAP.md`，生成并校验 `HarmonyTerm-0.1.4-arm64.dmg`、`HarmonyTerm-0.1.4-arm64.zip` 与 `SHA256SUMS.txt`。
- 2026-12-12 11:42 改造远端深目录精简启动包装以保留服务器 MOTD 欢迎与更新信息（本地未提交）：保持默认「保留 2 级」配置不变，更新 [SSHCommandBuilder.swift](Packages/HarmonyTermCore/Sources/HarmonyTermCore/SSH/SSHCommandBuilder.swift) 中 `compactPromptRemoteCommand(depth:)` 在不改动任何远端服务器文件的前提下，遵守 `$HOME/.hushlogin` 并按序只读输出 `/run/motd.dynamic`（或 `/var/run/motd.dynamic`）、`/etc/motd`（软链去重）、`/run/motd.d/*` 与 `/etc/motd.d/*` 后再 `exec "${SHELL:-/bin/sh}" -l`；同步更新 [SettingsView.swift](App/Views/SettingsView.swift) 终端设置说明文案（真实 Linux 服务器实机联调待用户验收）。
- 2026-12-11 19:27 修复左侧会话分组标题 `SidebarGroupHeader` 点击热区仅局部生效的问题（本地未提交）：在 [SidebarView.swift](App/Views/SidebarView.swift) 中为分组标题 `Button` 内部 `HStack` 补充 `.frame(maxWidth: .infinity, alignment: .leading)` 与 `.contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))`，并微调折叠箭头尺寸（`10pt`、`14×14`）与垂直内边距（`6pt`），使点击图标、分组名称、行内空白区及数量角标均可折叠/展开（桌面实机试用与观感待用户进一步确认）。
- 2026-12-11 14:03 完成方案 A 凭据保险库四层安全重构（本地未提交）：升级 [CredentialVault.swift](Packages/HarmonyTermCore/Sources/HarmonyTermCore/Vault/CredentialVault.swift) 至兼容旧 `HTV1` 的 `HTV2` 双层密钥封装格式并引入 `RecoveryKeyCodec` 一次性恢复密钥，支持首次建库/手动生成、改密保留恢复密钥与忘密码无损重设；彻底移除锁屏遮罩和解锁弹窗的重置按钮并为设置窗口接入锁屏覆盖保护；将重置收口至「设置 → 安全 → 危险操作与加密备份」，强要求当前主密码或 macOS 系统级身份验证（`LAContext` `.deviceOwnerAuthentication`）及输入 `RESET`，重置前强制终止全部终端/编辑器/SFTP/双栏窗口与后台 Socket，并自动将原密文归档至 `vault-backups/*.bin.bak`（支持验证原密码无损恢复）。
- 2026-12-10 21:02 完成 `v0.1.3`（Build `4`）版本升级、文档同步与 GitHub Release 产物打包：升级工程 `MARKETING_VERSION` 为 `0.1.3`（Build `4`）及界面兜底版本号，同步中英文 `README` 与 `ROADMAP.md`，生成并校验 `HarmonyTerm-0.1.3-arm64.dmg`、`HarmonyTerm-0.1.3-arm64.zip` 与 `SHA256SUMS.txt`。
- 2026-12-10 10:57 修复打开新连接自动显示右侧文件面板及隐藏文件面板导致终端空白的问题：将 `isFilePanelVisible` 由全局共享状态改为按 `TerminalTabModel` 独立管理（默认 `false`）；使用 `AnyLayout` 固定 `MainWindowView.workspaceStage` 与 `terminalStage` 中主终端容器的结构身份，避免显隐文件面板、切换停靠边或分屏时重建 `TerminalHostNSView`；并在 `TerminalContainerView` 补充 `instanceID`、`dismantleNSView` 与 `viewDidMoveToWindow` 防旧宿主抢占及焦点恢复保护。
- 2026-12-09 21:20 完成两轮改动 Code Review 修复与本地覆盖部署：修复窗口级悬浮快速提示与系统 `.help()` 双重重叠、打开菜单或失焦时浮层不收起及悬停状态切换文案未实时刷新问题；将重命名确认弹窗内聚进 `RemoteNamePromptSheet`（抽取 `RemoteNamePromptSheet.ConfirmationSpec.remoteRename` 复用逻辑），消除关闭 Sheet 触发父视图 Alert 的竞争条件；调优文件列表列宽默认值与自适应断点，消除默认 360pt 面板下的横向溢出并支持路径栏 `Esc` 撤销编辑；限定精简目录包装回退仅在建连初期异常退出时触发，防止长空闲断连误回退，并在底部状态栏菜单补齐“精简为 3 级”即时应用项。
- 2026-12-09 20:53 完成终端提示符深目录精简显示功能：在 `AppSettings` 与 `Session` 新增精简层级配置（默认保留 2 级，支持关闭 / 1 / 2 / 3 级及单会话独立覆盖），在 `SSHCommandBuilder` 实现远端 Bash 原生 `PROMPT_DIRTRIM` 包装、受限环境异常退出自动回退标准登录模式、本地 Zsh 轻量 shim 精简（保留原 `ZDOTDIR` 与 `HISTFILE`）及手动触发即时切换指令，并在设置“终端”页、会话编辑、底部状态栏菜单与 `⌘K` 命令面板提供管理与即时应用入口。
- 2026-12-09 20:37 完成 5 项界面交互与文件操作安全优化：新增顶栏/侧边栏/文件面板悬浮快速提示（160ms 延迟）；文件面板与双栏窗口支持可编辑目录路径栏、相对/波浪号路径跳转及右键复制目录与文件完整路径；支持侧边栏、终端上下/左右分栏、右侧/底部文件面板与双栏 SFTP 分割线手动拖拽调节及双击复位；实现文件列表按宽度自适应显示名称、大小、权限、所有者（`owner:group`）与修改时间，支持列宽拖拽与全列横向滚动切换；为删除、修改权限、重命名（含覆盖重名警告）、上传及拖拽上传、切换覆盖策略和编辑器强制覆盖接入敏感操作确认弹窗。
- 2026-12-09 10:32 完成 `v0.1.2`（Build `3`）版本升级、文档同步与 GitHub Release 产物打包：升级工程 `MARKETING_VERSION` 为 `0.1.2`（Build `3`）及界面兜底版本号，同步中英文 `README` 与 `ROADMAP.md`，生成并校验 `HarmonyTerm-0.1.2-arm64.dmg`、`HarmonyTerm-0.1.2-arm64.zip` 与 `SHA256SUMS.txt`。

- 2026-12-08 23:23 完成侧栏分组折叠、复制会话同步凭据与终端标签自定义名称三项功能：
  - **侧栏分组折叠与持久化**：新增 `AppState` 折叠状态持久化（`harmonyterm.sidebar.collapsedGroups.v1`）与 `SidebarGroupHeader` 可折叠分组标题栏（带分组内会话数量胶囊、悬停高亮与右键「展开/折叠当前、展开全部、折叠全部」菜单）；搜索过滤期间自动展开全部匹配分组，新建或复制会话落在已折叠分组时自动展开。
  - **复制会话同步复制保险库凭据**：在 `CredentialVault` 新增 `copyCredentials(from:to:)` 原子复制密码与私钥口令；在 `AppState.duplicateSession` 中检测锁定的凭据保险库并先引导输入主密码解锁，解锁后自动完成会话复制与凭据同步。
  - **终端标签页自定义名称**：为 `TerminalTabModel` 补充 `defaultTitle` / `customTitle` 与 `setCustomTitle(_:)`（编辑底层会话配置时保持自定义名称不被覆盖），并在右侧标签胶囊栏支持双击或右键「重命名标签 / 恢复默认名称」（同步接入 `⌘K` 命令面板）。

- 2026-12-01 21:00 完成 `v0.1.1`（Build `2`）版本升级、文档同步与 GitHub Release 产物打包：升级工程 `MARKETING_VERSION` 为 `0.1.1`（Build `2`）及界面兜底版本号，同步 `AGENTS.md`、中英文 `README` 与 `ROADMAP.md`，生成并校验 `HarmonyTerm-0.1.1-arm64.dmg`、`HarmonyTerm-0.1.1-arm64.zip` 与 `SHA256SUMS.txt`。

- 2026-12-01 20:21 完成全应用悬停指针反馈与终端输入/SSH 网络卡顿排查优化：
  - **全应用悬停指针与高亮反馈**：新增 [App/Views/InteractivePointerModifier.swift](App/Views/InteractivePointerModifier.swift)（封装基于原生 `.pointerStyle(.link)` 的 `pointingHandCursor`、`interactiveHover` 与 `interactiveRowHover`，禁用态自动还原默认箭头，全部沿用主题 token 零硬编码色值），全面覆盖主窗口标签栏与工具栏、侧栏会话行与底部按钮、命令面板、快捷命令、文件面板与双栏文件行、远程编辑器与设置主题卡片及所有弹窗控件。
  - **SSH 队列标记与主线程延迟优化**：确认高延迟抖动主要源于远端网络链路及 macOS OpenSSH 默认 `IPQoS=ef cs0`（DSCP EF 标记在部分 Wi-Fi/宽带/云链路上易被限速丢包），在 `SSHCommandBuilder.buildCommonSSHArguments` 统一加入 `-o IPQoS=none`；同步移除 `AppState` 全局按键监听的逐键 `Task` 分配与多余 `@Observable` 通知，将 `TerminalTabModel` 输入时间戳、`hasReceivedUserInput` 标记为 `@ObservationIgnored`，对终端标题/目录回调去重，并将 `REC` 会话录制日志清洗落盘移至低优先级后台串行队列。

- 2026-12-01 19:53 完成自动重连每秒动态倒计时与主题排序调整：
  - 扩展 `ConnectionState.reconnecting` 携带剩余秒数，断开重连等待期间通过每秒心跳同步更新状态栏、悬浮提示横幅（等宽数字 `monospacedDigit`）及终端当前行就地倒计时（`\r\u{1B}[2K`）；在取消或网络恢复加速重连时平滑清除倒计时行；
  - 将新增 4 套低疲劳主题调至已有 4 套（`极光青 Aurora` 默认 -> `石墨 Graphite`）之后，保持默认仍为极光青。

- 2026-12-01 14:55 完成四项高频使用体验与视觉打磨：
  - **标签关闭防误触确认**：点击终端标签栏叉号或 `⌘W` 时触发确认弹窗（保留终端内输入 `exit` 正常退出自动无感关闭行为），含分屏窗格一并关闭提示。
  - **新增 4 套日常护眼低疲劳主题**：扩展 `ThemeID`、`ThemeCatalog` 与 `AppIconRenderer` 至 8 套主题，新增**经典暗灰 One**、**北欧灰蓝 Nord**、**柔雾蓝紫 Catppuccin**、**护眼暖灰 Gruvbox**（全套深/浅双模式 + Dock 图标联动），并优化设置页主题卡片终端缩略图预览。
  - **统一会话编辑表单与输入框风格**：为 `NoAutoFillSecureField` 新增 `.groupedForm` 无边框右对齐样式以消除私钥口令与登录密码框视觉割裂；精简私钥路径、工作目录与跳板机标签，通过占位提示与问号浮窗说明 ProxyJump 格式。

- 2026-11-27 16:06 完成 `v0.1.0`（Build `1`）打包与首个 GitHub Release 发布准备：生成包含 `.dmg`（拖拽安装镜像）、`.zip`（保留代码签名与扩展属性归档）与 `SHA256SUMS.txt` 的 Release 产物。

- 2026-11-27 15:59 修复退出应用后 OpenSSH `ControlMaster` 后台残留与孤立 socket 问题：
  - 将 `AppState.terminateObserver` 退出清理从异步 `Task` 改为基于 `NSApplicationDelegate.applicationShouldTerminate` 与 `MainActor.assumeIsolated` 的同步退出清理（含幂等防重入）；
  - 当退出时仍存在存活的 `ControlMaster` socket、活动传输任务或未保存的远程编辑器标签时，弹出原生退出确认框并在确认「退出并清理」后同步终止连接与 socket；
  - 为 `ControlMasterRegistry` 增加 `1.5–2.0` 秒短超时防卡死、`liveSocketPaths` 盘活校验与控制目录遍历兜底清理；在 `AskpassBridgeServer` 启动建连时自动清理对应进程已退出的历史 `ap-*.sock`。

- 2026-11-27 14:43 完成第二轮代码审查边界修复与开源基线文档整理：
  - **SFTP 与编辑重连生命周期修复**：拆分 `askpass` 票据吊销与待保存凭据清理逻辑，在 SFTP 认证成功连接后及时落盘待保存凭据；调整编辑会话重连流程，保留 `FileManagerModel` 实例以防止已打开的远程 `EditorTabModel` 丢失底层连接引用，并在存在活跃文件面板或双栏窗口时自动重连 SFTP。
  - **并发超时、编辑器与 UI 细节修复**：将 `AskpassBridgeServer` 交互超时判定收敛至 `Box.stateLock` 原子裁决并区分超时文案；调整 `CodeEditorNSView` 文本同步时行号偏移计算顺序并改用 `lineRange` 兼容多种换行符；为 `DualPaneFileWindowView` 补充“全局密码锁未解锁”提示与解锁入口；清理无用状态与过期更新提示并精简 `AppSettings` 冗余字段。
  - **开源仓库与文档清理**：删除立项前调研归档并清理个人环境记录，统一中英文 README、项目决策与路线图至公开开源基线。

- 2026-11-27 14:28 完成第一轮全局安全与并发审查修复、固定开源仓库地址及本地测试剥离：
  - **安全与崩溃边界修复**：为双栏文件窗口补充锁屏覆盖与开窗前解锁校验；在 SFTP 路径解析与传输引擎补充单组件与前缀路径穿越校验；在 App、helper、Unix socket 服务端与 SFTP 客户端全面启用 `SIGPIPE` 防护；修复上传路径异常分支文件描述符双关问题。
  - **SSH / 逻辑 / 并发 / 性能修复**：统一 SSH 参数构建并加入 `--` 终止符与前导 `-` / 空白字符校验；异步化端口转发与 `ControlMaster` 退出控制；修正自动重连 5 次退避与认证取消拦截；优化编辑器行号标尺裁剪与二分行偏移索引，并清理第一轮历史死代码。
  - **开源基线对接**：固定 GitHub 仓库与更新检查地址为 `HarmonyChang/harmony-term`，将单元测试目录设为仅本地保留（已写入 `.gitignore`），完成中英文开源文档。

- 2026-11-26 23:44 完成 M0–M5 核心功能开发与集成打磨：交付基于 OpenSSH `ControlMaster` 复用的多标签终端与分屏、PBKDF2-SHA256 + AES-GCM 全局凭据保险库与 `harmony-askpass` 认证桥、多请求流水线 SFTP v3 双模式文件管理与断点续传、支持语法高亮与行级 Diff 的远程文本编辑器，以及 ProxyJump、端口转发、会话日志、快捷命令与 4 套主题自适应图标。

## 最近验证

- 2026-12-12 11:57 完成 `v0.1.4`（Build `5`）Review 修复后全量构建、加密回归测试、签名与 Release 产物校验：`App/Views`、`App/Editor`、`App/Terminal` 零硬编码 `Color`/`NSColor`、`App/` 零 `SecureField`；`swift build --package-path Packages/HarmonyTermCore` 通过（`1.21s`）；沙箱回归测试通过 `HTV2` 建库、`0700` 目录与 `0600` 密文权限、改密保留恢复密钥、恢复密钥轮换与旧密钥作废、`0600` 备份及无损恢复；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码警告；`.tmp/run/HarmonyTerm.app`（`CFBundleShortVersionString=0.1.4`、`CFBundleVersion=5`）通过 `codesign --verify --deep --strict`；生成并校验 `HarmonyTerm-0.1.4-arm64.dmg`（`4.9M`、`hdiutil verify` 有效）与 `HarmonyTerm-0.1.4-arm64.zip`（`4.2M`），`shasum -a 256 -c SHA256SUMS.txt` 全部 `OK`；用户已在实机验证 MOTD 与深目录精简及侧栏分组折叠后确认发版。
- 2026-12-12 11:42 完成 MOTD 保留包装命令静态扫描、本地多 Shell 沙箱实测、全量编译与签名校验：`App/Views`、`App/Editor`、`App/Terminal` 零硬编码 `Color`/`NSColor`、`App/` 零 `SecureField`；`swift build --package-path Packages/HarmonyTermCore` 通过（`1.27s`）；通过链接 `HarmonyTermCore` 在本地实测 `compactPromptRemoteCommand(depth: 2)` 原样命令跨 `/bin/sh`、`/bin/bash`、`/bin/zsh`、`/bin/tcsh` 均零错误退出且正确传递 `PROMPT_DIRTRIM=2` 与清理临时变量 `_ht_dyn`/`_ht_f`，并完成 4 组隔离沙箱场景（多级 MOTD 合并输出、`etc/motd` 软链去重、`/var/run/motd.dynamic` 回退无报错、`.hushlogin` 静音）全部通过；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码警告；Release 暂存应用包通过 `codesign --verify --deep --strict`；本机当前未运行 `HarmonyTerm` 与 `ssh [mux]` 进程，待用户确认覆盖安装并连接真实 Linux 服务器验收 MOTD 展示效果。
- 2026-12-11 19:27 完成侧栏分组标题点击热区修复静态扫描、全量编译与签名校验：`App/Views`、`App/Editor`、`App/Terminal` 零硬编码 `Color`/`NSColor`、`App/` 零 `SecureField`；`swift build --package-path Packages/HarmonyTermCore` 通过（`0.36s`）；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码警告；已更新并校验 Release 暂存应用包（`codesign --verify --deep --strict` 通过）；修改前离屏 `NSWindow` 合成鼠标事件测试对比了同名布局修复前（间距/空白 `MISS`）与整行 `contentShape` 方案（全行 9 点全 `HIT` 且搜索禁用态全 `MISS`）；当前 `/Applications/HarmonyTerm.app`（PID `3929`）仍在运行且无活跃 SSH mux 进程，未覆盖正式安装目录，桌面实机点击手感与观感待用户更新后验收。
- 2026-12-11 14:03 完成方案 A 凭据保险库重构静态扫描、全量编译与加密全链路实测：`App/Views`、`App/Editor`、`App/Terminal` 零硬编码 `Color`/`NSColor`、`App/` 零 `SecureField`；`swift build --package-path Packages/HarmonyTermCore` 通过（`0.24s`）；独立沙箱目录实测覆盖 `HTV1` 旧库兼容解锁与升级 `HTV2`、`HTV2` 建库/改密保留恢复密钥、容错恢复密钥无损重设与旧密钥作废、`verifyMasterPassword`、以及 `0600` `.bak` 归档与密码校验无损恢复（全部 4 组测试通过）；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码警告；`.tmp/run/HarmonyTerm.app` 通过 `codesign --verify --deep --strict`；本机当前无 `HarmonyTerm` 与 `ssh [mux]` 进程运行，待用户确认后覆盖 `/Applications/HarmonyTerm.app` 并实机验收 UI 流程。
- 2026-12-10 21:02 完成 `v0.1.3`（Build `4`）全量构建、签名与 Release 产物校验：`swift build --package-path Packages/HarmonyTermCore` 通过（`0.42s`）；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码编译警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色、`App/` 零原生 `SecureField` 残留；已生成并校验 `.tmp/run/HarmonyTerm.app`（`CFBundleShortVersionString=0.1.3`、`CFBundleVersion=4`，`codesign --verify --deep --strict` 通过；此前修复版 `/Applications/HarmonyTerm.app` PID `21037` 正在运行中故跳过二次覆盖）；生成 `HarmonyTerm-0.1.3-arm64.dmg`（`4.8M`）与 `HarmonyTerm-0.1.3-arm64.zip`（`4.1M`）并完成 `hdiutil verify` 与 `shasum -a 256 -c` 校验。
- 2026-12-10 10:57 完成终端显隐与文件面板隔离修复后的静态扫描、编译、覆盖安装与启动验证：`App/Views`、`App/Editor`、`App/Terminal` 零硬编码 `Color`/`NSColor`、`App/` 零 `SecureField`；`swift build --package-path Packages/HarmonyTermCore` 通过（`0.56s`）；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码警告；`.tmp/run/HarmonyTerm.app` 与已覆盖安装的 `/Applications/HarmonyTerm.app` 均通过 `codesign --verify --deep --strict`；已通过 `open -a /Applications/HarmonyTerm.app` 启动（PID `21037`），界面与交互表现待用户实机试用验证。
- 2026-12-09 21:20 完成两轮改动与 Review 修复后的全量编译、签名、覆盖安装与启动验证：`App/Views`、`App/Editor`、`App/Terminal` 零硬编码 `Color`/`NSColor`、`App/` 零 `SecureField`；`swift build --package-path Packages/HarmonyTermCore` 通过（`0.25s`）；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码警告；`.tmp/run/HarmonyTerm.app` 与已覆盖安装的 `/Applications/HarmonyTerm.app` 均通过 `codesign --verify --deep --strict`；已通过 `open -a /Applications/HarmonyTerm.app` 启动新版应用（PID `5940`），等待用户实机试用验收。
- 2026-12-09 20:53 完成终端提示符深目录精简静态扫描、全量编译与本地多 Shell 实测：`App/Views`、`App/Editor`、`App/Terminal` 零硬编码 `Color`/`NSColor`、`App/` 零 `SecureField`；`swift build --package-path Packages/HarmonyTermCore` 通过；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码警告；本地脚本实测通过 `SSHCommandBuilder` 包装命令、Zsh shim 四文件 `zsh -n` 语法校验及 `/bin/sh`、`/bin/bash`、`/bin/zsh`、`/bin/tcsh` 渲染与恢复验证；已更新 `.tmp/run/HarmonyTerm.app` 并通过 `codesign --verify --deep --strict`；检测到 `/Applications/HarmonyTerm.app`（PID `2809`）仍在运行，未覆盖正式安装目录，远端真实服务器与 UI 交互表现尚待上机试用。
- 2026-12-09 20:37 完成本地未提交改动静态扫描与全量构建验证：`App/Views`、`App/Editor`、`App/Terminal` 零硬编码 `Color`/`NSColor`、`App/` 零 `SecureField`；`swift build --package-path Packages/HarmonyTermCore` 通过（`0.25s`）；`xcodebuild` Debug 与 Release（`arm64`）均构建成功且零 Swift 源码编译警告；已生成并校验 `.tmp/run/HarmonyTerm.app`（`codesign --verify --deep --strict` 通过）；因当前 `/Applications/HarmonyTerm.app`（PID `2809`）与远端 SSH/SFTP 会话仍在运行，未覆盖正式安装目录，交互与视觉表现尚待实机试用验证。
- 2026-12-09 10:32 完成 `v0.1.2`（Build `3`）全量构建、签名、本地更新与 Release 产物校验：`swift build --package-path Packages/HarmonyTermCore` 通过（`0.32s`）；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零 Swift 源码编译警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色、`App/` 零原生 `SecureField` 残留；已部署并校验 `.tmp/run/HarmonyTerm.app` 与 `/Applications/HarmonyTerm.app`（`CFBundleShortVersionString=0.1.2`、`CFBundleVersion=3`，`codesign --verify --deep --strict` 均通过）；生成 `HarmonyTerm-0.1.2-arm64.dmg`（`4.5M`）与 `HarmonyTerm-0.1.2-arm64.zip`（`3.8M`）并完成 `hdiutil verify` 与 `shasum -a 256 -c` 校验。

- 2026-12-09 08:39 完成分组折叠、复制会话凭据与标签自定义名称全量编译及本地部署验证：`swift build --package-path Packages/HarmonyTermCore` 通过（`3.84s`）；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零 Swift 源码编译警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色、`App/` 零原生 `SecureField` 残留；已部署至 `.tmp/run/HarmonyTerm.app` 与 `/Applications/HarmonyTerm.app`（`codesign --verify --deep --strict` 均通过）并调用 `open` 发起打开，三项 UI 交互已由用户本地实机试用验收。

- 2026-12-01 21:00 完成 `v0.1.1`（Build `2`）全量构建、签名与 Release 产物校验：`swift build --package-path Packages/HarmonyTermCore` 通过（`0.27s`）；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零项目 Swift 编译警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色、`App/` 零原生 `SecureField` 残留；已部署并校验 `.tmp/run/HarmonyTerm.app` 与 `/Applications/HarmonyTerm.app`（`CFBundleShortVersionString=0.1.1`、`CFBundleVersion=2`，`codesign --verify --deep --strict` 均通过）；生成 `HarmonyTerm-0.1.1-arm64.dmg`（`4.4M`）与 `HarmonyTerm-0.1.1-arm64.zip`（`3.8M`）并完成 `hdiutil verify` 与 `shasum -a 256 -c` 校验。

- 2026-12-01 20:29 完成全应用悬停指针样式与输入延迟优化验证及本地覆盖部署：`swift build --package-path Packages/HarmonyTermCore` 通过；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零项目 Swift 编译警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色、`App/` 零原生 `SecureField` 残留；已将最新 Release 产物部署并覆盖至 `.tmp/run/HarmonyTerm.app` 与 `/Applications/HarmonyTerm.app`，两者均通过 `codesign --verify --deep --strict`（`.pointerStyle(.link)` 与 `-o IPQoS=none` 实机交互手感待打开新版应用体验确认）。

- 2026-12-01 19:56 完成重连动态倒计时与主题排序调整全量构建验证：`swift build --package-path Packages/HarmonyTermCore` 通过（`1.53s`）；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零代码警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色、`App/` 零原生 `SecureField` 残留；已部署并校验 `.tmp/run/HarmonyTerm.app` 与 `/Applications/HarmonyTerm.app`（`codesign --verify --deep --strict` 均通过；倒计时动态刷新行为经源码与编译验证，待连接真实服务器重启场景实测）。

- 2026-12-01 15:00 完成四项体验优化全量构建验证：`swift build --package-path Packages/HarmonyTermCore` 通过（`1.56s`）；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零代码警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色且 `App/` 零原生 `SecureField` 残留；Release 产物已部署至 `.tmp/run/HarmonyTerm.app` 并通过 `codesign --verify --deep --strict`。

- 2026-11-27 16:02 退出清理与 socket 确认功能全量验证：`swift build --package-path Packages/HarmonyTermCore` 通过（`1.00s`）；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零代码警告；静态检查 `App/` 硬编码颜色与原生 `SecureField` 均为 0 处；重装 `/Applications/HarmonyTerm.app` 并通过 `codesign --verify --deep --strict`，实测启动后经 `osascript` 正常退出时主进程、ControlMaster `[mux]` 进程与 `~/.harmony-term/cm/ap-*.sock` 全部同步清空（注：带活跃连接弹出 `NSAlert` 确认框路径通过代码审查与编译验证，实测为无活跃远程连接时的静默同步退出链路）。

- 2026-11-27 14:47 完成第二轮代码审查修复与开源基线全量验证：`swift build --package-path Packages/HarmonyTermCore` 通过；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零代码警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色、`App/` 零原生 `SecureField`、公开代码与文档零私人历史及过期引用；Release 产物已部署至 `.tmp/run/HarmonyTerm.app`（`HarmonyTerm` 与 `Contents/MacOS/harmony-askpass` 均为 `arm64` 可执行文件）。
