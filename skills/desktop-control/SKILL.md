---
name: desktop-control
description: >-
  Computer Use v2 workflow for controlling the local Windows desktop via the
  desktop-control_desktop-control-mcp server (screenshots with optional grid/window
  targeting, UI Automation control tree inspection, window layout management,
  batch action sequences, mouse, keyboard, clipboard, and app launching). Use
  whenever the user asks to visually inspect the desktop, locate UI controls,
  or automate GUI tasks across Windows applications.
---

# Desktop Control (Computer Use v2)

Operate Windows applications reliably and with minimal round-trips using the `desktop-control_desktop-control-mcp` MCP server (via `call_mcp_tool` after reading tool schemas in `<appDataDir>\mcp\desktop-control_desktop-control-mcp\`).

## Core Computer Use Loop: Observe → Focus → Act → Verify

1. **Observe (Structure + Visuals)**:
   - Call `desktop_list_windows` to inspect open windows (`hwnd`, `title`, `processName`, `rect`, `isMinimized`, `isMaximized`, `isForeground`).
   - **Prefer `desktop_ui_tree` for exact control coordinates**: On native Win32, WPF, WinUI, Electron, and browser windows, `desktop_ui_tree` returns visible controls with `name`, `controlType`, `automationId`, `rect`, `center` (`{ x, y }`), and non-password `value`. Use `nameContains` / `controlType` (e.g. `"Button"`, `"Edit"`, `"MenuItem"`) to narrow results quickly.
   - **Use `desktop_screenshot` for visual verification or canvas/custom UI**: Supports targeting a specific `window` (`{ hwnd }` or `{ titleContains }`), `monitorIndex`, or `region`. Pass `grid: true` to overlay a `0..1000` normalized coordinate grid, or `savePath` to write the image to disk.

2. **Focus & Layout (`desktop_focus_window` / `desktop_manage_window` / `desktop_launch_app`)**:
   - Use `desktop_launch_app` with `waitWindowTitle` to start an application and wait for its window to appear.
   - Use `desktop_focus_window` before sending keyboard input, or `desktop_manage_window` (`action: "snap"` with `"left"` / `"right"` / `"top_left"` / `"center"` / `"full"`, or `"move_resize"`, `"minimize"`, `"maximize"`, `"close"`) to arrange windows cleanly side-by-side.

3. **Act with Flexible Coordinates (`coordSpace`)**:
   All mouse tools (`desktop_mouse_move`, `desktop_mouse_click`, `desktop_mouse_drag`, `desktop_mouse_scroll`) accept `coordSpace`:
   - `"screen"` (default): Absolute physical virtual-screen pixels (ideal for `desktop_ui_tree` `center` coordinates and `desktop_screen_info`).
   - `"last_screenshot"`: Pixel `(x, y)` read directly from the most recent `desktop_screenshot` image (auto-mapped via `captureRect` and `scaleX`/`scaleY`).
   - `"normalized"`: `0..1000` normalized `(x, y)` mapped onto the latest screenshot's `captureRect` (or full virtual screen if no screenshot yet) — great when `grid: true` is enabled.
   - `"window"`: Coordinates relative to a target window's top-left corner (`windowHwnd` / `windowTitleContains`, defaulting to the foreground window).
   - **Modifier clicks & scrolling**: Use `modifiers` (e.g. `["ctrl"]`, `["shift"]`) on `desktop_mouse_click` / `desktop_mouse_drag`; use `direction: "horizontal"` or `"vertical"` on `desktop_mouse_scroll`.
   - **Text & hotkeys**: Use `desktop_type_text` (`clearFirst: true` to replace existing input) for Chinese/Unicode text regardless of IME state, and `desktop_key_press` (`repeat`, `holdMs`) for shortcuts (`"ctrl+c"`, `"alt+tab"`, `"win+r"`).

## Virtual Keyboard Control (Keyboard-Driven Software)

- **Scan-code mode (`inputMode: "scancode"`)**: Pass `inputMode: "scancode"` on `desktop_key_press`, `desktop_key_state`, `desktop_key_sequence`, or `desktop_type_text` when controlling software that listens to hardware scan codes (e.g. DirectInput/raw-input apps, terminal emulators, or full-screen tools). Keep `"auto"` (default) for normal Windows apps and `"vk"` for virtual-key-only targets.
- **Keystroke typing (`mode: "keystrokes"`)**: If a window ignores `KEYEVENTF_UNICODE` text injection, use `desktop_type_text` with `mode: "keystrokes"` (sends real `VkKeyScanW` keystrokes with modifiers for ASCII, falling back to Unicode for non-ASCII characters).
- **Persistent key hold & release (`desktop_key_state` / `desktop_key_release_all`)**: Use `desktop_key_state` (`state: "down"` / `"up"`) when you need to hold keys across multiple steps (e.g. hold `shift` or a direction key, click/wait, then release). Always release held keys promptly; call `desktop_key_release_all` if anything interrupts.
- **Timed keyboard sequences (`desktop_key_sequence`)**: Use `desktop_key_sequence` to execute multi-step keyboard workflows (`press`, `text`, `down`, `up`, `waitMs`) in one call with automatic release of held keys on completion or error.
- **Full key coverage**: Supports standard keys, `f1`..`f24`, navigation keys, `num0`..`num9` / `numenter` / `num+` / `num-` / `num*` / `num/` / `num.`, and media/browser keys (`volumeup`, `volumemute`, `mediaplaypause`, `browserback`, etc.).

4. **Batch & Auto-Verify (Fewer Round-Trips)**:
   - Use `desktop_batch` to chain multiple steps (`focus_window`, `manage_window`, `mouse_*`, `key_press`, `type_text`, `clipboard_set`, `wait`) in one call, and set `captureAfter: true` (or screenshot options) to automatically receive a verification screenshot afterward.
   - On single interactive calls (`desktop_focus_window`, `desktop_manage_window`, `desktop_mouse_click`, `desktop_mouse_drag`, `desktop_mouse_scroll`, `desktop_key_press`, `desktop_type_text`), pass `screenshotAfterMs` (e.g. `400`) to wait and append a verification screenshot in the same tool response.

## Safety & Fail-Safe

- **Top-left corner fail-safe**: Moving the mouse to `(0, 0)` (`x <= 1 && y <= 1`) immediately aborts automated mouse/keyboard actions unless `ignoreFailsafe: true` is explicitly passed. Never bypass it without explicit user instruction.
- **Confirm sensitive actions**: Always ask the user for explicit confirmation before irreversible, destructive, financial, account-security, or external-communication actions (deleting files, closing unsaved work, sending messages/emails, payments, altering system settings).
- **Elevated / UAC windows**: Standard user-space `SendInput` and UIA cannot interact with elevated Administrator/UAC windows if Antigravity is not elevated. Report this clearly when encountered.
