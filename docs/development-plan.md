# 开发计划

决策依据见 [decisions.md](decisions.md) ，界面与配色见 [design/design-spec.md](design/design-spec.md) ，进度见 [../ROADMAP.md](../ROADMAP.md) 。

## 技术基线

| 项目 | 选型 |
| --- | --- |
| 平台 | macOS 26+，仅 `arm64` |
| 工具链 | Xcode 27.2、Swift 6.4 |
| UI | SwiftUI 为主，终端、编辑器、文件列表用 AppKit |
| 终端 | SwiftTerm（锁定精确版本 `1.99.4`） |
| SSH | 系统 `/usr/bin/ssh`，`-o ControlMaster=auto`（或独立 `ssh -M -N` 主连接）复用连接，App 退出时统一清理 |
| SFTP | 自实现 v3，运行在 `ssh -S <ctl> -s sftp` 的 stdio 上 |
| 加密 | CryptoKit（AES-GCM）+ CommonCrypto（PBKDF2-SHA256，600,000 次迭代） |
| 签名 | Sign to Run Locally |

## 架构

```mermaid
flowchart TB
    subgraph UI["App（SwiftUI + AppKit）"]
        Sidebar["会话侧栏"]
        Term["终端标签（SwiftTerm）"]
        Files["文件面板 A / 双栏窗口 B"]
        Editor["内置编辑器"]
        Lock["锁屏 / 主密码"]
        Theme["主题系统"]
    end
    subgraph Core["HarmonyTermCore（本地 Swift Package）"]
        Store["会话存储 + 导入"]
        Vault["凭据保险库"]
        Conn["连接管理（OpenSSH + ControlMaster + 保活 / 重连）"]
        SFTP["SFTP v3 客户端 + 传输队列"]
    end
    Askpass["askpass helper"]
    SSH["/usr/bin/ssh"]

    Sidebar --> Store
    Term --> Conn
    Files --> SFTP
    Editor --> SFTP
    Lock --> Vault
    Conn --> SSH
    SFTP -->|"ssh -S ctl -s sftp"| SSH
    SSH -->|"需要密码 / 口令"| Askpass
    Askpass -->|"Unix socket + 一次性 token"| Vault
```

### 目录结构

```
harmony-term/
├── AGENTS.md / README.md / ROADMAP.md / .gitignore
├── HarmonyTerm.xcodeproj         # 文件夹同步组，新增文件无需改工程文件
├── App/                          # 界面层
├── Packages/HarmonyTermCore/     # 非 UI 核心业务库（单元测试类仅本地保留，不入库）
├── Tools/askpass/                # 内嵌 askpass 工具
└── docs/
```

### 数据存储

| 数据 | 位置 | 说明 |
| --- | --- | --- |
| 会话配置 | `~/Library/Application Support/HarmonyTerm/sessions.json` | 主机、端口、用户、分组、私钥路径、保活参数；不含任何密钥 |
| 凭据保险库 | `~/Library/Application Support/HarmonyTerm/vault.bin` | 密码与私钥口令，主密码加密 |
| 偏好设置 | `UserDefaults` | 主题、字体、默认保活参数等非敏感项 |
| 连接控制 socket | `confstr(_CS_DARWIN_USER_TEMP_DIR)` 下私有目录（权限 `0700`） | 路径严格控制在 86 字节以内，隔离用户私有空间并校验非软链 |
| 主机指纹 | `~/.ssh/known_hosts` | 由 OpenSSH 维护 |

### 连接模型

1. 打开 SSH 标签：在 PTY 中启动 `ssh -o ControlMaster=auto -S <ctl> -o ControlPersist=<n> -o ServerAliveInterval=30 -o ServerAliveCountMax=4 ...`（或由连接管理器维护独立的 `ssh -M -N` 主连接，终端与 SFTP 作为复用通道），SwiftTerm 负责显示与输入。App 登记所有活动 `ControlPath`，退出时统一执行 `ssh -S <ctl> -O exit` 清理。
2. 认证（方案 A）：统一设置 `SSH_ASKPASS` + `SSH_ASKPASS_REQUIRE=force`，askpass helper 通过环境变量携带短期随机 token 经 Unix socket 向 App 请求交互（服务端用 `getpeereid()` 校验同用户身份）。helper 区分 `SSH_ASKPASS_PROMPT`：`confirm` 弹原生主机指纹确认弹窗，`none` 展示提示；密码 / 口令 / 2FA 请求时，已保存凭据在首次尝试时自动填入（防输错死循环），未保存或重试时弹原生输入窗并支持勾选“保存到保险库”（登录成功后落盘）。会话支持配置主机指纹策略（首次信任 / 严格 / 忽略，默认首次信任）。
3. 文件面板：`ssh -S <ctl> -s sftp` 复用主连接，App 通过 stdio 与之进行 SFTP v3 通信。
4. 端口转发：`ssh -S <ctl> -O forward -L ...`。
5. 断线：检测进程退出或保活失败，提示并自动重连；监听 `NWPathMonitor` 与系统唤醒事件。

