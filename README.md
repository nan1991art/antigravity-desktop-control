# Antigravity Desktop Control (Computer Use v2.1.0)

A self-contained **Computer Use** plugin for **Windows 10 / 11** and **Antigravity** (MCP `2025-03-26`), enabling a complete **Observe (Screenshots / UIA Tree) -> Focus & Layout -> Virtual Keyboard & Mouse -> Auto-Verify** desktop automation workflow.

> **Zero external dependencies**: Powered by Node.js (built-in ESM), Windows PowerShell 5.1 (`-STA`), and standard Windows user-space APIs (`SendInput`, `MapVirtualKeyW`, `VkKeyScanW`, `SetCursorPos`, `EnumWindows`, `MoveWindow`, `System.Drawing`, `UIAutomationClient`). No Python or third-party npm packages required.

---

## Quick Start

### Requirements
- Windows 10 or Windows 11
- Node.js 18+ (`node` available in `PATH`)
- Windows PowerShell 5.1 (built into Windows)

### Installation
1. Download `desktop-control-v2.1.0.zip` from the [latest Release](https://github.com/nan1991art/antigravity-desktop-control/releases/latest) (or clone this repository).
2. Extract (or clone) the plugin files into your global Antigravity plugins directory:
   ```text
   %USERPROFILE%\.gemini\config\plugins\desktop-control\
   ```
   Ensure the directory directly contains `plugin.json`, `mcp_config.json`, `server/`, `skills/`, `rules/`, and `assets/`.
3. Start a new Antigravity conversation (or toggle the plugin on the Customizations page) to load the MCP server, skill, and safety rules automatically.

---

## Key Features (v2.1.0)

- **Virtual Keyboard Input Control**:
  - `inputMode`: Supports `"auto"` (default, virtual-key + scan code), `"scancode"` (hardware scan codes via `MapVirtualKeyW` + `KEYEVENTF_SCANCODE` for scan-code-sensitive or keyboard-driven software), and `"vk"` (virtual-key code only).
  - `desktop_key_state` & `desktop_key_release_all`: Hold (`down`) and release (`up`) keys across multiple steps with automatic stuck-key protection (all held keys are released automatically on fail-safe trigger or worker exit).
  - `desktop_key_sequence`: Execute timed multi-step keyboard workflows (`press`, `text`, `down`, `up`, `waitMs`) in a single call with automatic release on completion or error.
  - `desktop_type_text`: Supports both `"unicode"` (works across languages regardless of IME state) and `"keystrokes"` (per-character `VkKeyScanW` keystrokes with modifiers for apps that ignore Unicode input).
  - Full key coverage: standard keys, `F1`-`F24`, navigation keys, numpad (`num0`-`num9`, `numenter`, `num+`, `num-`, `num*`, `num/`, `num.`), and media/browser keys.
- **Windows UI Automation Inspection (`desktop_ui_tree`)**: Enumerate visible controls with `name`, `controlType`, `automationId`, `rect`, clickable `center` coordinates, and non-password `value` (automatically skips `IsPassword` fields).
- **4 Coordinate Modes (`coordSpace`)**:
  - `"screen"` (default): Physical virtual-screen pixels.
  - `"last_screenshot"`: Pixel coordinates read directly from the latest `desktop_screenshot` image (auto-mapped via `captureRect` and `scaleX`/`scaleY`).
  - `"normalized"`: `0..1000` normalized coordinates (pairs well with `grid: true` 10x10 grid screenshots).
  - `"window"`: Coordinates relative to a target window's top-left corner.
- **Batch Execution & Auto-Verification (`desktop_batch` & `screenshotAfterMs`)**: Chain multiple window, mouse, keyboard, clipboard, and wait actions in one call with `captureAfter: true`, or attach `screenshotAfterMs` to single interactive calls.
- **Flexible Window Management (`desktop_manage_window`) & App Launching (`desktop_launch_app`)**: Focus/restore, minimize, maximize, polite close (`WM_CLOSE`), move/resize, monitor snapping (`left`, `right`, `top_left`, `top_right`, `bottom_left`, `bottom_right`, `center`, `full`), and launch apps while waiting for their window to appear.

---

## Tool Reference (20 Tools)

| Category | Tool | Description |
| :--- | :--- | :--- |
| **Perception** | `desktop_screen_info` | Get virtual screen bounds, indexed monitors, cursor coordinates, and active foreground window |
| | `desktop_screenshot` | Capture full virtual screen, monitor, specific window, or region; optional cursor marker, `0..1000` grid overlay (`grid`), and disk save (`savePath`) |
| | `desktop_list_windows` | List visible top-level windows (`hwnd`, `title`, `processName`, `pid`, `rect`, `isMinimized`, `isMaximized`, `isForeground`) |
| | `desktop_ui_tree` | Inspect Windows UI Automation control tree with bounding rects, center coordinates, and non-password values |
| **Windows & Apps** | `desktop_focus_window` | Restore and bring a target window to the foreground (optional `screenshotAfterMs`) |
| | `desktop_manage_window` | Focus/restore, minimize, maximize, close, move/resize, or snap windows to monitor halves/quadrants/center |
| | `desktop_launch_app` | Launch an application, file, or URI via ShellExecute and optionally wait for its window |
| **Mouse** | `desktop_mouse_move` | Move cursor immediately or smoothly (supports all 4 `coordSpace` modes) |
| | `desktop_mouse_click` | Left/right/middle single, double, or triple click with optional `modifiers` and `screenshotAfterMs` |
| | `desktop_mouse_drag` | Drag from start to end coordinates with optional `modifiers` and `screenshotAfterMs` |
| | `desktop_mouse_scroll` | Vertical or horizontal (`direction: "horizontal"`) mouse wheel scrolling |
| **Virtual Keyboard & Clipboard** | `desktop_key_press` | Press keys or combos with `repeat`, `holdMs`, and `inputMode` (`auto` / `scancode` / `vk`) |
| | `desktop_key_state` | Press and hold (`down`) or release (`up`) one or more virtual keys |
| | `desktop_key_release_all` | Immediately release all currently held virtual keys |
| | `desktop_key_sequence` | Run a timed sequence of key presses, holds, releases, typing, and waits with auto-release |
| | `desktop_type_text` | Type text in `unicode` or `keystrokes` mode with optional `clearFirst` and `pressEnter` |
| | `desktop_clipboard_get` | Read plain text from the Windows clipboard (with Win32 fallback) |
| | `desktop_clipboard_set` | Write or clear plain text in the Windows clipboard |
| **Orchestration** | `desktop_batch` | Execute multiple desktop actions in one call with optional `captureAfter` verification screenshot |
| | `desktop_wait` | Pause execution for `0`-`30000` ms |

---

## Safety Boundaries & Fail-Safe

- **Top-Left Corner Fail-Safe**: Moving the mouse cursor to `(0, 0)` (`x <= 1 && y <= 1`) immediately aborts automated mouse/keyboard actions and releases all held virtual keys.
- **Windows UIPI / UAC Limitation**: Uses standard Windows user-space OS APIs only (no kernel drivers). Non-elevated sessions cannot inject input into elevated Administrator or UAC prompt windows.
- **Compliance**: Never use this plugin to bypass CAPTCHAs, anti-bot checks, access controls, or game anti-cheat protections. Always confirm before destructive, financial, security, or external-communication actions.

## License

[MIT](./LICENSE)
