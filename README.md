# HarmonyTerm

简体中文 | [English](README.en.md)

**HarmonyTerm** 是一款专为 **Apple Silicon（`arm64`）** 与 **macOS 26+** 打造的原生 **SSH 终端 + SFTP 文件管理 + 内置远程文本编辑器** 一体化客户端，基于 Swift 6、SwiftUI 与 AppKit 构建，面向开发者、运维与个人生产力场景，致力于替代 WindTerm、PuTTY 与 WinSCP 等跨平台或传统工具。

> 当前已完成全部核心与进阶模块开发（多标签 / 分屏终端、SFTP v3 双形态文件管理、内置文本编辑器、全局加密保险库、端口转发与快捷命令等），正在持续打磨真实服务器交互体验。完整里程碑与验证记录见 [ROADMAP.md](ROADMAP.md) 。

---

## 核心特性

### 1. 原生终端与 SSH 连接管理
- **基于系统 OpenSSH**：直接调用 `/usr/bin/ssh`（默认配置 `-o IPQoS=none` 以规避 DSCP EF 在部分网络下引起的交互卡顿；直连 `ConnectTimeout=15`，经跳板机 `ProxyJump` 时自动放宽至 `60` 秒），原生兼容 `~/.ssh/config`、`ProxyJump`（`-J`）、SSH Agent、各类私钥与双重认证（2FA），并通过 `-o ControlMaster=auto` 复用连接，应用退出时自动统一清理控制 socket。
- **高效会话与标签组织**：左侧浮动玻璃侧栏支持可折叠分组（带数量角标、分组标题整行点击折叠/展开、折叠状态持久化与搜索自动展开）、`⌃⌘S` 一键收起/展开、收藏 / 搜索过滤与「待补全」标记；全应用可点击控件支持原生悬停手型指针与高亮反馈，工具栏/侧栏/文件面板按钮配备快速悬浮提示；支持侧栏、终端左右 / 上下分屏、停靠文件面板与双栏窗口分隔条手动拖拽调节（双击恢复默认）；双击连接、单会话多开顺序编号（`Name`、`Name 2`）、标签页双击或右键自定义重命名 / 复制 / 关闭其他标签、`⌘1`–`⌘9` 与 `⌘⇧[`/`⌘⇧]` 切换、`⌘=`/`⌘-`/`⌘0` 缩放终端字号、SSH 多行粘贴安全预览确认、`exit` 正常退出自动关闭标签、点击叉号或 `⌘W` 手动关闭活跃 SSH 标签弹出确认，支持左右 / 上下分屏（`⌘D` / `⌘⇧D`）。
- **深目录提示符精简**：支持终端提示符深目录精简（全局与单会话可配置关闭或保留 `1~3` 级，默认保留 `2` 级；远端 Bash 利用原生 `PROMPT_DIRTRIM` 并在启动登录 Shell 前自动只读输出服务器 MOTD 运行与更新提示、遵守 `~/.hushlogin` 且支持软链去重，受限堡垒机环境下自动回退标准登录；本地 Zsh 通过轻量 shim 自动精简，状态栏与 `⌘K` 命令面板支持手动一键即时切换）。
- **保活、防闲置与有限重连**：支持配置 `ServerAliveInterval`、`ServerAliveCountMax`、`ControlPersist` 及防闲置主动输入（应对服务器 `TMOUT`）；断线重连支持每秒动态倒计时（横幅与终端行内实时同步），网络恢复或系统唤醒时自动加速重连，连续失败最多重连 5 次（`2 / 4 / 8 / 16 / 30` 秒退避）即停止。
- **会话日志与快捷命令**：支持按窗格录制终端日志（自动剥离 ANSI 转义序列、`0600` 权限落盘及状态栏 `REC` 指示）、快捷命令收藏与一键发送、内置端口转发规则管理（`-O forward` / `-O cancel`）。

