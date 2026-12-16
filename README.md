# Antigravity Desktop Control (Computer Use v2.1.0)

适用于 **Windows 10 / 11** 与新版 **Antigravity**（MCP `2025-03-26`）的本地桌面控制插件，提供「**观察（截屏 / UIA 控件树）→ 聚焦与排版 → 虚拟键盘与鼠标操作 → 自动验证**」的 Computer Use 能力。

> **Zero external dependencies**: Uses Node.js (built-in ESM) + Windows PowerShell 5.1 (`-STA`) + Win32 / Windows UI Automation (`SendInput`, `MapVirtualKeyW`, `VkKeyScanW`, `SetCursorPos`, `EnumWindows`, `MoveWindow`, `System.Drawing`, `UIAutomationClient`). No Python or third-party npm packages required.

---

## 快速安装 / Quick Start

### 环境要求 / Requirements
- Windows 10 或 Windows 11
- Node.js 18+（`node` 命令已加入系统 `PATH`）
- Windows PowerShell 5.1（系统自带）

### 安装步骤 / Installation
1. 下载本仓库最新 Release 中的 `desktop-control-v2.1.0.zip`（或直接克隆本仓库）。
2. 将压缩包内容解压（或克隆）到 Antigravity 全局插件目录：
   ```text
   %USERPROFILE%\.gemini\config\plugins\desktop-control\
   ```
   确认目录内直接包含 `plugin.json`、`mcp_config.json`、`server/`、`skills/`、`rules/`、`assets/`。
3. 重启或开启一轮新的 Antigravity 对话即可自动发现并启用；也可以在 Antigravity 插件管理页检查 **Desktop Control (Computer Use)** 状态。

*(English Quick Start: Extract `desktop-control-v2.1.0.zip` or clone this repo into `%USERPROFILE%\.gemini\config\plugins\desktop-control\`, ensure `node` is in `PATH`, and start a new Antigravity turn.)*

---

## 核心特性（v2.1.0）

- **虚拟键盘输入控制**：
  - `inputMode`: 支持 `"auto"`（默认，VK+扫描码）、`"scancode"`（通过 `MapVirtualKeyW` 发送纯硬件扫描码 `KEYEVENTF_SCANCODE`，适合对扫描码敏感或键盘驱动型软件）和 `"vk"`。
  - `desktop_key_state` & `desktop_key_release_all`：支持跨步骤按住（`down`）与释放（`up`）按键，触发急停或服务退出时自动释放所有残留按住键，防止卡键。
  - `desktop_key_sequence`：单次调用按时序编排按键点击、长按、释放、文本输入与等待。
  - `desktop_type_text`：支持 `"unicode"`（中英文不受输入法干扰）与 `"keystrokes"`（通过 `VkKeyScanW` 逐键模拟）双模式。
  - 完整键位覆盖：主键区、`F1`–`F24`、方向/导航键、小键盘（`num0`–`num9`、`numenter`、`num+`/`-`/`*`/`/`）与多媒体/浏览器键。
- **Windows UI Automation 控件树识别（`desktop_ui_tree`）**：直接读取按钮、输入框、菜单项等控件结构、边界框与点击中心点 `center`（自动跳过 `IsPassword` 密码框）。
- **4 种坐标模式（`coordSpace`）**：`"screen"`（物理虚拟屏幕像素）、`"last_screenshot"`（最近一次截屏缩放图坐标自动换算）、`"normalized"`（`0..1000` 归一化坐标，可配 `grid: true` 网格截屏）和 `"window"`（相对目标窗口左上角）。
- **批量编排与自动截屏验证（`desktop_batch` & `screenshotAfterMs`）**：一次调用串行执行多步窗口、键鼠、剪贴板与等待操作，并自动返回验证截图。
- **灵活窗口排版（`desktop_manage_window`）与应用启动（`desktop_launch_app`）**：支持左/右半屏、四角贴靠、居中、自定义移动缩放、最小化/最大化/温和关闭，以及启动应用并等待目标窗口就绪。

---

## 工具清单（20 个）

| 类别 | 工具名 | 用途 |
| :--- | :--- | :--- |
| **感知与调试** | `desktop_screen_info` | 获取虚拟桌面尺寸、带索引的显示器列表、光标位置与前台窗口 |
| | `desktop_screenshot` | 支持全屏、指定窗口、指定显示器或自定义区域截屏；可选光标准星、10×10 归一化网格（`grid`）及落盘保存（`savePath`） |
| | `desktop_list_windows` | 列出可见顶层窗口（`hwnd`、标题、进程、位置、`isMinimized`/`isMaximized`/`isForeground`） |
| | `desktop_ui_tree` | 基于 Windows UIA 枚举窗口控件树、边界框、点击中心点与非密码文本值 |
| **窗口与应用** | `desktop_focus_window` | 恢复并置顶指定窗口（可选 `screenshotAfterMs`） |
| | `desktop_manage_window` | 聚焦/还原、最小化、最大化、关闭、移动缩放或分屏贴靠（`left`/`right`/`top_left`/`center`/`full` 等） |
| | `desktop_launch_app` | 通过 ShellExecute 启动应用、文件或 URI，并可等待目标窗口出现 |
| **鼠标操作** | `desktop_mouse_move` | 瞬时或平滑移动鼠标（支持 4 种 `coordSpace`） |
| | `desktop_mouse_click` | 左/右/中键单双三击，支持 `modifiers` 修饰键与 `screenshotAfterMs` |
| | `desktop_mouse_drag` | 拖拽操作，支持 `modifiers` 修饰键与 `screenshotAfterMs` |
| | `desktop_mouse_scroll` | 垂直或水平（`direction: "horizontal"`）滚轮滚动 |
| **虚拟键盘与剪贴板** | `desktop_key_press` | 组合键与单键输入，支持 `repeat`、`holdMs` 与 `inputMode`（`auto`/`scancode`/`vk`） |
| | `desktop_key_state` | 持续按住（`down`）或释放（`up`）一个或多个虚拟按键 |
| | `desktop_key_release_all` | 立即释放所有处于按住状态的虚拟按键（防卡键安全工具） |
| | `desktop_key_sequence` | 按时序连续执行按键、按住、释放、文本输入与等待，结束自动释放残留按住键 |
| | `desktop_type_text` | 支持 `unicode` 与 `keystrokes` 两种输入模式及 `clearFirst` |
| | `desktop_clipboard_get` | 读取 Windows 剪贴板文本（含 Win32 回退） |
| | `desktop_clipboard_set` | 写入或清空 Windows 剪贴板文本 |
| **编排与等待** | `desktop_batch` | 批量执行多步桌面动作并可选 `captureAfter` 自动截屏验证 |
| | `desktop_wait` | 等待指定毫秒数（0–30000 ms） |

---

## 安全边界与紧急停止（Fail-Safe）

- **左上角急停**：手动将鼠标移至屏幕**左上角 `(0, 0)`**（`x <= 1 && y <= 1`）时，所有单步与批量键鼠操作会立即中止并自动释放已按住的虚拟按键。
- **权限限制（Windows UIPI）**：本插件仅使用标准 Windows 用户态 API（非内核驱动）；受 Windows UIPI 隔离限制，无法操作以管理员（UAC 提权）身份运行的窗口（除非 Antigravity 本身以管理员权限运行）。
- **合规边界**：严禁用于绕过人机验证（CAPTCHA）、访问控制或游戏反作弊保护；破坏性或敏感操作前需由用户明确确认。

## License

[MIT](./LICENSE)
