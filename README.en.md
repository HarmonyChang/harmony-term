# HarmonyTerm

[简体中文](README.md) | English

**HarmonyTerm** is a native **SSH Terminal + SFTP File Manager + Built-in Remote Text Editor** built specifically for **Apple Silicon (`arm64`)** and **macOS 26+**. Crafted with Swift 6, SwiftUI, and AppKit, it provides a fast, cohesive macOS-native workspace designed for developers and sysadmins looking to replace WindTerm, PuTTY, and WinSCP.

> All core and advanced modules (multi-tab & split-pane terminal, dual-mode SFTP v3 file manager, built-in remote text editor, encrypted credential vault, port forwarding, and quick commands) are implemented and actively being refined. See [ROADMAP.md](ROADMAP.md) for current milestones and verification history.

---

## Key Features

### 1. Native Terminal & OpenSSH Connection Management
- **Built on System OpenSSH**: Invokes `/usr/bin/ssh` directly (with `-o IPQoS=none` to avoid DSCP EF interactive stutter on Wi-Fi/ISP links; `ConnectTimeout=15` for direct hosts and `60`s for `ProxyJump`) for full compatibility with `~/.ssh/config`, `ProxyJump` (`-J`), SSH Agent, passphrased keys, and 2FA. Connections are multiplexed over `-o ControlMaster=auto` and cleanly shut down via `ssh -S <ctl> -O exit` when quitting the app.
- **Session & Tab Workflow**: Floating glass sidebar (`⌃⌘S` to toggle) with collapsible groups (full-row click-to-toggle headers, session counts, persisted collapse state, and search auto-expand), favorites, live search, incomplete-host badges, native hover pointer/highlight feedback, and quick floating tooltips across toolbar, sidebar, and file-panel icon buttons; draggable split handles (with double-click reset) for the sidebar, horizontal/vertical terminal splits, docked file panel, and dual-pane SFTP window; double-click to connect, automatic sequential tab numbering (`Name`, `Name 2`), custom per-tab renaming, duplicate & close-others actions, `⌘1`–`⌘9` / `⌘⇧[` / `⌘⇧]` tab switching, `⌘=` / `⌘-` / `⌘0` terminal font zoom, SSH multi-line paste confirmation preview, auto-close on clean `exit`, confirmation prompt on manual close of active SSH tabs (`×` / `⌘W`), and horizontal (`⌘D`) / vertical (`⌘⇧D`) split panes (`⌘⇧W` to close).
- **Compact Prompt Directory Trimming**: Configurable deep-directory trimming for shell prompts (global default keeping `2` levels, per-session override for `Off` / `1`–`3` levels, native `PROMPT_DIRTRIM` on remote Bash while read-only printing server MOTD system status and pending update banners -- respecting `~/.hushlogin` and deduplicating symlinks -- with automatic fallback to standard login for restricted bastions/devices, lightweight local Zsh shim, plus instant live apply via status-bar menu or `⌘K`).
- **KeepAlive, Anti-Idle & Bounded Reconnect**: Configurable `ServerAliveInterval`, `ServerAliveCountMax`, `ControlPersist`, and optional anti-idle payloads (for servers enforcing `TMOUT`). Auto-reconnect displays a live 1-second countdown in both the floating banner and terminal line, accelerates pending retries on network restoration or system wake, and caps strictly at 5 attempts (`2 / 4 / 8 / 16 / 30`s backoff).
- **Session Logging & Quick Commands**: Per-pane terminal transcript logging with ANSI stripping, `0600` file permissions, and status-bar `REC` badge; quick command popover and SSH port forwarding management (`-O forward` / `-O cancel`).

