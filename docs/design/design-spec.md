# 设计规范

交互预览：[design-preview.html](design-preview.html) （浏览器打开，地址后缀可直达指定主题，如 `#aurora-dark`、`#nebula-light`、`#ember-dark`、`#graphite-light`）。

## 主题

- 内置 8 套主题：
  - 经典主题系列：**极光青 Aurora（默认）**、星夜紫 Nebula、琥珀 Ember、石墨 Graphite
  - 日常护眼低疲劳系列：**经典暗灰 One**、**北欧灰蓝 Nord**、**柔雾蓝紫 Catppuccin**、**护眼暖灰 Gruvbox**
- 每套主题含深色、浅色两种模式，默认深色并跟随系统切换。
- 切换主题时，界面色板、终端 ANSI 16 色、编辑器语法高亮和 Dock 图标同步切换。
- 代码中只通过 token 引用颜色，token 名称与下表一致。
- 预览页中的桌面壁纸渐变、窗口阴影和窗口半透明背景仅用于演示，不属于 App token；实际窗口材质使用系统提供的效果。

### Token 说明

| Token | 用途 |
| --- | --- |
| `bg` | 窗口背景 |
| `surface` | 面板（文件面板、卡片） |
| `elev` | 浮层、激活标签 |
| `border` | 边框、分隔线 |
| `field` | 输入框、搜索框背景 |
| `glass` / `glassBorder` | 侧栏、工具栏胶囊、锁屏卡片、命令面板的半透明材质 |
| `text` / `text2` / `muted` | 主文字 / 次要文字 / 弱化文字 |
| `accent` / `accent2` | 强调色及渐变终点（主按钮、进度条、选中态） |
| `accentFg` | 强调色上的文字 |
| `sel` | 选中行、激活项背景 |
| `success` / `warning` / `error` / `info` | 状态色 |
| `warningFg` / `errorFg` | 警告色 / 错误色实心按钮上的文字 |
| `termbg` / `termfg` | 终端与编辑器背景 / 前景 |

### 经典暗灰 One

中灰低眩光底 + 柔和蓝青高亮（One Dark / One Light 经典护眼配色），适合长时间编码与运维值守。

| Token | 深色 | 浅色 |
| --- | --- | --- |
| bg | `#1D2026` | `#EAECEF` |
| surface | `#21252B` | `#F4F5F7` |
| elev | `#282C34` | `#FFFFFF` |
| border | `#323842` | `#D4D8DF` |
| field | `rgba(255,255,255,.06)` | `rgba(31,35,40,.05)` |
| glass | `rgba(35,39,46,.70)` | `rgba(242,244,247,.78)` |
| glassBorder | `rgba(255,255,255,.08)` | `rgba(31,35,40,.10)` |
| text | `#D7DAE0` | `#24292F` |
| text2 | `#9DA5B4` | `#57606A` |
| muted | `#848C9D` | `#61686F` |
| accent | `#528BFF` | `#2563EB` |
| accent2 | `#56B6C2` | `#0891B2` |
| accentFg | `#0A1426` | `#FFFFFF` |
| sel | `rgba(82,139,255,.20)` | `rgba(37,99,235,.14)` |
| success | `#98C379` | `#2E8B57` |
| warning | `#E5C07B` | `#C18401` |
| warningFg | `#1C1608` | `#1C1300` |
| error | `#E06C75` | `#E45649` |
| errorFg | `#1F0B0D` | `#1E0B0A` |
| info | `#61AFEF` | `#4078F2` |
| termbg | `#21252B` | `#FAFAFA` |
| termfg | `#C8CFD8` | `#383A42` |

### 北欧灰蓝 Nord

雾面灰蓝底 + 冰蓝雪白字色，整体色温冷静柔和、无刺眼高亮。

