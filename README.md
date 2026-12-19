# Antigravity Desktop Control (Computer Use v2.2.0)

A self-contained **Computer Use** plugin for **Windows 10 / 11** and **Antigravity** (MCP `2025-03-26`), built around a reliable **Observe -> Locate (UIA / OCR / Visual) -> Act -> Verify** desktop automation loop with hardware-level emergency-stop and human-takeover protection.

> **Zero external dependencies**: Powered by Node.js (built-in ESM), Windows PowerShell 5.1 (`-STA`), and standard Windows user-space APIs (`SendInput`, `WH_KEYBOARD_LL`, `WH_MOUSE_LL`, `MapVirtualKeyW`, `VkKeyScanW`, `SetCursorPos`, `EnumWindows`, `MoveWindow`, `System.Drawing`, `UIAutomationClient`, and `Windows.Media.Ocr` WinRT OCR). No Python or third-party npm packages required.

---

## Quick Start

### One-Line Install with Antigravity (Recommended)

Copy and paste the following instruction directly into **Antigravity** to download, extract, install, and verify the plugin automatically:

```text
Install the Antigravity plugin from https://github.com/nan1991art/antigravity-desktop-control (latest release) into %USERPROFILE%\.gemini\config\plugins\desktop-control\ and verify that all MCP tools load cleanly.
```