### 2. Dual-Mode SFTP v3 File Management
- **Zero Secondary Authentication**: Custom SFTP v3 client running over `ssh -S <ctl> -s sftp` stdio, featuring 64 in-flight × 32 KB pipelined transfers and resume support.
- **Style A (Docked Panel)**: Hidden by default per terminal tab and isolated across tabs; toggle inside any SSH tab (`⌘⇧F`, trailing or bottom dock) with focus restored cleanly on close; includes an editable directory path bar (absolute, relative, and `~` navigation on Return, `Esc` to revert, right-click path copy), breadcrumbs, filtering/sorting, OSC 7 working-directory follow mode, Finder drag-and-drop uploads, and double-click remote editing.
- **Style B (Dual-Pane Window)**: Pop out a dedicated local/remote dual-pane window sharing the same connection and 2-concurrent transfer queue (recursive expansion, symlink-loop protection, 5 conflict strategies, cancel/retry).
- **Width-Adaptive Columns & Safety Confirmations**: File lists adapt columns by available width (Name, Size, Permissions, Owner `owner:group`, and Modified Time), support dragging column dividers or toggling full horizontal scroll, and require confirmation alerts for delete, `chmod`, rename (with collision warnings), upload / Finder drops, and switching conflict policy to Overwrite.

### 3. Built-in Remote Text Editor
- **Focused Configuration & Log Editing**: Built with `NSTextView` and a custom line-number ruler, supporting lightweight syntax highlighting (`Plain Text`, `Shell`, `YAML`, `JSON`, `INI / Conf`, `Nginx`, `XML`, `Properties`), 2-space Tab indentation in YAML, CJK IME composition safety, and Find & Replace (`⌘F`).
- **Safe Round-Trip Encodings**: Auto-detects and lets you switch UTF-8 (with optional BOM), GB18030 / GBK, UTF-16 LE / BE, ISO Latin-1, and `LF` / `CRLF` / `CR` line endings; blocks UTF-32, binary payloads, and >10 MB files; writes back atomically via same-directory temp files (preserving permissions and ownership, safely falling back to in-place writes with optional `.bak` backups for symlinks or cross-owner files) with off-main-thread line-by-line conflict diffs (`⌘S` to save) and destructive confirmation before force-overwriting external remote changes.

### 4. Global Credential Vault & `harmony-askpass` Bridge
- **Encrypted Credential Storage & Recovery Key**: Uses PBKDF2-SHA256 (600,000 iterations) + AES-GCM dual-slot DEK/KEK wrapping (`HTV2`, with seamless read/upgrade from legacy `HTV1`) to protect saved passwords and key passphrases, including atomic credential copying when duplicating SSH sessions. Supports one-time offline recovery keys (Concealed/Transient clipboard copy with 60-second auto-clear, or `0600` `.txt` export; vault and backup folders are excluded from Time Machine) for lossless master-password recovery with automatic key rotation. Plaintext secrets are never written to logs, CLI args, environment variables, or `UserDefaults`.
- **Embedded `harmony-askpass` Helper**: Communicates over a strict-permission Unix domain socket verified via `getpeereid()` and short-lived random tokens; handles host-key confirmation (`SSH_ASKPASS_PROMPT=confirm`), target host/user matching to prevent `ProxyJump` credential leaks, retry-loop guards, deferred saving after successful login, and immediate token revocation when canceled.
- **Global Lock, Anti-Bypass & Archived Reset**: Configurable inactivity auto-lock timeout (`5 min`, `10 min`, `20 min`, `30 min`, or `Never`) plus instant lock (`⌘⇧L`) and optional Touch ID quick unlock (via memory-only ephemeral sealed secrets). Locking covers and disables the main window, dual-pane file window, and Settings window without exposing destructive reset buttons, keeping active SSH sessions and transfers alive without reconnecting upon unlock. Vault reset and backup replacement live in `Settings → Security → Danger Zone & Encrypted Backups`, require current master password or macOS device-owner authentication, terminate active terminals/editors/SFTP/ControlMaster sockets first to prevent bypass, and automatically archive the prior encrypted vault to `.bin.bak` for password-verified lossless restore.

