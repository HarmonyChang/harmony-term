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

- 2026-11-27 16:02 退出清理与 socket 确认功能全量验证：`swift build --package-path Packages/HarmonyTermCore` 通过（`1.00s`）；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零代码警告；静态检查 `App/` 硬编码颜色与原生 `SecureField` 均为 0 处；重装 `/Applications/HarmonyTerm.app` 并通过 `codesign --verify --deep --strict`，实测启动后经 `osascript` 正常退出时主进程、ControlMaster `[mux]` 进程与 `~/.harmony-term/cm/ap-*.sock` 全部同步清空（注：带活跃连接弹出 `NSAlert` 确认框路径通过代码审查与编译验证，实测为无活跃远程连接时的静默同步退出链路）。

- 2026-11-27 14:47 完成第二轮代码审查修复与开源基线全量验证：`swift build --package-path Packages/HarmonyTermCore` 通过；`xcodebuild` Debug 与 Release (`arm64`) 均构建成功且零代码警告；静态扫描确认 `App/Views`、`App/Editor`、`App/Terminal` 零硬编码颜色、`App/` 零原生 `SecureField`、公开代码与文档零私人历史及过期引用；Release 产物已部署至 `.tmp/run/HarmonyTerm.app`（`HarmonyTerm` 与 `Contents/MacOS/harmony-askpass` 均为 `arm64` 可执行文件）。