### 2. 双形态 SFTP v3 文件管理
- **零二次认证复用**：内置自研 SFTP v3 客户端，直接运行在活跃 `ControlMaster` 隧道的 `-s sftp` stdio 通道上，64 并发 × 32 KB 流水线高速读写与断点续传。
- **样式 A（停靠面板）**：默认按标签独立隐藏、互不干扰，按 `⌘⇧F` 或点击工具栏按钮在终端右侧或底部按需展开，关闭后自动还原终端焦点；支持可编辑目录路径栏（输入绝对 / 相对 / `~` 路径回车跳转、`Esc` 撤销及右键复制目录/文件完整路径）、面包屑导航、过滤排序、OSC 7 跟随终端当前目录、从 Finder 直接拖拽上传及常见文件快捷打开。
- **样式 B（独立双栏窗口）**：一键弹出本地 / 远端对称双栏视图，共享同一底层连接与 2 并发传输引擎（支持递归展开、防符号链接循环、5 种冲突策略与取消 / 重试）。
- **自适应列信息与安全确认**：文件列表按可用宽度渐进显示名称、大小、权限、所有者（`owner:group`）与修改时间，支持拖动表头列宽或一键切换全列横向滚动展示；删除、`chmod` 修改权限、重命名（含重名覆盖警告）、上传与 Finder 拖拽上传、切换「直接覆盖」冲突策略及敏感目录操作均弹出确认弹窗。

### 3. 内置远程文本编辑器
- **轻量原位编辑**：双击 SFTP 面板中的配置文件或日志直接打开，基于 `NSTextView` 与自定义行号标尺渲染，支持语法高亮（Shell、YAML、JSON、INI / Conf、Nginx、XML、Properties、纯文本）、YAML 模式下 Tab 自动插入 2 空格、中文输入法组合态保护与查找替换（`⌘F`）。
- **编解码与安全护栏**：自动识别并支持工具栏切换 UTF-8（含可选 BOM）、GB18030 / GBK、UTF-16 LE / BE、ISO Latin-1 编码及 `LF` / `CRLF` / `CR` 换行符；拦截 UTF-32、二进制文件与超 10 MB 大文件；支持原子临时文件替换写回（自动保留权限与属主/属组，符号链接与跨属主文件安全降级为原地写入并按需保存 `.bak` 备份），以及远端修改冲突时的后台逐行差异对比（Diff）与强制覆盖二次确认。

### 4. 软件全局凭据保险库与 `harmony-askpass` 认证桥
- **主密码加密保险库与恢复密钥**：采用 PBKDF2-SHA256（600,000 次迭代）+ AES-GCM 双层密钥封装（`HTV2`，兼容读取升级旧 `HTV1`）保存登录密码与私钥口令，支持在复制会话时同步复制已保存凭据；首次建库或手动生成一次性恢复密钥（支持带 Concealed/Transient 标记且 60 秒自动清空的剪贴板复制与 `0600` 权限文本导出，保险库与备份目录均自动排除 Time Machine），忘记主密码时可通过恢复密钥无损重设并自动轮换密钥；明文凭据绝不出现在日志、命令行参数、环境变量或 `UserDefaults` 中。
- **内嵌 `harmony-askpass` 守护桥**：通过权限 `0700` / `0600` 的 Unix domain socket + `getpeereid()` 同用户校验与短期随机 token 通信，支持主机指纹首次确认（`SSH_ASKPASS_PROMPT=confirm`）、跳板机目标主机与用户归属校验、防错误密码死循环以及登录成功后延迟保存凭据；认证取消时立即吊销 token，不反复弹窗。
- **全局锁、防绕过与加密备份重置**：支持在「设置 → 安全」自定义无操作自动锁定时间（`5 分钟` / `10 分钟` / `20 分钟` / `30 分钟` / `不锁定`），支持 `⌘⇧L` 立即锁屏及可选 Touch ID 快速解屏（纯内存临时密封密钥）；锁屏期间同步遮蔽并禁用主窗口、双栏文件窗口与设置窗口且移除直接清空入口，保持已有 SSH 连接与后台任务持续运行且解锁不触发重连；保险库重置与覆盖恢复收口于「设置 → 安全 → 危险操作与加密备份」，强要求当前主密码或 macOS 系统级身份验证、强制结束全部活跃会话与后台 Socket 防绕过，自动归档原密文为 `.bin.bak` 且支持验证原密码无损恢复。