### 5. Themes, Custom Fonts, Import & Updates
- **8 Adaptive Themes × Light/Dark Modes**: Features **Aurora** (default), **Nebula**, **Ember**, and **Graphite** alongside 4 everyday low-fatigue palettes (**One**, **Nord**, **Catppuccin**, and **Gruvbox**), synchronized across SwiftUI views, SwiftTerm ANSI 16-color terminal palettes, the code editor, and the app Dock icon.
- **Fonts, Importers & Update Checks**: Independent UI and monospace font family/size/line-height customization; read-only import from WindTerm (`user.sessions`, without attempting to decrypt WindTerm OneKey vaults) and `~/.ssh/config`; built-in version viewer and Release update checks pointed to [HarmonyChang/harmony-term](https://github.com/HarmonyChang/harmony-term).

---

## Requirements

- **Architecture**: Apple Silicon (`arm64`)
- **OS**: macOS 26.0+
- **Toolchain**: Xcode 27.2+ (Swift 6.x)
- **Dependencies**: `SwiftTerm` (`1.99.4`) is the sole direct third-party dependency; cryptography, SFTP, and editing use Apple system frameworks and `/usr/bin/ssh`.

---

## Clone & Build

```bash
# 1. Clone the repository
git clone https://github.com/HarmonyChang/harmony-term.git
cd harmony-term

# 2. Build the core Swift package
swift build --package-path Packages/HarmonyTermCore

# 3. Build Debug app (macOS arm64)
xcodebuild -project HarmonyTerm.xcodeproj -scheme HarmonyTerm -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .tmp/build \
  -skipPackagePluginValidation build

# 4. Build Release app (macOS arm64)
xcodebuild -project HarmonyTerm.xcodeproj -scheme HarmonyTerm -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .tmp/build \
  -skipPackagePluginValidation build
```

> Note: Pass `-skipPackagePluginValidation` on CLI `xcodebuild` invocations for `SwiftTermBuildInfoPlugin`. Unit/integration test suites are kept local-only and excluded from the Git repository.

---

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘T` | New local terminal tab |
| `⌘N` | New SSH / local session |
| `⌘⇧N` | Show main window |
| `⌘I` | Import WindTerm / `~/.ssh/config` sessions |
| `⌘K` | Open command palette |
| `⌃⌘S` | Show / hide session sidebar |
| `⌘1`–`⌘9` | Jump to tab 1–8 or last tab |
| `⌘⇧[` / `⌘⇧]` | Previous / next tab |
| `⌘=` / `⌘-` / `⌘0` | Zoom in / zoom out / reset terminal font size |
| `⌘W` | Close active terminal / editor tab (or window when empty) |
| `⌘D` / `⌘⇧D` | Split horizontally / vertically |
| `⌘⇧W` | Close secondary split pane |
| `⌘⇧F` | Toggle docked SFTP file panel |
| `⌘F` | Find in terminal or editor |
| `⌘S` | Save remote file to server |
| `⌘⇧L` | Lock HarmonyTerm immediately |
| `⌘,` | Open Settings |

---

## Project Structure

```text
harmony-term/
├── App/                        # SwiftUI / AppKit UI layer (window, terminal, SFTP, editor, settings, themes)
├── Packages/HarmonyTermCore/   # Core library (models, Vault, askpass, SSH, SFTP, codec, updates)
├── Tools/askpass/              # Embedded helper executable (.app/Contents/MacOS/harmony-askpass)
├── HarmonyTerm.xcodeproj/      # Xcode project & shared build scheme
├── docs/                       # Decisions, development plan, design spec, and preview
├── AGENTS.md                   # Repository conventions and security boundaries
└── ROADMAP.md                  # Milestone status and recent verification log
```

---

## License

Licensed under the **MIT License**. See the [LICENSE](LICENSE) file in the repository root for details.

---

## Documentation

- [Roadmap & Verification Log](ROADMAP.md)
- [Development Plan](docs/development-plan.md)
- [Architecture Decisions](docs/decisions.md)
- [Design Specification](docs/design/design-spec.md) & [Interactive Preview](docs/design/design-preview.html)