## 里程碑

每个里程碑验证通过后更新 `ROADMAP.md`、提交一次，并直接进入下一个。

### M0 项目骨架

- 创建 `HarmonyTerm.xcodeproj`：文件夹同步组、`ARCHS = arm64`、部署目标 macOS 26、Sign to Run Locally。
- 创建 `Packages/HarmonyTermCore` 并接入 App。
- 引入 SwiftTerm，锁定精确版本 `1.99.4`。
- 空 App 窗口可启动。

**验收**：`swift build` 与 `xcodebuild` Debug / Release 构建成功；App 可启动。

### M1a 最小可用终端

- 主题架构与极光青默认主题（深浅色）。
- 主窗口：浮动玻璃侧栏（分组、搜索、在线状态）、胶囊标签栏、状态栏（连接状态、`user@host:port`、保活、编码、尺寸 -- 不含延迟）。
- 会话模型与 `sessions.json` 读写；会话新建 / 编辑表单（主机、端口、用户、认证方式、私钥路径、分组、保活参数、主机指纹策略）。
- 本地 Shell 标签与 SSH 标签（OpenSSH + PTY + `ControlMaster=auto` + App 退出时 `ssh -S <ctl> -O exit` 清理）。

**验收**：本地 Shell 与用户态临时 `127.0.0.1` `sshd` 登录正常；vim、htop、tmux、中文显示与输入法正常；退出 App 无残留 master 进程。

### M1b 完整终端体验与主题图标

- 其余 3 套经典主题（星夜紫、琥珀、石墨）深浅色实时切换（后续已扩展新增 One / Nord / Catppuccin / Gruvbox 共 8 套主题）。
- 导入 WindTerm `user.sessions`（缺用户名补全提示并标“待补全”、映射 `ssh.verifyServerFingerprint` 至主机指纹策略、默认不勾选内置本地 Shell 会话、保留 `keepAlive` 与未分组）与 `~/.ssh/config`。
- 保活与自动重连：`ServerAlive` 参数、`ControlPersist`、断线检测与自动重连、监听 `NWPathMonitor` 与系统唤醒、有活动会话时禁止 App Nap、可选“防闲置”。
- `⌘K` 命令面板、设置窗口（外观、软件与终端 / 编辑器字体自定义、保活默认值）。
- App 图标：F1 矢量重绘（macOS 26 分层规范），运行时 Dock 图标跟随当前主题。

**验收**：WindTerm SSH 导入与补全正常；4 套主题与字体自定义正常；临时 `sshd` 断线重连正常；截图由用户确认观感。

### M2 凭据保险库 + 自动登录

- 保险库：文件格式带版本号；PBKDF2-SHA256（600,000 次迭代，每次写入生成新随机 salt 与 nonce）派生密钥 + AES-GCM 加密。
- 主密码：首次设置、解锁、修改；支持 HTV2 双层密钥封装与一次性恢复密钥无损重设主密码；“重置凭据保险库”收口至设置页危险操作区并要求强鉴权、断开活动连接且自动归档加密 `.bak` 备份（锁屏界面不提供重置入口）。
- 锁屏策略：启动不锁屏（保险库初始锁定）；发起新的远程 SSH 连接时若未解锁则弹主密码解锁；无操作 5 分钟（默认，设置可调）、系统睡眠或屏幕锁定时自动锁定；锁定时仅遮挡界面，保持已有连接与传输不断。
- askpass helper 与 App 内 Unix socket 服务（`getpeereid()` 同用户校验、短期随机 token）；按方案 A 区分 `SSH_ASKPASS_PROMPT`，实现主机指纹确认弹窗、已保存凭据自动填入、未保存 / 重试 / 2FA 原生输入窗与“首次登录询问保存”。

**验收**：错误主密码无法解密；`vault.bin` 中无明文；重置保险库可清空凭据并保留会话；锁定后无法取用凭据且已有连接不断；临时 `127.0.0.1` `sshd` 端到端一键登录与保存验证通过。

### M3 文件管理