### 5. 主题、字体、会话导入与检查更新
- **8 套主题 × 深浅色适配**：内置**极光青 Aurora（默认）**、**星夜紫 Nebula**、**琥珀 Ember**、**石墨 Graphite** 四套特色主题，以及更适合长时间使用的**经典暗灰 One**、**北欧灰蓝 Nord**、**柔雾蓝紫 Catppuccin**、**护眼暖灰 Gruvbox** 四套低疲劳护眼主题，实时同步 SwiftUI 界面、SwiftTerm 终端调色板（ANSI 16 色）、内置编辑器配色及 Dock 矢量图标。
- **字体、导入与版本更新**：支持分别自定义界面与终端 / 编辑器等宽字体及字号、行高；支持只读导入 WindTerm 会话与 `~/.ssh/config`（带缺失用户名行内补全引导，不尝试破解第三方加密凭据）；支持在设置或应用菜单查看版本，并固定对接 [HarmonyChang/harmony-term](https://github.com/HarmonyChang/harmony-term) GitHub Releases 检查更新。

---

## 环境要求

- **芯片架构**：Apple Silicon（`arm64`）
- **操作系统**：macOS 26.0 或更高版本
- **开发工具**：Xcode 27.2+（Swift 6.x）
- **第三方依赖**：直接依赖仅 `SwiftTerm`（锁定 `1.99.4`），其余核心能力均基于 Apple 系统原生框架与 OpenSSH / SFTP 实现

---

## 获取源码与构建

```bash
# 1. 克隆仓库
git clone https://github.com/HarmonyChang/harmony-term.git
cd harmony-term

# 2. 构建核心包（Swift Package）
swift build --package-path Packages/HarmonyTermCore

# 3. 构建 Debug 版本（macOS arm64）
xcodebuild -project HarmonyTerm.xcodeproj -scheme HarmonyTerm -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .tmp/build \
  -skipPackagePluginValidation build

# 4. 构建 Release 版本（macOS arm64）
xcodebuild -project HarmonyTerm.xcodeproj -scheme HarmonyTerm -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .tmp/build \
  -skipPackagePluginValidation build
```

> 说明：命令行构建需添加 `-skipPackagePluginValidation` 以放行 `SwiftTermBuildInfoPlugin`；单元与集成测试类仅用于本地验证，不随公开仓库提交。

---

## 常用快捷键

| 快捷键 | 功能 |
| --- | --- |
| `⌘T` | 新建本地终端标签 |
| `⌘N` | 新建 SSH / 本地会话 |
| `⌘⇧N` | 新建主窗口 |
| `⌘I` | 导入 WindTerm / `~/.ssh/config` 会话 |
| `⌘K` | 打开命令面板 |
| `⌃⌘S` | 显示 / 隐藏左侧会话侧边栏 |
| `⌘1`–`⌘9` | 切换到第 1–8 个或最后一个标签页 |
| `⌘⇧[` / `⌘⇧]` | 切换到上一个 / 下一个标签页 |
| `⌘=` / `⌘-` / `⌘0` | 增大 / 减小 / 重置终端字号 |
| `⌘W` | 关闭当前终端 / 编辑器标签（无标签时关闭窗口） |
| `⌘D` / `⌘⇧D` | 当前终端左右分屏 / 上下分屏 |
| `⌘⇧W` | 关闭当前分屏窗格 |
| `⌘⇧F` | 显示 / 隐藏停靠 SFTP 文件面板 |
| `⌘F` | 在当前终端或编辑器内查找 |
| `⌘S` | 保存当前远程文件到服务器 |
| `⌘⇧L` | 立即锁定 HarmonyTerm 软件界面 |
| `⌘,` | 打开软件设置 |

---

## 目录结构

```text
harmony-term/
├── App/                        # SwiftUI / AppKit 应用层（主窗口、终端、SFTP、编辑器、设置、主题）
├── Packages/HarmonyTermCore/   # 核心业务库（模型、Vault、askpass、SSH、SFTP、编解码、更新检查）
├── Tools/askpass/              # 内嵌到 .app/Contents/MacOS/harmony-askpass 的认证桥辅助可执行文件
├── HarmonyTerm.xcodeproj/      # Xcode 工程与共享 Scheme
├── docs/                       # 决策记录、开发计划、设计规范与交互预览
├── AGENTS.md                   # 项目工程约定与安全红线
└── ROADMAP.md                  # 里程碑进度与最近验证记录
```

---

## 开源协议

本项目采用 **MIT License** 开源协议，详情请查阅仓库根目录的 [LICENSE](LICENSE) 文件。

---

## 延伸文档

- [项目进度与验证记录（ROADMAP）](ROADMAP.md)
- [工程架构与开发计划](docs/development-plan.md)
- [关键架构决策记录](docs/decisions.md)
- [视觉设计规范](docs/design/design-spec.md) 与 [交互式预览](docs/design/design-preview.html)
