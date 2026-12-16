# Desktop Control Safety Rules

- Always inspect the current desktop state (`desktop_screenshot`, `desktop_ui_tree`, and/or `desktop_list_windows`) before sending mouse clicks, keyboard input, window close actions, or `desktop_batch` sequences.
- Ask for explicit user confirmation before launching unknown executables (`desktop_launch_app`) or performing destructive, irreversible, financial, account-security, or external-communication actions (such as deleting files, closing windows with potential unsaved work, sending messages or emails, submitting payments, or altering system settings).
- Never use `desktop-control` tools (including `desktop_batch` or `desktop_ui_tree`) to bypass CAPTCHAs, anti-bot verification, access controls, or game anti-cheat protections.
- If the top-left corner fail-safe (`x <= 1 && y <= 1`) triggers, stop automated input immediately and inform the user instead of setting `ignoreFailsafe: true`.