- SFTP v3 客户端：数据包编解码、句柄管理、多请求流水线读写。
- 样式 A 文件面板：面包屑路径、筛选、排序、右侧 / 底部停靠、`⌘⇧F` 切换。
- 文件操作：新建目录、重命名、删除（含非空目录递归删除及二次确认）、修改权限（chmod）。
- 传输队列：上传、下载、目录递归上传 / 下载（软链接防死循环）、Finder 双向拖拽、进度与速度、取消、重试、断点续传、文件冲突策略（询问 / 覆盖 / 跳过 / 断点续传）。
- 跟随终端目录（OSC 7）。
- 样式 B 独立双栏窗口：左本机右远程，与样式 A 共用连接和传输队列；状态栏“剩余空间”依赖 `statvfs@openssh.com`，服务端不支持时静默隐藏。

**验收**：本机 `/usr/libexec/sftp-server` stdio 集成测试与临时 `127.0.0.1` `sshd` 连接复用测试通过；打开文件面板不重新认证；100 MB 文件传输吞吐不明显低于 `scp`；队列可取消、重试；递归目录与 Finder 拖拽可用。

### M4 内置编辑器

- 打开：大小上限 10 MB、二进制检测、编码识别（UTF-8、GBK / GB18030）、保留 BOM 与换行符。
- 编辑：`NSTextView`、行号、等宽字体（默认 SF Mono，支持设置自定义）、`NSTextFinder` 查找替换、常见配置语言语法高亮（sh、yaml、json、ini / conf、nginx、xml、properties），配色随主题。
- 保存：`⌘S` 写回；保存前比较远端 mtime 与 size，冲突时提示（查看差异 / 覆盖 / 重新加载），其中“查看差异”为基于 Swift `CollectionDifference` 的简洁只读逐行 diff 弹窗；常规文件采用同目录临时文件 + 权限还原 + `posix-rename` 原子覆盖，遇到符号链接、跨属主或无 `posix-rename` 服务端时先探测可写性再回退原地写回并保留权限与 `.bak` 备份；内存保留原文以防写回断网截断（写失败保持未保存状态并提示重连后重试，可选写前 `.bak` 备份开关）。
- 标签状态：未保存标记、关闭前提示。

**验收**：UTF-8、GBK、CRLF 文件修改后回写字节级正确；远端被改时提示冲突与 diff；写回失败保留未保存状态；属主与权限不变。

### M5 打磨

- Touch ID 解锁（当前 ad-hoc 本地签名版本采用 `LAContext` 生物识别 + 纯内存随机密钥密封临时副本 `SealedSessionSecret`；冷启动仍需主密码，锁屏期间保险库原始密钥已从内存清零）。
- 端口转发（`-L`、`-R`、`-D`）管理界面、会话表单支持 ProxyJump。
- 分屏、会话日志、快捷命令。
- 按实际使用问题清单优化界面细节。

**验收**：按问题清单逐项关闭。

### M6 真实服务器验收

- 在真实服务器环境逐项验证 M1–M5 功能；写入类测试仅在 `/tmp/harmony-term-test/` 下进行。
- 项目已在 GitHub 开源发布（`https://github.com/HarmonyChang/harmony-term.git`），同步维护公开文档与 Release 版本检查。

## 验证方式

| 类型 | 方式 |
| --- | --- |
| 单元测试 | 开发期通过本地单元测试验证会话读写、导入器、保险库加解密、SFTP 编解码与文本编码识别（测试类不提交至公开 Git 仓库） |
| SSH 集成测试 | M1-M3 在 `.tmp/` 下以临时配置和临时 host key 启动仅监听 `127.0.0.1` 高端口的用户态临时 `sshd`，测完即销毁 |
| SFTP 集成测试 | 子进程运行本机 `/usr/libexec/sftp-server`，通过 stdio 对接，无需开启远程登录 |
| 构建 | `xcodebuild` Debug / Release（`arm64`） |
| 界面 | 启动 App 截图，观感由用户确认 |
| 真实环境 | M6 统一进行 |

## 风险

| 风险 | 应对 |
| --- | --- |
| 中文输入法、宽字符在 SwiftTerm 中表现不佳 | M1 回归清单逐项实测，优先向上游定位或局部修补 |
| 控制 socket 路径超过 104 字节 | 使用短路径 + OpenSSH `%C` 哈希 |
| SFTP 吞吐不足 | 多请求流水线（如 64 个并发 32 KB 块） |
| Touch ID 在本地签名下不可用 | 退回仅主密码，不影响核心功能 |
| 无写权限的远程文件无法保存 | 先提示；`sudo` 保存列为后续需求 |
| 范围膨胀 | 严格按里程碑推进；Zmodem、目录同步、命令补全等不进入 M0-M6 |

## 后续需求（暂不排期）

- `sudo` 保存远程文件
- 目录同步与差异对比
- 命令自动补全与历史
- Zmodem（`rz` / `sz`）、Telnet、串口
- 配置导出 / iCloud 同步
- 私钥导入保险库
