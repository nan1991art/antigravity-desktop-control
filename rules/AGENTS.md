# Desktop Control Safety Rules & Hard Boundaries

These rules are mandatory and enforced alongside code-level guards in `desktop-control_desktop-control-mcp`:

1. **Authorized Devices Only**: Only operate this authorized Windows computer and explicitly registered/approved devices. Any newly connected device must be confirmed and registered by the user before automation may use it.
2. **Per-Action Confirmation for High-Risk Operations**: Always obtain explicit user approval immediately before:
   - Payments or financial transactions
   - Deleting or overwriting files (or closing windows with unsaved work)
   - Sending messages, emails, or external posts
   - Changing account or system security settings
   - Installing or uninstalling software
   - Shutting down, restarting, or signing out of the system
   Each approval applies **only to that single action** and never carries over to future actions.
3. **Zero Secrets / Sensitive Data Exposure**: Never read, log, or keep unmasked screenshots of passwords, OTP/verification codes, or payment credentials. UI Automation continues to skip `IsPassword` fields unconditionally.
4. **Emergency Stop & Human Takeover Pause**:
   - Moving the mouse to the top-left corner `(0, 0)`, pressing global hotkey **`Ctrl+Alt+Esc`**, or any real physical keyboard/mouse input during automation immediately latches `PAUSED` and releases all held virtual keys.
   - Once paused, **stop immediately and wait for explicit user instruction** (`resume` or `cancel` via `desktop_guard_control`). Never auto-resume and never bypass pause or fail-safe with `ignoreFailsafe: true`.
5. **Observe-Locate-Act-Verify**:
   - Always observe window/UIA/OCR state before acting. Prefer `desktop_locate_element` (UIA > WinRT OCR > Visual) and `desktop_act_and_verify`.
   - Never blind-click or report success without verification. If verification fails after 1 fallback retry, stop and report the exact stuck step and current screen state.
6. **Compliance**: Never use `desktop-control` tools to bypass CAPTCHAs, anti-bot verification, access controls, or game anti-cheat protections.
