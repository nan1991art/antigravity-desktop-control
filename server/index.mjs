import { spawn } from 'node:child_process';
import { dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const WORKER_PATH = join(__dirname, 'win_worker.ps1');
const SERVER_INFO = { name: 'desktop-control-mcp', version: '2.2.0' };
const DEFAULT_PROTOCOL_VERSION = '2025-03-26';
const DEFAULT_WORKER_TIMEOUT_MS = 35000;

const SERVER_INSTRUCTIONS = [
  'Desktop Control (Computer Use v2.2.0) controls the local Windows desktop via standard OS APIs with safety guardrails.',
  'Workflow: Observe -> Locate (UIA > OCR > Visual) -> Act -> Verify (Retry once with fallback, never blind-click).',
  '1) Prefer desktop_locate_element (3-way fusion: UIA + WinRT OCR + visual hint with discrepancy reporting & DPI/window validation) or desktop_ui_tree to get exact control centers; use desktop_ocr for text detection on custom/canvas UI.',
  '2) Prefer desktop_act_and_verify for interactive UI steps: it verifies target existence before acting, recalculates coordinates if the window moved, checks post-action state (UIA / OCR / window / visual diff), retries once with a fallback strategy if verification fails, and reports honestly with screenshot + screen state if still stuck.',
  "3) Mouse tools support 4 coordSpace modes: 'screen' (physical pixels), 'last_screenshot' (pixels from latest screenshot), 'normalized' (0..1000), and 'window' (relative to target window top-left).",
  "4) Virtual keyboard control: desktop_key_press / desktop_key_state / desktop_key_sequence support inputMode:'auto'|'scancode'|'vk', desktop_type_text supports 'unicode'|'keystrokes', and desktop_key_release_all releases held keys.",
  '5) Hard Safety Guard (desktop_guard_control): Top-left corner (0,0), global hotkey Ctrl+Alt+Esc, or real human keyboard/mouse input during automation immediately latches PAUSED and releases held keys. NEVER bypass PAUSED or auto-resume — wait for explicit user instruction (resume or cancel). Confirm before payments, delete/overwrite, messaging, security settings, software installs, or shutdown/reboot.',
].join(' ');

const COORD_SPACE_PROP = {
  type: 'string',
  enum: ['screen', 'last_screenshot', 'normalized', 'window'],
  default: 'screen',
  description:
    "Coordinate space: 'screen' (physical virtual-screen pixels), 'last_screenshot' (pixels on the latest screenshot image), 'normalized' (0..1000 scaled to latest capture or virtual screen), or 'window' (relative to target window top-left).",
};

const WINDOW_HWND_PROP = {
  type: 'integer',
  description: "Optional window handle (hwnd) used when coordSpace is 'window'.",
};

const WINDOW_TITLE_PROP = {
  type: 'string',
  description: "Optional case-insensitive window title substring used when coordSpace is 'window' (defaults to foreground window if omitted).",
};

const FAILSAFE_PROP = {
  type: 'boolean',
  default: false,
  description:
    'If false (default), aborts immediately when the cursor is in the top-left corner (x <= 1 && y <= 1).',
};

const SCREENSHOT_AFTER_MS_PROP = {
  type: 'integer',
  minimum: 0,
  maximum: 10000,
  description:
    'Optional delay in milliseconds (0..10000) after the action completes to automatically capture and append a verification screenshot.',
};

const MODIFIERS_PROP = {
  type: 'array',
  items: { type: 'string' },
  description: "Optional modifier keys held during the mouse action (e.g. ['ctrl'], ['shift'], ['ctrl', 'shift']).",
};

const INPUT_MODE_PROP = {
  type: 'string',
  enum: ['auto', 'vk', 'scancode'],
  default: 'auto',
  description:
    "Virtual keyboard event mode: 'auto' (VK + hardware scan code), 'scancode' (hardware scan code only, ideal for DirectInput/keyboard-driven apps), or 'vk' (virtual-key code only).",
};

const SCREENSHOT_PROPERTIES = {
  region: {
    type: 'object',
    description: 'Optional capture rectangle in physical screen pixels. Takes precedence over window/monitorIndex.',
    properties: {
      x: { type: 'integer' },
      y: { type: 'integer' },
      width: { type: 'integer', minimum: 1 },
      height: { type: 'integer', minimum: 1 },
    },
    required: ['x', 'y', 'width', 'height'],
    additionalProperties: false,
  },
  window: {
    type: 'object',
    description: 'Optional target window to crop the screenshot to (by hwnd or titleContains).',
    properties: {
      hwnd: { type: 'integer' },
      titleContains: { type: 'string' },
    },
    additionalProperties: false,
  },
  monitorIndex: {
    type: 'integer',
    minimum: 0,
    description: 'Optional 0-based monitor index from desktop_screen_info to capture a single monitor.',
  },
  maxWidth: {
    type: 'integer',
    default: 1280,
    minimum: 0,
    description: 'Maximum output image width in pixels (0 disables scaling). Default 1280.',
  },
  format: {
    type: 'string',
    enum: ['jpeg', 'png'],
    default: 'jpeg',
    description: "Output image format ('jpeg' or 'png'). Default 'jpeg'.",
  },
  quality: {
    type: 'integer',
    default: 80,
    minimum: 1,
    maximum: 100,
    description: 'JPEG quality (1-100). Default 80.',
  },
  drawCursor: {
    type: 'boolean',
    default: true,
    description: 'Draw a visible crosshair/ring indicator at the current cursor position. Default true.',
  },
  grid: {
    type: 'boolean',
    default: false,
    description: 'Overlay a 10x10 normalized (0..1000) coordinate grid on the output image. Default false.',
  },
  savePath: {
    type: 'string',
    description: 'Optional file path to save the encoded screenshot image on disk.',
  },
};

const TOOLS = [
  {
    name: 'desktop_screen_info',
    description:
      'Get virtual screen bounds, indexed monitor bounds/working areas, current mouse cursor coordinates, and the active foreground window.',
    inputSchema: {
      type: 'object',
      properties: {},
      additionalProperties: false,
    },
    annotations: {
      title: 'Get Screen & Monitor Info',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_screenshot',
    description:
      'Capture a screenshot of the full virtual screen, a monitor, a specific window, or a region, with optional cursor marker, normalized 0..1000 grid overlay, scaling, and file saving.',
    inputSchema: {
      type: 'object',
      properties: SCREENSHOT_PROPERTIES,
      additionalProperties: false,
    },
    annotations: {
      title: 'Capture Desktop Screenshot',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_list_windows',
    description:
      'List visible top-level desktop windows with hwnd, title, processName, pid, rect, isMinimized, isMaximized, and isForeground.',
    inputSchema: {
      type: 'object',
      properties: {
        titleContains: {
          type: 'string',
          description: 'Optional case-insensitive substring filter on window title.',
        },
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'List Open Windows',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_focus_window',
    description:
      'Restore (if minimized) and bring a target window to the foreground by hwnd or titleContains.',
    inputSchema: {
      type: 'object',
      properties: {
        hwnd: {
          type: 'integer',
          description: 'Window handle (hwnd) from desktop_list_windows.',
        },
        titleContains: {
          type: 'string',
          description: 'Case-insensitive substring of the window title to match if hwnd is not provided.',
        },
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'Focus Window',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_manage_window',
    description:
      'Manage window state and layout: focus/restore, minimize, maximize, polite close (WM_CLOSE), move_resize, or snap to monitor quadrants/halves/center.',
    inputSchema: {
      type: 'object',
      properties: {
        action: {
          type: 'string',
          enum: ['focus', 'restore', 'minimize', 'maximize', 'close', 'move_resize', 'snap'],
          description: 'Window management action to perform.',
        },
        hwnd: {
          type: 'integer',
          description: 'Optional target window handle. Defaults to titleContains or foreground window.',
        },
        titleContains: {
          type: 'string',
          description: 'Optional case-insensitive substring of the window title.',
        },
        x: { type: 'integer', description: 'Target X position for move_resize.' },
        y: { type: 'integer', description: 'Target Y position for move_resize.' },
        width: { type: 'integer', minimum: 1, description: 'Target width for move_resize.' },
        height: { type: 'integer', minimum: 1, description: 'Target height for move_resize.' },
        snap: {
          type: 'string',
          enum: ['left', 'right', 'top_left', 'top_right', 'bottom_left', 'bottom_right', 'center', 'full'],
          description: "Snap layout preset when action is 'snap'.",
        },
        monitorIndex: {
          type: 'integer',
          minimum: 0,
          description: "Optional 0-based monitor index when action is 'snap'.",
        },
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      required: ['action'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Manage Window Layout & State',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_ui_tree',
    description:
      'Inspect the Windows UI Automation (UIA) control tree of a window (default: foreground window) with bounding rects, clickable center coordinates, controlType, automationId, and non-password text values.',
    inputSchema: {
      type: 'object',
      properties: {
        hwnd: { type: 'integer', description: 'Optional target window handle.' },
        titleContains: { type: 'string', description: 'Optional window title substring.' },
        nameContains: { type: 'string', description: 'Filter controls whose Name contains this substring (case-insensitive).' },
        controlType: { type: 'string', description: "Filter by UIA ControlType (e.g. 'Button', 'Edit', 'MenuItem', 'ListItem', 'TabItem')." },
        automationId: { type: 'string', description: 'Filter controls whose AutomationId contains this substring (case-insensitive).' },
        maxDepth: { type: 'integer', default: 4, minimum: 1, maximum: 8, description: 'Max BFS traversal depth (1..8, default 4).' },
        maxNodes: { type: 'integer', default: 120, minimum: 1, maximum: 400, description: 'Max returned nodes (1..400, default 120).' },
        includeOffscreen: { type: 'boolean', default: false, description: 'Include offscreen elements (default false).' },
        timeoutMs: { type: 'integer', default: 3000, minimum: 200, maximum: 10000, description: 'Time budget in ms (200..10000, default 3000).' },
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'Inspect UI Automation Tree',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_mouse_move',
    description: 'Move the mouse cursor to (x, y) immediately or smoothly over durationMs.',
    inputSchema: {
      type: 'object',
      properties: {
        x: { type: 'integer' },
        y: { type: 'integer' },
        durationMs: {
          type: 'integer',
          default: 0,
          minimum: 0,
          maximum: 5000,
          description: 'Optional smooth movement duration in milliseconds (default 0).',
        },
        coordSpace: COORD_SPACE_PROP,
        windowHwnd: WINDOW_HWND_PROP,
        windowTitleContains: WINDOW_TITLE_PROP,
        ignoreFailsafe: FAILSAFE_PROP,
      },
      required: ['x', 'y'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Move Mouse Cursor',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_mouse_click',
    description:
      'Click the mouse (optionally moving to (x, y) first and holding modifier keys). Omit x and y to click at the current cursor position.',
    inputSchema: {
      type: 'object',
      properties: {
        x: { type: 'integer' },
        y: { type: 'integer' },
        button: {
          type: 'string',
          enum: ['left', 'right', 'middle'],
          default: 'left',
        },
        clicks: {
          type: 'integer',
          default: 1,
          minimum: 1,
          maximum: 3,
          description: 'Number of clicks (1 = single, 2 = double, 3 = triple).',
        },
        modifiers: MODIFIERS_PROP,
        coordSpace: COORD_SPACE_PROP,
        windowHwnd: WINDOW_HWND_PROP,
        windowTitleContains: WINDOW_TITLE_PROP,
        ignoreFailsafe: FAILSAFE_PROP,
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'Click Mouse',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_mouse_drag',
    description: 'Press and drag the mouse from (fromX, fromY) to (toX, toY), optionally holding modifier keys.',
    inputSchema: {
      type: 'object',
      properties: {
        fromX: { type: 'integer' },
        fromY: { type: 'integer' },
        toX: { type: 'integer' },
        toY: { type: 'integer' },
        button: {
          type: 'string',
          enum: ['left', 'right', 'middle'],
          default: 'left',
        },
        durationMs: {
          type: 'integer',
          default: 200,
          minimum: 0,
          maximum: 5000,
        },
        modifiers: MODIFIERS_PROP,
        coordSpace: COORD_SPACE_PROP,
        windowHwnd: WINDOW_HWND_PROP,
        windowTitleContains: WINDOW_TITLE_PROP,
        ignoreFailsafe: FAILSAFE_PROP,
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      required: ['fromX', 'fromY', 'toX', 'toY'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Drag Mouse',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_mouse_scroll',
    description:
      'Scroll the mouse wheel vertically or horizontally (120 units per wheel notch). Positive = up/right, negative = down/left.',
    inputSchema: {
      type: 'object',
      properties: {
        x: { type: 'integer' },
        y: { type: 'integer' },
        delta: {
          type: 'integer',
          description: 'Wheel delta in Win32 units (e.g. 360 to scroll up/right 3 notches, -360 to scroll down/left 3 notches).',
        },
        clicks: {
          type: 'integer',
          description: 'Alternative to delta: number of wheel notches (each notch = 120).',
        },
        direction: {
          type: 'string',
          enum: ['vertical', 'horizontal'],
          default: 'vertical',
          description: "Scroll axis ('vertical' default or 'horizontal').",
        },
        coordSpace: COORD_SPACE_PROP,
        windowHwnd: WINDOW_HWND_PROP,
        windowTitleContains: WINDOW_TITLE_PROP,
        ignoreFailsafe: FAILSAFE_PROP,
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'Scroll Mouse Wheel',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_key_press',
    description:
      "Press a key or key combination (supports standard, numpad, and media keys) such as 'enter', 'ctrl+c', 'alt+tab', 'num5', or 'up', with repeat count, holdMs, and inputMode ('auto'|'scancode'|'vk').",
    inputSchema: {
      type: 'object',
      properties: {
        combo: {
          type: 'string',
          description: "Key or '+'-separated combination (e.g. 'ctrl+c', 'alt+tab', 'enter', 'num1').",
        },
        repeat: {
          type: 'integer',
          default: 1,
          minimum: 1,
          maximum: 20,
          description: 'Number of times to press the combo (1..20, default 1).',
        },
        holdMs: {
          type: 'integer',
          default: 25,
          minimum: 10,
          maximum: 5000,
          description: 'Duration in ms to hold the main key down (10..5000, default 25).',
        },
        inputMode: INPUT_MODE_PROP,
        ignoreFailsafe: FAILSAFE_PROP,
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      required: ['combo'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Press Key or Shortcut',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_key_state',
    description:
      "Hold ('down') or release ('up') one or more virtual keys persistently across steps (e.g. hold 'shift' or 'w', then release later). Automatically released on fail-safe or worker exit.",
    inputSchema: {
      type: 'object',
      properties: {
        keys: {
          description: "Key name or array of key names (e.g. 'shift', ['ctrl', 'alt'], 'w').",
          oneOf: [
            { type: 'string' },
            { type: 'array', minItems: 1, maxItems: 10, items: { type: 'string' } },
          ],
        },
        state: {
          type: 'string',
          enum: ['down', 'up'],
          description: "Whether to press and hold ('down') or release ('up') the specified keys.",
        },
        inputMode: INPUT_MODE_PROP,
        ignoreFailsafe: FAILSAFE_PROP,
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      required: ['keys', 'state'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Hold or Release Virtual Keys',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_key_release_all',
    description:
      'Safety tool to immediately release all currently held virtual keys tracked by desktop_key_state.',
    inputSchema: {
      type: 'object',
      properties: {},
      additionalProperties: false,
    },
    annotations: {
      title: 'Release All Held Keys',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_key_sequence',
    description:
      'Execute a timed multi-step virtual keyboard sequence (key presses, holds, releases, text typing, and waits) in one call, with automatic release of any held keys on completion or error.',
    inputSchema: {
      type: 'object',
      properties: {
        items: {
          type: 'array',
          minItems: 1,
          maxItems: 100,
          description: 'Ordered sequence of keyboard actions. Each item specifies one of: press, text, down, up, or waitMs.',
          items: {
            type: 'object',
            properties: {
              press: { type: 'string', description: "Key or combo to tap (e.g. 'tab', 'ctrl+s')." },
              repeat: { type: 'integer', minimum: 1, maximum: 20, default: 1 },
              holdMs: { type: 'integer', minimum: 10, maximum: 5000, default: 25 },
              text: { type: 'string', description: 'Text to type.' },
              intervalMs: { type: 'integer', minimum: 0, maximum: 1000, default: 0 },
              pressEnter: { type: 'boolean', default: false },
              clearFirst: { type: 'boolean', default: false },
              mode: { type: 'string', enum: ['unicode', 'keystrokes'], default: 'unicode' },
              down: {
                description: 'Key name or array of keys to press and hold.',
                oneOf: [{ type: 'string' }, { type: 'array', items: { type: 'string' } }],
              },
              up: {
                description: 'Key name or array of keys to release.',
                oneOf: [{ type: 'string' }, { type: 'array', items: { type: 'string' } }],
              },
              waitMs: { type: 'integer', minimum: 0, maximum: 30000, description: 'Pause duration in ms.' },
              inputMode: INPUT_MODE_PROP,
              ignoreFailsafe: FAILSAFE_PROP,
            },
            additionalProperties: false,
          },
        },
        defaultDelayMs: {
          type: 'integer',
          default: 40,
          minimum: 0,
          maximum: 5000,
          description: 'Delay in ms between consecutive non-wait items (default 40).',
        },
        inputMode: INPUT_MODE_PROP,
        releaseHeldOnFinish: {
          type: 'boolean',
          default: true,
          description: 'Automatically release any remaining held keys when the sequence finishes (default true).',
        },
        ignoreFailsafe: FAILSAFE_PROP,
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      required: ['items'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Execute Virtual Keyboard Sequence',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_type_text',
    description:
      "Type text into the focused window. Supports 'unicode' mode (all languages regardless of IME) and 'keystrokes' mode (hardware/VK keystrokes for apps that ignore Unicode events).",
    inputSchema: {
      type: 'object',
      properties: {
        text: { type: 'string' },
        intervalMs: {
          type: 'integer',
          default: 0,
          minimum: 0,
          maximum: 1000,
          description: 'Optional delay between characters in milliseconds.',
        },
        pressEnter: {
          type: 'boolean',
          default: false,
          description: 'Whether to press Enter after typing the text.',
        },
        clearFirst: {
          type: 'boolean',
          default: false,
          description: 'Send Ctrl+A then Backspace before typing to replace existing text.',
        },
        mode: {
          type: 'string',
          enum: ['unicode', 'keystrokes'],
          default: 'unicode',
          description: "Typing mode: 'unicode' (default) or 'keystrokes' (VK/scancode per character, falling back to Unicode for non-ASCII).",
        },
        inputMode: INPUT_MODE_PROP,
        ignoreFailsafe: FAILSAFE_PROP,
        screenshotAfterMs: SCREENSHOT_AFTER_MS_PROP,
      },
      required: ['text'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Type Text',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_clipboard_get',
    description: 'Read plain text currently stored in the Windows clipboard.',
    inputSchema: {
      type: 'object',
      properties: {},
      additionalProperties: false,
    },
    annotations: {
      title: 'Read Clipboard Text',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_clipboard_set',
    description: 'Write plain text to the Windows clipboard (or clear it if empty string).',
    inputSchema: {
      type: 'object',
      properties: {
        text: { type: 'string' },
      },
      required: ['text'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Write Clipboard Text',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_launch_app',
    description:
      'Launch a Windows application, file, or URI via ShellExecute and optionally wait until its window appears.',
    inputSchema: {
      type: 'object',
      properties: {
        target: {
          type: 'string',
          description: "Executable name, file path, or URI (e.g. 'notepad', 'calc', 'C:\\\\path\\\\app.exe').",
        },
        arguments: {
          type: 'string',
          description: 'Optional command-line arguments.',
        },
        workingDirectory: {
          type: 'string',
          description: 'Optional working directory.',
        },
        waitWindowTitle: {
          type: 'string',
          description: 'Optional case-insensitive window title substring to wait for after launching.',
        },
        waitTimeoutMs: {
          type: 'integer',
          default: 5000,
          minimum: 200,
          maximum: 15000,
          description: 'Max milliseconds to wait for waitWindowTitle (200..15000, default 5000).',
        },
      },
      required: ['target'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Launch Application',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: true,
    },
  },
  {
    name: 'desktop_batch',
    description:
      'Execute a sequence of desktop actions (focus_window, manage_window, mouse_move, mouse_click, mouse_drag, mouse_scroll, key_press, key_state, key_release_all, key_sequence, type_text, clipboard_set, wait) in a single tool call, optionally capturing a verification screenshot afterward.',
    inputSchema: {
      type: 'object',
      properties: {
        steps: {
          type: 'array',
          minItems: 1,
          maxItems: 50,
          description: 'Ordered list of action steps to execute.',
          items: {
            type: 'object',
            properties: {
              action: {
                type: 'string',
                enum: [
                  'focus_window',
                  'manage_window',
                  'mouse_move',
                  'mouse_click',
                  'mouse_drag',
                  'mouse_scroll',
                  'key_press',
                  'key_state',
                  'key_release_all',
                  'key_sequence',
                  'type_text',
                  'clipboard_set',
                  'wait',
                ],
              },
              params: {
                type: 'object',
                description: 'Arguments object matching the corresponding action.',
              },
            },
            required: ['action'],
            additionalProperties: false,
          },
        },
        stepDelayMs: {
          type: 'integer',
          default: 50,
          minimum: 0,
          maximum: 5000,
          description: 'Delay in ms between consecutive steps (default 50).',
        },
        stopOnError: {
          type: 'boolean',
          default: true,
          description: 'Stop executing remaining steps if a step fails (default true).',
        },
        captureAfter: {
          description: 'Set true (or pass desktop_screenshot options) to capture a verification screenshot after the batch completes.',
          oneOf: [
            { type: 'boolean' },
            { type: 'object', properties: SCREENSHOT_PROPERTIES, additionalProperties: false },
          ],
        },
      },
      required: ['steps'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Execute Batch Desktop Actions',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_wait',
    description: 'Pause execution for durationMs milliseconds (clamped to 0..30000) to wait for UI transitions.',
    inputSchema: {
      type: 'object',
      properties: {
        durationMs: {
          type: 'integer',
          default: 500,
          minimum: 0,
          maximum: 30000,
        },
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'Wait / Pause',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_ocr',
    description:
      'Run zero-dependency Windows WinRT OCR on a window, monitor, region, or full screen. Returns recognized lines and CJK-aware matching bounding boxes/centers for searchText in physical screen pixels.',
    inputSchema: {
      type: 'object',
      properties: {
        window: {
          type: 'object',
          description: 'Optional target window (hwnd or titleContains).',
          properties: {
            hwnd: { type: 'integer' },
            titleContains: { type: 'string' },
          },
          additionalProperties: false,
        },
        hwnd: { type: 'integer', description: 'Shortcut for window.hwnd.' },
        titleContains: { type: 'string', description: 'Shortcut for window.titleContains.' },
        monitorIndex: { type: 'integer', minimum: 0, description: 'Optional 0-based monitor index.' },
        region: {
          type: 'object',
          properties: {
            x: { type: 'integer' },
            y: { type: 'integer' },
            width: { type: 'integer', minimum: 1 },
            height: { type: 'integer', minimum: 1 },
          },
          required: ['x', 'y', 'width', 'height'],
          additionalProperties: false,
        },
        searchText: { type: 'string', description: 'Optional text to locate (space-insensitive for CJK text).' },
        upscale: { type: 'number', default: 2.0, minimum: 1.0, maximum: 3.0, description: 'Image upscale factor before OCR to improve small-font accuracy (default 2.0).' },
        maxLines: { type: 'integer', default: 200, minimum: 1, maximum: 500 },
        includeWords: { type: 'boolean', default: false },
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'Recognize Text (OCR)',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_locate_element',
    description:
      'Three-way element location fusion: UIA (automationId/name/controlType) > WinRT OCR > visualHint. Reports per-channel results, coordinate discrepancies (preferring UIA when inconsistent), DPI scale, monitor index, window-relative coords, and coordinate validity.',
    inputSchema: {
      type: 'object',
      properties: {
        hwnd: { type: 'integer', description: 'Optional target window handle.' },
        titleContains: { type: 'string', description: 'Optional target window title substring.' },
        scope: {
          type: 'string',
          enum: ['window', 'screen'],
          default: 'window',
          description: "Search scope ('window' default or 'screen').",
        },
        strategy: {
          type: 'string',
          enum: ['fused', 'uia', 'ocr', 'visual'],
          default: 'fused',
          description: "Location strategy: 'fused' (UIA > OCR > Visual), 'uia', 'ocr', or 'visual'.",
        },
        automationId: { type: 'string' },
        name: { type: 'string' },
        text: { type: 'string' },
        controlType: { type: 'string' },
        visualHint: {
          type: 'object',
          description: 'Optional fallback/cross-check coordinates from visual inspection.',
          properties: {
            x: { type: 'integer' },
            y: { type: 'integer' },
            coordSpace: COORD_SPACE_PROP,
          },
          required: ['x', 'y'],
          additionalProperties: false,
        },
        crossCheck: {
          type: 'boolean',
          default: false,
          description: 'When true, also runs OCR even if UIA already matched, to record any UIA vs OCR deviation.',
        },
        maxDepth: { type: 'integer', default: 5, minimum: 1, maximum: 8 },
        maxNodes: { type: 'integer', default: 250, minimum: 1, maximum: 400 },
        timeoutMs: { type: 'integer', default: 4000, minimum: 200, maximum: 10000 },
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'Locate UI Element (UIA/OCR/Visual)',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_guard_control',
    description:
      'Inspect or control the emergency-stop & human-takeover guard (WH_KEYBOARD_LL / WH_MOUSE_LL hooks). Actions: status, pause, resume, cancel, arm, disarm, configure. When paused by Ctrl+Alt+Esc, top-left (0,0), or real human input, all interactive tools stay blocked until explicit resume or cancel.',
    inputSchema: {
      type: 'object',
      properties: {
        action: {
          type: 'string',
          enum: ['status', 'pause', 'resume', 'cancel', 'arm', 'disarm', 'configure'],
          default: 'status',
        },
        reason: { type: 'string', description: 'Optional reason recorded for pause/cancel.' },
        mouseMoveThresholdPx: {
          type: 'integer',
          minimum: 5,
          maximum: 200,
          description: 'Manhattan pixel displacement threshold for human mouse takeover detection (default 20).',
        },
        detectHumanTakeover: {
          type: 'boolean',
          description: 'Enable/disable pausing when real physical keyboard/mouse input is detected during automation.',
        },
        emergencyHotkey: {
          type: 'string',
          description: "Emergency hotkey label (currently enforced in hook: 'ctrl+alt+esc').",
        },
      },
      additionalProperties: false,
    },
    annotations: {
      title: 'Emergency Stop & Takeover Guard',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  },
  {
    name: 'desktop_act_and_verify',
    description:
      'Observe-Plan-Act-Verify closed loop: validates target exists before acting (never blind-clicks), auto-recalculates coordinates if the target window moved/resized, performs the action, verifies post-action state (UIA / OCR / window / visual diff), retries once with a fallback strategy if verification fails, and reports exact stuck step + screen state + screenshot if still unsuccessful.',
    inputSchema: {
      type: 'object',
      properties: {
        action: {
          type: 'string',
          enum: ['click', 'double_click', 'right_click', 'type_text', 'key_press', 'scroll', 'focus_window', 'manage_window'],
          description: 'Action to perform inside the closed loop.',
        },
        target: {
          type: 'object',
          description: 'Target window and/or element descriptor for pre-check and fused location.',
          properties: {
            hwnd: { type: 'integer' },
            titleContains: { type: 'string' },
            scope: { type: 'string', enum: ['window', 'screen'], default: 'window' },
            strategy: { type: 'string', enum: ['fused', 'uia', 'ocr', 'visual'], default: 'fused' },
            automationId: { type: 'string' },
            name: { type: 'string' },
            text: { type: 'string' },
            controlType: { type: 'string' },
            crossCheck: { type: 'boolean', default: false },
            visualHint: {
              type: 'object',
              properties: {
                x: { type: 'integer' },
                y: { type: 'integer' },
                coordSpace: COORD_SPACE_PROP,
              },
              required: ['x', 'y'],
              additionalProperties: false,
            },
            maxDepth: { type: 'integer', default: 5, minimum: 1, maximum: 8 },
          },
          additionalProperties: false,
        },
        params: {
          type: 'object',
          description: 'Action parameters (e.g. text, clearFirst, pressEnter, mode, combo, clicks, delta, direction, modifiers, inputMode, manageAction, snap).',
        },
        verify: {
          type: 'object',
          description: 'Post-action verification criteria. If omitted, defaults to checking visual change on target window/screen.',
          properties: {
            waitAfterMs: { type: 'integer', default: 350, minimum: 0, maximum: 10000 },
            expectVisualChange: { type: 'boolean' },
            minVisualDiffRatio: { type: 'number', default: 0.002, minimum: 0, maximum: 1 },
            expectUia: {
              type: 'object',
              properties: {
                hwnd: { type: 'integer' },
                titleContains: { type: 'string' },
                automationId: { type: 'string' },
                nameContains: { type: 'string' },
                controlType: { type: 'string' },
                valueContains: { type: 'string' },
                exists: { type: 'boolean', default: true },
                isEnabled: { type: 'boolean' },
                maxDepth: { type: 'integer', default: 5, minimum: 1, maximum: 8 },
              },
              additionalProperties: false,
            },
            expectOcr: {
              type: 'object',
              properties: {
                hwnd: { type: 'integer' },
                titleContains: { type: 'string' },
                textContains: { type: 'string' },
                present: { type: 'boolean', default: true },
              },
              required: ['textContains'],
              additionalProperties: false,
            },
            expectWindow: {
              type: 'object',
              properties: {
                titleContains: { type: 'string' },
                exists: { type: 'boolean', default: true },
                isForeground: { type: 'boolean' },
              },
              additionalProperties: false,
            },
          },
          additionalProperties: false,
        },
        autoFocus: { type: 'boolean', default: true },
        retryWithFallback: { type: 'boolean', default: true },
        includeScreenshot: { type: 'boolean', default: true },
        ignoreFailsafe: FAILSAFE_PROP,
      },
      required: ['action'],
      additionalProperties: false,
    },
    annotations: {
      title: 'Observe-Act-Verify Closed Loop',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: false,
    },
  },
];

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

class WinWorkerClient {
  constructor() {
    this.proc = null;
    this.rl = null;
    this.readyPromise = null;
    this.pending = new Map();
    this.nextId = 1;
    this.queue = Promise.resolve();
    this.shuttingDown = false;
  }

  ensureStarted() {
    if (this.proc && !this.proc.killed && this.proc.exitCode === null && this.readyPromise) {
      return this.readyPromise;
    }

    this.readyPromise = new Promise((resolve, reject) => {
      const child = spawn(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-STA', '-File', WORKER_PATH],
        {
          stdio: ['pipe', 'pipe', 'pipe'],
          windowsHide: true,
        },
      );
      this.proc = child;

      let settledReady = false;
      const readyTimer = setTimeout(() => {
        if (!settledReady) {
          settledReady = true;
          this.resetWorker();
          reject(new Error('Timed out waiting for PowerShell Win32/UIA worker initialization.'));
        }
      }, 25000);

      const rl = createInterface({ input: child.stdout, crlfDelay: Infinity });
      this.rl = rl;

      child.stderr.on('data', (chunk) => {
        process.stderr.write(`[win_worker] ${chunk.toString('utf8')}`);
      });

      rl.on('line', (line) => {
        const trimmed = line.trim();
        if (!trimmed) return;

        let msg;
        try {
          msg = JSON.parse(trimmed);
        } catch {
          process.stderr.write(`[win_worker invalid json] ${trimmed}\n`);
          return;
        }

        if (!settledReady && msg.ready === true) {
          settledReady = true;
          clearTimeout(readyTimer);
          resolve();
          return;
        }

        if (msg.id !== undefined && msg.id !== null) {
          const entry = this.pending.get(msg.id);
          if (entry) {
            this.pending.delete(msg.id);
            clearTimeout(entry.timer);
            if (msg.ok) {
              entry.resolve(msg.result);
            } else {
              entry.reject(new Error(msg.error || 'Worker action failed'));
            }
          }
        }
      });

      const handleExit = (reason) => {
        clearTimeout(readyTimer);
        if (!settledReady) {
          settledReady = true;
          reject(new Error(`PowerShell worker exited before becoming ready (${reason})`));
        }
        for (const [id, entry] of this.pending.entries()) {
          this.pending.delete(id);
          clearTimeout(entry.timer);
          entry.reject(new Error(`PowerShell worker terminated (${reason})`));
        }
        if (this.proc === child) {
          this.proc = null;
          this.rl = null;
          this.readyPromise = null;
        }
      };

      child.on('error', (err) => handleExit(err.message));
      child.on('exit', (code, signal) => handleExit(`code=${code}, signal=${signal}`));
    });

    return this.readyPromise;
  }

  resetWorker() {
    try {
      if (this.proc && this.proc.exitCode === null) {
        this.proc.kill();
      }
    } catch {
      // Ignore cleanup errors
    }
    this.proc = null;
    this.rl = null;
    this.readyPromise = null;
  }

  call(action, params = {}, timeoutMs = DEFAULT_WORKER_TIMEOUT_MS) {
    const run = async () => {
      await this.ensureStarted();
      if (!this.proc || !this.proc.stdin.writable) {
        throw new Error('PowerShell worker stdin is not writable.');
      }
      const id = this.nextId++;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          if (this.pending.has(id)) {
            this.pending.delete(id);
            this.resetWorker();
            reject(new Error(`Worker action '${action}' timed out after ${timeoutMs}ms and worker was reset.`));
          }
        }, timeoutMs);

        this.pending.set(id, { resolve, reject, timer });
        const payload = JSON.stringify({ id, action, params }) + '\n';
        this.proc.stdin.write(payload, 'utf8', (err) => {
          if (err) {
            this.pending.delete(id);
            clearTimeout(timer);
            reject(err);
          }
        });
      });
    };

    const queued = this.queue.then(run, run);
    this.queue = queued.catch(() => {});
    return queued;
  }

  dispose() {
    this.shuttingDown = true;
    for (const [id, entry] of this.pending.entries()) {
      this.pending.delete(id);
      clearTimeout(entry.timer);
      entry.reject(new Error('Server shutting down'));
    }
    try {
      if (this.proc && this.proc.stdin.writable) {
        this.proc.stdin.end();
      }
    } catch {
      // Ignore cleanup errors
    }
    this.resetWorker();
  }
}

const worker = new WinWorkerClient();

function writeRpc(message) {
  process.stdout.write(JSON.stringify(message) + '\n');
}

function sendResult(id, result) {
  writeRpc({ jsonrpc: '2.0', id, result });
}

function sendError(id, code, message) {
  writeRpc({ jsonrpc: '2.0', id, error: { code, message } });
}

function formatScreenshotContent(shotRes) {
  const { base64, ...metadata } = shotRes;
  return [
    { type: 'image', data: base64, mimeType: shotRes.mimeType },
    { type: 'text', text: JSON.stringify(metadata) },
  ];
}

async function maybeAppendScreenshot(content, screenshotAfterMs) {
  if (screenshotAfterMs === undefined || screenshotAfterMs === null) {
    return content;
  }
  const raw = Number(screenshotAfterMs);
  const delay = Number.isFinite(raw) ? Math.max(0, Math.min(10000, Math.round(raw))) : 0;
  if (delay > 0) {
    await sleep(delay);
  }
  const shot = await worker.call('screenshot', {});
  return [...content, ...formatScreenshotContent(shot)];
}

function isPausedError(err) {
  const msg = err instanceof Error ? err.message : String(err);
  return msg.includes('[PAUSED:');
}

function hasElementSelector(target) {
  if (!target || typeof target !== 'object') return false;
  return Boolean(target.automationId || target.name || target.text || target.controlType || target.visualHint);
}

async function captureScreenState(targetHwnd, targetTitle) {
  const state = {};
  try {
    const info = await worker.call('screen_info', {});
    state.foregroundWindow = info.foregroundWindow || null;
    state.cursor = info.cursor || null;
    state.guardState = info.guardState || null;
  } catch (e) {
    state.screenInfoError = e instanceof Error ? e.message : String(e);
  }
  try {
    const wins = await worker.call('list_windows', {});
    state.visibleWindows = (wins.windows || []).slice(0, 12).map((w) => ({
      hwnd: w.hwnd,
      title: w.title,
      processName: w.processName,
      isForeground: w.isForeground,
    }));
  } catch (e) {
    state.listWindowsError = e instanceof Error ? e.message : String(e);
  }
  let shot = null;
  try {
    const shotOpts = {};
    if (targetHwnd || targetTitle) {
      shotOpts.window = targetHwnd ? { hwnd: targetHwnd } : { titleContains: targetTitle };
    }
    shot = await worker.call('screenshot', shotOpts);
  } catch {
    try {
      shot = await worker.call('screenshot', {});
    } catch {
      shot = null;
    }
  }
  return { state, shot };
}

async function runPostVerification(verifyOpts, targetHwnd, targetTitle, diffSlot) {
  const checks = [];
  const hasExplicit = Boolean(verifyOpts.expectUia || verifyOpts.expectOcr || verifyOpts.expectWindow);
  const wantVisual = verifyOpts.expectVisualChange === true || (!hasExplicit && verifyOpts.expectVisualChange !== false);

  if (verifyOpts.expectWindow) {
    const ew = verifyOpts.expectWindow;
    const winsRes = await worker.call('list_windows', { titleContains: ew.titleContains || '' });
    const wins = Array.isArray(winsRes.windows) ? winsRes.windows : [];
    const expectedExists = ew.exists !== false;
    const existsOk = expectedExists ? wins.length > 0 : wins.length === 0;
    let fgOk = true;
    if (ew.isForeground === true) {
      fgOk = wins.some((w) => w.isForeground);
    } else if (ew.isForeground === false) {
      fgOk = !wins.some((w) => w.isForeground);
    }
    checks.push({
      type: 'window',
      ok: existsOk && fgOk,
      expectedExists,
      matchedCount: wins.length,
      fgOk,
      sampleTitles: wins.slice(0, 3).map((w) => w.title),
    });
  }

  if (verifyOpts.expectUia) {
    const eu = verifyOpts.expectUia;
    const tree = await worker.call('ui_tree', {
      hwnd: eu.hwnd || targetHwnd || undefined,
      titleContains: eu.hwnd ? undefined : eu.titleContains || (targetHwnd ? undefined : targetTitle),
      automationId: eu.automationId || undefined,
      nameContains: eu.nameContains || undefined,
      controlType: eu.controlType || undefined,
      maxDepth: eu.maxDepth || 5,
      maxNodes: 200,
    });
    let nodes = Array.isArray(tree.nodes) ? tree.nodes : [];
    if (eu.valueContains) {
      const needle = String(eu.valueContains).toLowerCase();
      nodes = nodes.filter((n) => String(n.value || '').toLowerCase().includes(needle));
    }
    if (typeof eu.isEnabled === 'boolean') {
      nodes = nodes.filter((n) => Boolean(n.isEnabled) === eu.isEnabled);
    }
    const expectedExists = eu.exists !== false;
    const ok = expectedExists ? nodes.length > 0 : nodes.length === 0;
    checks.push({
      type: 'uia',
      ok,
      expectedExists,
      matchedCount: nodes.length,
      sampleNodes: nodes.slice(0, 3).map((n) => ({ name: n.name, controlType: n.controlType, automationId: n.automationId, value: n.value })),
    });
  }

  if (verifyOpts.expectOcr) {
    const eo = verifyOpts.expectOcr;
    const ocr = await worker.call('ocr', {
      hwnd: eo.hwnd || targetHwnd || undefined,
      titleContains: eo.hwnd ? undefined : eo.titleContains || (targetHwnd ? undefined : targetTitle),
      searchText: eo.textContains,
      maxLines: 120,
    });
    const matches = Array.isArray(ocr.matches) ? ocr.matches : [];
    const expectedPresent = eo.present !== false;
    const ok = expectedPresent ? matches.length > 0 : matches.length === 0;
    checks.push({
      type: 'ocr',
      ok,
      expectedPresent,
      query: eo.textContains,
      matchedCount: matches.length,
      language: ocr.language,
      sampleText: String(ocr.fullText || '').slice(0, 160),
    });
  }

  if (wantVisual && diffSlot) {
    const minDiff = Number.isFinite(Number(verifyOpts.minVisualDiffRatio)) ? Number(verifyOpts.minVisualDiffRatio) : 0.002;
    const diff = await worker.call('diff_snapshot_compare', {
      slot: diffSlot,
      hwnd: targetHwnd || undefined,
      titleContains: targetHwnd ? undefined : targetTitle,
      minDiffRatio: minDiff,
    });
    checks.push({
      type: 'visual_diff',
      ok: Boolean(diff.changed),
      ...diff,
    });
  }

  const allOk = checks.length > 0 && checks.every((c) => c.ok);
  return { ok: allOk, checks };
}

async function runActAndVerify(args = {}) {
  const action = String(args.action || '').trim();
  const target = args.target && typeof args.target === 'object' ? args.target : {};
  const params = args.params && typeof args.params === 'object' ? args.params : {};
  const verifyOpts = args.verify && typeof args.verify === 'object' ? args.verify : {};
  const autoFocus = args.autoFocus !== false;
  const retryWithFallback = args.retryWithFallback !== false;
  const includeScreenshot = args.includeScreenshot !== false;
  const ignoreFailsafe = Boolean(args.ignoreFailsafe);
  const waitAfterMs = Number.isFinite(Number(verifyOpts.waitAfterMs))
    ? Math.max(0, Math.min(10000, Math.round(Number(verifyOpts.waitAfterMs))))
    : 350;

  // Step 1: Check guard before doing anything
  const guardBefore = await worker.call('guard_control', { action: 'status' });
  if (guardBefore.paused) {
    return {
      isError: true,
      content: [
        {
          type: 'text',
          text: JSON.stringify({
            ok: false,
            verified: false,
            paused: true,
            stuckAt: 'guard_precheck',
            message: `[PAUSED:${guardBefore.pauseReason}] 已暂停，等你指令。原因: ${guardBefore.pauseDetail}`,
            guardState: guardBefore,
          }),
        },
      ],
    };
  }

  const targetHwnd = target.hwnd || undefined;
  const targetTitle = target.titleContains || undefined;
  const needElementLocation =
    ['click', 'double_click', 'right_click', 'scroll'].includes(action) ||
    (action === 'type_text' && hasElementSelector(target));

  // Auto-focus target window if requested
  let activeHwnd = targetHwnd;
  if (autoFocus && (targetHwnd || targetTitle) && action !== 'focus_window' && action !== 'manage_window') {
    try {
      const focused = await worker.call('focus_window', {
        hwnd: targetHwnd,
        titleContains: targetHwnd ? undefined : targetTitle,
      });
      if (focused && focused.hwnd) activeHwnd = focused.hwnd;
      await sleep(80);
    } catch (err) {
      if (isPausedError(err)) {
        const g = await worker.call('guard_control', { action: 'status' });
        return {
          isError: true,
          content: [{ type: 'text', text: JSON.stringify({ ok: false, verified: false, paused: true, stuckAt: 'auto_focus', message: err.message, guardState: g }) }],
        };
      }
      // Continue and let locate report failure honestly if target window is gone
    }
  }

  const attempts = [];
  const maxAttempts = retryWithFallback ? 2 : 1;
  let lastLocation = null;
  let lastVerification = null;
  let stuckAt = null;
  let finalStrategy = null;
  let abortedByPause = false;
  let pauseErrorMsg = '';

  const buildAttemptPlan = (attemptIdx) => {
    const baseStrat = target.strategy || 'fused';
    if (attemptIdx === 1) {
      return {
        strategy: baseStrat,
        maxDepth: target.maxDepth || 5,
        typeMode: params.mode || 'unicode',
      };
    }
    // Fallback strategy for attempt 2
    const prev = attempts[0];
    let nextStrat = baseStrat;
    let nextDepth = Math.min(8, (target.maxDepth || 5) + 2);
    let nextTypeMode = params.mode || 'unicode';

    const prevSource = prev && prev.location && prev.location.selectedSource;
    if (prevSource === 'uia') {
      if (target.text || target.name) {
        nextStrat = 'ocr';
      } else if (target.visualHint) {
        nextStrat = 'visual';
      } else {
        nextStrat = 'uia';
      }
    } else if (prevSource === 'ocr') {
      nextStrat = target.automationId || target.controlType || target.name ? 'uia' : target.visualHint ? 'visual' : 'ocr';
    } else if (!prevSource && baseStrat === 'uia' && (target.text || target.name)) {
      nextStrat = 'ocr';
    } else if (!prevSource && baseStrat === 'ocr' && (target.automationId || target.controlType || target.name)) {
      nextStrat = 'uia';
    }

    if (action === 'type_text' && nextTypeMode === 'unicode') {
      nextTypeMode = 'keystrokes';
    }

    return { strategy: nextStrat, maxDepth: nextDepth, typeMode: nextTypeMode };
  };

  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    const plan = buildAttemptPlan(attempt);
    const attemptLog = { attempt, plan, phase: 'observe' };
    attempts.push(attemptLog);

    try {
      // Capture visual baseline before acting
      const diffSlot = `act_verify_${Date.now()}_${attempt}`;
      try {
        await worker.call('diff_snapshot_capture', {
          slot: diffSlot,
          hwnd: activeHwnd,
          titleContains: activeHwnd ? undefined : targetTitle,
        });
      } catch {
        // Non-fatal if window not available yet
      }

      // Observe & Locate target element
      let resolvedPoint = null;
      if (needElementLocation) {
        if (!hasElementSelector(target)) {
          attemptLog.ok = false;
          attemptLog.error = 'No element selector provided (automationId, name, text, controlType, or visualHint). Refusing blind click.';
          stuckAt = `attempt_${attempt}:missing_selector`;
          break;
        }
        const loc = await worker.call('locate_element', {
          hwnd: activeHwnd,
          titleContains: activeHwnd ? undefined : targetTitle,
          scope: target.scope || 'window',
          strategy: plan.strategy,
          automationId: target.automationId || '',
          name: target.name || '',
          text: target.text || '',
          controlType: target.controlType || '',
          visualHint: target.visualHint || null,
          crossCheck: Boolean(target.crossCheck),
          maxDepth: plan.maxDepth,
        });
        attemptLog.location = loc;
        lastLocation = loc;

        if (!loc.found || !loc.target || !loc.target.valid) {
          attemptLog.ok = false;
          attemptLog.phase = 'precheck_failed';
          attemptLog.error = !loc.found
            ? `Element not found via strategy='${plan.strategy}'. Refusing blind click.`
            : `Located coordinates (${loc.target.screenCenter.x}, ${loc.target.screenCenter.y}) failed bounds validation (inVirtualScreen=${loc.target.inVirtualScreen}, inWindow=${loc.target.inWindow}).`;
          stuckAt = `attempt_${attempt}:locate_failed`;
          continue;
        }

        if (loc.windowSnapshot && loc.windowSnapshot.hwnd) {
          activeHwnd = loc.windowSnapshot.hwnd;
        }

        resolvedPoint = { ...loc.target.screenCenter };
        // Auto-recalculate if target window moved/resized between locate and act
        if (loc.windowSnapshot && loc.windowSnapshot.hwnd && loc.windowSnapshot.rect && target.scope !== 'screen') {
          try {
            const recalc = await worker.call('recalc_window_point', {
              hwnd: loc.windowSnapshot.hwnd,
              origWindowLeft: loc.windowSnapshot.rect.x,
              origWindowTop: loc.windowSnapshot.rect.y,
              origWindowWidth: loc.windowSnapshot.rect.width,
              origWindowHeight: loc.windowSnapshot.rect.height,
              origScreenX: resolvedPoint.x,
              origScreenY: resolvedPoint.y,
            });
            if (recalc && recalc.recalculated) {
              attemptLog.recalculatedPoint = recalc;
              resolvedPoint = { x: recalc.x, y: recalc.y };
            }
          } catch {
            // Keep validated point if live recalc unavailable
          }
        }
      }

      // Act
      attemptLog.phase = 'act';
      let actionResult = null;
      if (action === 'click' || action === 'double_click' || action === 'right_click') {
        const clicks = action === 'double_click' ? 2 : Number(params.clicks || 1);
        const button = action === 'right_click' ? 'right' : params.button || 'left';
        actionResult = await worker.call('mouse_click', {
          x: resolvedPoint.x,
          y: resolvedPoint.y,
          button,
          clicks,
          modifiers: params.modifiers || undefined,
          coordSpace: 'screen',
          ignoreFailsafe,
        });
      } else if (action === 'scroll') {
        actionResult = await worker.call('mouse_scroll', {
          x: resolvedPoint.x,
          y: resolvedPoint.y,
          delta: params.delta,
          clicks: params.clicks !== undefined ? params.clicks : params.delta === undefined ? -3 : undefined,
          direction: params.direction || 'vertical',
          coordSpace: 'screen',
          ignoreFailsafe,
        });
      } else if (action === 'type_text') {
        if (resolvedPoint) {
          await worker.call('mouse_click', {
            x: resolvedPoint.x,
            y: resolvedPoint.y,
            button: 'left',
            clicks: 1,
            coordSpace: 'screen',
            ignoreFailsafe,
          });
          await sleep(60);
        }
        actionResult = await worker.call('type_text', {
          text: String(params.text ?? ''),
          intervalMs: Number(params.intervalMs !== undefined ? params.intervalMs : 6),
          pressEnter: Boolean(params.pressEnter),
          clearFirst: Boolean(params.clearFirst),
          mode: plan.typeMode,
          inputMode: params.inputMode || 'auto',
          ignoreFailsafe,
        });
      } else if (action === 'key_press') {
        actionResult = await worker.call('key_press', {
          combo: String(params.combo || ''),
          repeat: Number(params.repeat || 1),
          holdMs: Number(params.holdMs || 25),
          inputMode: params.inputMode || 'auto',
          ignoreFailsafe,
        });
      } else if (action === 'focus_window') {
        actionResult = await worker.call('focus_window', {
          hwnd: activeHwnd,
          titleContains: activeHwnd ? undefined : targetTitle,
        });
        if (actionResult && actionResult.hwnd) activeHwnd = actionResult.hwnd;
      } else if (action === 'manage_window') {
        actionResult = await worker.call('manage_window', {
          action: params.manageAction || params.action || 'focus',
          hwnd: activeHwnd,
          titleContains: activeHwnd ? undefined : targetTitle,
          x: params.x,
          y: params.y,
          width: params.width,
          height: params.height,
          snap: params.snap,
          monitorIndex: params.monitorIndex,
        });
        if (actionResult && actionResult.hwnd) activeHwnd = actionResult.hwnd;
      } else {
        throw new Error(`Unsupported desktop_act_and_verify action: ${action}`);
      }
      attemptLog.actionResult = actionResult;

      // Wait & check guard before verifying
      if (waitAfterMs > 0) {
        await sleep(waitAfterMs);
      }
      const guardMid = await worker.call('guard_control', { action: 'status' });
      if (guardMid.paused) {
        abortedByPause = true;
        pauseErrorMsg = `[PAUSED:${guardMid.pauseReason}] 已暂停，等你指令。原因: ${guardMid.pauseDetail}`;
        attemptLog.phase = 'paused_during_wait';
        attemptLog.ok = false;
        attemptLog.error = pauseErrorMsg;
        stuckAt = `attempt_${attempt}:paused`;
        break;
      }

      // Verify
      attemptLog.phase = 'verify';
      const verification = await runPostVerification(verifyOpts, activeHwnd, targetTitle, diffSlot);
      attemptLog.verification = verification;
      lastVerification = verification;

      if (verification.ok) {
        attemptLog.ok = true;
        finalStrategy = lastLocation ? `${plan.strategy}->${lastLocation.selectedSource}` : plan.strategy;
        stuckAt = null;
        break;
      } else {
        attemptLog.ok = false;
        stuckAt = `attempt_${attempt}:verify_failed`;
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      attemptLog.ok = false;
      attemptLog.error = msg;
      if (isPausedError(err)) {
        abortedByPause = true;
        pauseErrorMsg = msg;
        stuckAt = `attempt_${attempt}:paused`;
        break;
      }
      stuckAt = `attempt_${attempt}:${attemptLog.phase}_error`;
    }
  }

  const succeeded = !abortedByPause && stuckAt === null && Boolean(lastVerification && lastVerification.ok);

  if (succeeded) {
    const payload = {
      ok: true,
      verified: true,
      action,
      attemptCount: attempts.length,
      finalStrategy,
      location: lastLocation,
      verification: lastVerification,
      attempts,
    };
    const content = [{ type: 'text', text: JSON.stringify(payload) }];
    if (includeScreenshot) {
      try {
        const shotOpts = activeHwnd ? { window: { hwnd: activeHwnd } } : targetTitle ? { window: { titleContains: targetTitle } } : {};
        const shot = await worker.call('screenshot', shotOpts);
        content.push(...formatScreenshotContent(shot));
      } catch {
        // Non-fatal
      }
    }
    return { content };
  }

  const { state: screenState, shot } = await captureScreenState(activeHwnd, targetTitle);
  const failurePayload = {
    ok: false,
    verified: false,
    paused: abortedByPause,
    action,
    stuckAt: stuckAt || 'unknown',
    message: abortedByPause ? pauseErrorMsg : `Action '${action}' did not pass verification after ${attempts.length} attempt(s). Stopped at ${stuckAt}.`,
    attemptCount: attempts.length,
    attempts,
    screenState,
  };
  const content = [{ type: 'text', text: JSON.stringify(failurePayload) }];
  if (shot && includeScreenshot) {
    content.push(...formatScreenshotContent(shot));
  }
  return { isError: true, content };
}

async function handleToolCall(name, args = {}) {
  switch (name) {
    case 'desktop_screen_info': {
      const res = await worker.call('screen_info', {});
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_screenshot': {
      const res = await worker.call('screenshot', args);
      return { content: formatScreenshotContent(res) };
    }
    case 'desktop_list_windows': {
      const res = await worker.call('list_windows', args);
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_focus_window': {
      const { screenshotAfterMs, ...workerArgs } = args;
      const res = await worker.call('focus_window', workerArgs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_manage_window': {
      const { screenshotAfterMs, ...workerArgs } = args;
      const res = await worker.call('manage_window', workerArgs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_ui_tree': {
      const timeoutMs = Math.max(DEFAULT_WORKER_TIMEOUT_MS, (Number(args.timeoutMs) || 3000) + 10000);
      const res = await worker.call('ui_tree', args, timeoutMs);
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_mouse_move': {
      const res = await worker.call('mouse_move', args);
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_mouse_click': {
      const { screenshotAfterMs, ...workerArgs } = args;
      const res = await worker.call('mouse_click', workerArgs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_mouse_drag': {
      const { screenshotAfterMs, ...workerArgs } = args;
      const res = await worker.call('mouse_drag', workerArgs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_mouse_scroll': {
      if (args.delta === undefined && args.clicks === undefined) {
        throw new Error("Either 'delta' or 'clicks' must be provided.");
      }
      const { screenshotAfterMs, ...workerArgs } = args;
      const res = await worker.call('mouse_scroll', workerArgs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_key_press': {
      const { screenshotAfterMs, ...workerArgs } = args;
      const res = await worker.call('key_press', workerArgs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_key_state': {
      const { screenshotAfterMs, ...workerArgs } = args;
      const res = await worker.call('key_state', workerArgs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_key_release_all': {
      const res = await worker.call('key_release_all', {});
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_key_sequence': {
      const { screenshotAfterMs, ...workerArgs } = args;
      const items = Array.isArray(workerArgs.items) ? workerArgs.items : [];
      const delayMs = Math.max(0, Math.min(5000, Number(workerArgs.defaultDelayMs ?? 40) || 0));
      const estimatedWait = items.reduce((acc, it) => {
        if (it && Number.isFinite(Number(it.waitMs))) {
          return acc + Math.max(0, Math.min(30000, Number(it.waitMs)));
        }
        if (it && Number.isFinite(Number(it.holdMs))) {
          return acc + Math.max(0, Math.min(5000, Number(it.holdMs))) * Math.max(1, Math.min(20, Number(it.repeat) || 1));
        }
        return acc;
      }, 0);
      const seqTimeoutMs = Math.max(DEFAULT_WORKER_TIMEOUT_MS, estimatedWait + items.length * (delayMs + 500) + 15000);
      const res = await worker.call('key_sequence', workerArgs, seqTimeoutMs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_type_text': {
      const { screenshotAfterMs, ...workerArgs } = args;
      const res = await worker.call('type_text', workerArgs);
      const content = await maybeAppendScreenshot([{ type: 'text', text: JSON.stringify(res) }], screenshotAfterMs);
      return { content };
    }
    case 'desktop_clipboard_get': {
      const res = await worker.call('clipboard_get', {});
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_clipboard_set': {
      const res = await worker.call('clipboard_set', args);
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_launch_app': {
      const timeoutMs = Math.max(DEFAULT_WORKER_TIMEOUT_MS, (Number(args.waitTimeoutMs) || 5000) + 10000);
      const res = await worker.call('launch_app', args, timeoutMs);
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_batch': {
      const { captureAfter, ...workerArgs } = args;
      const steps = Array.isArray(workerArgs.steps) ? workerArgs.steps : [];
      const delayMs = Math.max(0, Math.min(5000, Number(workerArgs.stepDelayMs ?? 50) || 0));
      const estimatedWait = steps.reduce((acc, s) => {
        if (s && s.action === 'wait' && s.params && Number.isFinite(Number(s.params.durationMs))) {
          return acc + Math.max(0, Math.min(30000, Number(s.params.durationMs)));
        }
        if (s && s.action === 'key_sequence' && s.params && Array.isArray(s.params.items)) {
          const itemWait = s.params.items.reduce((sum, it) => {
            if (it && Number.isFinite(Number(it.waitMs))) {
              return sum + Math.max(0, Math.min(30000, Number(it.waitMs)));
            }
            return sum + 200;
          }, 0);
          return acc + itemWait;
        }
        return acc;
      }, 0);
      const batchTimeoutMs = Math.max(DEFAULT_WORKER_TIMEOUT_MS, estimatedWait + steps.length * (delayMs + 1000) + 15000);

      const res = await worker.call('batch', workerArgs, batchTimeoutMs);
      const hasFailure = Array.isArray(res.results) && res.results.some((r) => !r.ok);
      let content = [{ type: 'text', text: JSON.stringify(res) }];
      if (captureAfter) {
        const shotOpts = typeof captureAfter === 'object' && captureAfter !== null ? captureAfter : {};
        try {
          const shot = await worker.call('screenshot', shotOpts);
          content = [...content, ...formatScreenshotContent(shot)];
        } catch (shotErr) {
          content.push({
            type: 'text',
            text: JSON.stringify({ captureAfterError: shotErr instanceof Error ? shotErr.message : String(shotErr) }),
          });
        }
      }
      return hasFailure ? { isError: true, content } : { content };
    }
    case 'desktop_wait': {
      const raw = Number(args.durationMs ?? 500);
      const ms = Number.isFinite(raw) ? Math.max(0, Math.min(30000, Math.round(raw))) : 500;
      await sleep(ms);
      return { content: [{ type: 'text', text: JSON.stringify({ waitedMs: ms }) }] };
    }
    case 'desktop_ocr': {
      const res = await worker.call('ocr', args, 45000);
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_locate_element': {
      const timeoutMs = Math.max(DEFAULT_WORKER_TIMEOUT_MS, (Number(args.timeoutMs) || 4000) + 15000);
      const res = await worker.call('locate_element', args, timeoutMs);
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_guard_control': {
      const res = await worker.call('guard_control', args);
      return { content: [{ type: 'text', text: JSON.stringify(res) }] };
    }
    case 'desktop_act_and_verify': {
      return await runActAndVerify(args);
    }
    default:
      throw new Error(`Unknown tool: ${name}`);
  }
}

async function handleMessage(msg) {
  if (!msg || typeof msg !== 'object') {
    return;
  }

  const hasId = Object.prototype.hasOwnProperty.call(msg, 'id') && msg.id !== null;
  const method = msg.method;

  if (!method) {
    if (hasId) {
      sendError(msg.id, -32600, 'Invalid Request: missing method');
    }
    return;
  }

  // Notifications carry no id and expect no response
  if (!hasId) {
    return;
  }

  try {
    switch (method) {
      case 'initialize': {
        const protocolVersion =
          (msg.params && typeof msg.params.protocolVersion === 'string' && msg.params.protocolVersion) ||
          DEFAULT_PROTOCOL_VERSION;
        sendResult(msg.id, {
          protocolVersion,
          capabilities: { tools: {} },
          serverInfo: SERVER_INFO,
          instructions: SERVER_INSTRUCTIONS,
        });
        break;
      }
      case 'ping': {
        sendResult(msg.id, {});
        break;
      }
      case 'resources/list': {
        sendResult(msg.id, { resources: [] });
        break;
      }
      case 'prompts/list': {
        sendResult(msg.id, { prompts: [] });
        break;
      }
      case 'tools/list': {
        sendResult(msg.id, { tools: TOOLS });
        break;
      }
      case 'tools/call': {
        const toolName = msg.params && msg.params.name;
        const toolArgs = (msg.params && msg.params.arguments) || {};
        try {
          const result = await handleToolCall(toolName, toolArgs);
          sendResult(msg.id, result);
        } catch (err) {
          sendResult(msg.id, {
            isError: true,
            content: [{ type: 'text', text: err instanceof Error ? err.message : String(err) }],
          });
        }
        break;
      }
      default: {
        sendError(msg.id, -32601, `Method not found: ${method}`);
        break;
      }
    }
  } catch (err) {
    sendError(msg.id, -32603, err instanceof Error ? err.message : String(err));
  }
}

const stdinRl = createInterface({ input: process.stdin, crlfDelay: Infinity });

stdinRl.on('line', (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let parsed;
  try {
    parsed = JSON.parse(trimmed);
  } catch (err) {
    writeRpc({ jsonrpc: '2.0', id: null, error: { code: -32700, message: `Parse error: ${err.message}` } });
    return;
  }
  void handleMessage(parsed);
});

stdinRl.on('close', () => {
  worker.dispose();
  process.exit(0);
});

process.on('SIGINT', () => {
  worker.dispose();
  process.exit(0);
});

process.on('SIGTERM', () => {
  worker.dispose();
  process.exit(0);
});