| Token | 深色 | 浅色 |
| --- | --- | --- |
| bg | `#242933` | `#E5E9F0` |
| surface | `#292E39` | `#ECEFF4` |
| elev | `#323846` | `#F7F9FC` |
| border | `#3E4657` | `#CBD3E0` |
| field | `rgba(236,239,244,.06)` | `rgba(46,52,64,.06)` |
| glass | `rgba(46,52,64,.72)` | `rgba(238,242,247,.78)` |
| glassBorder | `rgba(236,239,244,.08)` | `rgba(94,129,172,.16)` |
| text | `#ECEFF4` | `#2E3440` |
| text2 | `#B7C0D1` | `#4C566A` |
| muted | `#8B96AC` | `#5D677A` |
| accent | `#88C0D0` | `#4B6C96` |
| accent2 | `#81A1C1` | `#4C7A94` |
| accentFg | `#1B222C` | `#FFFFFF` |
| sel | `rgba(136,192,208,.18)` | `rgba(94,129,172,.15)` |
| success | `#A3BE8C` | `#5B8A56` |
| warning | `#EBCB8B` | `#B8862B` |
| warningFg | `#1F180A` | `#1B1304` |
| error | `#BF616A` | `#B54954` |
| errorFg | `#1A0A0C` | `#FFFFFF` |
| info | `#81A1C1` | `#5E81AC` |
| termbg | `#2E3440` | `#F8FAFC` |
| termfg | `#D8DEE9` | `#2E3440` |

### 柔雾蓝紫 Catppuccin

Mocha / Latte 柔和粉彩搭配低对比舒适灰底，层次温润耐看。

| Token | 深色 | 浅色 |
| --- | --- | --- |
| bg | `#181825` | `#E6E9EF` |
| surface | `#1E1E2E` | `#EFF1F5` |
| elev | `#27273A` | `#FAFBFD` |
| border | `#36374D` | `#CCD0DA` |
| field | `rgba(205,214,244,.06)` | `rgba(76,79,105,.06)` |
| glass | `rgba(30,30,46,.72)` | `rgba(239,241,245,.78)` |
| glassBorder | `rgba(205,214,244,.08)` | `rgba(30,102,245,.14)` |
| text | `#CDD6F4` | `#4C4F69` |
| text2 | `#A6ADC8` | `#56596E` |
| muted | `#84889A` | `#646673` |
| accent | `#89B4FA` | `#1A5CE0` |
| accent2 | `#B4BEFE` | `#7287FD` |
| accentFg | `#11111B` | `#FFFFFF` |
| sel | `rgba(137,180,250,.18)` | `rgba(30,102,245,.14)` |
| success | `#A6E3A1` | `#40A02B` |
| warning | `#F9E2AF` | `#DF8E1D` |
| warningFg | `#1E190B` | `#211402` |
| error | `#F38BA8` | `#D20F39` |
| errorFg | `#220A12` | `#FFFFFF` |
| info | `#89DCEB` | `#04A5E5` |
| termbg | `#1E1E2E` | `#F7F8FB` |
| termfg | `#CDD6F4` | `#3A3D54` |

### 护眼暖灰 Gruvbox

去蓝光暖炭灰与护眼米白纸面底色，减轻长时间阅读日志与配置文件的视疲劳。

| Token | 深色 | 浅色 |
| --- | --- | --- |
| bg | `#242424` | `#ECE6D6` |
| surface | `#282828` | `#F4EFE2` |
| elev | `#32302F` | `#FAF7F0` |
| border | `#443F3B` | `#D5CBB6` |
| field | `rgba(235,219,178,.06)` | `rgba(60,56,54,.06)` |
| glass | `rgba(45,43,42,.72)` | `rgba(244,239,226,.78)` |
| glassBorder | `rgba(235,219,178,.08)` | `rgba(80,73,69,.14)` |
| text | `#EBDBB2` | `#2E2A27` |
| text2 | `#BDAE93` | `#5C544B` |
| muted | `#978F86` | `#6D645A` |
| accent | `#83A598` | `#356E71` |
| accent2 | `#B8BB26` | `#689D6A` |
| accentFg | `#1D2021` | `#FFFFFF` |
| sel | `rgba(131,165,152,.20)` | `rgba(61,122,125,.15)` |
| success | `#B8BB26` | `#6C7A17` |
| warning | `#FABD2F` | `#B57614` |
| warningFg | `#1F1602` | `#1C1202` |
| error | `#FB4934` | `#B8251C` |
| errorFg | `#1F0704` | `#FFFFFF` |
| info | `#83A598` | `#3D7A7D` |
| termbg | `#282828` | `#F9F6EC` |
| termfg | `#EBDBB2` | `#3C3836` |

