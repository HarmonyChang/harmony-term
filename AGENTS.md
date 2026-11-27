# AGENTS.md

## 项目定位

HarmonyTerm（开源仓库 `https://github.com/HarmonyChang/harmony-term.git`）是仅面向 Apple Silicon 的 macOS 原生 SSH 终端 + SFTP 文件管理 + 内置远程文本编辑器客户端，用于替代 WindTerm、PuTTY 和 WinSCP。

## 文档指针

| 文档 | 用途 |
| --- | --- |
| `ROADMAP.md` | 项目进度唯一来源：当前阶段、待办、待确认、最近完成与验证 |
| `docs/decisions.md` | 已确定的决策及理由；推翻或新增决策时先更新此文件 |
| `docs/development-plan.md` | 架构、模块划分、里程碑任务与验收标准、验证方式、风险 |
| `docs/design/design-spec.md` | 主题色板（4 套 × 深浅色）、ANSI 16 色、字体、布局、组件、图标规范 |
| `docs/design/design-preview.html` | 交互式设计预览（浏览器打开，地址后缀如 `#aurora-dark`、`#graphite-light`） |

## 目录与职责

| 路径 | 职责 | 状态 |
| --- | --- | --- |
| `App/` | SwiftUI / AppKit 界面：窗口、侧栏、终端标签、文件面板、编辑器、设置、主题 | 已建立 |
| `Packages/HarmonyTermCore/` | 非 UI 核心业务库：会话存储与导入、保险库、连接管理、SFTP 客户端、更新检查（`Tests/` 仅保留于本地验证，不提交至 Git） | 已建立 |
| `Tools/askpass/` | 内嵌到 `.app` 的 askpass 小工具，向 App 请求凭据 | 已建立 |
| `docs/` | 决策、计划与设计规范 | 已建立 |
| `.tmp/` | 任务临时文件（已忽略，正式代码不得依赖） | 按需使用 |

## 技术约束

- Swift 6.x、Xcode 27.x，最低 macOS 26，仅 `arm64`。
- SwiftUI 为主；终端、编辑器、文件列表等性能敏感部分用 AppKit。
- 直接第三方依赖仅 SwiftTerm，锁定精确版本（`1.99.4`）；SwiftPM 会解析其间接包。新增直接依赖须先在 `docs/decisions.md` 写明理由并经用户确认。
- SSH 一律调用系统 `/usr/bin/ssh`，通过 `-o ControlMaster=auto`（或独立 `ssh -M -N` 主连接）复用连接，App 退出时统一清理所有控制 socket；不引入 SSH 协议库。
- SFTP 为自实现的 v3 客户端，运行在 `ssh -S <ctl> -s sftp` 的 stdio 上。
- 内置编辑器基于 `NSTextView`。
- 颜色一律通过主题 token 引用，视图中不得硬编码色值；新增 token 须同步更新 `docs/design/design-spec.md`。

## 项目特有红线

- 密码、私钥口令、主密码及其派生密钥不得出现在日志、命令行参数、环境变量、明文文件或 `UserDefaults` 中（允许将不含明文凭据的短期一次性随机 token 通过环境变量传给内嵌 askpass helper，服务端须使用 `getpeereid()` 校验同用户身份）。
- 只读取 `~/.ssh` 下的文件，不修改 `~/.ssh/config` 和私钥；`known_hosts` 由 OpenSSH 自身维护。
- 未经用户明确指定，不连接任何真实服务器；真实服务器上的写入测试仅限 `/tmp/harmony-term-test/`。
- 不读取、不尝试解密 WindTerm OneKey 等第三方加密凭据。
- 不为测试修改系统配置（如开启“远程登录”）；开发期 SFTP 集成测试使用本机 `/usr/libexec/sftp-server` 的 stdio 模式，M1-M3 的 SSH 集成测试允许在 `.tmp/` 下以临时配置和临时 host key 启动仅监听 `127.0.0.1` 高端口的用户态临时 `sshd`，测试结束即销毁。

## 验证入口

以下命令已在本地实测通过（CLI 下 `SwiftTermBuildInfoPlugin` 需加 `-skipPackagePluginValidation`），路径或 scheme 变化时同步更新；后续单元测试类仅用于本地验证，不提交到 Git（已写入 `.gitignore`）。

```bash
swift build --package-path Packages/HarmonyTermCore
xcodebuild -project HarmonyTerm.xcodeproj -scheme HarmonyTerm -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .tmp/build \
  -skipPackagePluginValidation build
xcodebuild -project HarmonyTerm.xcodeproj -scheme HarmonyTerm -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .tmp/build \
  -skipPackagePluginValidation build
```

## 工作流

- 按 `ROADMAP.md` 的里程碑顺序推进，单个里程碑验证通过后直接进入下一个；仅在需要决策或用户手动验收时暂停。
- 每个里程碑验收通过后更新 `ROADMAP.md` 并提交一次（中文 commit 信息）。
- 公开仓库地址固定为 `https://github.com/HarmonyChang/harmony-term.git`，应用内检查更新固定对接 `HarmonyChang/harmony-term`；所有 `git commit` 与 `git push` 须用户明确指示。
- 涉及界面的交付附截图，观感由用户最终确认。
