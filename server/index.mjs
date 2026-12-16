import { spawn } from 'node:child_process';
import { dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const WORKER_PATH = join(__dirname, 'win_worker.ps1');
const SERVER_INFO = { name: 'desktop-control-mcp', version: '2.1.0' };
const DEFAULT_PROTOCOL_VERSION = '2025-03-26';
const DEFAULT_WORKER_TIMEOUT_MS = 35000;

const SERVER_INSTRUCTIONS = [
  'Desktop Control (Computer Use v2.1) controls the local Windows desktop via standard OS APIs.',
  'Workflow: Observe -> Focus -> Act -> Verify.',
  '1) Prefer desktop_ui_tree on the foreground or target window to get exact clickable control centers without guessing; use desktop_screenshot (optionally with window targeting or grid:true) for visual state.',
  "2) Mouse tools support 4 coordSpace modes: 'screen' (physical pixels), 'last_screenshot' (pixel coords from latest screenshot), 'normalized' (0..1000 coords mapped to latest capture or virtual screen), and 'window' (relative to window top-left).",
  "3) Virtual keyboard control: use desktop_key_press / desktop_key_state / desktop_key_sequence with inputMode:'scancode' for scan-code-sensitive or keyboard-driven software, desktop_type_text with mode:'keystrokes' when an app ignores Unicode events, and desktop_key_release_all to safely release held keys.",
  '4) Chain multi-step UI sequences cleanly with desktop_batch (and captureAfter:true) or pass screenshotAfterMs on interactive tools to reduce round-trips.',
  '5) Safety: Top-left corner (x <= 1 && y <= 1) triggers an immediate fail-safe abort and releases held keys unless ignoreFailsafe:true. Always confirm with the user before destructive, financial, security, or external-communication actions.',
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