### 极光青 Aurora（默认）

深墨蓝底 + 青绿到天蓝渐变：继承终端绿的辨识度，冷静、专业。

| Token | 深色 | 浅色 |
| --- | --- | --- |
| bg | `#0B1015` | `#E4F2F5` |
| surface | `#10171D` | `#F0F8FA` |
| elev | `#18222B` | `#F8FCFD` |
| border | `#22303A` | `#B8D7DE` |
| field | `rgba(255,255,255,.05)` | `rgba(14,116,144,.08)` |
| glass | `rgba(22,32,40,.62)` | `rgba(232,246,249,.72)` |
| glassBorder | `rgba(255,255,255,.08)` | `rgba(13,148,136,.18)` |
| text | `#E6EDF3` | `#0E1A22` |
| text2 | `#A3B3BF` | `#3E5663` |
| muted | `#75848E` | `#596D76` |
| accent | `#2DD4BF` | `#0B7F75` |
| accent2 | `#38BDF8` | `#0284C7` |
| accentFg | `#03201C` | `#FFFFFF` |
| sel | `rgba(45,212,191,.14)` | `rgba(13,148,136,.16)` |
| success | `#34D399` | `#059669` |
| warning | `#FBBF24` | `#D97706` |
| warningFg | `#211602` | `#1F1000` |
| error | `#F87171` | `#DC2626` |
| errorFg | `#210909` | `#FFFFFF` |
| info | `#60A5FA` | `#0284C7` |
| termbg | `#0A0F13` | `#F2FAFC` |
| termfg | `#D7E2EA` | `#0F2933` |

### 星夜紫 Nebula

近黑紫底 + 紫罗兰到靛蓝渐变：精致、潮流。

| Token | 深色 | 浅色 |
| --- | --- | --- |
| bg | `#0E0D14` | `#ECE7FA` |
| surface | `#13121B` | `#F4F1FC` |
| elev | `#1C1A27` | `#FAF8FF` |
| border | `#2A2738` | `#CCC1EC` |
| field | `rgba(255,255,255,.05)` | `rgba(109,40,217,.08)` |
| glass | `rgba(30,27,44,.62)` | `rgba(239,234,251,.72)` |
| glassBorder | `rgba(255,255,255,.08)` | `rgba(124,58,237,.18)` |
| text | `#ECEAF4` | `#16131F` |
| text2 | `#ADA8C2` | `#4C4469` |
| muted | `#807C95` | `#6A6287` |
| accent | `#A78BFA` | `#7C3AED` |
| accent2 | `#6366F1` | `#4F46E5` |
| accentFg | `#140E26` | `#FFFFFF` |
| sel | `rgba(167,139,250,.16)` | `rgba(124,58,237,.16)` |
| success | `#4ADE80` | `#16A34A` |
| warning | `#FACC15` | `#CA8A04` |
| warningFg | `#211A00` | `#1F1500` |
| error | `#FB7185` | `#E11D48` |
| errorFg | `#22080D` | `#FFFFFF` |
| info | `#818CF8` | `#4F46E5` |
| termbg | `#0C0B11` | `#F7F4FE` |
| termfg | `#DEDAEC` | `#1E1638` |

### 琥珀 Ember

暖石墨底 + 琥珀到橙色渐变：致敬琥珀色 CRT 终端。强调色与警告色接近，警告提示须同时使用图标区分。