### Requirements
- Windows 10 or Windows 11
- Node.js 18+ (`node` available in `PATH`, or Antigravity's bundled Node runtime)
- Windows PowerShell 5.1 (built into Windows)

### Manual Installation
1. Download `desktop-control-v2.2.0.zip` from the [latest Release](https://github.com/nan1991art/antigravity-desktop-control/releases/latest).
2. Extract the archive contents directly into your global Antigravity plugins directory:
   ```text
   %USERPROFILE%\.gemini\config\plugins\desktop-control\
   ```
   Ensure the directory directly contains `plugin.json`, `mcp_config.json`, `server/`, `skills/`, `rules/`, and `assets/`.
3. Start a new Antigravity conversation (or refresh/toggle the plugin on the Customizations page) to load the MCP server, skill, and safety rules automatically.

---

## What's New in v2.2.0

- **Observe–Locate–Act–Verify Closed Loop (`desktop_act_and_verify`)**:
  - Verifies target element existence and screen/window bounds **before** acting — never blind-clicks.
  - Auto-recalculates coordinates if the target window moved or resized between locate and click (`recalc_window_point`).
  - Verifies post-action state via `expectUia`, `expectOcr`, `expectWindow`, and/or in-memory `visual_diff`.
  - Retries **once** with a fallback strategy if verification fails (e.g., `uia` <-> `ocr`, deeper `maxDepth`, or `unicode` -> `keystrokes`).
  - Never fakes completion: if still unverified after fallback retry, returns `isError: true` with `ok: false`, `verified: false`, `stuckAt`, `attempts`, `screenState`, and a screenshot.
- **Three-Way Element Location Fusion (`desktop_locate_element`) & WinRT OCR (`desktop_ocr`)**:
  - Fuses three independent channels with deterministic priority: **UIA > WinRT OCR > Visual Hint**.
  - Optional `crossCheck: true` runs OCR alongside UIA and records exact `dx`, `dy`, and `distancePx` discrepancies (preferring UIA when inconsistent).
  - Zero-dependency Windows `Windows.Media.Ocr` with CJK space-insensitive matching, `2.0x` default upscaling (inverse-mapped to true physical screen pixels), and sans-serif confusable-glyph fallback (`i`/`l`/`|` -> `l`, `0` -> `o`).
  - Per-monitor DPI awareness (`dpiX`, `dpiY`, `scaleFactor`, `monitorIndex`, and `windowRelativeCenter`).
- **Hardened Emergency Stop & Human Takeover Guard (`desktop_guard_control`)**:
  - Dedicated STA thread running `WH_KEYBOARD_LL` and `WH_MOUSE_LL` low-level hooks.
  - All agent-injected input is tagged with `AGENT_INPUT_MARKER` and cursor tracking so normal automation never self-triggers pauses.
  - Moving the cursor to the **top-left corner `(0, 0)`**, pressing global hotkey **`Ctrl+Alt+Esc`**, or any real physical keyboard/mouse input during automation immediately latches **`PAUSED`** and asynchronously releases all held virtual keys.
  - `PAUSED` **cannot be bypassed** (even with `ignoreFailsafe: true`) and never auto-resumes — explicit `resume` or `cancel` is required.

---

## Key Features (Core v2.1 Capabilities Included)

- **Virtual Keyboard Input Control**:
  - `inputMode`: `"auto"` (default, VK + scan code), `"scancode"` (hardware scan codes via `MapVirtualKeyW` + `KEYEVENTF_SCANCODE`), and `"vk"` (virtual-key code only).
  - `desktop_key_state` & `desktop_key_release_all`: Persistent key hold/release across steps with automatic stuck-key protection.
  - `desktop_key_sequence`: Timed multi-step keyboard workflows (`press`, `text`, `down`, `up`, `waitMs`) with auto-release.
  - `desktop_type_text`: `"unicode"` (IME-independent across languages) and `"keystrokes"` (`VkKeyScanW` per-character mode).
  - Full key coverage: standard keys, `F1`-`F24`, navigation keys, numpad (`num0`-`num9`, `numenter`, `num+`, `num-`, `num*`, `num/`, `num.`), and media/browser keys.
- **4 Coordinate Modes (`coordSpace`)**: `"screen"` (physical pixels), `"last_screenshot"`, `"normalized"` (`0..1000`), and `"window"` (relative to target window top-left).
- **Window Management & App Launching**: Focus/restore, minimize, maximize, polite close (`WM_CLOSE`), move/resize, monitor snapping (`left`, `right`, `top_left`, `top_right`, `bottom_left`, `bottom_right`, `center`, `full`), and `desktop_launch_app` with window-wait.
- **Batch Execution & Auto-Verification**: Chain steps with `desktop_batch` (`captureAfter: true`) or attach `screenshotAfterMs` to single actions.

---

## Tool Reference (24 Tools)

| Category | Tool | Description |
| :--- | :--- | :--- |
| **Perception & Location** | `desktop_screen_info` | Get virtual screen bounds, per-monitor bounds/working areas/DPI (`dpiX`, `dpiY`, `scaleFactor`), cursor coordinates, active window, and live `guardState` |
| | `desktop_screenshot` | Capture full virtual screen, monitor, specific window, or region; optional cursor marker, `0..1000` grid overlay (`grid`), and disk save (`savePath`) |
| | `desktop_list_windows` | List visible top-level windows (`hwnd`, `title`, `processName`, `pid`, `rect`, `dpi`, `dpiScale`, `monitorIndex`, `isMinimized`, `isMaximized`, `isForeground`) |
| | `desktop_ui_tree` | Inspect Windows UI Automation control tree with `automationId`/`nameContains`/`controlType` filters, bounding rects, centers, `windowRelativeCenter`, and non-password values (always skips `IsPassword`) |
| | `desktop_ocr` | Run zero-dependency Windows WinRT OCR on a window, monitor, region, or screen with CJK-aware matching, `2.0x` upscaling, and physical-pixel bounding boxes |
| | `desktop_locate_element` | Three-way element location fusion (`UIA > OCR > Visual`) with `crossCheck` discrepancy reporting, bounds validation, DPI scale, and window-relative coordinates |
| **Closed-Loop & Safety Guard** | `desktop_act_and_verify` | Observe-Locate-Act-Verify closed loop with pre-check validation, window-move coordinate recalculation, post-action UIA/OCR/window/visual-diff verification, 1x fallback retry, and honest failure reporting |
| | `desktop_guard_control` | Inspect or control the emergency-stop & human-takeover guard (`status`, `pause`, `resume`, `cancel`, `arm`, `disarm`, `configure`) |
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

1. **Authorized Devices Only**: Only operate this authorized Windows computer and explicitly registered/approved devices.
2. **Per-Action Confirmation for High-Risk Actions**: Always obtain explicit user confirmation immediately before payments, deleting/overwriting files (or closing unsaved work), sending messages/emails/posts, changing account or system security settings, installing/uninstalling software, or shutting down/restarting the system. Each approval applies only to that single action.
3. **Zero Secrets Exposure**: Never read, log, or keep unmasked screenshots of passwords, OTP/verification codes, or payment credentials. UI Automation unconditionally skips `IsPassword` fields.
4. **Emergency Stop & Human Takeover Pause**:
   - Moving the cursor to the top-left corner **`(0, 0)`**, pressing **`Ctrl+Alt+Esc`**, or any real physical keyboard/mouse input during automation immediately latches `PAUSED` and releases all held virtual keys.
   - While paused, all interactive actions remain blocked until explicit `desktop_guard_control(action="resume")` or `action="cancel"`. Never auto-resume or bypass with `ignoreFailsafe: true`.
5. **Windows UIPI / UAC Limitation**: Uses standard user-space Windows APIs only (no kernel drivers). Non-elevated sessions cannot inject input into elevated Administrator or UAC prompt windows.
6. **Compliance**: Never use this plugin to bypass CAPTCHAs, anti-bot verification, access controls, or game anti-cheat protections.

## License

[MIT](./LICENSE)
