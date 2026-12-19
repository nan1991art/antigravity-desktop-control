---
name: desktop-control
description: >-
  Computer Use workflow for controlling the local Windows desktop via the
  desktop-control_desktop-control-mcp server (observe-act-verify closed loop,
  three-way element location fusion UIA/OCR/visual, emergency-stop & human
  takeover guard, screenshots with grid/window targeting, UI Automation tree,
  window layout management, batch actions, mouse, virtual keyboard, clipboard,
  and app launching).
---

# Desktop Control (Computer Use v2.2.0)

Operate Windows applications reliably using `desktop-control_desktop-control-mcp`.

## Core Closed Loop: Observe → Locate → Act → Verify

1. **Check Guard & Observe State**:
   - `desktop_guard_control(action="status")` shows whether execution is paused (`Ctrl+Alt+Esc`, corner `(0,0)`, or human takeover) and whether low-level keyboard/mouse hooks are active.
   - `desktop_screen_info` returns per-monitor bounds, `dpiX`, `dpiY`, `scaleFactor`, cursor coordinates, foreground window, and live `guardState`.
   - `desktop_list_windows` and `desktop_ui_tree` (now supports `automationId`, `nameContains`, `controlType`, and returns `windowRelativeCenter`, `dpiScale`, `monitorIndex`).
   - `desktop_ocr` runs zero-dependency Windows WinRT OCR (CJK-aware) on a window, monitor, region, or full screen.

2. **Three-Way Element Location Fusion (`desktop_locate_element`)**:
   - Priority: **UIA > WinRT OCR > Visual hint**.
   - Set `crossCheck: true` to run OCR alongside UIA and record any `dx`/`dy`/`distancePx` discrepancy (UIA wins when inconsistent).
   - Validates coordinates against virtual screen bounds and target window rect, and exposes `windowRelativeCenter` + `dpiScale` + `monitorIndex`.

3. **Closed-Loop Action & Verification (`desktop_act_and_verify`)**:
   - Verifies target element exists and is within bounds **before** acting (refuses blind clicks).
   - Recalculates coordinates automatically if the target window moved or resized between locate and click.
   - Verifies post-action state via `expectUia`, `expectOcr`, `expectWindow`, and/or `visual_diff`.
   - If verification fails, retries **once** using a fallback strategy (e.g., `uia` ↔ `ocr`, deeper `maxDepth`, or `unicode` → `keystrokes`).
   - If still unsuccessful, returns `isError: true` with `ok: false`, `verified: false`, `stuckAt`, `attempts`, `screenState`, and a screenshot — never fakes completion.

4. **Emergency Stop & Human Takeover (`desktop_guard_control`)**:
   - `Ctrl+Alt+Esc`, top-left `(0, 0)`, or physical user keyboard/mouse input during automation immediately latches `PAUSED` and releases held keys.
   - All interactive tools stay blocked (`[PAUSED:...]`) until explicit user instruction calls `desktop_guard_control(action="resume")` or `desktop_guard_control(action="cancel")`.
   - `arm` / `disarm` enables/disables takeover watching between tool calls. `configure` adjusts `mouseMoveThresholdPx` and `detectHumanTakeover`.

5. **Focus, Layout & Virtual Keyboard**:
   - Existing v2.1 tools remain available: `desktop_screenshot`, `desktop_focus_window`, `desktop_manage_window`, `desktop_launch_app`, `desktop_mouse_*`, `desktop_key_*` (`inputMode: "auto" | "scancode" | "vk"`), `desktop_type_text` (`mode: "unicode" | "keystrokes"`), `desktop_clipboard_*`, `desktop_batch`, `desktop_wait`.