| Token | 深色 | 浅色 |
| --- | --- | --- |
| bg | `#121110` | `#F7ECDC` |
| surface | `#181614` | `#FCF5EA` |
| elev | `#221F1C` | `#FFFBF4` |
| border | `#302B26` | `#DFC8A6` |
| field | `rgba(255,255,255,.05)` | `rgba(180,83,9,.08)` |
| glass | `rgba(36,32,28,.62)` | `rgba(249,239,224,.72)` |
| glassBorder | `rgba(255,255,255,.08)` | `rgba(217,119,6,.18)` |
| text | `#F2EEE8` | `#1F1A15` |
| text2 | `#B8AFA4` | `#5C4E3C` |
| muted | `#887F78` | `#756655` |
| accent | `#F59E0B` | `#B45309` |
| accent2 | `#F97316` | `#EA580C` |
| accentFg | `#261400` | `#FFFFFF` |
| sel | `rgba(245,158,11,.14)` | `rgba(217,119,6,.16)` |
| success | `#A3C76D` | `#4D7C0F` |
| warning | `#F5B841` | `#B45309` |
| warningFg | `#211602` | `#FFFFFF` |
| error | `#EF6B5B` | `#C2410C` |
| errorFg | `#210B08` | `#FFFFFF` |
| info | `#7FA7D9` | `#1D4ED8` |
| termbg | `#0F0E0D` | `#FFF9F0` |
| termfg | `#E8E1D7` | `#2D1F12` |

### 石墨 Graphite

纯黑白灰 + 极少量青柠绿点缀：Vercel / Geist 式极简。

| Token | 深色 | 浅色 |
| --- | --- | --- |
| bg | `#0A0A0A` | `#E5E7EB` |
| surface | `#111111` | `#F1F3F5` |
| elev | `#1A1A1A` | `#FFFFFF` |
| border | `#262626` | `#C5CAD1` |
| field | `rgba(255,255,255,.05)` | `rgba(17,24,39,.07)` |
| glass | `rgba(28,28,28,.62)` | `rgba(236,238,241,.74)` |
| glassBorder | `rgba(255,255,255,.08)` | `rgba(17,24,39,.14)` |
| text | `#EDEDED` | `#0A0A0A` |
| text2 | `#A1A1A1` | `#4B5563` |
| muted | `#7D7D7D` | `#5F6670` |
| accent | `#FAFAFA` | `#18181B` |
| accent2 | `#A1A1AA` | `#4B5563` |
| accentFg | `#0A0A0A` | `#FFFFFF` |
| sel | `rgba(255,255,255,.16)` | `rgba(24,24,27,.12)` |
| success | `#A3E635` | `#4D7C0F` |
| warning | `#FBBF24` | `#B45309` |
| warningFg | `#211602` | `#FFFFFF` |
| error | `#F87171` | `#DC2626` |
| errorFg | `#210909` | `#FFFFFF` |
| info | `#60A5FA` | `#2563EB` |
| termbg | `#080808` | `#F9FAFB` |
| termfg | `#E5E5E5` | `#111827` |

### 终端 ANSI 16 色

顺序：0 黑、1 红、2 绿、3 黄、4 蓝、5 品红、6 青、7 白，8-15 为对应高亮色。

| 主题 / 模式 | 0-7 | 8-15 |
| --- | --- | --- |
| Aurora 深色 | `#1B2630 #F87171 #34D399 #FBBF24 #60A5FA #C084FC #2DD4BF #CBD5DC` | `#4B5D6B #FCA5A5 #6EE7B7 #FDE68A #93C5FD #D8B4FE #5EEAD4 #F1F5F9` |
| Aurora 浅色 | `#1C2B35 #DC2626 #059669 #B45309 #2563EB #9333EA #0D9488 #64748B` | `#475569 #EF4444 #10B981 #D97706 #3B82F6 #A855F7 #14B8A6 #94A3B8` |
| Nebula 深色 | `#211E2E #FB7185 #4ADE80 #FACC15 #818CF8 #E879F9 #67E8F9 #D4D0E2` | `#4E4966 #FDA4AF #86EFAC #FDE047 #A5B4FC #F0ABFC #A5F3FC #F5F3FA` |
| Nebula 浅色 | `#1F1B2E #E11D48 #16A34A #A16207 #4F46E5 #C026D3 #0891B2 #6B6585` | `#4A4560 #F43F5E #22C55E #CA8A04 #6366F1 #D946EF #06B6D4 #9C97B2` |
| Ember 深色 | `#2A2521 #EF6B5B #A3C76D #F5B841 #7FA7D9 #D38FC6 #6CC5B0 #D9D0C4` | `#5A5048 #F4948A #BFDA8E #F8CF72 #A3C2E6 #E2B0D9 #94D8C7 #F7F2EA` |
| Ember 浅色 | `#2A2018 #C2410C #4D7C0F #B45309 #1D4ED8 #A21CAF #0F766E #78716C` | `#57534E #EA580C #65A30D #D97706 #2563EB #C026D3 #0D9488 #A8A29E` |
| Graphite 深色 | `#262626 #F87171 #A3E635 #FBBF24 #60A5FA #C084FC #22D3EE #D4D4D4` | `#525252 #FCA5A5 #BEF264 #FDE68A #93C5FD #D8B4FE #67E8F9 #FAFAFA` |
| Graphite 浅色 | `#171717 #DC2626 #4D7C0F #A16207 #2563EB #9333EA #0E7490 #737373` | `#404040 #EF4444 #65A30D #CA8A04 #3B82F6 #A855F7 #0891B2 #A3A3A3` |
| One 深色 | `#282C34 #E06C75 #98C379 #E5C07B #61AFEF #C678DD #56B6C2 #ABB2BF` | `#5C6370 #EE8A91 #B1D696 #F0D197 #82C2F5 #D69AE8 #76CBD6 #E6EBF2` |
| One 浅色 | `#383A42 #E45649 #50A14F #C18401 #4078F2 #A626A4 #0184BC #696C77` | `#8E929E #EE6E63 #3E8E3E #986801 #2664E0 #8F1F8E #016B99 #A0A1A7` |
| Nord 深色 | `#3B4252 #BF616A #A3BE8C #EBCB8B #81A1C1 #B48EAD #88C0D0 #E5E9F0` | `#616E88 #D07A82 #B6D09F #F2D9A2 #96B5D4 #C7A3C0 #9CD2E0 #ECEFF4` |
| Nord 浅色 | `#3B4252 #B54954 #5B8A56 #B8862B #5E81AC #8E638B #3F8396 #677285` | `#5D687D #CC5B66 #4A7545 #9C6F1E #4C6E96 #7A5177 #2E6E80 #8B95A8` |
| Catppuccin 深色 | `#45475A #F38BA8 #A6E3A1 #F9E2AF #89B4FA #F5C2E7 #94E2D5 #BAC2DE` | `#6C7086 #F7A5BC #BCECB8 #FCEBC4 #A6C8FC #F8D5EE #B0ECE2 #DCE2F7` |
| Catppuccin 浅色 | `#4C4F69 #D20F39 #40A02B #DF8E1D #1E66F5 #EA76CB #179299 #6C6F85` | `#6C6F85 #E64553 #2F8A1E #C47812 #1652CC #D05BB2 #107A80 #8C8FA1` |
| Gruvbox 深色 | `#3C3836 #CC241D #98971A #D79921 #458588 #B16286 #689D6A #A89984` | `#7C6F64 #FB4934 #B8BB26 #FABD2F #83A598 #D3869B #8EC07C #EBDBB2` |
| Gruvbox 浅色 | `#3C3836 #B8251C #6C7A17 #B57614 #3D7A7D #8F3F71 #427B58 #665C54` | `#7C6F64 #D13429 #79740E #C9851A #2F6366 #A85086 #356648 #928374` |

## 字体

| 场景 | 字体 | 字号 |
| --- | --- | --- |
| 标题 | SF Pro（中文回退苹方） | 22 pt |
| 正文（会话列表、面板、设置） | SF Pro | 13 pt |
| 辅助信息（时间、大小、主机） | SF Pro | 11 pt |
| 终端、编辑器 | SF Mono | 13 pt，可调字号与行高 |

设置中支持分别自定义软件字体与终端 / 编辑器字体。

## 形状与材质

- 圆角：窗口 18 pt、面板 12 pt、侧栏 14 pt、按钮 / 输入框 8 pt、标签与徽章为胶囊形。
- 材质：侧栏、工具栏胶囊按钮、锁屏卡片、命令面板使用 macOS 26 Liquid Glass；终端与编辑器区域为实色，保证文字对比度。原生 `.glassEffect()` 会随桌面壁纸实时折射，实际视觉与预览页固定 `rgba` 略有差异。
- 层级：主要靠明度区分（`bg` → `surface` → `elev`），少用描边。
- 强调色仅用于主按钮、选中项、进度条和关键状态（如“跟随终端”），避免大面积高饱和色。
- 动效：克制，仅在面板展开、标签切换、传输完成时使用系统默认弹性动画。

## 窗口与视图

| 窗口 / 视图 | 内容 |
| --- | --- |
| 主窗口 | 左侧浮动玻璃侧栏（红绿灯、`⌘K` 搜索、分组会话列表与在线状态、底部 Logo 与设置）；顶部胶囊标签栏与右侧工具胶囊（分屏、文件面板、端口转发、更多）；中部终端；状态栏（连接状态、`user@host:port`、保活、编码、终端尺寸） |
| 文件面板（样式 A） | 停靠在终端右侧或底部，`⌘⇧F` 切换；面包屑路径、“跟随终端”标记、上传 / 下载 / 新建 / 刷新、筛选、弹出按钮；文件列表（名称、大小、修改时间）；底部传输队列 |
| 双栏窗口（样式 B） | 工具栏（会话标识、传输操作、列表 / 图标视图、搜索）；左本机右远程，中间传输方向按钮；底部传输队列；状态栏（项目数、剩余空间 -- 服务端支持 `statvfs@openssh.com` 时显示） |
| 编辑器标签 | 标签显示文件名与未保存标记；“`⌘S` 保存到服务器”按钮；冲突提示条（查看差异 / 覆盖 / 重新加载，查看差异为简洁只读逐行 diff 弹窗）；行号 + 语法高亮；状态栏（远程路径、语言、编码、换行符、行列、权限与属主） |
| 锁屏 | 启动不锁屏，连接新远程服务器或无操作 5 分钟 / 系统睡眠 / 系统锁屏时触发；仅遮挡界面、保持已有连接与传输不断。半透明遮罩上的玻璃卡片：Logo、“HarmonyTerm 已锁定”、主密码输入框、解锁按钮、Touch ID 入口、底部“忘记主密码？使用恢复密钥重设...”入口（锁屏页不提供重置保险库入口以防绕过锁屏） |
| 命令面板 `⌘K` | 搜索框；“会话”分组（状态点、名称、分组 · 主机）；“操作”分组（打开文件管理、新建端口转发、新建本地终端）及快捷键 |
| 会话编辑表单 | 主机、端口、用户、认证方式、私钥路径、分组、保活参数、主机指纹策略（M1a 开发时细化） |
| 设置窗口 | 外观（主题、明暗、软件字体）、终端（字体、字号、行高）、连接（保活默认值、防闲置）、安全（主密码、自动锁定、Touch ID） |

## 图标

- 造型：F1 系列，终端提示符 `>` 加下划线，下划线延伸为一个周期的正弦波，寓意 Term + Harmony。
- 风格：扁平科技风，粗细一致的圆头线条，仅保留双色渐变，无玻璃、光晕和立体高光。
- 配色：8 套主题各一版；默认（Finder、启动台）显示极光青版本，运行时 Dock 图标跟随当前主题（注意：运行时切换 Dock 图标会替换 Icon Composer 动态玻璃分层效果，退出 App 后恢复默认极光青图标）。
- 正式绘制：矢量重绘，图形占图标面积约 60%，按 macOS 26 分层图标规范输出（适配浅色、深色、着色模式），16 px 下清晰可辨。

| 版本 | 概念稿 |
| --- | --- |
| 极光青（默认） | ![F1 极光青](logos/f1_aurora_wave.jpg) |
| 星夜紫 | ![F1 星夜紫](logos/f1_nebula_wave.jpg) |
| 琥珀 | ![F1 琥珀](logos/f1_ember_wave.jpg) |
| 石墨 | ![F1 石墨](logos/f1_graphite_wave.jpg) |
| 原始参考 L1 | ![L1 玻璃质感](logos/l1_aurora_glass_reference.jpg) |
