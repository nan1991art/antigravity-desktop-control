$ErrorActionPreference = 'Stop'

# Force UTF-8 without BOM for stdio to prevent encoding issues on non-English Windows locales
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName WindowsBase

$referencedAssemblies = @(
    'System.Drawing',
    'System.Windows.Forms',
    ([System.Windows.Automation.AutomationElement].Assembly.Location),
    ([System.Windows.Automation.ControlType].Assembly.Location),
    ([System.Windows.Rect].Assembly.Location)
)

$csharpSource = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Forms;

public static class DesktopWin32
{
    private const int SM_XVIRTUALSCREEN = 76;
    private const int SM_YVIRTUALSCREEN = 77;
    private const int SM_CXVIRTUALSCREEN = 78;
    private const int SM_CYVIRTUALSCREEN = 79;

    private const uint INPUT_MOUSE = 0;
    private const uint INPUT_KEYBOARD = 1;

    private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    private const uint MOUSEEVENTF_LEFTUP = 0x0004;
    private const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    private const uint MOUSEEVENTF_RIGHTUP = 0x0010;
    private const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020;
    private const uint MOUSEEVENTF_MIDDLEUP = 0x0040;
    private const uint MOUSEEVENTF_WHEEL = 0x0800;
    private const uint MOUSEEVENTF_HWHEEL = 0x1000;

    private const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    private const uint KEYEVENTF_KEYUP = 0x0002;
    private const uint KEYEVENTF_UNICODE = 0x0004;
    private const uint KEYEVENTF_SCANCODE = 0x0008;

    private const uint MAPVK_VK_TO_VSC = 0;
    private const uint MAPVK_VK_TO_VSC_EX = 4;

    private const int SW_MAXIMIZE = 3;
    private const int SW_MINIMIZE = 6;
    private const int SW_RESTORE = 9;
    private const uint WM_CLOSE = 0x0010;
    private const int DWMWA_CLOAKED = 14;
    private const uint CF_UNICODETEXT = 13;

    private const int WH_KEYBOARD_LL = 13;
    private const int WH_MOUSE_LL = 14;
    private const int WM_QUIT = 0x0012;
    private const int WM_KEYDOWN = 0x0100;
    private const int WM_SYSKEYDOWN = 0x0104;
    private const int WM_MOUSEMOVE = 0x0200;
    private const int WM_LBUTTONDOWN = 0x0201;
    private const int WM_RBUTTONDOWN = 0x0204;
    private const int WM_MBUTTONDOWN = 0x0207;
    private const int WM_MOUSEWHEEL = 0x020A;
    private const int WM_MOUSEHWHEEL = 0x020E;
    private const uint LLKHF_INJECTED = 0x0010;
    private const uint LLMHF_INJECTED = 0x0001;
    private const uint MONITOR_DEFAULTTONEAREST = 2;
    private const int MDT_EFFECTIVE_DPI = 0;

    private static readonly IntPtr AGENT_INPUT_MARKER = new IntPtr(0x41475933);

    private static readonly object GuardLock = new object();
    private static bool GuardPaused = false;
    private static string GuardPauseReason = string.Empty;
    private static string GuardPauseDetail = string.Empty;
    private static string GuardPausedAtUtc = string.Empty;
    private static int GuardPauseCount = 0;
    private static int GuardCancelCount = 0;
    private static string GuardLastCancelReason = string.Empty;
    private static bool GuardArmed = false;
    private static int GuardActiveActionDepth = 0;
    private static bool GuardDetectHumanTakeover = true;
    private static int GuardMouseMoveThresholdPx = 20;
    private static string GuardEmergencyHotkey = "ctrl+alt+esc";
    private static string GuardLastHumanInputKind = string.Empty;
    private static string GuardLastHumanInputUtc = string.Empty;
    private static int LastAgentCursorX = -99999;
    private static int LastAgentCursorY = -99999;
    private static int LastAgentMoveTick = 0;
    private static int BaselineCursorX = -99999;
    private static int BaselineCursorY = -99999;

    private static Thread GuardThread = null;
    private static uint GuardThreadId = 0;
    private static IntPtr KbHookHandle = IntPtr.Zero;
    private static IntPtr MouseHookHandle = IntPtr.Zero;
    private static LowLevelProc KbHookDelegate = null;
    private static LowLevelProc MouseHookDelegate = null;
    private static bool KbHookActive = false;
    private static bool MouseHookActive = false;
    private static int ReleaseKeysInFlight = 0;

    private class DiffSnapshotEntry
    {
        public string Slot;
        public byte[] Rgb;
        public int Width;
        public int Height;
        public int CaptureX;
        public int CaptureY;
        public int CaptureWidth;
        public int CaptureHeight;
        public long WindowHwnd;
        public string CapturedAtUtc;
    }

    private static readonly object DiffLock = new object();
    private static readonly Dictionary<string, DiffSnapshotEntry> DiffSnapshots = new Dictionary<string, DiffSnapshotEntry>(StringComparer.OrdinalIgnoreCase);

    private static readonly object CaptureLock = new object();
    private static bool HasLastCapture = false;
    private static int LastCaptureX = 0;
    private static int LastCaptureY = 0;
    private static int LastCaptureWidth = 0;
    private static int LastCaptureHeight = 0;
    private static double LastScaleX = 1.0;
    private static double LastScaleY = 1.0;

    private class HeldKeyEntry
    {
        public string Name;
        public ushort Vk;
        public bool Extended;
        public string InputMode;
    }

    private static readonly object HeldKeysLock = new object();
    private static readonly Dictionary<string, HeldKeyEntry> HeldKeys = new Dictionary<string, HeldKeyEntry>(StringComparer.OrdinalIgnoreCase);

    static DesktopWin32()
    {
        try
        {
            // Per-Monitor Aware V2 = -4
            if (!SetProcessDpiAwarenessContext(new IntPtr(-4)))
            {
                SetProcessDPIAware();
            }
        }
        catch
        {
            try
            {
                SetProcessDPIAware();
            }
            catch
            {
                // Best effort on older OS versions
            }
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct HARDWAREINPUT
    {
        public uint uMsg;
        public ushort wParamL;
        public ushort wParamH;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct InputUnion
    {
        [FieldOffset(0)]
        public MOUSEINPUT mi;
        [FieldOffset(0)]
        public KEYBDINPUT ki;
        [FieldOffset(0)]
        public HARDWAREINPUT hi;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT
    {
        public uint type;
        public InputUnion u;
    }

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    private delegate IntPtr LowLevelProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    public struct KBDLLHOOKSTRUCT
    {
        public uint vkCode;
        public uint scanCode;
        public uint flags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MSLLHOOKSTRUCT
    {
        public POINT pt;
        public uint mouseData;
        public uint flags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct WINMSG
    {
        public IntPtr hwnd;
        public uint message;
        public IntPtr wParam;
        public IntPtr lParam;
        public uint time;
        public POINT pt;
    }

    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr value);

    [DllImport("user32.dll")]
    private static extern bool SetProcessDPIAware();

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int nIndex);

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out POINT lpPoint);

    [DllImport("user32.dll")]
    private static extern bool SetCursorPos(int X, int Y);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    [DllImport("user32.dll")]
    private static extern uint MapVirtualKeyW(uint uCode, uint uMapType);

    [DllImport("user32.dll")]
    private static extern short VkKeyScanW(char ch);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsZoomed(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);

    [DllImport("user32.dll")]
    private static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();

    [DllImport("dwmapi.dll")]
    private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool OpenClipboard(IntPtr hWndNewOwner);

    [DllImport("user32.dll")]
    private static extern bool CloseClipboard();

    [DllImport("user32.dll")]
    private static extern IntPtr GetClipboardData(uint uFormat);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GlobalLock(IntPtr hMem);

    [DllImport("kernel32.dll")]
    private static extern bool GlobalUnlock(IntPtr hMem);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int idHook, LowLevelProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll")]
    private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr GetModuleHandle(string lpModuleName);

    [DllImport("user32.dll")]
    private static extern int GetMessage(out WINMSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);

    [DllImport("user32.dll")]
    private static extern bool TranslateMessage(ref WINMSG lpMsg);

    [DllImport("user32.dll")]
    private static extern IntPtr DispatchMessage(ref WINMSG lpMsg);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool PostThreadMessage(uint idThread, uint Msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int vKey);

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromPoint(POINT pt, uint dwFlags);

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);

    [DllImport("Shcore.dll")]
    private static extern int GetDpiForMonitor(IntPtr hmonitor, int dpiType, out uint dpiX, out uint dpiY);

    private static void QueueReleaseHeldKeysAsync()
    {
        if (Interlocked.CompareExchange(ref ReleaseKeysInFlight, 1, 0) == 0)
        {
            ThreadPool.QueueUserWorkItem(delegate(object state)
            {
                try
                {
                    ReleaseAllHeldKeys();
                }
                catch
                {
                    // Best-effort async release
                }
                finally
                {
                    Interlocked.Exchange(ref ReleaseKeysInFlight, 0);
                }
            });
        }
    }

    private static void LatchPause(string reason, string detail, bool releaseKeysAsync)
    {
        bool newlyPaused = false;
        lock (GuardLock)
        {
            if (!GuardPaused)
            {
                GuardPaused = true;
                GuardPauseReason = reason ?? "paused";
                GuardPauseDetail = detail ?? string.Empty;
                GuardPausedAtUtc = DateTime.UtcNow.ToString("o");
                GuardPauseCount++;
                newlyPaused = true;
            }
        }
        if (newlyPaused)
        {
            if (releaseKeysAsync)
            {
                QueueReleaseHeldKeysAsync();
            }
            else
            {
                try { ReleaseAllHeldKeys(); } catch {}
            }
        }
    }

    private static void MoveCursorInternal(int x, int y)
    {
        lock (GuardLock)
        {
            LastAgentCursorX = x;
            LastAgentCursorY = y;
            BaselineCursorX = x;
            BaselineCursorY = y;
            LastAgentMoveTick = Environment.TickCount;
        }
        SetCursorPos(x, y);
    }

    private static IntPtr KeyboardHookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        try
        {
            if (nCode >= 0)
            {
                int msg = wParam.ToInt32();
                if (msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN)
                {
                    KBDLLHOOKSTRUCT kb = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
                    if (kb.dwExtraInfo != AGENT_INPUT_MARKER)
                    {
                        bool ctrlDown = (GetAsyncKeyState(0x11) & 0x8000) != 0;
                        bool altDown = (GetAsyncKeyState(0x12) & 0x8000) != 0;
                        if (kb.vkCode == 0x1B && ctrlDown && altDown)
                        {
                            lock (GuardLock)
                            {
                                GuardLastHumanInputKind = "hotkey:ctrl+alt+esc";
                                GuardLastHumanInputUtc = DateTime.UtcNow.ToString("o");
                            }
                            LatchPause("hotkey_emergency_stop", "Global emergency hotkey Ctrl+Alt+Esc pressed.", true);
                        }
                        else if ((kb.flags & LLKHF_INJECTED) == 0)
                        {
                            bool shouldPause = false;
                            lock (GuardLock)
                            {
                                if (GuardDetectHumanTakeover && (GuardActiveActionDepth > 0 || GuardArmed) && !GuardPaused)
                                {
                                    GuardLastHumanInputKind = "keyboard:vk=" + kb.vkCode;
                                    GuardLastHumanInputUtc = DateTime.UtcNow.ToString("o");
                                    shouldPause = true;
                                }
                            }
                            if (shouldPause)
                            {
                                LatchPause("human_takeover", "Real keyboard input detected (vk=" + kb.vkCode + ").", true);
                            }
                        }
                    }
                }
            }
        }
        catch
        {
            // Never throw inside a Windows hook callback
        }
        return CallNextHookEx(KbHookHandle, nCode, wParam, lParam);
    }

    private static IntPtr MouseHookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        try
        {
            if (nCode >= 0)
            {
                int msg = wParam.ToInt32();
                MSLLHOOKSTRUCT ms = (MSLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(MSLLHOOKSTRUCT));
                if (ms.dwExtraInfo != AGENT_INPUT_MARKER)
                {
                    bool isInjected = (ms.flags & LLMHF_INJECTED) != 0;
                    if (msg == WM_LBUTTONDOWN || msg == WM_RBUTTONDOWN || msg == WM_MBUTTONDOWN ||
                        msg == WM_MOUSEWHEEL || msg == WM_MOUSEHWHEEL)
                    {
                        if (!isInjected)
                        {
                            bool shouldPause = false;
                            lock (GuardLock)
                            {
                                if (GuardDetectHumanTakeover && (GuardActiveActionDepth > 0 || GuardArmed) && !GuardPaused)
                                {
                                    GuardLastHumanInputKind = "mouse:msg=0x" + msg.ToString("X");
                                    GuardLastHumanInputUtc = DateTime.UtcNow.ToString("o");
                                    shouldPause = true;
                                }
                            }
                            if (shouldPause)
                            {
                                LatchPause("human_takeover", "Real mouse button/wheel input detected.", true);
                            }
                        }
                    }
                    else if (msg == WM_MOUSEMOVE)
                    {
                        bool active = false;
                        bool detect = false;
                        bool alreadyPaused = false;
                        bool isRecentAgentMove = false;
                        int threshold = 20;
                        int baseX = -99999;
                        int baseY = -99999;

                        lock (GuardLock)
                        {
                            active = (GuardActiveActionDepth > 0 || GuardArmed);
                            detect = GuardDetectHumanTakeover;
                            alreadyPaused = GuardPaused;
                            threshold = GuardMouseMoveThresholdPx;
                            baseX = BaselineCursorX;
                            baseY = BaselineCursorY;
                            uint elapsed = unchecked((uint)(Environment.TickCount - LastAgentMoveTick));
                            if (elapsed <= 150u && Math.Abs(ms.pt.X - LastAgentCursorX) <= 8 && Math.Abs(ms.pt.Y - LastAgentCursorY) <= 8)
                            {
                                isRecentAgentMove = true;
                            }
                        }

                        if (!isRecentAgentMove && active && !alreadyPaused)
                        {
                            if (ms.pt.X <= 1 && ms.pt.Y <= 1)
                            {
                                lock (GuardLock)
                                {
                                    GuardLastHumanInputKind = "corner_failsafe:(" + ms.pt.X + "," + ms.pt.Y + ")";
                                    GuardLastHumanInputUtc = DateTime.UtcNow.ToString("o");
                                }
                                LatchPause("corner_failsafe", "Cursor moved to top-left corner (" + ms.pt.X + ", " + ms.pt.Y + ").", true);
                            }
                            else if (!isInjected && detect && baseX > -90000 && baseY > -90000)
                            {
                                int dx = Math.Abs(ms.pt.X - baseX);
                                int dy = Math.Abs(ms.pt.Y - baseY);
                                if (dx + dy >= threshold)
                                {
                                    lock (GuardLock)
                                    {
                                        GuardLastHumanInputKind = "mouse_move:(" + ms.pt.X + "," + ms.pt.Y + ")";
                                        GuardLastHumanInputUtc = DateTime.UtcNow.ToString("o");
                                    }
                                    LatchPause("human_takeover", "Real mouse movement detected (" + ms.pt.X + ", " + ms.pt.Y + ").", true);
                                }
                            }
                        }
                    }
                }
            }
        }
        catch
        {
            // Never throw inside a Windows hook callback
        }
        return CallNextHookEx(MouseHookHandle, nCode, wParam, lParam);
    }

    public static void StartInputGuard()
    {
        lock (GuardLock)
        {
            if (GuardThread != null && GuardThread.IsAlive)
            {
                return;
            }
        }

        ManualResetEvent initDone = new ManualResetEvent(false);
        Thread t = new Thread(delegate()
        {
            GuardThreadId = GetCurrentThreadId();
            KbHookDelegate = new LowLevelProc(KeyboardHookCallback);
            MouseHookDelegate = new LowLevelProc(MouseHookCallback);

            IntPtr hMod = IntPtr.Zero;
            try
            {
                using (Process curProc = Process.GetCurrentProcess())
                using (ProcessModule curMod = curProc.MainModule)
                {
                    if (curMod != null)
                    {
                        hMod = GetModuleHandle(curMod.ModuleName);
                    }
                }
            }
            catch
            {
                hMod = IntPtr.Zero;
            }

            KbHookHandle = SetWindowsHookEx(WH_KEYBOARD_LL, KbHookDelegate, hMod, 0);
            if (KbHookHandle == IntPtr.Zero)
            {
                KbHookHandle = SetWindowsHookEx(WH_KEYBOARD_LL, KbHookDelegate, IntPtr.Zero, 0);
            }
            MouseHookHandle = SetWindowsHookEx(WH_MOUSE_LL, MouseHookDelegate, hMod, 0);
            if (MouseHookHandle == IntPtr.Zero)
            {
                MouseHookHandle = SetWindowsHookEx(WH_MOUSE_LL, MouseHookDelegate, IntPtr.Zero, 0);
            }

            lock (GuardLock)
            {
                KbHookActive = (KbHookHandle != IntPtr.Zero);
                MouseHookActive = (MouseHookHandle != IntPtr.Zero);
            }

            initDone.Set();

            try
            {
                WINMSG msg;
                while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0)
                {
                    TranslateMessage(ref msg);
                    DispatchMessage(ref msg);
                }
            }
            finally
            {
                if (KbHookHandle != IntPtr.Zero)
                {
                    UnhookWindowsHookEx(KbHookHandle);
                    KbHookHandle = IntPtr.Zero;
                }
                if (MouseHookHandle != IntPtr.Zero)
                {
                    UnhookWindowsHookEx(MouseHookHandle);
                    MouseHookHandle = IntPtr.Zero;
                }
                lock (GuardLock)
                {
                    KbHookActive = false;
                    MouseHookActive = false;
                }
            }
        });

        t.IsBackground = true;
        t.SetApartmentState(ApartmentState.STA);
        t.Name = "DesktopControlInputGuard";
        lock (GuardLock)
        {
            GuardThread = t;
        }
        t.Start();
        initDone.WaitOne(2000);
        initDone.Dispose();
    }

    public static void ShutdownInputGuard()
    {
        uint tid = 0;
        Thread t = null;
        lock (GuardLock)
        {
            tid = GuardThreadId;
            t = GuardThread;
        }
        if (tid != 0)
        {
            try { PostThreadMessage(tid, WM_QUIT, IntPtr.Zero, IntPtr.Zero); } catch {}
        }
        if (t != null && t.IsAlive)
        {
            try { t.Join(1000); } catch {}
        }
        lock (GuardLock)
        {
            GuardThread = null;
            GuardThreadId = 0;
        }
    }

    public static Dictionary<string, object> GetGuardStatus()
    {
        Dictionary<string, object> hooks = new Dictionary<string, object>();
        Dictionary<string, object> res = new Dictionary<string, object>();
        lock (GuardLock)
        {
            hooks["keyboard"] = KbHookActive;
            hooks["mouse"] = MouseHookActive;

            res["paused"] = GuardPaused;
            res["pauseReason"] = GuardPauseReason;
            res["pauseDetail"] = GuardPauseDetail;
            res["pausedAtUtc"] = GuardPausedAtUtc;
            res["pauseCount"] = GuardPauseCount;
            res["cancelCount"] = GuardCancelCount;
            res["lastCancelReason"] = GuardLastCancelReason;
            res["armed"] = GuardArmed;
            res["activeActionDepth"] = GuardActiveActionDepth;
            res["detectHumanTakeover"] = GuardDetectHumanTakeover;
            res["mouseMoveThresholdPx"] = GuardMouseMoveThresholdPx;
            res["emergencyHotkey"] = GuardEmergencyHotkey;
            res["lastHumanInputKind"] = GuardLastHumanInputKind;
            res["lastHumanInputUtc"] = GuardLastHumanInputUtc;
            res["hooksActive"] = hooks;
        }
        res["heldKeys"] = GetHeldKeyNamesSnapshot();
        return res;
    }

    public static void BeginAutomationAction(string label, bool ignoreFailsafe)
    {
        CheckFailsafe(ignoreFailsafe);
        POINT pt;
        bool hasPt = GetCursorPos(out pt);
        lock (GuardLock)
        {
            if (hasPt)
            {
                BaselineCursorX = pt.X;
                BaselineCursorY = pt.Y;
            }
            GuardActiveActionDepth++;
        }
    }

    public static void EndAutomationAction()
    {
        POINT pt;
        bool hasPt = GetCursorPos(out pt);
        lock (GuardLock)
        {
            if (GuardActiveActionDepth > 0)
            {
                GuardActiveActionDepth--;
            }
            if (hasPt && !GuardPaused)
            {
                BaselineCursorX = pt.X;
                BaselineCursorY = pt.Y;
            }
        }
    }

    public static Dictionary<string, object> GuardControl(
        string action, string reason, int? mouseMoveThresholdPx, bool? detectHumanTakeover, string emergencyHotkey)
    {
        string act = string.IsNullOrWhiteSpace(action) ? "status" : action.Trim().ToLowerInvariant();
        if (act == "status")
        {
            return GetGuardStatus();
        }
        if (act == "pause")
        {
            string detail = string.IsNullOrWhiteSpace(reason) ? "Manually paused via desktop_guard_control." : reason.Trim();
            LatchPause("manual_pause", detail, false);
            return GetGuardStatus();
        }
        if (act == "resume")
        {
            POINT pt;
            if (GetCursorPos(out pt) && pt.X <= 1 && pt.Y <= 1)
            {
                throw new InvalidOperationException("Cannot resume while cursor is still in top-left corner (" + pt.X + ", " + pt.Y + "). Move cursor away first.");
            }
            lock (GuardLock)
            {
                GuardPaused = false;
                GuardPauseReason = string.Empty;
                GuardPauseDetail = string.Empty;
                GuardPausedAtUtc = string.Empty;
                if (GetCursorPos(out pt))
                {
                    BaselineCursorX = pt.X;
                    BaselineCursorY = pt.Y;
                    LastAgentCursorX = pt.X;
                    LastAgentCursorY = pt.Y;
                }
                LastAgentMoveTick = Environment.TickCount;
            }
            return GetGuardStatus();
        }
        if (act == "cancel")
        {
            ReleaseAllHeldKeys();
            POINT pt;
            lock (GuardLock)
            {
                GuardPaused = false;
                GuardPauseReason = string.Empty;
                GuardPauseDetail = string.Empty;
                GuardPausedAtUtc = string.Empty;
                GuardArmed = false;
                GuardCancelCount++;
                GuardLastCancelReason = string.IsNullOrWhiteSpace(reason) ? "Cancelled by user/agent." : reason.Trim();
                if (GetCursorPos(out pt))
                {
                    BaselineCursorX = pt.X;
                    BaselineCursorY = pt.Y;
                    LastAgentCursorX = pt.X;
                    LastAgentCursorY = pt.Y;
                }
            }
            return GetGuardStatus();
        }
        if (act == "arm")
        {
            POINT pt;
            lock (GuardLock)
            {
                if (GuardPaused)
                {
                    throw new InvalidOperationException("Cannot arm guard while paused. Call resume or cancel first.");
                }
                GuardArmed = true;
                if (GetCursorPos(out pt))
                {
                    BaselineCursorX = pt.X;
                    BaselineCursorY = pt.Y;
                    LastAgentCursorX = pt.X;
                    LastAgentCursorY = pt.Y;
                }
                LastAgentMoveTick = Environment.TickCount;
            }
            return GetGuardStatus();
        }
        if (act == "disarm")
        {
            lock (GuardLock)
            {
                GuardArmed = false;
            }
            return GetGuardStatus();
        }
        if (act == "configure")
        {
            lock (GuardLock)
            {
                if (mouseMoveThresholdPx.HasValue)
                {
                    GuardMouseMoveThresholdPx = Math.Max(5, Math.Min(200, mouseMoveThresholdPx.Value));
                }
                if (detectHumanTakeover.HasValue)
                {
                    GuardDetectHumanTakeover = detectHumanTakeover.Value;
                }
                if (!string.IsNullOrWhiteSpace(emergencyHotkey))
                {
                    GuardEmergencyHotkey = emergencyHotkey.Trim().ToLowerInvariant();
                }
            }
            return GetGuardStatus();
        }
        throw new ArgumentException("Unsupported guard_control action: " + action + ". Expected 'status', 'pause', 'resume', 'cancel', 'arm', 'disarm', or 'configure'.");
    }

    private static void GetMonitorDpi(Screen s, out uint dpiX, out uint dpiY)
    {
        dpiX = 96;
        dpiY = 96;
        try
        {
            POINT center;
            center.X = s.Bounds.X + (s.Bounds.Width / 2);
            center.Y = s.Bounds.Y + (s.Bounds.Height / 2);
            IntPtr hMon = MonitorFromPoint(center, MONITOR_DEFAULTTONEAREST);
            if (hMon != IntPtr.Zero)
            {
                uint dx = 96, dy = 96;
                int hr = GetDpiForMonitor(hMon, MDT_EFFECTIVE_DPI, out dx, out dy);
                if (hr == 0 && dx > 0 && dy > 0)
                {
                    dpiX = dx;
                    dpiY = dy;
                }
            }
        }
        catch
        {
            dpiX = 96;
            dpiY = 96;
        }
    }

    private static int GetWindowMonitorIndex(IntPtr hWnd)
    {
        try
        {
            Screen[] screens = Screen.AllScreens;
            Screen target = Screen.FromHandle(hWnd);
            for (int i = 0; i < screens.Length; i++)
            {
                if (string.Equals(screens[i].DeviceName, target.DeviceName, StringComparison.OrdinalIgnoreCase))
                {
                    return i;
                }
            }
        }
        catch {}
        return 0;
    }

    private static int GetPointMonitorIndex(int x, int y)
    {
        try
        {
            Screen[] screens = Screen.AllScreens;
            System.Drawing.Point pt = new System.Drawing.Point(x, y);
            for (int i = 0; i < screens.Length; i++)
            {
                if (screens[i].Bounds.Contains(pt))
                {
                    return i;
                }
            }
        }
        catch {}
        return 0;
    }

    private static uint GetSafeWindowDpi(IntPtr hWnd)
    {
        try
        {
            uint dpi = GetDpiForWindow(hWnd);
            if (dpi > 0) return dpi;
        }
        catch {}
        try
        {
            Screen s = Screen.FromHandle(hWnd);
            uint dx, dy;
            GetMonitorDpi(s, out dx, out dy);
            return dx;
        }
        catch {}
        return 96;
    }

    public static void CheckFailsafe(bool ignoreFailsafe)
    {
        bool paused = false;
        string pReason = string.Empty;
        string pDetail = string.Empty;
        lock (GuardLock)
        {
            paused = GuardPaused;
            pReason = GuardPauseReason;
            pDetail = GuardPauseDetail;
        }
        if (paused)
        {
            throw new InvalidOperationException("[PAUSED:" + pReason + "] 已暂停，等你指令。原因: " + pDetail + " 请调用 desktop_guard_control(action='resume') 继续，或 desktop_guard_control(action='cancel') 取消当前任务。");
        }

        if (ignoreFailsafe)
        {
            return;
        }
        POINT pt;
        if (GetCursorPos(out pt))
        {
            if (pt.X <= 1 && pt.Y <= 1)
            {
                LatchPause("corner_failsafe", "Cursor is in top-left corner (" + pt.X + ", " + pt.Y + ").", false);
                throw new InvalidOperationException("[PAUSED:corner_failsafe] 已暂停，等你指令。原因: 光标位于左上角急停区 (" + pt.X + ", " + pt.Y + ")，已释放所有按住的按键。请移开鼠标后调用 desktop_guard_control(action='resume') 或 desktop_guard_control(action='cancel')。");
            }
        }
    }

    private static IntPtr ResolveTargetWindow(long? hwndValue, string titleContains, bool fallbackForeground)
    {
        IntPtr target = IntPtr.Zero;
        if (hwndValue.HasValue && hwndValue.Value > 0)
        {
            target = new IntPtr(hwndValue.Value);
            if (!IsWindow(target) || !IsWindowVisible(target))
            {
                throw new InvalidOperationException("Target window handle is not visible: " + hwndValue.Value);
            }
            return target;
        }

        if (!string.IsNullOrWhiteSpace(titleContains))
        {
            string filter = titleContains.Trim();
            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                if (!IsWindowVisible(hWnd) || IsWindowCloaked(hWnd))
                {
                    return true;
                }
                string title = GetWindowTitle(hWnd);
                if (!string.IsNullOrWhiteSpace(title) && title.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    target = hWnd;
                    return false;
                }
                return true;
            }, IntPtr.Zero);

            if (target == IntPtr.Zero)
            {
                throw new InvalidOperationException("No matching window found for titleContains='" + titleContains + "'.");
            }
            return target;
        }

        if (fallbackForeground)
        {
            target = GetForegroundWindow();
            if (target == IntPtr.Zero)
            {
                throw new InvalidOperationException("No foreground window is currently active.");
            }
            return target;
        }

        throw new ArgumentException("Either hwnd or titleContains must be provided.");
    }

    public static POINT ResolvePoint(int x, int y, string coordSpace, long? windowHwnd, string windowTitleContains)
    {
        string mode = string.IsNullOrEmpty(coordSpace) ? "screen" : coordSpace.Trim().ToLowerInvariant();
        if (mode == "screen")
        {
            POINT pt = new POINT();
            pt.X = x;
            pt.Y = y;
            return pt;
        }
        if (mode == "last_screenshot")
        {
            lock (CaptureLock)
            {
                if (!HasLastCapture)
                {
                    throw new InvalidOperationException("No screenshot has been captured in this session yet; call desktop_screenshot before using coordSpace='last_screenshot'.");
                }
                POINT pt = new POINT();
                pt.X = LastCaptureX + (int)Math.Round(x * LastScaleX);
                pt.Y = LastCaptureY + (int)Math.Round(y * LastScaleY);
                return pt;
            }
        }
        if (mode == "normalized")
        {
            int bx, by, bw, bh;
            lock (CaptureLock)
            {
                if (HasLastCapture && LastCaptureWidth > 0 && LastCaptureHeight > 0)
                {
                    bx = LastCaptureX;
                    by = LastCaptureY;
                    bw = LastCaptureWidth;
                    bh = LastCaptureHeight;
                }
                else
                {
                    bx = GetSystemMetrics(SM_XVIRTUALSCREEN);
                    by = GetSystemMetrics(SM_YVIRTUALSCREEN);
                    bw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
                    bh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
                }
            }
            POINT pt = new POINT();
            pt.X = bx + (int)Math.Round((x / 1000.0) * bw);
            pt.Y = by + (int)Math.Round((y / 1000.0) * bh);
            return pt;
        }
        if (mode == "window")
        {
            IntPtr win = ResolveTargetWindow(windowHwnd, windowTitleContains, true);
            RECT rc;
            if (!GetWindowRect(win, out rc))
            {
                throw new InvalidOperationException("Failed to read target window rectangle.");
            }
            POINT pt = new POINT();
            pt.X = rc.Left + x;
            pt.Y = rc.Top + y;
            return pt;
        }
        throw new ArgumentException("Unsupported coordSpace: " + coordSpace + ". Expected 'screen', 'last_screenshot', 'normalized', or 'window'.");
    }

    private static Dictionary<string, object> RectToDict(int x, int y, int width, int height)
    {
        Dictionary<string, object> d = new Dictionary<string, object>();
        d["x"] = x;
        d["y"] = y;
        d["width"] = width;
        d["height"] = height;
        return d;
    }

    private static string GetWindowTitle(IntPtr hWnd)
    {
        int len = GetWindowTextLength(hWnd);
        if (len <= 0)
        {
            return string.Empty;
        }
        StringBuilder sb = new StringBuilder(len + 2);
        GetWindowText(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    private static bool IsWindowCloaked(IntPtr hWnd)
    {
        try
        {
            int cloaked = 0;
            int hr = DwmGetWindowAttribute(hWnd, DWMWA_CLOAKED, out cloaked, Marshal.SizeOf(typeof(int)));
            return hr == 0 && cloaked != 0;
        }
        catch
        {
            return false;
        }
    }

    private static Dictionary<string, object> BuildWindowInfo(IntPtr hWnd, IntPtr fgHwnd)
    {
        string title = GetWindowTitle(hWnd);
        RECT rc;
        GetWindowRect(hWnd, out rc);
        uint pid = 0;
        GetWindowThreadProcessId(hWnd, out pid);
        string procName = string.Empty;
        try
        {
            if (pid > 0)
            {
                using (Process p = Process.GetProcessById((int)pid))
                {
                    procName = p.ProcessName;
                }
            }
        }
        catch
        {
            procName = string.Empty;
        }

        uint dpi = GetSafeWindowDpi(hWnd);
        int monIdx = GetWindowMonitorIndex(hWnd);

        Dictionary<string, object> info = new Dictionary<string, object>();
        info["hwnd"] = hWnd.ToInt64();
        info["title"] = title;
        info["processName"] = procName;
        info["pid"] = (int)pid;
        info["rect"] = RectToDict(rc.Left, rc.Top, rc.Right - rc.Left, rc.Bottom - rc.Top);
        info["isMinimized"] = IsIconic(hWnd);
        info["isMaximized"] = IsZoomed(hWnd);
        info["isForeground"] = (hWnd == fgHwnd);
        info["dpi"] = (int)dpi;
        info["dpiScale"] = Math.Round(dpi / 96.0, 4);
        info["monitorIndex"] = monIdx;
        return info;
    }

    public static Dictionary<string, object> GetScreenInfo()
    {
        int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
        int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
        int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
        int vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);

        Screen[] allScreens = Screen.AllScreens;
        List<Dictionary<string, object>> monitors = new List<Dictionary<string, object>>();
        for (int i = 0; i < allScreens.Length; i++)
        {
            Screen s = allScreens[i];
            uint dpiX, dpiY;
            GetMonitorDpi(s, out dpiX, out dpiY);
            Dictionary<string, object> m = new Dictionary<string, object>();
            m["index"] = i;
            m["deviceName"] = s.DeviceName;
            m["primary"] = s.Primary;
            m["bounds"] = RectToDict(s.Bounds.X, s.Bounds.Y, s.Bounds.Width, s.Bounds.Height);
            m["workingArea"] = RectToDict(s.WorkingArea.X, s.WorkingArea.Y, s.WorkingArea.Width, s.WorkingArea.Height);
            m["dpiX"] = (int)dpiX;
            m["dpiY"] = (int)dpiY;
            m["scaleFactor"] = Math.Round(dpiX / 96.0, 4);
            monitors.Add(m);
        }

        POINT pt;
        GetCursorPos(out pt);
        Dictionary<string, object> cursor = new Dictionary<string, object>();
        cursor["x"] = pt.X;
        cursor["y"] = pt.Y;

        IntPtr fg = GetForegroundWindow();
        Dictionary<string, object> fgInfo = null;
        if (fg != IntPtr.Zero)
        {
            fgInfo = BuildWindowInfo(fg, fg);
        }

        Dictionary<string, object> result = new Dictionary<string, object>();
        result["virtualScreen"] = RectToDict(vx, vy, vw, vh);
        result["monitors"] = monitors;
        result["cursor"] = cursor;
        result["foregroundWindow"] = fgInfo;
        result["guardState"] = GetGuardStatus();
        return result;
    }

    private static void DrawNormalizedGrid(Bitmap bmp)
    {
        int w = bmp.Width;
        int h = bmp.Height;
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.None;
            using (Pen gridPen = new Pen(Color.FromArgb(110, 56, 189, 248), 1f))
            using (Font font = new Font("Segoe UI", 9f, FontStyle.Bold))
            using (Brush bgBrush = new SolidBrush(Color.FromArgb(150, 15, 23, 42)))
            using (Brush fgBrush = new SolidBrush(Color.FromArgb(245, 255, 255, 255)))
            {
                for (int step = 100; step < 1000; step += 100)
                {
                    int gx = (int)Math.Round(w * (step / 1000.0));
                    int gy = (int)Math.Round(h * (step / 1000.0));
                    g.DrawLine(gridPen, gx, 0, gx, h);
                    g.DrawLine(gridPen, 0, gy, w, gy);

                    string label = step.ToString();
                    g.FillRectangle(bgBrush, gx + 2, 2, 26, 15);
                    g.DrawString(label, font, fgBrush, gx + 3, 2);
                    g.FillRectangle(bgBrush, 2, gy + 2, 26, 15);
                    g.DrawString(label, font, fgBrush, 3, gy + 2);
                }
            }
        }
    }

    public static Dictionary<string, object> CaptureScreenshot(
        int? x, int? y, int? width, int? height,
        long? windowHwnd, string windowTitleContains, int? monitorIndex,
        int maxWidth, string format, int quality, bool drawCursor, bool grid, string savePath)
    {
        int rx;
        int ry;
        int rw;
        int rh;

        if (x.HasValue && y.HasValue && width.HasValue && height.HasValue)
        {
            rx = x.Value;
            ry = y.Value;
            rw = width.Value;
            rh = height.Value;
        }
        else if ((windowHwnd.HasValue && windowHwnd.Value > 0) || !string.IsNullOrWhiteSpace(windowTitleContains))
        {
            IntPtr win = ResolveTargetWindow(windowHwnd, windowTitleContains, false);
            RECT rc;
            if (!GetWindowRect(win, out rc))
            {
                throw new InvalidOperationException("Failed to read target window rectangle.");
            }
            rx = rc.Left;
            ry = rc.Top;
            rw = rc.Right - rc.Left;
            rh = rc.Bottom - rc.Top;
        }
        else if (monitorIndex.HasValue)
        {
            Screen[] screens = Screen.AllScreens;
            int idx = monitorIndex.Value;
            if (idx < 0 || idx >= screens.Length)
            {
                throw new ArgumentException("monitorIndex out of range: " + idx + " (available: 0.." + (screens.Length - 1) + ").");
            }
            Rectangle b = screens[idx].Bounds;
            rx = b.X;
            ry = b.Y;
            rw = b.Width;
            rh = b.Height;
        }
        else
        {
            rx = GetSystemMetrics(SM_XVIRTUALSCREEN);
            ry = GetSystemMetrics(SM_YVIRTUALSCREEN);
            rw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
            rh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
        }

        if (rw <= 0 || rh <= 0)
        {
            throw new ArgumentException("Capture region width and height must be positive.");
        }

        string fmt = string.IsNullOrEmpty(format) ? "jpeg" : format.Trim().ToLowerInvariant();
        if (fmt != "jpeg" && fmt != "jpg" && fmt != "png")
        {
            throw new ArgumentException("Unsupported screenshot format: " + format + ". Expected 'jpeg' or 'png'.");
        }
        int jpegQuality = Math.Max(1, Math.Min(100, quality > 0 ? quality : 80));

        POINT cursorPt;
        GetCursorPos(out cursorPt);

        Bitmap captureBmp = null;
        Bitmap outputBmp = null;
        try
        {
            captureBmp = new Bitmap(rw, rh, PixelFormat.Format32bppArgb);
            using (Graphics g = Graphics.FromImage(captureBmp))
            {
                g.CopyFromScreen(rx, ry, 0, 0, new Size(rw, rh), CopyPixelOperation.SourceCopy);
                if (drawCursor && cursorPt.X >= rx && cursorPt.X < rx + rw && cursorPt.Y >= ry && cursorPt.Y < ry + rh)
                {
                    int cx = cursorPt.X - rx;
                    int cy = cursorPt.Y - ry;
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    using (Pen outerPen = new Pen(Color.FromArgb(220, 255, 255, 255), 3f))
                    using (Pen innerPen = new Pen(Color.FromArgb(230, 220, 38, 38), 1.8f))
                    {
                        g.DrawEllipse(outerPen, cx - 10, cy - 10, 20, 20);
                        g.DrawEllipse(innerPen, cx - 10, cy - 10, 20, 20);
                        g.DrawLine(outerPen, cx - 15, cy, cx - 4, cy);
                        g.DrawLine(outerPen, cx + 4, cy, cx + 15, cy);
                        g.DrawLine(outerPen, cx, cy - 15, cx, cy - 4);
                        g.DrawLine(outerPen, cx, cy + 4, cx, cy + 15);
                    }
                }
            }

            int outW = rw;
            int outH = rh;
            if (maxWidth > 0 && rw > maxWidth)
            {
                outW = maxWidth;
                outH = Math.Max(1, (int)Math.Round((double)rh * maxWidth / rw));
                outputBmp = new Bitmap(outW, outH, PixelFormat.Format32bppArgb);
                using (Graphics sg = Graphics.FromImage(outputBmp))
                {
                    sg.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    sg.PixelOffsetMode = PixelOffsetMode.HighQuality;
                    sg.SmoothingMode = SmoothingMode.HighQuality;
                    sg.DrawImage(captureBmp, 0, 0, outW, outH);
                }
            }
            else
            {
                outputBmp = captureBmp;
                captureBmp = null;
            }

            if (grid)
            {
                DrawNormalizedGrid(outputBmp);
            }

            byte[] bytes;
            string mimeType;
            using (MemoryStream ms = new MemoryStream())
            {
                if (fmt == "png")
                {
                    outputBmp.Save(ms, ImageFormat.Png);
                    mimeType = "image/png";
                }
                else
                {
                    ImageCodecInfo jpegCodec = null;
                    foreach (ImageCodecInfo codec in ImageCodecInfo.GetImageEncoders())
                    {
                        if (codec.FormatID == ImageFormat.Jpeg.Guid)
                        {
                            jpegCodec = codec;
                            break;
                        }
                    }
                    if (jpegCodec != null)
                    {
                        using (EncoderParameters ep = new EncoderParameters(1))
                        {
                            ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, (long)jpegQuality);
                            outputBmp.Save(ms, jpegCodec, ep);
                        }
                    }
                    else
                    {
                        outputBmp.Save(ms, ImageFormat.Jpeg);
                    }
                    mimeType = "image/jpeg";
                }
                bytes = ms.ToArray();
            }

            string resolvedSavePath = null;
            if (!string.IsNullOrWhiteSpace(savePath))
            {
                resolvedSavePath = Path.GetFullPath(savePath.Trim());
                string parentDir = Path.GetDirectoryName(resolvedSavePath);
                if (!string.IsNullOrEmpty(parentDir) && !Directory.Exists(parentDir))
                {
                    Directory.CreateDirectory(parentDir);
                }
                File.WriteAllBytes(resolvedSavePath, bytes);
            }

            double scaleX = (double)rw / outW;
            double scaleY = (double)rh / outH;

            lock (CaptureLock)
            {
                HasLastCapture = true;
                LastCaptureX = rx;
                LastCaptureY = ry;
                LastCaptureWidth = rw;
                LastCaptureHeight = rh;
                LastScaleX = scaleX;
                LastScaleY = scaleY;
            }

            Dictionary<string, object> cursorDict = new Dictionary<string, object>();
            cursorDict["x"] = cursorPt.X;
            cursorDict["y"] = cursorPt.Y;

            Dictionary<string, object> result = new Dictionary<string, object>();
            result["base64"] = Convert.ToBase64String(bytes);
            result["mimeType"] = mimeType;
            result["captureRect"] = RectToDict(rx, ry, rw, rh);
            result["imageWidth"] = outW;
            result["imageHeight"] = outH;
            result["scaleX"] = scaleX;
            result["scaleY"] = scaleY;
            result["grid"] = grid;
            result["cursor"] = cursorDict;
            if (resolvedSavePath != null)
            {
                result["savedPath"] = resolvedSavePath;
            }
            return result;
        }
        finally
        {
            if (outputBmp != null) outputBmp.Dispose();
            if (captureBmp != null) captureBmp.Dispose();
        }
    }

    public static List<Dictionary<string, object>> ListWindows(string titleContains)
    {
        List<Dictionary<string, object>> windows = new List<Dictionary<string, object>>();
        IntPtr fgHwnd = GetForegroundWindow();
        string filter = string.IsNullOrEmpty(titleContains) ? null : titleContains.Trim();

        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
        {
            if (!IsWindowVisible(hWnd) || IsWindowCloaked(hWnd))
            {
                return true;
            }
            string title = GetWindowTitle(hWnd);
            if (string.IsNullOrWhiteSpace(title))
            {
                return true;
            }
            if (filter != null && title.IndexOf(filter, StringComparison.OrdinalIgnoreCase) < 0)
            {
                return true;
            }
            windows.Add(BuildWindowInfo(hWnd, fgHwnd));
            return true;
        }, IntPtr.Zero);

        return windows;
    }

    private static void ActivateWindowHandle(IntPtr target)
    {
        if (IsIconic(target))
        {
            ShowWindow(target, SW_RESTORE);
            Thread.Sleep(120);
        }

        SetForegroundWindow(target);
        if (GetForegroundWindow() != target)
        {
            IntPtr fg = GetForegroundWindow();
            uint curThread = GetCurrentThreadId();
            uint fgDummy;
            uint fgThread = fg != IntPtr.Zero ? GetWindowThreadProcessId(fg, out fgDummy) : 0;
            uint targetDummy;
            uint targetThread = GetWindowThreadProcessId(target, out targetDummy);

            bool attachedFg = false;
            bool attachedTarget = false;
            try
            {
                if (fgThread != 0 && fgThread != curThread)
                {
                    attachedFg = AttachThreadInput(curThread, fgThread, true);
                }
                if (targetThread != 0 && targetThread != curThread)
                {
                    attachedTarget = AttachThreadInput(curThread, targetThread, true);
                }
                BringWindowToTop(target);
                SetForegroundWindow(target);
            }
            finally
            {
                if (attachedTarget) AttachThreadInput(curThread, targetThread, false);
                if (attachedFg) AttachThreadInput(curThread, fgThread, false);
            }
        }
    }

    public static Dictionary<string, object> FocusWindow(long? hwndValue, string titleContains)
    {
        IntPtr target = ResolveTargetWindow(hwndValue, titleContains, false);
        ActivateWindowHandle(target);
        Thread.Sleep(50);
        return BuildWindowInfo(target, GetForegroundWindow());
    }

    public static Dictionary<string, object> ManageWindow(
        string action, long? hwndValue, string titleContains,
        int? x, int? y, int? width, int? height, string snap, int? monitorIndex)
    {
        string act = string.IsNullOrEmpty(action) ? "focus" : action.Trim().ToLowerInvariant();
        IntPtr target = ResolveTargetWindow(hwndValue, titleContains, true);

        if (act == "focus" || act == "restore")
        {
            if (IsIconic(target))
            {
                ShowWindow(target, SW_RESTORE);
                Thread.Sleep(100);
            }
            ActivateWindowHandle(target);
            Thread.Sleep(50);
            return BuildWindowInfo(target, GetForegroundWindow());
        }
        if (act == "minimize")
        {
            ShowWindow(target, SW_MINIMIZE);
            Thread.Sleep(60);
            return BuildWindowInfo(target, GetForegroundWindow());
        }
        if (act == "maximize")
        {
            ShowWindow(target, SW_MAXIMIZE);
            Thread.Sleep(60);
            return BuildWindowInfo(target, GetForegroundWindow());
        }
        if (act == "close")
        {
            string title = GetWindowTitle(target);
            PostMessage(target, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
            Dictionary<string, object> res = new Dictionary<string, object>();
            res["hwnd"] = target.ToInt64();
            res["title"] = title;
            res["action"] = "close";
            res["closeRequested"] = true;
            return res;
        }
        if (act == "move_resize")
        {
            if (IsIconic(target) || IsZoomed(target))
            {
                ShowWindow(target, SW_RESTORE);
                Thread.Sleep(80);
            }
            RECT rc;
            GetWindowRect(target, out rc);
            int nx = x.HasValue ? x.Value : rc.Left;
            int ny = y.HasValue ? y.Value : rc.Top;
            int nw = width.HasValue ? width.Value : (rc.Right - rc.Left);
            int nh = height.HasValue ? height.Value : (rc.Bottom - rc.Top);
            if (nw <= 0 || nh <= 0)
            {
                throw new ArgumentException("Window width and height must be positive.");
            }
            MoveWindow(target, nx, ny, nw, nh, true);
            Thread.Sleep(60);
            return BuildWindowInfo(target, GetForegroundWindow());
        }
        if (act == "snap")
        {
            Screen scr;
            if (monitorIndex.HasValue)
            {
                Screen[] screens = Screen.AllScreens;
                int idx = monitorIndex.Value;
                if (idx < 0 || idx >= screens.Length)
                {
                    throw new ArgumentException("monitorIndex out of range: " + idx);
                }
                scr = screens[idx];
            }
            else
            {
                scr = Screen.FromHandle(target);
            }

            if (IsIconic(target) || IsZoomed(target))
            {
                ShowWindow(target, SW_RESTORE);
                Thread.Sleep(80);
            }

            Rectangle wa = scr.WorkingArea;
            string s = string.IsNullOrEmpty(snap) ? "full" : snap.Trim().ToLowerInvariant();
            int nx = wa.X;
            int ny = wa.Y;
            int nw = wa.Width;
            int nh = wa.Height;
            int halfW = wa.Width / 2;
            int halfH = wa.Height / 2;

            if (s == "left")
            {
                nw = halfW;
            }
            else if (s == "right")
            {
                nx = wa.X + halfW;
                nw = wa.Width - halfW;
            }
            else if (s == "top_left")
            {
                nw = halfW;
                nh = halfH;
            }
            else if (s == "top_right")
            {
                nx = wa.X + halfW;
                nw = wa.Width - halfW;
                nh = halfH;
            }
            else if (s == "bottom_left")
            {
                ny = wa.Y + halfH;
                nw = halfW;
                nh = wa.Height - halfH;
            }
            else if (s == "bottom_right")
            {
                nx = wa.X + halfW;
                ny = wa.Y + halfH;
                nw = wa.Width - halfW;
                nh = wa.Height - halfH;
            }
            else if (s == "center")
            {
                nw = (int)Math.Round(wa.Width * 0.75);
                nh = (int)Math.Round(wa.Height * 0.80);
                nx = wa.X + (wa.Width - nw) / 2;
                ny = wa.Y + (wa.Height - nh) / 2;
            }
            else if (s != "full")
            {
                throw new ArgumentException("Unsupported snap preset: " + snap);
            }

            MoveWindow(target, nx, ny, nw, nh, true);
            ActivateWindowHandle(target);
            Thread.Sleep(60);
            return BuildWindowInfo(target, GetForegroundWindow());
        }

        throw new ArgumentException("Unsupported manage_window action: " + action);
    }

    private class UiaQueueItem
    {
        public AutomationElement Element;
        public int Depth;
    }

    public static Dictionary<string, object> CaptureRegionPngBytes(
        int? x, int? y, int? width, int? height,
        long? windowHwnd, string windowTitleContains, int? monitorIndex)
    {
        return CaptureRegionPngBytes(x, y, width, height, windowHwnd, windowTitleContains, monitorIndex, 1.0);
    }

    public static Dictionary<string, object> CaptureRegionPngBytes(
        int? x, int? y, int? width, int? height,
        long? windowHwnd, string windowTitleContains, int? monitorIndex, double upscale)
    {
        int rx, ry, rw, rh;
        Dictionary<string, object> winInfo = null;
        if (x.HasValue && y.HasValue && width.HasValue && height.HasValue)
        {
            rx = x.Value;
            ry = y.Value;
            rw = width.Value;
            rh = height.Value;
        }
        else if ((windowHwnd.HasValue && windowHwnd.Value > 0) || !string.IsNullOrWhiteSpace(windowTitleContains))
        {
            IntPtr win = ResolveTargetWindow(windowHwnd, windowTitleContains, false);
            RECT rc;
            if (!GetWindowRect(win, out rc))
            {
                throw new InvalidOperationException("Failed to read target window rectangle.");
            }
            rx = rc.Left;
            ry = rc.Top;
            rw = rc.Right - rc.Left;
            rh = rc.Bottom - rc.Top;
            winInfo = BuildWindowInfo(win, GetForegroundWindow());
        }
        else if (monitorIndex.HasValue)
        {
            Screen[] screens = Screen.AllScreens;
            int idx = monitorIndex.Value;
            if (idx < 0 || idx >= screens.Length)
            {
                throw new ArgumentException("monitorIndex out of range: " + idx);
            }
            Rectangle b = screens[idx].Bounds;
            rx = b.X;
            ry = b.Y;
            rw = b.Width;
            rh = b.Height;
        }
        else
        {
            rx = GetSystemMetrics(SM_XVIRTUALSCREEN);
            ry = GetSystemMetrics(SM_YVIRTUALSCREEN);
            rw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
            rh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
        }

        if (rw <= 0 || rh <= 0)
        {
            throw new ArgumentException("Capture region width and height must be positive.");
        }

        using (Bitmap bmp = new Bitmap(rw, rh, PixelFormat.Format32bppArgb))
        {
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.CopyFromScreen(rx, ry, 0, 0, new Size(rw, rh), CopyPixelOperation.SourceCopy);
            }
            double effScale = (upscale > 1.0) ? upscale : 1.0;
            // Clamp so largest edge stays within safe OCR limits (3840px)
            int maxDim = Math.Max(rw, rh);
            if (effScale > 1.0 && (maxDim * effScale) > 3840.0)
            {
                effScale = Math.Max(1.0, 3840.0 / maxDim);
            }
            Bitmap toEncode = bmp;
            Bitmap scaled = null;
            try
            {
                if (effScale > 1.05)
                {
                    int sw = Math.Max(1, (int)Math.Round(rw * effScale));
                    int sh = Math.Max(1, (int)Math.Round(rh * effScale));
                    scaled = new Bitmap(sw, sh, PixelFormat.Format32bppArgb);
                    using (Graphics sg = Graphics.FromImage(scaled))
                    {
                        sg.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        sg.PixelOffsetMode = PixelOffsetMode.HighQuality;
                        sg.SmoothingMode = SmoothingMode.HighQuality;
                        sg.DrawImage(bmp, 0, 0, sw, sh);
                    }
                    toEncode = scaled;
                }
                else
                {
                    effScale = 1.0;
                }
                byte[] pngBytes;
                using (MemoryStream ms = new MemoryStream())
                {
                    toEncode.Save(ms, ImageFormat.Png);
                    pngBytes = ms.ToArray();
                }
                Dictionary<string, object> res = new Dictionary<string, object>();
                res["pngBytes"] = pngBytes;
                res["captureRect"] = RectToDict(rx, ry, rw, rh);
                res["ocrScale"] = effScale;
                res["window"] = winInfo;
                return res;
            }
            finally
            {
                if (scaled != null) scaled.Dispose();
            }
        }
    }

    private static byte[] CaptureSmallRgb(int rx, int ry, int rw, int rh, out int outW, out int outH)
    {
        int maxW = 320;
        outW = rw;
        outH = rh;
        if (rw > maxW)
        {
            outW = maxW;
            outH = Math.Max(1, (int)Math.Round((double)rh * maxW / rw));
        }

        using (Bitmap cap = new Bitmap(rw, rh, PixelFormat.Format24bppRgb))
        {
            using (Graphics g = Graphics.FromImage(cap))
            {
                g.CopyFromScreen(rx, ry, 0, 0, new Size(rw, rh), CopyPixelOperation.SourceCopy);
            }
            Bitmap target = cap;
            Bitmap scaled = null;
            try
            {
                if (outW != rw || outH != rh)
                {
                    scaled = new Bitmap(outW, outH, PixelFormat.Format24bppRgb);
                    using (Graphics sg = Graphics.FromImage(scaled))
                    {
                        sg.InterpolationMode = InterpolationMode.Bilinear;
                        sg.DrawImage(cap, 0, 0, outW, outH);
                    }
                    target = scaled;
                }
                Rectangle lockRect = new Rectangle(0, 0, outW, outH);
                BitmapData bd = target.LockBits(lockRect, ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
                try
                {
                    int rowBytes = outW * 3;
                    byte[] rgb = new byte[rowBytes * outH];
                    for (int row = 0; row < outH; row++)
                    {
                        IntPtr srcRow = IntPtr.Add(bd.Scan0, row * bd.Stride);
                        Marshal.Copy(srcRow, rgb, row * rowBytes, rowBytes);
                    }
                    return rgb;
                }
                finally
                {
                    target.UnlockBits(bd);
                }
            }
            finally
            {
                if (scaled != null) scaled.Dispose();
            }
        }
    }

    public static Dictionary<string, object> CaptureDiffSnapshot(
        string slot, long? windowHwnd, string windowTitleContains,
        int? x, int? y, int? width, int? height)
    {
        string key = string.IsNullOrWhiteSpace(slot) ? "default" : slot.Trim();
        int rx, ry, rw, rh;
        long wHwnd = 0;

        if (x.HasValue && y.HasValue && width.HasValue && height.HasValue)
        {
            rx = x.Value;
            ry = y.Value;
            rw = width.Value;
            rh = height.Value;
        }
        else if ((windowHwnd.HasValue && windowHwnd.Value > 0) || !string.IsNullOrWhiteSpace(windowTitleContains))
        {
            IntPtr win = ResolveTargetWindow(windowHwnd, windowTitleContains, false);
            RECT rc;
            if (!GetWindowRect(win, out rc))
            {
                throw new InvalidOperationException("Failed to read target window rectangle.");
            }
            rx = rc.Left;
            ry = rc.Top;
            rw = rc.Right - rc.Left;
            rh = rc.Bottom - rc.Top;
            wHwnd = win.ToInt64();
        }
        else
        {
            rx = GetSystemMetrics(SM_XVIRTUALSCREEN);
            ry = GetSystemMetrics(SM_YVIRTUALSCREEN);
            rw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
            rh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
        }

        if (rw <= 0 || rh <= 0)
        {
            throw new ArgumentException("Diff capture region width and height must be positive.");
        }

        int outW, outH;
        byte[] rgb = CaptureSmallRgb(rx, ry, rw, rh, out outW, out outH);

        DiffSnapshotEntry entry = new DiffSnapshotEntry();
        entry.Slot = key;
        entry.Rgb = rgb;
        entry.Width = outW;
        entry.Height = outH;
        entry.CaptureX = rx;
        entry.CaptureY = ry;
        entry.CaptureWidth = rw;
        entry.CaptureHeight = rh;
        entry.WindowHwnd = wHwnd;
        entry.CapturedAtUtc = DateTime.UtcNow.ToString("o");

        lock (DiffLock)
        {
            DiffSnapshots[key] = entry;
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["slot"] = key;
        res["rect"] = RectToDict(rx, ry, rw, rh);
        res["width"] = outW;
        res["height"] = outH;
        res["windowHwnd"] = wHwnd;
        res["capturedAtUtc"] = entry.CapturedAtUtc;
        return res;
    }

    public static Dictionary<string, object> CompareDiffSnapshot(
        string slot, long? windowHwnd, string windowTitleContains,
        int? x, int? y, int? width, int? height, double minDiffRatio)
    {
        string key = string.IsNullOrWhiteSpace(slot) ? "default" : slot.Trim();
        DiffSnapshotEntry before = null;
        lock (DiffLock)
        {
            if (!DiffSnapshots.TryGetValue(key, out before))
            {
                throw new InvalidOperationException("No diff snapshot found for slot '" + key + "'.");
            }
        }

        int rx = before.CaptureX;
        int ry = before.CaptureY;
        int rw = before.CaptureWidth;
        int rh = before.CaptureHeight;
        bool windowMoved = false;

        if (x.HasValue && y.HasValue && width.HasValue && height.HasValue)
        {
            rx = x.Value;
            ry = y.Value;
            rw = width.Value;
            rh = height.Value;
        }
        else if ((windowHwnd.HasValue && windowHwnd.Value > 0) || !string.IsNullOrWhiteSpace(windowTitleContains) || before.WindowHwnd > 0)
        {
            long? targetHwnd = (windowHwnd.HasValue && windowHwnd.Value > 0) ? windowHwnd : (before.WindowHwnd > 0 ? (long?)before.WindowHwnd : null);
            IntPtr win = ResolveTargetWindow(targetHwnd, windowTitleContains, false);
            RECT rc;
            if (GetWindowRect(win, out rc))
            {
                rx = rc.Left;
                ry = rc.Top;
                rw = rc.Right - rc.Left;
                rh = rc.Bottom - rc.Top;
                windowMoved = (rx != before.CaptureX || ry != before.CaptureY || rw != before.CaptureWidth || rh != before.CaptureHeight);
            }
        }

        int curW, curH;
        byte[] curRgb = CaptureSmallRgb(rx, ry, rw, rh, out curW, out curH);

        int changedPixels = 0;
        int totalPixels = Math.Max(1, before.Width * before.Height);
        double diffRatio = 1.0;

        if (curW == before.Width && curH == before.Height && curRgb.Length == before.Rgb.Length)
        {
            for (int i = 0; i < curRgb.Length; i += 3)
            {
                int db = Math.Abs(curRgb[i] - before.Rgb[i]);
                int dg = Math.Abs(curRgb[i + 1] - before.Rgb[i + 1]);
                int dr = Math.Abs(curRgb[i + 2] - before.Rgb[i + 2]);
                if (db + dg + dr > 24)
                {
                    changedPixels++;
                }
            }
            diffRatio = (double)changedPixels / totalPixels;
        }
        else
        {
            changedPixels = totalPixels;
            diffRatio = 1.0;
        }

        double threshold = minDiffRatio >= 0 ? minDiffRatio : 0.002;
        Dictionary<string, object> res = new Dictionary<string, object>();
        res["slot"] = key;
        res["changed"] = (diffRatio >= threshold) || windowMoved;
        res["diffRatio"] = Math.Round(diffRatio, 6);
        res["minDiffRatio"] = threshold;
        res["changedPixels"] = changedPixels;
        res["totalPixels"] = totalPixels;
        res["windowMoved"] = windowMoved;
        res["beforeRect"] = RectToDict(before.CaptureX, before.CaptureY, before.CaptureWidth, before.CaptureHeight);
        res["afterRect"] = RectToDict(rx, ry, rw, rh);
        return res;
    }

    public static Dictionary<string, object> ValidateCoordinates(int x, int y, long? windowHwnd)
    {
        int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
        int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
        int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
        int vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
        bool inVirtualScreen = (x >= vx && x < vx + vw && y >= vy && y < vy + vh);

        bool inWindow = true;
        Dictionary<string, object> windowRectDict = null;
        if (windowHwnd.HasValue && windowHwnd.Value > 0)
        {
            IntPtr hWnd = new IntPtr(windowHwnd.Value);
            if (IsWindow(hWnd) && IsWindowVisible(hWnd))
            {
                RECT rc;
                if (GetWindowRect(hWnd, out rc))
                {
                    inWindow = (x >= rc.Left && x < rc.Right && y >= rc.Top && y < rc.Bottom);
                    windowRectDict = RectToDict(rc.Left, rc.Top, rc.Right - rc.Left, rc.Bottom - rc.Top);
                }
                else
                {
                    inWindow = false;
                }
            }
            else
            {
                inWindow = false;
            }
        }

        int monIdx = GetPointMonitorIndex(x, y);
        double scale = 1.0;
        try
        {
            Screen[] screens = Screen.AllScreens;
            if (monIdx >= 0 && monIdx < screens.Length)
            {
                uint dx, dy;
                GetMonitorDpi(screens[monIdx], out dx, out dy);
                scale = Math.Round(dx / 96.0, 4);
            }
        }
        catch {}

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["valid"] = inVirtualScreen && inWindow;
        res["inVirtualScreen"] = inVirtualScreen;
        res["inWindow"] = inWindow;
        res["monitorIndex"] = monIdx;
        res["dpiScale"] = scale;
        res["virtualScreen"] = RectToDict(vx, vy, vw, vh);
        if (windowRectDict != null)
        {
            res["windowRect"] = windowRectDict;
        }
        return res;
    }

    public static Dictionary<string, object> RecalculateWindowPoint(
        long hwndValue, int origLeft, int origTop, int origWidth, int origHeight, int origScreenX, int origScreenY)
    {
        IntPtr hWnd = new IntPtr(hwndValue);
        if (!IsWindow(hWnd) || !IsWindowVisible(hWnd))
        {
            throw new InvalidOperationException("Target window is no longer visible: " + hwndValue);
        }
        RECT rc;
        if (!GetWindowRect(hWnd, out rc))
        {
            throw new InvalidOperationException("Failed to read live window rectangle.");
        }
        int curW = rc.Right - rc.Left;
        int curH = rc.Bottom - rc.Top;
        int dx = rc.Left - origLeft;
        int dy = rc.Top - origTop;
        int dw = curW - origWidth;
        int dh = curH - origHeight;

        int newX = origScreenX;
        int newY = origScreenY;
        bool recalc = false;

        if (dx != 0 || dy != 0 || dw != 0 || dh != 0)
        {
            recalc = true;
            if (dw == 0 && dh == 0)
            {
                newX = rc.Left + (origScreenX - origLeft);
                newY = rc.Top + (origScreenY - origTop);
            }
            else if (origWidth > 0 && origHeight > 0)
            {
                double normX = (double)(origScreenX - origLeft) / origWidth;
                double normY = (double)(origScreenY - origTop) / origHeight;
                newX = rc.Left + (int)Math.Round(normX * curW);
                newY = rc.Top + (int)Math.Round(normY * curH);
            }
        }

        Dictionary<string, object> delta = new Dictionary<string, object>();
        delta["dx"] = dx;
        delta["dy"] = dy;
        delta["dw"] = dw;
        delta["dh"] = dh;

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["x"] = newX;
        res["y"] = newY;
        res["recalculated"] = recalc;
        res["windowDelta"] = delta;
        res["currentWindowRect"] = RectToDict(rc.Left, rc.Top, curW, curH);
        return res;
    }

    public static Dictionary<string, object> InspectUiTree(
        long? hwndValue, string titleContains,
        string nameContains, string controlTypeFilter,
        int maxDepth, int maxNodes, bool includeOffscreen, int timeoutMs)
    {
        return InspectUiTree(hwndValue, titleContains, nameContains, controlTypeFilter, null, maxDepth, maxNodes, includeOffscreen, timeoutMs);
    }

    public static Dictionary<string, object> InspectUiTree(
        long? hwndValue, string titleContains,
        string nameContains, string controlTypeFilter, string automationIdFilter,
        int maxDepth, int maxNodes, bool includeOffscreen, int timeoutMs)
    {
        IntPtr target = ResolveTargetWindow(hwndValue, titleContains, true);
        RECT winRect;
        GetWindowRect(target, out winRect);
        int winW = Math.Max(1, winRect.Right - winRect.Left);
        int winH = Math.Max(1, winRect.Bottom - winRect.Top);
        uint winDpi = GetSafeWindowDpi(target);
        double winScale = Math.Round(winDpi / 96.0, 4);
        int winMonIdx = GetWindowMonitorIndex(target);

        int depthLimit = Math.Max(1, Math.Min(8, maxDepth > 0 ? maxDepth : 4));
        int nodeLimit = Math.Max(1, Math.Min(400, maxNodes > 0 ? maxNodes : 120));
        int timeBudgetMs = Math.Max(200, Math.Min(10000, timeoutMs > 0 ? timeoutMs : 3000));

        string nameFilter = string.IsNullOrWhiteSpace(nameContains) ? null : nameContains.Trim();
        string ctFilter = string.IsNullOrWhiteSpace(controlTypeFilter) ? null : controlTypeFilter.Trim();
        string autoIdFilter = string.IsNullOrWhiteSpace(automationIdFilter) ? null : automationIdFilter.Trim();

        Stopwatch sw = Stopwatch.StartNew();
        AutomationElement root = AutomationElement.FromHandle(target);
        TreeWalker walker = TreeWalker.ControlViewWalker;

        List<Dictionary<string, object>> nodes = new List<Dictionary<string, object>>();
        Queue<UiaQueueItem> queue = new Queue<UiaQueueItem>();
        UiaQueueItem rootItem = new UiaQueueItem();
        rootItem.Element = root;
        rootItem.Depth = 0;
        queue.Enqueue(rootItem);

        bool truncated = false;

        while (queue.Count > 0)
        {
            if (sw.ElapsedMilliseconds >= timeBudgetMs || nodes.Count >= nodeLimit)
            {
                truncated = true;
                break;
            }

            UiaQueueItem cur = queue.Dequeue();
            if (cur.Depth > 0)
            {
                try
                {
                    AutomationElement.AutomationElementInformation info = cur.Element.Current;
                    bool isOffscreen = info.IsOffscreen;
                    System.Windows.Rect rect = info.BoundingRectangle;
                    bool validRect = !rect.IsEmpty && rect.Width > 0 && rect.Height > 0 &&
                                     !double.IsInfinity(rect.X) && !double.IsInfinity(rect.Y) &&
                                     !double.IsNaN(rect.X) && !double.IsNaN(rect.Y);

                    if (validRect && (includeOffscreen || !isOffscreen))
                    {
                        string ctName = info.ControlType != null ? info.ControlType.ProgrammaticName : string.Empty;
                        if (ctName.StartsWith("ControlType."))
                        {
                            ctName = ctName.Substring("ControlType.".Length);
                        }
                        string elName = info.Name ?? string.Empty;
                        string elAutoId = info.AutomationId ?? string.Empty;

                        bool matchesName = (nameFilter == null) || (elName.IndexOf(nameFilter, StringComparison.OrdinalIgnoreCase) >= 0);
                        bool matchesCt = (ctFilter == null) || ctName.Equals(ctFilter, StringComparison.OrdinalIgnoreCase);
                        bool matchesAutoId = (autoIdFilter == null) || (elAutoId.IndexOf(autoIdFilter, StringComparison.OrdinalIgnoreCase) >= 0);

                        if (matchesName && matchesCt && matchesAutoId)
                        {
                            int rx = (int)Math.Round(rect.X);
                            int ry = (int)Math.Round(rect.Y);
                            int rw = (int)Math.Round(rect.Width);
                            int rh = (int)Math.Round(rect.Height);
                            int cx = rx + (rw / 2);
                            int cy = ry + (rh / 2);

                            Dictionary<string, object> node = new Dictionary<string, object>();
                            node["name"] = elName;
                            node["controlType"] = ctName;
                            node["automationId"] = elAutoId;
                            node["className"] = info.ClassName ?? string.Empty;
                            node["isEnabled"] = info.IsEnabled;
                            node["depth"] = cur.Depth;
                            node["rect"] = RectToDict(rx, ry, rw, rh);

                            Dictionary<string, object> center = new Dictionary<string, object>();
                            center["x"] = cx;
                            center["y"] = cy;
                            node["center"] = center;

                            Dictionary<string, object> relCenter = new Dictionary<string, object>();
                            relCenter["rx"] = cx - winRect.Left;
                            relCenter["ry"] = cy - winRect.Top;
                            relCenter["normX"] = Math.Round((double)(cx - winRect.Left) / winW, 4);
                            relCenter["normY"] = Math.Round((double)(cy - winRect.Top) / winH, 4);
                            node["windowRelativeCenter"] = relCenter;
                            node["dpiScale"] = winScale;
                            node["monitorIndex"] = winMonIdx;

                            if (!info.IsPassword)
                            {
                                object patObj;
                                if (cur.Element.TryGetCurrentPattern(ValuePattern.Pattern, out patObj))
                                {
                                    ValuePattern vp = patObj as ValuePattern;
                                    if (vp != null)
                                    {
                                        string val = vp.Current.Value ?? string.Empty;
                                        if (val.Length > 200)
                                        {
                                            val = val.Substring(0, 200);
                                        }
                                        node["value"] = val;
                                    }
                                }
                            }

                            nodes.Add(node);
                            if (nodes.Count >= nodeLimit)
                            {
                                truncated = true;
                                break;
                            }
                        }
                    }
                }
                catch
                {
                    // Skip stale or transiently inaccessible UI elements
                }
            }

            if (cur.Depth < depthLimit)
            {
                try
                {
                    AutomationElement child = walker.GetFirstChild(cur.Element);
                    while (child != null)
                    {
                        if (sw.ElapsedMilliseconds >= timeBudgetMs)
                        {
                            truncated = true;
                            break;
                        }
                        UiaQueueItem childItem = new UiaQueueItem();
                        childItem.Element = child;
                        childItem.Depth = cur.Depth + 1;
                        queue.Enqueue(childItem);
                        child = walker.GetNextSibling(child);
                    }
                }
                catch
                {
                    // Skip subtree if element vanished mid-walk
                }
            }
        }

        sw.Stop();
        Dictionary<string, object> result = new Dictionary<string, object>();
        result["window"] = BuildWindowInfo(target, GetForegroundWindow());
        result["truncated"] = truncated;
        result["elapsedMs"] = sw.ElapsedMilliseconds;
        result["count"] = nodes.Count;
        result["nodes"] = nodes;
        return result;
    }

    private static void SmoothMoveTo(int targetX, int targetY, int durationMs, bool ignoreFailsafe)
    {
        CheckFailsafe(ignoreFailsafe);
        if (durationMs <= 0)
        {
            MoveCursorInternal(targetX, targetY);
            return;
        }

        POINT start;
        if (!GetCursorPos(out start))
        {
            MoveCursorInternal(targetX, targetY);
            return;
        }

        int steps = Math.Max(1, durationMs / 15);
        int stepDelay = Math.Max(1, durationMs / steps);
        for (int i = 1; i <= steps; i++)
        {
            CheckFailsafe(ignoreFailsafe);
            double t = (double)i / steps;
            int nx = start.X + (int)Math.Round((targetX - start.X) * t);
            int ny = start.Y + (int)Math.Round((targetY - start.Y) * t);
            MoveCursorInternal(nx, ny);
            if (i < steps)
            {
                Thread.Sleep(stepDelay);
            }
        }
    }

    private static void SendMouseFlags(uint flags, uint mouseData)
    {
        INPUT[] inputs = new INPUT[1];
        inputs[0].type = INPUT_MOUSE;
        inputs[0].u.mi.dwFlags = flags;
        inputs[0].u.mi.mouseData = mouseData;
        inputs[0].u.mi.dwExtraInfo = AGENT_INPUT_MARKER;
        uint sent = SendInput(1, inputs, Marshal.SizeOf(typeof(INPUT)));
        if (sent == 0)
        {
            throw new InvalidOperationException("SendInput (mouse) failed with Win32 error " + Marshal.GetLastWin32Error());
        }
    }

    private static void GetMouseButtonFlags(string button, out uint downFlag, out uint upFlag)
    {
        string b = string.IsNullOrEmpty(button) ? "left" : button.Trim().ToLowerInvariant();
        if (b == "left")
        {
            downFlag = MOUSEEVENTF_LEFTDOWN;
            upFlag = MOUSEEVENTF_LEFTUP;
            return;
        }
        if (b == "right")
        {
            downFlag = MOUSEEVENTF_RIGHTDOWN;
            upFlag = MOUSEEVENTF_RIGHTUP;
            return;
        }
        if (b == "middle")
        {
            downFlag = MOUSEEVENTF_MIDDLEDOWN;
            upFlag = MOUSEEVENTF_MIDDLEUP;
            return;
        }
        throw new ArgumentException("Unsupported mouse button: " + button + ". Expected 'left', 'right', or 'middle'.");
    }

    private static List<KeySpec> ParseModifierList(string[] modifiers)
    {
        List<KeySpec> specs = new List<KeySpec>();
        if (modifiers == null)
        {
            return specs;
        }
        for (int i = 0; i < modifiers.Length; i++)
        {
            if (!string.IsNullOrWhiteSpace(modifiers[i]))
            {
                specs.Add(MapKey(modifiers[i]));
            }
        }
        return specs;
    }

    private static void PressModifiers(List<KeySpec> mods)
    {
        for (int i = 0; i < mods.Count; i++)
        {
            SendVk(mods[i].Vk, mods[i].Extended, false);
            Thread.Sleep(15);
        }
    }

    private static void ReleaseModifiers(List<KeySpec> mods)
    {
        for (int i = mods.Count - 1; i >= 0; i--)
        {
            Thread.Sleep(10);
            SendVk(mods[i].Vk, mods[i].Extended, true);
        }
    }

    public static Dictionary<string, object> MouseMove(
        int x, int y, int durationMs, string coordSpace,
        long? windowHwnd, string windowTitleContains, bool ignoreFailsafe)
    {
        POINT target = ResolvePoint(x, y, coordSpace, windowHwnd, windowTitleContains);
        SmoothMoveTo(target.X, target.Y, durationMs, ignoreFailsafe);
        POINT finalPt;
        GetCursorPos(out finalPt);
        Dictionary<string, object> res = new Dictionary<string, object>();
        res["x"] = finalPt.X;
        res["y"] = finalPt.Y;
        return res;
    }

    public static Dictionary<string, object> MouseClick(
        int? x, int? y, string button, int clicks, string coordSpace,
        long? windowHwnd, string windowTitleContains, string[] modifiers, bool ignoreFailsafe)
    {
        CheckFailsafe(ignoreFailsafe);
        uint downFlag, upFlag;
        GetMouseButtonFlags(button, out downFlag, out upFlag);
        int clickCount = Math.Max(1, Math.Min(3, clicks > 0 ? clicks : 1));
        List<KeySpec> modSpecs = ParseModifierList(modifiers);

        if (x.HasValue && y.HasValue)
        {
            POINT target = ResolvePoint(x.Value, y.Value, coordSpace, windowHwnd, windowTitleContains);
            MoveCursorInternal(target.X, target.Y);
            Thread.Sleep(25);
        }
        else if (x.HasValue || y.HasValue)
        {
            throw new ArgumentException("Both x and y must be provided together, or omit both to click at the current cursor position.");
        }

        PressModifiers(modSpecs);
        try
        {
            for (int i = 0; i < clickCount; i++)
            {
                CheckFailsafe(ignoreFailsafe);
                SendMouseFlags(downFlag, 0);
                Thread.Sleep(25);
                SendMouseFlags(upFlag, 0);
                if (i + 1 < clickCount)
                {
                    Thread.Sleep(60);
                }
            }
        }
        finally
        {
            ReleaseModifiers(modSpecs);
        }

        POINT finalPt;
        GetCursorPos(out finalPt);
        Dictionary<string, object> res = new Dictionary<string, object>();
        res["x"] = finalPt.X;
        res["y"] = finalPt.Y;
        res["button"] = string.IsNullOrEmpty(button) ? "left" : button.Trim().ToLowerInvariant();
        res["clicks"] = clickCount;
        return res;
    }

    public static Dictionary<string, object> MouseDrag(
        int fromX, int fromY, int toX, int toY, string button, int durationMs,
        string coordSpace, long? windowHwnd, string windowTitleContains, string[] modifiers, bool ignoreFailsafe)
    {
        CheckFailsafe(ignoreFailsafe);
        uint downFlag, upFlag;
        GetMouseButtonFlags(button, out downFlag, out upFlag);
        List<KeySpec> modSpecs = ParseModifierList(modifiers);

        POINT startPt = ResolvePoint(fromX, fromY, coordSpace, windowHwnd, windowTitleContains);
        POINT endPt = ResolvePoint(toX, toY, coordSpace, windowHwnd, windowTitleContains);
        int dragMs = durationMs > 0 ? durationMs : 200;

        MoveCursorInternal(startPt.X, startPt.Y);
        Thread.Sleep(30);
        PressModifiers(modSpecs);
        SendMouseFlags(downFlag, 0);
        try
        {
            Thread.Sleep(30);
            SmoothMoveTo(endPt.X, endPt.Y, dragMs, ignoreFailsafe);
            Thread.Sleep(30);
        }
        finally
        {
            SendMouseFlags(upFlag, 0);
            ReleaseModifiers(modSpecs);
        }

        POINT finalPt;
        GetCursorPos(out finalPt);
        Dictionary<string, object> res = new Dictionary<string, object>();
        res["from"] = RectToDict(startPt.X, startPt.Y, 0, 0);
        res["to"] = RectToDict(finalPt.X, finalPt.Y, 0, 0);
        res["button"] = string.IsNullOrEmpty(button) ? "left" : button.Trim().ToLowerInvariant();
        return res;
    }

    public static Dictionary<string, object> MouseScroll(
        int? x, int? y, int delta, string direction, string coordSpace,
        long? windowHwnd, string windowTitleContains, bool ignoreFailsafe)
    {
        CheckFailsafe(ignoreFailsafe);
        string dir = string.IsNullOrEmpty(direction) ? "vertical" : direction.Trim().ToLowerInvariant();
        uint wheelFlag;
        if (dir == "vertical")
        {
            wheelFlag = MOUSEEVENTF_WHEEL;
        }
        else if (dir == "horizontal")
        {
            wheelFlag = MOUSEEVENTF_HWHEEL;
        }
        else
        {
            throw new ArgumentException("Unsupported scroll direction: " + direction + ". Expected 'vertical' or 'horizontal'.");
        }

        if (x.HasValue && y.HasValue)
        {
            POINT target = ResolvePoint(x.Value, y.Value, coordSpace, windowHwnd, windowTitleContains);
            MoveCursorInternal(target.X, target.Y);
            Thread.Sleep(25);
        }
        else if (x.HasValue || y.HasValue)
        {
            throw new ArgumentException("Both x and y must be provided together, or omit both to scroll at the current cursor position.");
        }

        SendMouseFlags(wheelFlag, unchecked((uint)delta));

        POINT finalPt;
        GetCursorPos(out finalPt);
        Dictionary<string, object> res = new Dictionary<string, object>();
        res["x"] = finalPt.X;
        res["y"] = finalPt.Y;
        res["delta"] = delta;
        res["direction"] = dir;
        return res;
    }

    private struct KeySpec
    {
        public ushort Vk;
        public bool Extended;
    }

    private static KeySpec MapKey(string token)
    {
        if (string.IsNullOrWhiteSpace(token))
        {
            throw new ArgumentException("Empty key token in key combo.");
        }
        string k = token.Trim().ToLowerInvariant();
        KeySpec spec = new KeySpec();

        if (k.Length == 1)
        {
            char c = k[0];
            if (c >= 'a' && c <= 'z')
            {
                spec.Vk = (ushort)(0x41 + (c - 'a'));
                return spec;
            }
            if (c >= '0' && c <= '9')
            {
                spec.Vk = (ushort)(0x30 + (c - '0'));
                return spec;
            }
            switch (c)
            {
                case ';': spec.Vk = 0xBA; return spec;
                case '=': spec.Vk = 0xBB; return spec;
                case ',': spec.Vk = 0xBC; return spec;
                case '-': spec.Vk = 0xBD; return spec;
                case '.': spec.Vk = 0xBE; return spec;
                case '/': spec.Vk = 0xBF; return spec;
                case '`': spec.Vk = 0xC0; return spec;
                case '[': spec.Vk = 0xDB; return spec;
                case '\\': spec.Vk = 0xDC; return spec;
                case ']': spec.Vk = 0xDD; return spec;
                case '\'': spec.Vk = 0xDE; return spec;
            }
        }

        if (k.StartsWith("f") && k.Length >= 2)
        {
            int fn;
            if (int.TryParse(k.Substring(1), out fn) && fn >= 1 && fn <= 24)
            {
                spec.Vk = (ushort)(0x70 + (fn - 1));
                return spec;
            }
        }

        switch (k)
        {
            case "ctrl":
            case "control":
            case "lctrl":
                spec.Vk = 0xA2; return spec;
            case "rctrl":
                spec.Vk = 0xA3; spec.Extended = true; return spec;
            case "shift":
            case "lshift":
                spec.Vk = 0xA0; return spec;
            case "rshift":
                spec.Vk = 0xA1; return spec;
            case "alt":
            case "lalt":
            case "menu":
                spec.Vk = 0xA4; return spec;
            case "ralt":
                spec.Vk = 0xA5; spec.Extended = true; return spec;
            case "win":
            case "lwin":
            case "meta":
            case "super":
                spec.Vk = 0x5B; spec.Extended = true; return spec;
            case "rwin":
                spec.Vk = 0x5C; spec.Extended = true; return spec;
            case "apps":
            case "contextmenu":
                spec.Vk = 0x5D; spec.Extended = true; return spec;
            case "enter":
            case "return":
                spec.Vk = 0x0D; return spec;
            case "esc":
            case "escape":
                spec.Vk = 0x1B; return spec;
            case "tab":
                spec.Vk = 0x09; return spec;
            case "space":
                spec.Vk = 0x20; return spec;
            case "backspace":
            case "bs":
                spec.Vk = 0x08; return spec;
            case "delete":
            case "del":
                spec.Vk = 0x2E; spec.Extended = true; return spec;
            case "insert":
            case "ins":
                spec.Vk = 0x2D; spec.Extended = true; return spec;
            case "home":
                spec.Vk = 0x24; spec.Extended = true; return spec;
            case "end":
                spec.Vk = 0x23; spec.Extended = true; return spec;
            case "pageup":
            case "pgup":
                spec.Vk = 0x21; spec.Extended = true; return spec;
            case "pagedown":
            case "pgdn":
                spec.Vk = 0x22; spec.Extended = true; return spec;
            case "left":
                spec.Vk = 0x25; spec.Extended = true; return spec;
            case "up":
                spec.Vk = 0x26; spec.Extended = true; return spec;
            case "right":
                spec.Vk = 0x27; spec.Extended = true; return spec;
            case "down":
                spec.Vk = 0x28; spec.Extended = true; return spec;
            case "capslock":
                spec.Vk = 0x14; return spec;
            case "numlock":
                spec.Vk = 0x90; spec.Extended = true; return spec;
            case "scrolllock":
                spec.Vk = 0x91; return spec;
            case "printscreen":
            case "prtsc":
                spec.Vk = 0x2C; spec.Extended = true; return spec;
            case "pause":
                spec.Vk = 0x13; return spec;
            case "plus":
                spec.Vk = 0xBB; return spec;
            case "minus":
                spec.Vk = 0xBD; return spec;
            case "num0":
            case "numpad0":
                spec.Vk = 0x60; return spec;
            case "num1":
            case "numpad1":
                spec.Vk = 0x61; return spec;
            case "num2":
            case "numpad2":
                spec.Vk = 0x62; return spec;
            case "num3":
            case "numpad3":
                spec.Vk = 0x63; return spec;
            case "num4":
            case "numpad4":
                spec.Vk = 0x64; return spec;
            case "num5":
            case "numpad5":
                spec.Vk = 0x65; return spec;
            case "num6":
            case "numpad6":
                spec.Vk = 0x66; return spec;
            case "num7":
            case "numpad7":
                spec.Vk = 0x67; return spec;
            case "num8":
            case "numpad8":
                spec.Vk = 0x68; return spec;
            case "num9":
            case "numpad9":
                spec.Vk = 0x69; return spec;
            case "nummultiply":
            case "num*":
            case "multiply":
                spec.Vk = 0x6A; return spec;
            case "numadd":
            case "num+":
            case "add":
                spec.Vk = 0x6B; return spec;
            case "numsubtract":
            case "num-":
            case "subtract":
                spec.Vk = 0x6D; return spec;
            case "numdecimal":
            case "num.":
            case "decimal":
                spec.Vk = 0x6E; return spec;
            case "numdivide":
            case "num/":
            case "divide":
                spec.Vk = 0x6F; spec.Extended = true; return spec;
            case "numenter":
                spec.Vk = 0x0D; spec.Extended = true; return spec;
            case "volumemute":
                spec.Vk = 0xAD; spec.Extended = true; return spec;
            case "volumedown":
                spec.Vk = 0xAE; spec.Extended = true; return spec;
            case "volumeup":
                spec.Vk = 0xAF; spec.Extended = true; return spec;
            case "medianext":
                spec.Vk = 0xB0; spec.Extended = true; return spec;
            case "mediaprev":
                spec.Vk = 0xB1; spec.Extended = true; return spec;
            case "mediastop":
                spec.Vk = 0xB2; spec.Extended = true; return spec;
            case "mediaplaypause":
                spec.Vk = 0xB3; spec.Extended = true; return spec;
            case "browserback":
                spec.Vk = 0xA6; spec.Extended = true; return spec;
            case "browserforward":
                spec.Vk = 0xA7; spec.Extended = true; return spec;
            case "browserrefresh":
                spec.Vk = 0xA8; spec.Extended = true; return spec;
        }

        throw new ArgumentException("Unknown key name: '" + token + "'.");
    }

    private static string NormalizeInputMode(string inputMode)
    {
        string mode = string.IsNullOrWhiteSpace(inputMode) ? "auto" : inputMode.Trim().ToLowerInvariant();
        if (mode != "auto" && mode != "scancode" && mode != "vk")
        {
            throw new ArgumentException("Unsupported inputMode: '" + inputMode + "'. Expected 'auto', 'scancode', or 'vk'.");
        }
        return mode;
    }

    private static void SendVk(ushort vk, bool extended, bool keyUp)
    {
        SendVk(vk, extended, keyUp, "auto");
    }

    private static void SendVk(ushort vk, bool extended, bool keyUp, string inputMode)
    {
        string mode = NormalizeInputMode(inputMode);
        uint scanFull = MapVirtualKeyW(vk, MAPVK_VK_TO_VSC_EX);
        if (scanFull == 0)
        {
            scanFull = MapVirtualKeyW(vk, MAPVK_VK_TO_VSC);
        }
        ushort scan = (ushort)(scanFull & 0xFF);
        bool ext = extended || ((scanFull & 0xFF00) == 0xE000) || ((scanFull & 0xFF00) == 0xE100);

        INPUT[] inputs = new INPUT[1];
        inputs[0].type = INPUT_KEYBOARD;

        if (mode == "scancode" && scan != 0)
        {
            inputs[0].u.ki.wVk = 0;
            inputs[0].u.ki.wScan = scan;
            inputs[0].u.ki.dwFlags = KEYEVENTF_SCANCODE | (ext ? KEYEVENTF_EXTENDEDKEY : 0u) | (keyUp ? KEYEVENTF_KEYUP : 0u);
        }
        else if (mode == "vk")
        {
            inputs[0].u.ki.wVk = vk;
            inputs[0].u.ki.wScan = 0;
            inputs[0].u.ki.dwFlags = (ext ? KEYEVENTF_EXTENDEDKEY : 0u) | (keyUp ? KEYEVENTF_KEYUP : 0u);
        }
        else
        {
            inputs[0].u.ki.wVk = vk;
            inputs[0].u.ki.wScan = scan;
            inputs[0].u.ki.dwFlags = (ext ? KEYEVENTF_EXTENDEDKEY : 0u) | (keyUp ? KEYEVENTF_KEYUP : 0u);
        }

        inputs[0].u.ki.dwExtraInfo = AGENT_INPUT_MARKER;

        uint sent = SendInput(1, inputs, Marshal.SizeOf(typeof(INPUT)));
        if (sent == 0)
        {
            throw new InvalidOperationException("SendInput (keyboard) failed with Win32 error " + Marshal.GetLastWin32Error());
        }
    }

    private static void SendUnicodeChar(char ch, bool keyUp)
    {
        INPUT[] inputs = new INPUT[1];
        inputs[0].type = INPUT_KEYBOARD;
        inputs[0].u.ki.wVk = 0;
        inputs[0].u.ki.wScan = (ushort)ch;
        inputs[0].u.ki.dwFlags = KEYEVENTF_UNICODE | (keyUp ? KEYEVENTF_KEYUP : 0u);
        inputs[0].u.ki.dwExtraInfo = AGENT_INPUT_MARKER;
        uint sent = SendInput(1, inputs, Marshal.SizeOf(typeof(INPUT)));
        if (sent == 0)
        {
            throw new InvalidOperationException("SendInput (unicode) failed with Win32 error " + Marshal.GetLastWin32Error());
        }
    }

    public static List<string> GetHeldKeyNamesSnapshot()
    {
        lock (HeldKeysLock)
        {
            return new List<string>(HeldKeys.Keys);
        }
    }

    public static Dictionary<string, object> ReleaseAllHeldKeys()
    {
        List<HeldKeyEntry> snapshot = new List<HeldKeyEntry>();
        lock (HeldKeysLock)
        {
            foreach (HeldKeyEntry entry in HeldKeys.Values)
            {
                snapshot.Add(entry);
            }
            HeldKeys.Clear();
        }

        List<string> released = new List<string>();
        for (int i = snapshot.Count - 1; i >= 0; i--)
        {
            HeldKeyEntry entry = snapshot[i];
            try
            {
                SendVk(entry.Vk, entry.Extended, true, entry.InputMode);
                released.Add(entry.Name);
            }
            catch
            {
                // Continue releasing any remaining keys
            }
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["releasedCount"] = released.Count;
        res["releasedKeys"] = released;
        return res;
    }

    public static Dictionary<string, object> KeyState(string[] keys, string state, string inputMode, bool ignoreFailsafe)
    {
        if (keys == null || keys.Length == 0)
        {
            throw new ArgumentException("keys must contain at least one key name.");
        }
        string st = string.IsNullOrWhiteSpace(state) ? string.Empty : state.Trim().ToLowerInvariant();
        if (st != "down" && st != "up")
        {
            throw new ArgumentException("Unsupported key state: '" + state + "'. Expected 'down' or 'up'.");
        }
        string mode = NormalizeInputMode(inputMode);

        List<string> normalizedNames = new List<string>();
        List<KeySpec> specs = new List<KeySpec>();
        for (int i = 0; i < keys.Length; i++)
        {
            string raw = keys[i];
            KeySpec spec = MapKey(raw);
            normalizedNames.Add(raw.Trim().ToLowerInvariant());
            specs.Add(spec);
        }

        if (st == "down")
        {
            CheckFailsafe(ignoreFailsafe);
            for (int i = 0; i < specs.Count; i++)
            {
                SendVk(specs[i].Vk, specs[i].Extended, false, mode);
                lock (HeldKeysLock)
                {
                    HeldKeyEntry entry = new HeldKeyEntry();
                    entry.Name = normalizedNames[i];
                    entry.Vk = specs[i].Vk;
                    entry.Extended = specs[i].Extended;
                    entry.InputMode = mode;
                    HeldKeys[entry.Name] = entry;
                }
                if (i + 1 < specs.Count)
                {
                    Thread.Sleep(15);
                }
            }
        }
        else
        {
            for (int i = specs.Count - 1; i >= 0; i--)
            {
                string releaseMode = mode;
                lock (HeldKeysLock)
                {
                    HeldKeyEntry existing;
                    if (HeldKeys.TryGetValue(normalizedNames[i], out existing))
                    {
                        if (string.IsNullOrWhiteSpace(inputMode))
                        {
                            releaseMode = existing.InputMode;
                        }
                        HeldKeys.Remove(normalizedNames[i]);
                    }
                }
                SendVk(specs[i].Vk, specs[i].Extended, true, releaseMode);
                if (i > 0)
                {
                    Thread.Sleep(15);
                }
            }
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["state"] = st;
        res["keys"] = normalizedNames;
        res["inputMode"] = mode;
        res["heldKeys"] = GetHeldKeyNamesSnapshot();
        return res;
    }

    public static Dictionary<string, object> KeyPress(string combo, int repeat, int holdMs, string inputMode, bool ignoreFailsafe)
    {
        CheckFailsafe(ignoreFailsafe);
        if (string.IsNullOrWhiteSpace(combo))
        {
            throw new ArgumentException("combo must not be empty.");
        }
        string mode = NormalizeInputMode(inputMode);

        string[] parts = combo.Split(new char[] { '+' }, StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0)
        {
            throw new ArgumentException("combo must contain at least one key.");
        }

        List<KeySpec> specs = new List<KeySpec>();
        for (int i = 0; i < parts.Length; i++)
        {
            specs.Add(MapKey(parts[i]));
        }

        int rep = Math.Max(1, Math.Min(20, repeat > 0 ? repeat : 1));
        int hold = Math.Max(10, Math.Min(5000, holdMs > 0 ? holdMs : 25));

        for (int r = 0; r < rep; r++)
        {
            CheckFailsafe(ignoreFailsafe);
            List<KeySpec> pressed = new List<KeySpec>();
            try
            {
                for (int i = 0; i < specs.Count - 1; i++)
                {
                    SendVk(specs[i].Vk, specs[i].Extended, false, mode);
                    pressed.Add(specs[i]);
                    Thread.Sleep(15);
                }

                KeySpec mainKey = specs[specs.Count - 1];
                SendVk(mainKey.Vk, mainKey.Extended, false, mode);
                Thread.Sleep(hold);
                SendVk(mainKey.Vk, mainKey.Extended, true, mode);
            }
            finally
            {
                for (int i = pressed.Count - 1; i >= 0; i--)
                {
                    Thread.Sleep(10);
                    SendVk(pressed[i].Vk, pressed[i].Extended, true, mode);
                }
            }
            if (r + 1 < rep)
            {
                Thread.Sleep(40);
            }
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["combo"] = combo;
        res["repeat"] = rep;
        res["inputMode"] = mode;
        return res;
    }

    public static Dictionary<string, object> TypeText(
        string text, int intervalMs, bool pressEnter, bool clearFirst,
        string mode, string inputMode, bool ignoreFailsafe)
    {
        CheckFailsafe(ignoreFailsafe);
        string typeMode = string.IsNullOrWhiteSpace(mode) ? "unicode" : mode.Trim().ToLowerInvariant();
        if (typeMode != "unicode" && typeMode != "keystrokes")
        {
            throw new ArgumentException("Unsupported type_text mode: '" + mode + "'. Expected 'unicode' or 'keystrokes'.");
        }
        string inMode = NormalizeInputMode(inputMode);

        if (clearFirst)
        {
            KeyPress("ctrl+a", 1, 20, inMode, ignoreFailsafe);
            Thread.Sleep(25);
            KeyPress("backspace", 1, 20, inMode, ignoreFailsafe);
            Thread.Sleep(25);
        }

        if (text == null)
        {
            text = string.Empty;
        }
        int delay = Math.Max(0, intervalMs);
        int sentChars = 0;

        for (int i = 0; i < text.Length; i++)
        {
            if (i % 16 == 0 || delay > 0)
            {
                CheckFailsafe(ignoreFailsafe);
            }
            char c = text[i];
            if (c == '\r')
            {
                if (i + 1 < text.Length && text[i + 1] == '\n')
                {
                    i++;
                }
                SendVk(0x0D, false, false, inMode);
                SendVk(0x0D, false, true, inMode);
            }
            else if (c == '\n')
            {
                SendVk(0x0D, false, false, inMode);
                SendVk(0x0D, false, true, inMode);
            }
            else if (c == '\t')
            {
                SendVk(0x09, false, false, inMode);
                SendVk(0x09, false, true, inMode);
            }
            else if (typeMode == "keystrokes")
            {
                short vkScan = VkKeyScanW(c);
                if (vkScan == -1)
                {
                    SendUnicodeChar(c, false);
                    SendUnicodeChar(c, true);
                }
                else
                {
                    ushort vk = (ushort)(vkScan & 0xFF);
                    int shiftState = (vkScan >> 8) & 0xFF;
                    List<ushort> modVks = new List<ushort>();
                    if ((shiftState & 1) != 0) modVks.Add(0xA0);
                    if ((shiftState & 2) != 0) modVks.Add(0xA2);
                    if ((shiftState & 4) != 0) modVks.Add(0xA4);

                    try
                    {
                        for (int m = 0; m < modVks.Count; m++)
                        {
                            SendVk(modVks[m], false, false, inMode);
                        }
                        SendVk(vk, false, false, inMode);
                        Thread.Sleep(10);
                        SendVk(vk, false, true, inMode);
                    }
                    finally
                    {
                        for (int m = modVks.Count - 1; m >= 0; m--)
                        {
                            SendVk(modVks[m], false, true, inMode);
                        }
                    }
                }
            }
            else
            {
                SendUnicodeChar(c, false);
                SendUnicodeChar(c, true);
            }
            sentChars++;
            if (delay > 0 && i + 1 < text.Length)
            {
                Thread.Sleep(delay);
            }
        }

        if (pressEnter)
        {
            CheckFailsafe(ignoreFailsafe);
            SendVk(0x0D, false, false, inMode);
            SendVk(0x0D, false, true, inMode);
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["length"] = text.Length;
        res["sentChars"] = sentChars;
        res["pressEnter"] = pressEnter;
        res["clearFirst"] = clearFirst;
        res["mode"] = typeMode;
        res["inputMode"] = inMode;
        return res;
    }

    public static Dictionary<string, object> LaunchApp(string target, string arguments, string workingDirectory, string waitWindowTitle, int waitTimeoutMs)
    {
        if (string.IsNullOrWhiteSpace(target))
        {
            throw new ArgumentException("target must not be empty.");
        }
        ProcessStartInfo psi = new ProcessStartInfo();
        psi.FileName = target.Trim();
        psi.UseShellExecute = true;
        if (!string.IsNullOrEmpty(arguments))
        {
            psi.Arguments = arguments;
        }
        if (!string.IsNullOrWhiteSpace(workingDirectory))
        {
            psi.WorkingDirectory = workingDirectory.Trim();
        }

        Process proc = Process.Start(psi);
        int? pid = null;
        if (proc != null)
        {
            try { pid = proc.Id; } catch { pid = null; }
        }

        Dictionary<string, object> matchedWindow = null;
        if (!string.IsNullOrWhiteSpace(waitWindowTitle))
        {
            int budget = Math.Max(200, Math.Min(15000, waitTimeoutMs > 0 ? waitTimeoutMs : 5000));
            Stopwatch sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < budget)
            {
                List<Dictionary<string, object>> wins = ListWindows(waitWindowTitle);
                if (wins.Count > 0)
                {
                    matchedWindow = wins[0];
                    break;
                }
                Thread.Sleep(150);
            }
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["target"] = target;
        if (pid.HasValue)
        {
            res["pid"] = pid.Value;
        }
        if (matchedWindow != null)
        {
            res["window"] = matchedWindow;
        }
        return res;
    }

    public static string ClipboardGetWin32Fallback()
    {
        if (!OpenClipboard(IntPtr.Zero))
        {
            throw new InvalidOperationException("OpenClipboard failed with Win32 error " + Marshal.GetLastWin32Error());
        }
        try
        {
            IntPtr h = GetClipboardData(CF_UNICODETEXT);
            if (h == IntPtr.Zero)
            {
                return string.Empty;
            }
            IntPtr ptr = GlobalLock(h);
            if (ptr == IntPtr.Zero)
            {
                return string.Empty;
            }
            try
            {
                return Marshal.PtrToStringUni(ptr) ?? string.Empty;
            }
            finally
            {
                GlobalUnlock(h);
            }
        }
        finally
        {
            CloseClipboard();
        }
    }
}
'@

Add-Type -TypeDefinition $csharpSource -ReferencedAssemblies $referencedAssemblies
[DesktopWin32]::StartInputGuard()

$script:winRtOcrInitialized = $false
$script:winRtOcrEngine = $null
$script:winRtOcrLang = ''
$script:winRtAsTaskGeneric = $null

function Initialize-WinRtOcr {
    if ($script:winRtOcrInitialized) { return }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType=WindowsRuntime]
    $null = [Windows.Storage.Streams.DataWriter, Windows.Storage.Streams, ContentType=WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
    $null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
    $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType=WindowsRuntime]
    $null = [Windows.Media.Ocr.OcrResult, Windows.Foundation, ContentType=WindowsRuntime]

    $script:winRtAsTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]

    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    if ($null -eq $engine) {
        $langs = [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages
        if ($langs.Count -gt 0) {
            $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($langs[0])
        }
    }
    if ($null -eq $engine) {
        throw "No Windows OCR recognizer language is available on this machine."
    }
    $script:winRtOcrEngine = $engine
    $script:winRtOcrLang = $engine.RecognizerLanguage.LanguageTag
    $script:winRtOcrInitialized = $true
}

function Await-WinRtOp($winRtOp, $resultType) {
    $netTask = $script:winRtAsTaskGeneric.MakeGenericMethod($resultType).Invoke($null, @($winRtOp))
    $netTask.Wait(15000) | Out-Null
    return $netTask.Result
}

function Normalize-OcrCompareText([string]$text) {
    if ([string]::IsNullOrEmpty($text)) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $prevSpace = $false
    foreach ($ch in $text.ToLowerInvariant().ToCharArray()) {
        if ([char]::IsWhiteSpace($ch)) {
            if (-not $prevSpace -and $sb.Length -gt 0) {
                [void]$sb.Append(' ')
                $prevSpace = $true
            }
        } else {
            [void]$sb.Append($ch)
            $prevSpace = $false
        }
    }
    return $sb.ToString().Trim()
}

function Strip-AllSpaces([string]$text) {
    if ([string]::IsNullOrEmpty($text)) { return '' }
    return ($text.ToLowerInvariant() -replace '\s+', '')
}

function Normalize-OcrConfusables([string]$text) {
    if ([string]::IsNullOrEmpty($text)) { return '' }
    return ($text.ToLowerInvariant() -replace '[il|]', 'l' -replace '0', 'o')
}

function Invoke-WinRtOcr($p) {
    Initialize-WinRtOcr

    $region = Get-Prop $p 'region' $null
    $rx = To-NullableInt (Get-Prop $region 'x' $null)
    $ry = To-NullableInt (Get-Prop $region 'y' $null)
    $rw = To-NullableInt (Get-Prop $region 'width' $null)
    $rh = To-NullableInt (Get-Prop $region 'height' $null)

    $winTarget = Get-Prop $p 'window' $null
    $whwnd = To-NullableLong (Get-Prop $winTarget 'hwnd' $null)
    $wtitle = [string](Get-Prop $winTarget 'titleContains' '')
    if (-not $whwnd -and [string]::IsNullOrWhiteSpace($wtitle)) {
        $whwnd = To-NullableLong (Get-Prop $p 'hwnd' $null)
        $wtitle = [string](Get-Prop $p 'titleContains' '')
    }
    $monIdx = To-NullableInt (Get-Prop $p 'monitorIndex' $null)
    $searchText = [string](Get-Prop $p 'searchText' '')
    $maxLines = [int](Get-Prop $p 'maxLines' 200)
    $includeWords = [bool](Get-Prop $p 'includeWords' $false)
    $upscale = [double](Get-Prop $p 'upscale' 2.0)

    $cap = [DesktopWin32]::CaptureRegionPngBytes($rx, $ry, $rw, $rh, $whwnd, $wtitle, $monIdx, $upscale)
    $pngBytes = [byte[]]$cap['pngBytes']
    $capRect = $cap['captureRect']
    $ocrScale = [double]$cap['ocrScale']
    if ($ocrScale -le 0) { $ocrScale = 1.0 }
    $winInfo = $cap['window']

    $ras = $null
    $writer = $null
    $softBmp = $null
    try {
        $ras = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
        $writer = New-Object Windows.Storage.Streams.DataWriter($ras.GetOutputStreamAt(0))
        $writer.WriteBytes($pngBytes)
        $null = Await-WinRtOp ($writer.StoreAsync()) ([UInt32])
        $null = $writer.DetachStream()
        $writer.Dispose()
        $writer = $null
        $ras.Seek(0)

        $decoder = Await-WinRtOp ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $softBmp = Await-WinRtOp ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $ocrRes = Await-WinRtOp ($script:winRtOcrEngine.RecognizeAsync($softBmp)) ([Windows.Media.Ocr.OcrResult])

        $capX = [int]$capRect['x']
        $capY = [int]$capRect['y']
        $winLeft = if ($null -ne $winInfo) { [int]$winInfo['rect']['x'] } else { $capX }
        $winTop = if ($null -ne $winInfo) { [int]$winInfo['rect']['y'] } else { $capY }
        $winW = if ($null -ne $winInfo) { [Math]::Max(1, [int]$winInfo['rect']['width']) } else { [Math]::Max(1, [int]$capRect['width']) }
        $winH = if ($null -ne $winInfo) { [Math]::Max(1, [int]$winInfo['rect']['height']) } else { [Math]::Max(1, [int]$capRect['height']) }

        $queryNorm = Strip-AllSpaces $searchText
        $linesOut = New-Object System.Collections.ArrayList
        $matchesOut = New-Object System.Collections.ArrayList

        $ocrLines = @($ocrRes.Lines)
        foreach ($line in $ocrLines) {
            $words = @($line.Words)
            if ($words.Count -eq 0) { continue }

            $minX = [double]::PositiveInfinity
            $minY = [double]::PositiveInfinity
            $maxX = [double]::NegativeInfinity
            $maxY = [double]::NegativeInfinity

            $compactBuilder = New-Object System.Text.StringBuilder
            $wordSpans = New-Object System.Collections.ArrayList
            $wordsJson = New-Object System.Collections.ArrayList

            for ($wi = 0; $wi -lt $words.Count; $wi++) {
                $w = $words[$wi]
                $wr = $w.BoundingRect
                $wx1 = [double]$wr.X / $ocrScale
                $wy1 = [double]$wr.Y / $ocrScale
                $wx2 = ($wr.X + [double]$wr.Width) / $ocrScale
                $wy2 = ($wr.Y + [double]$wr.Height) / $ocrScale
                if ($wx1 -lt $minX) { $minX = $wx1 }
                if ($wy1 -lt $minY) { $minY = $wy1 }
                if ($wx2 -gt $maxX) { $maxX = $wx2 }
                if ($wy2 -gt $maxY) { $maxY = $wy2 }

                $wCompact = Strip-AllSpaces ([string]$w.Text)
                $startIdx = $compactBuilder.Length
                [void]$compactBuilder.Append($wCompact)
                $endIdx = $compactBuilder.Length
                [void]$wordSpans.Add(@{
                    start = $startIdx
                    end = $endIdx
                    x1 = $wx1; y1 = $wy1; x2 = $wx2; y2 = $wy2
                    text = [string]$w.Text
                })

                if ($includeWords) {
                    $sx = $capX + [int][Math]::Round($wx1)
                    $sy = $capY + [int][Math]::Round($wy1)
                    $sw = [Math]::Max(1, [int][Math]::Round([double]$wr.Width / $ocrScale))
                    $sh = [Math]::Max(1, [int][Math]::Round([double]$wr.Height / $ocrScale))
                    [void]$wordsJson.Add(@{
                        text = [string]$w.Text
                        rect = @{ x = $sx; y = $sy; width = $sw; height = $sh }
                        center = @{ x = $sx + [int]($sw / 2); y = $sy + [int]($sh / 2) }
                    })
                }
            }

            $lsx = $capX + [int][Math]::Round($minX)
            $lsy = $capY + [int][Math]::Round($minY)
            $lsw = [Math]::Max(1, [int][Math]::Round($maxX - $minX))
            $lsh = [Math]::Max(1, [int][Math]::Round($maxY - $minY))

            if ($linesOut.Count -lt $maxLines) {
                $lineObj = @{
                    text = [string]$line.Text
                    compactText = $compactBuilder.ToString()
                    rect = @{ x = $lsx; y = $lsy; width = $lsw; height = $lsh }
                    center = @{ x = $lsx + [int]($lsw / 2); y = $lsy + [int]($lsh / 2) }
                }
                if ($includeWords) {
                    $lineObj['words'] = @($wordsJson)
                }
                [void]$linesOut.Add($lineObj)
            }

            if (-not [string]::IsNullOrEmpty($queryNorm)) {
                $lineCompact = $compactBuilder.ToString()
                $fuzzyLine = Normalize-OcrConfusables $lineCompact
                $fuzzyQuery = Normalize-OcrConfusables $queryNorm

                $matchedOnLine = $false
                foreach ($pass in @('exact', 'fuzzy')) {
                    if ($pass -eq 'fuzzy' -and $matchedOnLine) { break }
                    $haystack = if ($pass -eq 'exact') { $lineCompact } else { $fuzzyLine }
                    $needle = if ($pass -eq 'exact') { $queryNorm } else { $fuzzyQuery }
                    $isFuzzy = ($pass -eq 'fuzzy')

                    $searchFrom = 0
                    while ($searchFrom -lt $haystack.Length) {
                        $pos = $haystack.IndexOf($needle, $searchFrom, [StringComparison]::OrdinalIgnoreCase)
                        if ($pos -lt 0) { break }
                        $matchEnd = $pos + $needle.Length

                        $mx1 = [double]::PositiveInfinity
                        $my1 = [double]::PositiveInfinity
                        $mx2 = [double]::NegativeInfinity
                        $my2 = [double]::NegativeInfinity
                        $matchedTextParts = New-Object System.Collections.ArrayList

                        foreach ($sp in $wordSpans) {
                            if ($sp.end -gt $pos -and $sp.start -lt $matchEnd) {
                                if ($sp.x1 -lt $mx1) { $mx1 = $sp.x1 }
                                if ($sp.y1 -lt $my1) { $my1 = $sp.y1 }
                                if ($sp.x2 -gt $mx2) { $mx2 = $sp.x2 }
                                if ($sp.y2 -gt $my2) { $my2 = $sp.y2 }
                                [void]$matchedTextParts.Add($sp.text)
                            }
                        }

                        if ($mx1 -lt [double]::PositiveInfinity) {
                            $rxOut = $capX + [int][Math]::Round($mx1)
                            $ryOut = $capY + [int][Math]::Round($my1)
                            $rwOut = [Math]::Max(1, [int][Math]::Round($mx2 - $mx1))
                            $rhOut = [Math]::Max(1, [int][Math]::Round($my2 - $my1))
                            $cxOut = $rxOut + [int]($rwOut / 2)
                            $cyOut = $ryOut + [int]($rhOut / 2)
                            $exact = (-not $isFuzzy) -and ($lineCompact.Equals($queryNorm, [StringComparison]::OrdinalIgnoreCase))
                            $score = if ($isFuzzy) { 0.78 } elseif ($exact) { 1.0 } else { 0.85 }

                            $matchedOnLine = $true
                            [void]$matchesOut.Add(@{
                                text = ($matchedTextParts -join '')
                                lineText = [string]$line.Text
                                exact = $exact
                                fuzzyMatch = $isFuzzy
                                score = $score
                                rect = @{ x = $rxOut; y = $ryOut; width = $rwOut; height = $rhOut }
                                center = @{ x = $cxOut; y = $cyOut }
                                windowRelativeCenter = @{
                                    rx = $cxOut - $winLeft
                                    ry = $cyOut - $winTop
                                    normX = [Math]::Round([double]($cxOut - $winLeft) / $winW, 4)
                                    normY = [Math]::Round([double]($cyOut - $winTop) / $winH, 4)
                                }
                            })
                        }
                        $searchFrom = $pos + [Math]::Max(1, $needle.Length)
                    }
                }
            }
        }

        $sortedMatches = @($matchesOut | Sort-Object -Property @{ Expression = { $_.score }; Descending = $true })

        $result = @{
            language = $script:winRtOcrLang
            ocrScale = [Math]::Round($ocrScale, 3)
            captureRect = $capRect
            fullText = [string]$ocrRes.Text
            lineCount = $ocrLines.Count
            lines = @($linesOut)
            matches = $sortedMatches
        }
        if ($null -ne $winInfo) {
            $result['window'] = $winInfo
        }
        return $result
    }
    finally {
        if ($null -ne $softBmp) { $softBmp.Dispose() }
        if ($null -ne $writer) { $writer.Dispose() }
        if ($null -ne $ras) { $ras.Dispose() }
    }
}

function Invoke-LocateElement($p) {
    $hwnd = To-NullableLong (Get-Prop $p 'hwnd' $null)
    $titleContains = [string](Get-Prop $p 'titleContains' '')
    $scope = [string](Get-Prop $p 'scope' 'window')
    $strategy = ([string](Get-Prop $p 'strategy' 'fused')).Trim().ToLowerInvariant()
    $automationId = [string](Get-Prop $p 'automationId' '')
    $name = [string](Get-Prop $p 'name' '')
    $text = [string](Get-Prop $p 'text' '')
    $controlType = [string](Get-Prop $p 'controlType' '')
    $crossCheck = [bool](Get-Prop $p 'crossCheck' $false)
    $maxDepth = [int](Get-Prop $p 'maxDepth' 5)
    $maxNodes = [int](Get-Prop $p 'maxNodes' 250)
    $timeoutMs = [int](Get-Prop $p 'timeoutMs' 4000)
    $visualHint = Get-Prop $p 'visualHint' $null

    $queryText = if (-not [string]::IsNullOrWhiteSpace($text)) { $text } else { $name }
    $windowSnapshot = $null
    $targetHwndVal = $hwnd

    if ($scope -ne 'screen') {
        $winList = $null
        if ($hwnd -or -not [string]::IsNullOrWhiteSpace($titleContains)) {
            $winInfo = [DesktopWin32]::InspectUiTree($hwnd, $titleContains, '', '', '', 1, 1, $false, 1000)
            $windowSnapshot = $winInfo['window']
            $targetHwndVal = To-NullableLong $windowSnapshot['hwnd']
        } else {
            $scr = [DesktopWin32]::GetScreenInfo()
            if ($null -ne $scr['foregroundWindow']) {
                $windowSnapshot = $scr['foregroundWindow']
                $targetHwndVal = To-NullableLong $windowSnapshot['hwnd']
            }
        }
    }

    $uiaResult = @{ attempted = $false; found = $false; candidate = $null }
    $ocrResult = @{ attempted = $false; found = $false; candidate = $null }
    $visualResult = @{ attempted = $false; found = $false; candidate = $null }

    # Channel 1: UIA
    $wantUia = ($strategy -eq 'fused' -or $strategy -eq 'uia') -and (
        -not [string]::IsNullOrWhiteSpace($automationId) -or
        -not [string]::IsNullOrWhiteSpace($name) -or
        -not [string]::IsNullOrWhiteSpace($text) -or
        -not [string]::IsNullOrWhiteSpace($controlType)
    )
    if ($wantUia) {
        $uiaResult.attempted = $true
        try {
            $tree = [DesktopWin32]::InspectUiTree($targetHwndVal, '', '', '', '', $maxDepth, $maxNodes, $false, $timeoutMs)
            if ($null -eq $windowSnapshot -and $null -ne $tree['window']) {
                $windowSnapshot = $tree['window']
                $targetHwndVal = To-NullableLong $windowSnapshot['hwnd']
            }
            $bestNode = $null
            $bestScore = 0
            foreach ($node in @($tree['nodes'])) {
                $score = 0
                $nName = [string]$node['name']
                $nAuto = [string]$node['automationId']
                $nCt = [string]$node['controlType']
                $nVal = if ($node.ContainsKey('value')) { [string]$node['value'] } else { '' }
                $hasFilter = $false

                if (-not [string]::IsNullOrWhiteSpace($automationId)) {
                    $hasFilter = $true
                    if ($nAuto.Equals($automationId.Trim(), [StringComparison]::OrdinalIgnoreCase)) { $score += 100 }
                    elseif ($nAuto.IndexOf($automationId.Trim(), [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score += 60 }
                    else { continue }
                }
                if (-not [string]::IsNullOrWhiteSpace($controlType)) {
                    $hasFilter = $true
                    if ($nCt.Equals($controlType.Trim(), [StringComparison]::OrdinalIgnoreCase)) { $score += 25 }
                    else { continue }
                }
                if (-not [string]::IsNullOrWhiteSpace($name)) {
                    $hasFilter = $true
                    if ($nName.Equals($name.Trim(), [StringComparison]::OrdinalIgnoreCase)) { $score += 80 }
                    elseif ($nName.IndexOf($name.Trim(), [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score += 50 }
                    elseif ($nVal.IndexOf($name.Trim(), [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score += 30 }
                    else { continue }
                } elseif (-not [string]::IsNullOrWhiteSpace($text)) {
                    $hasFilter = $true
                    if ($nName.Equals($text.Trim(), [StringComparison]::OrdinalIgnoreCase)) { $score += 75 }
                    elseif ($nName.IndexOf($text.Trim(), [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score += 45 }
                    elseif ($nVal.IndexOf($text.Trim(), [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score += 30 }
                    else { continue }
                }
                if (-not $hasFilter) { continue }
                if ([bool]$node['isEnabled']) { $score += 15 }
                $nr = $node['rect']
                if ([int]$nr['width'] -gt 0 -and [int]$nr['height'] -gt 0) { $score += 10 }

                if ($score -gt $bestScore) {
                    $bestScore = $score
                    $bestNode = $node
                }
            }
            if ($null -ne $bestNode) {
                $uiaResult.found = $true
                $uiaResult.candidate = @{
                    score = $bestScore
                    confidence = [Math]::Round([Math]::Min(1.0, $bestScore / 130.0), 3)
                    label = if (-not [string]::IsNullOrEmpty($bestNode['name'])) { $bestNode['name'] } else { $bestNode['automationId'] }
                    controlType = $bestNode['controlType']
                    automationId = $bestNode['automationId']
                    isEnabled = [bool]$bestNode['isEnabled']
                    screenCenter = $bestNode['center']
                    screenRect = $bestNode['rect']
                    windowRelativeCenter = $bestNode['windowRelativeCenter']
                    dpiScale = $bestNode['dpiScale']
                    monitorIndex = $bestNode['monitorIndex']
                }
            }
        } catch {
            $uiaResult['error'] = $_.Exception.Message
        }
    }

    # Channel 2: OCR
    $wantOcr = ($strategy -eq 'ocr' -or ($strategy -eq 'fused' -and (-not $uiaResult.found -or $crossCheck))) -and (-not [string]::IsNullOrWhiteSpace($queryText))
    if ($wantOcr) {
        $ocrResult.attempted = $true
        try {
            $ocrParams = @{ searchText = $queryText; maxLines = 100 }
            if ($scope -ne 'screen' -and $null -ne $targetHwndVal) {
                $ocrParams['hwnd'] = [long]$targetHwndVal
            }
            $ocr = Invoke-WinRtOcr $ocrParams
            if ($ocr['matches'].Count -gt 0) {
                $m = $ocr['matches'][0]
                $ocrResult.found = $true
                $ocrResult.candidate = @{
                    score = $m['score']
                    confidence = $m['score']
                    label = $m['text']
                    lineText = $m['lineText']
                    exact = $m['exact']
                    screenCenter = $m['center']
                    screenRect = $m['rect']
                    windowRelativeCenter = $m['windowRelativeCenter']
                    language = $ocr['language']
                }
            }
        } catch {
            $ocrResult['error'] = $_.Exception.Message
        }
    }

    # Channel 3: Visual hint
    if ($null -ne $visualHint -and ($strategy -eq 'fused' -or $strategy -eq 'visual')) {
        $vx = Get-Prop $visualHint 'x' $null
        $vy = Get-Prop $visualHint 'y' $null
        if ($null -ne $vx -and $null -ne $vy) {
            $visualResult.attempted = $true
            try {
                $vSpace = [string](Get-Prop $visualHint 'coordSpace' 'screen')
                $pt = [DesktopWin32]::ResolvePoint([int]$vx, [int]$vy, $vSpace, $targetHwndVal, '')
                $valV = [DesktopWin32]::ValidateCoordinates($pt.X, $pt.Y, $targetHwndVal)
                $visualResult.found = $true
                $visualResult.candidate = @{
                    confidence = 0.6
                    label = "visual($($pt.X),$($pt.Y))"
                    screenCenter = @{ x = $pt.X; y = $pt.Y }
                    screenRect = @{ x = $pt.X; y = $pt.Y; width = 1; height = 1 }
                    valid = [bool]$valV['valid']
                    monitorIndex = $valV['monitorIndex']
                    dpiScale = $valV['dpiScale']
                }
            } catch {
                $visualResult['error'] = $_.Exception.Message
            }
        }
    }

    # Discrepancies between channels
    $foundChannels = New-Object System.Collections.ArrayList
    if ($uiaResult.found) { [void]$foundChannels.Add(@{ name = 'uia'; pt = $uiaResult.candidate.screenCenter }) }
    if ($ocrResult.found) { [void]$foundChannels.Add(@{ name = 'ocr'; pt = $ocrResult.candidate.screenCenter }) }
    if ($visualResult.found) { [void]$foundChannels.Add(@{ name = 'visual'; pt = $visualResult.candidate.screenCenter }) }

    $discrepancies = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $foundChannels.Count; $i++) {
        for ($j = $i + 1; $j -lt $foundChannels.Count; $j++) {
            $a = $foundChannels[$i]
            $b = $foundChannels[$j]
            $dx = [int]$b.pt['x'] - [int]$a.pt['x']
            $dy = [int]$b.pt['y'] - [int]$a.pt['y']
            $dist = [Math]::Round([Math]::Sqrt($dx * $dx + $dy * $dy), 1)
            $note = if ($a.name -eq 'uia' -and $dist -gt 10) { "UIA preferred over $($b.name) (deviation ${dist}px)" } else { "deviation ${dist}px" }
            [void]$discrepancies.Add(@{
                pair = "$($a.name)_vs_$($b.name)"
                dx = $dx
                dy = $dy
                distancePx = $dist
                note = $note
            })
        }
    }

    # Priority: UIA > OCR > Visual
    $selectedSource = $null
    $selectedCand = $null
    if ($uiaResult.found) {
        $selectedSource = 'uia'
        $selectedCand = $uiaResult.candidate
    } elseif ($ocrResult.found) {
        $selectedSource = 'ocr'
        $selectedCand = $ocrResult.candidate
    } elseif ($visualResult.found) {
        $selectedSource = 'visual'
        $selectedCand = $visualResult.candidate
    }

    $found = ($null -ne $selectedCand)
    $targetOut = $null
    if ($found) {
        $sc = $selectedCand['screenCenter']
        $checkHwnd = if ($scope -ne 'screen') { $targetHwndVal } else { [Nullable[long]]$null }
        $validation = [DesktopWin32]::ValidateCoordinates([int]$sc['x'], [int]$sc['y'], $checkHwnd)
        $targetOut = @{
            screenCenter = $sc
            screenRect = $selectedCand['screenRect']
            windowRelativeCenter = $selectedCand['windowRelativeCenter']
            label = $selectedCand['label']
            valid = [bool]$validation['valid']
            inVirtualScreen = [bool]$validation['inVirtualScreen']
            inWindow = [bool]$validation['inWindow']
            monitorIndex = $validation['monitorIndex']
            dpiScale = $validation['dpiScale']
        }
    }

    return @{
        found = $found
        strategy = $strategy
        selectedSource = $selectedSource
        confidence = if ($found) { $selectedCand['confidence'] } else { 0 }
        target = $targetOut
        windowSnapshot = $windowSnapshot
        channels = @{
            uia = $uiaResult
            ocr = $ocrResult
            visual = $visualResult
        }
        discrepancies = @($discrepancies)
    }
}

function Write-JsonLine($obj) {
    $json = $obj | ConvertTo-Json -Depth 14 -Compress
    [Console]::Out.WriteLine($json)
    [Console]::Out.Flush()
}

function Get-Prop($obj, [string]$name, $default = $null) {
    if ($null -eq $obj) { return $default }
    if ($obj -is [System.Collections.IDictionary]) {
        if ($obj.Contains($name) -and $null -ne $obj[$name]) { return $obj[$name] }
        return $default
    }
    $prop = $obj.PSObject.Properties[$name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $default }
    return $prop.Value
}

function To-NullableInt($val) {
    if ($null -eq $val) { return [Nullable[int]]$null }
    return [Nullable[int]][int]$val
}

function To-NullableLong($val) {
    if ($null -eq $val) { return [Nullable[long]]$null }
    return [Nullable[long]][long]$val
}

function To-StringArray($val) {
    if ($null -eq $val) { return $null }
    $arr = @($val) | ForEach-Object { [string]$_ }
    return [string[]]$arr
}

function Invoke-WorkerAction([string]$action, $p) {
    switch ($action) {
        'guard_control' {
            $gAct = [string](Get-Prop $p 'action' 'status')
            $gReason = [string](Get-Prop $p 'reason' '')
            $gThresh = To-NullableInt (Get-Prop $p 'mouseMoveThresholdPx' $null)
            $gDetectRaw = Get-Prop $p 'detectHumanTakeover' $null
            $gDetect = if ($null -eq $gDetectRaw) { [Nullable[bool]]$null } else { [Nullable[bool]][bool]$gDetectRaw }
            $gHotkey = [string](Get-Prop $p 'emergencyHotkey' '')
            return [DesktopWin32]::GuardControl($gAct, $gReason, $gThresh, $gDetect, $gHotkey)
        }
        'ocr' {
            return Invoke-WinRtOcr $p
        }
        'locate_element' {
            return Invoke-LocateElement $p
        }
        'diff_snapshot_capture' {
            $slot = [string](Get-Prop $p 'slot' 'default')
            $whwnd = To-NullableLong (Get-Prop $p 'hwnd' $null)
            $wtitle = [string](Get-Prop $p 'titleContains' '')
            $region = Get-Prop $p 'region' $null
            $rx = To-NullableInt (Get-Prop $region 'x' $null)
            $ry = To-NullableInt (Get-Prop $region 'y' $null)
            $rw = To-NullableInt (Get-Prop $region 'width' $null)
            $rh = To-NullableInt (Get-Prop $region 'height' $null)
            return [DesktopWin32]::CaptureDiffSnapshot($slot, $whwnd, $wtitle, $rx, $ry, $rw, $rh)
        }
        'diff_snapshot_compare' {
            $slot = [string](Get-Prop $p 'slot' 'default')
            $whwnd = To-NullableLong (Get-Prop $p 'hwnd' $null)
            $wtitle = [string](Get-Prop $p 'titleContains' '')
            $region = Get-Prop $p 'region' $null
            $rx = To-NullableInt (Get-Prop $region 'x' $null)
            $ry = To-NullableInt (Get-Prop $region 'y' $null)
            $rw = To-NullableInt (Get-Prop $region 'width' $null)
            $rh = To-NullableInt (Get-Prop $region 'height' $null)
            $minDiff = [double](Get-Prop $p 'minDiffRatio' 0.002)
            return [DesktopWin32]::CompareDiffSnapshot($slot, $whwnd, $wtitle, $rx, $ry, $rw, $rh, $minDiff)
        }
        'validate_coords' {
            $vx = [int](Get-Prop $p 'x' 0)
            $vy = [int](Get-Prop $p 'y' 0)
            $whwnd = To-NullableLong (Get-Prop $p 'hwnd' $null)
            return [DesktopWin32]::ValidateCoordinates($vx, $vy, $whwnd)
        }
        'recalc_window_point' {
            $whwnd = [long](Get-Prop $p 'hwnd' 0)
            $ol = [int](Get-Prop $p 'origWindowLeft' 0)
            $ot = [int](Get-Prop $p 'origWindowTop' 0)
            $ow = [int](Get-Prop $p 'origWindowWidth' 0)
            $oh = [int](Get-Prop $p 'origWindowHeight' 0)
            $ox = [int](Get-Prop $p 'origScreenX' 0)
            $oy = [int](Get-Prop $p 'origScreenY' 0)
            return [DesktopWin32]::RecalculateWindowPoint($whwnd, $ol, $ot, $ow, $oh, $ox, $oy)
        }
        'screen_info' {
            return [DesktopWin32]::GetScreenInfo()
        }
        'screenshot' {
            $region = Get-Prop $p 'region' $null
            $rx = To-NullableInt (Get-Prop $region 'x' $null)
            $ry = To-NullableInt (Get-Prop $region 'y' $null)
            $rw = To-NullableInt (Get-Prop $region 'width' $null)
            $rh = To-NullableInt (Get-Prop $region 'height' $null)

            $winTarget = Get-Prop $p 'window' $null
            $whwnd = To-NullableLong (Get-Prop $winTarget 'hwnd' $null)
            $wtitle = [string](Get-Prop $winTarget 'titleContains' '')

            $monIdx = To-NullableInt (Get-Prop $p 'monitorIndex' $null)
            $maxWidth = [int](Get-Prop $p 'maxWidth' 1280)
            $format = [string](Get-Prop $p 'format' 'jpeg')
            $quality = [int](Get-Prop $p 'quality' 80)
            $drawCursor = [bool](Get-Prop $p 'drawCursor' $true)
            $grid = [bool](Get-Prop $p 'grid' $false)
            $savePath = [string](Get-Prop $p 'savePath' '')
            return [DesktopWin32]::CaptureScreenshot($rx, $ry, $rw, $rh, $whwnd, $wtitle, $monIdx, $maxWidth, $format, $quality, $drawCursor, $grid, $savePath)
        }
        'list_windows' {
            $titleContains = [string](Get-Prop $p 'titleContains' '')
            $windows = [DesktopWin32]::ListWindows($titleContains)
            return @{ windows = @($windows) }
        }
        'focus_window' {
            $hwnd = To-NullableLong (Get-Prop $p 'hwnd' $null)
            $titleContains = [string](Get-Prop $p 'titleContains' '')
            return [DesktopWin32]::FocusWindow($hwnd, $titleContains)
        }
        'manage_window' {
            $winAction = [string](Get-Prop $p 'action' 'focus')
            $hwnd = To-NullableLong (Get-Prop $p 'hwnd' $null)
            $titleContains = [string](Get-Prop $p 'titleContains' '')
            $x = To-NullableInt (Get-Prop $p 'x' $null)
            $y = To-NullableInt (Get-Prop $p 'y' $null)
            $width = To-NullableInt (Get-Prop $p 'width' $null)
            $height = To-NullableInt (Get-Prop $p 'height' $null)
            $snap = [string](Get-Prop $p 'snap' '')
            $monIdx = To-NullableInt (Get-Prop $p 'monitorIndex' $null)
            return [DesktopWin32]::ManageWindow($winAction, $hwnd, $titleContains, $x, $y, $width, $height, $snap, $monIdx)
        }
        'ui_tree' {
            $hwnd = To-NullableLong (Get-Prop $p 'hwnd' $null)
            $titleContains = [string](Get-Prop $p 'titleContains' '')
            $nameContains = [string](Get-Prop $p 'nameContains' '')
            $controlType = [string](Get-Prop $p 'controlType' '')
            $automationId = [string](Get-Prop $p 'automationId' '')
            $maxDepth = [int](Get-Prop $p 'maxDepth' 4)
            $maxNodes = [int](Get-Prop $p 'maxNodes' 120)
            $includeOffscreen = [bool](Get-Prop $p 'includeOffscreen' $false)
            $timeoutMs = [int](Get-Prop $p 'timeoutMs' 3000)
            return [DesktopWin32]::InspectUiTree($hwnd, $titleContains, $nameContains, $controlType, $automationId, $maxDepth, $maxNodes, $includeOffscreen, $timeoutMs)
        }
        'mouse_move' {
            $x = [int](Get-Prop $p 'x' 0)
            $y = [int](Get-Prop $p 'y' 0)
            $durationMs = [int](Get-Prop $p 'durationMs' 0)
            $coordSpace = [string](Get-Prop $p 'coordSpace' 'screen')
            $whwnd = To-NullableLong (Get-Prop $p 'windowHwnd' $null)
            $wtitle = [string](Get-Prop $p 'windowTitleContains' '')
            $ignoreFailsafe = [bool](Get-Prop $p 'ignoreFailsafe' $false)
            return [DesktopWin32]::MouseMove($x, $y, $durationMs, $coordSpace, $whwnd, $wtitle, $ignoreFailsafe)
        }
        'mouse_click' {
            $x = To-NullableInt (Get-Prop $p 'x' $null)
            $y = To-NullableInt (Get-Prop $p 'y' $null)
            $button = [string](Get-Prop $p 'button' 'left')
            $clicks = [int](Get-Prop $p 'clicks' 1)
            $coordSpace = [string](Get-Prop $p 'coordSpace' 'screen')
            $whwnd = To-NullableLong (Get-Prop $p 'windowHwnd' $null)
            $wtitle = [string](Get-Prop $p 'windowTitleContains' '')
            $modifiers = To-StringArray (Get-Prop $p 'modifiers' $null)
            $ignoreFailsafe = [bool](Get-Prop $p 'ignoreFailsafe' $false)
            return [DesktopWin32]::MouseClick($x, $y, $button, $clicks, $coordSpace, $whwnd, $wtitle, $modifiers, $ignoreFailsafe)
        }
        'mouse_drag' {
            $fromX = [int](Get-Prop $p 'fromX' 0)
            $fromY = [int](Get-Prop $p 'fromY' 0)
            $toX = [int](Get-Prop $p 'toX' 0)
            $toY = [int](Get-Prop $p 'toY' 0)
            $button = [string](Get-Prop $p 'button' 'left')
            $durationMs = [int](Get-Prop $p 'durationMs' 200)
            $coordSpace = [string](Get-Prop $p 'coordSpace' 'screen')
            $whwnd = To-NullableLong (Get-Prop $p 'windowHwnd' $null)
            $wtitle = [string](Get-Prop $p 'windowTitleContains' '')
            $modifiers = To-StringArray (Get-Prop $p 'modifiers' $null)
            $ignoreFailsafe = [bool](Get-Prop $p 'ignoreFailsafe' $false)
            return [DesktopWin32]::MouseDrag($fromX, $fromY, $toX, $toY, $button, $durationMs, $coordSpace, $whwnd, $wtitle, $modifiers, $ignoreFailsafe)
        }
        'mouse_scroll' {
            $x = To-NullableInt (Get-Prop $p 'x' $null)
            $y = To-NullableInt (Get-Prop $p 'y' $null)
            $deltaVal = Get-Prop $p 'delta' $null
            if ($null -eq $deltaVal) {
                $clicks = [int](Get-Prop $p 'clicks' 0)
                $delta = $clicks * 120
            } else {
                $delta = [int]$deltaVal
            }
            $direction = [string](Get-Prop $p 'direction' 'vertical')
            $coordSpace = [string](Get-Prop $p 'coordSpace' 'screen')
            $whwnd = To-NullableLong (Get-Prop $p 'windowHwnd' $null)
            $wtitle = [string](Get-Prop $p 'windowTitleContains' '')
            $ignoreFailsafe = [bool](Get-Prop $p 'ignoreFailsafe' $false)
            return [DesktopWin32]::MouseScroll($x, $y, $delta, $direction, $coordSpace, $whwnd, $wtitle, $ignoreFailsafe)
        }
        'key_press' {
            $combo = [string](Get-Prop $p 'combo' '')
            $repeat = [int](Get-Prop $p 'repeat' 1)
            $holdMs = [int](Get-Prop $p 'holdMs' 25)
            $inputMode = [string](Get-Prop $p 'inputMode' 'auto')
            $ignoreFailsafe = [bool](Get-Prop $p 'ignoreFailsafe' $false)
            return [DesktopWin32]::KeyPress($combo, $repeat, $holdMs, $inputMode, $ignoreFailsafe)
        }
        'key_state' {
            $rawKeys = Get-Prop $p 'keys' $null
            if ($rawKeys -is [string]) {
                $keys = [string[]]@($rawKeys)
            } else {
                $keys = To-StringArray $rawKeys
            }
            $state = [string](Get-Prop $p 'state' '')
            $inputMode = [string](Get-Prop $p 'inputMode' 'auto')
            $ignoreFailsafe = [bool](Get-Prop $p 'ignoreFailsafe' $false)
            return [DesktopWin32]::KeyState($keys, $state, $inputMode, $ignoreFailsafe)
        }
        'key_release_all' {
            return [DesktopWin32]::ReleaseAllHeldKeys()
        }
        'key_sequence' {
            $items = @(Get-Prop $p 'items' @())
            if ($items.Count -eq 0) {
                throw "items must contain at least one keyboard sequence item."
            }
            $defaultDelayRaw = [int](Get-Prop $p 'defaultDelayMs' 40)
            $defaultDelayMs = [Math]::Max(0, [Math]::Min(5000, $defaultDelayRaw))
            $seqInputMode = [string](Get-Prop $p 'inputMode' 'auto')
            $releaseHeldOnFinish = [bool](Get-Prop $p 'releaseHeldOnFinish' $true)
            $seqIgnoreFailsafe = [bool](Get-Prop $p 'ignoreFailsafe' $false)

            $seqResults = New-Object System.Collections.ArrayList
            $completed = 0
            try {
                for ($i = 0; $i -lt $items.Count; $i++) {
                    $item = $items[$i]
                    $itemIgnore = [bool](Get-Prop $item 'ignoreFailsafe' $seqIgnoreFailsafe)
                    $itemInputMode = [string](Get-Prop $item 'inputMode' $seqInputMode)
                    [DesktopWin32]::CheckFailsafe($itemIgnore)

                    $pressVal = Get-Prop $item 'press' $null
                    $textVal = Get-Prop $item 'text' $null
                    $downVal = Get-Prop $item 'down' $null
                    $upVal = Get-Prop $item 'up' $null
                    $waitVal = Get-Prop $item 'waitMs' $null

                    $kind = $null
                    $itemRes = $null
                    if ($null -ne $pressVal) {
                        $kind = 'press'
                        $rep = [int](Get-Prop $item 'repeat' 1)
                        $hold = [int](Get-Prop $item 'holdMs' 25)
                        $itemRes = [DesktopWin32]::KeyPress([string]$pressVal, $rep, $hold, $itemInputMode, $itemIgnore)
                    } elseif ($null -ne $textVal) {
                        $kind = 'text'
                        $interval = [int](Get-Prop $item 'intervalMs' 0)
                        $pressEnt = [bool](Get-Prop $item 'pressEnter' $false)
                        $clr = [bool](Get-Prop $item 'clearFirst' $false)
                        $tMode = [string](Get-Prop $item 'mode' 'unicode')
                        $itemRes = [DesktopWin32]::TypeText([string]$textVal, $interval, $pressEnt, $clr, $tMode, $itemInputMode, $itemIgnore)
                    } elseif ($null -ne $downVal) {
                        $kind = 'down'
                        $kArr = if ($downVal -is [string]) { [string[]]@($downVal) } else { To-StringArray $downVal }
                        $itemRes = [DesktopWin32]::KeyState($kArr, 'down', $itemInputMode, $itemIgnore)
                    } elseif ($null -ne $upVal) {
                        $kind = 'up'
                        $kArr = if ($upVal -is [string]) { [string[]]@($upVal) } else { To-StringArray $upVal }
                        $itemRes = [DesktopWin32]::KeyState($kArr, 'up', $itemInputMode, $itemIgnore)
                    } elseif ($null -ne $waitVal) {
                        $kind = 'wait'
                        $ms = [Math]::Max(0, [Math]::Min(30000, [int]$waitVal))
                        if ($ms -gt 0) { Start-Sleep -Milliseconds $ms }
                        $itemRes = @{ waitedMs = $ms }
                    } else {
                        throw "Sequence item at index $i must specify one of: press, text, down, up, or waitMs."
                    }

                    [void]$seqResults.Add(@{
                        index = $i
                        kind = $kind
                        ok = $true
                        result = $itemRes
                    })
                    $completed++

                    if ($defaultDelayMs -gt 0 -and $kind -ne 'wait' -and ($i + 1) -lt $items.Count) {
                        Start-Sleep -Milliseconds $defaultDelayMs
                    }
                }
            }
            catch {
                try { [DesktopWin32]::ReleaseAllHeldKeys() | Out-Null } catch {}
                throw
            }
            finally {
                if ($releaseHeldOnFinish) {
                    try { [DesktopWin32]::ReleaseAllHeldKeys() | Out-Null } catch {}
                }
            }

            return @{
                completed = $completed
                total = $items.Count
                inputMode = $seqInputMode
                releaseHeldOnFinish = $releaseHeldOnFinish
                heldKeys = @([DesktopWin32]::GetHeldKeyNamesSnapshot())
                results = @($seqResults)
            }
        }
        'type_text' {
            $text = [string](Get-Prop $p 'text' '')
            $intervalMs = [int](Get-Prop $p 'intervalMs' 0)
            $pressEnter = [bool](Get-Prop $p 'pressEnter' $false)
            $clearFirst = [bool](Get-Prop $p 'clearFirst' $false)
            $mode = [string](Get-Prop $p 'mode' 'unicode')
            $inputMode = [string](Get-Prop $p 'inputMode' 'auto')
            $ignoreFailsafe = [bool](Get-Prop $p 'ignoreFailsafe' $false)
            return [DesktopWin32]::TypeText($text, $intervalMs, $pressEnter, $clearFirst, $mode, $inputMode, $ignoreFailsafe)
        }
        'clipboard_get' {
            $clipText = $null
            $lastErr = $null
            for ($attempt = 0; $attempt -lt 3; $attempt++) {
                try {
                    $clipText = [System.Windows.Forms.Clipboard]::GetText()
                    $lastErr = $null
                    break
                } catch {
                    $lastErr = $_
                    Start-Sleep -Milliseconds 50
                }
            }
            if ($null -ne $lastErr) {
                try {
                    $clipText = [DesktopWin32]::ClipboardGetWin32Fallback()
                } catch {
                    throw $lastErr
                }
            }
            return @{ text = $clipText }
        }
        'clipboard_set' {
            $text = [string](Get-Prop $p 'text' '')
            $lastErr = $null
            for ($attempt = 0; $attempt -lt 3; $attempt++) {
                try {
                    if ([string]::IsNullOrEmpty($text)) {
                        [System.Windows.Forms.Clipboard]::Clear()
                    } else {
                        [System.Windows.Forms.Clipboard]::SetText($text)
                    }
                    $lastErr = $null
                    break
                } catch {
                    $lastErr = $_
                    Start-Sleep -Milliseconds 50
                }
            }
            if ($null -ne $lastErr) { throw $lastErr }
            return @{ length = $text.Length }
        }
        'launch_app' {
            $target = [string](Get-Prop $p 'target' '')
            $arguments = [string](Get-Prop $p 'arguments' '')
            $workingDirectory = [string](Get-Prop $p 'workingDirectory' '')
            $waitWindowTitle = [string](Get-Prop $p 'waitWindowTitle' '')
            $waitTimeoutMs = [int](Get-Prop $p 'waitTimeoutMs' 5000)
            return [DesktopWin32]::LaunchApp($target, $arguments, $workingDirectory, $waitWindowTitle, $waitTimeoutMs)
        }
        'wait' {
            $rawMs = [int](Get-Prop $p 'durationMs' 500)
            $ms = [Math]::Max(0, [Math]::Min(30000, $rawMs))
            if ($ms -gt 0) {
                Start-Sleep -Milliseconds $ms
            }
            return @{ waitedMs = $ms }
        }
        'batch' {
            $steps = @(Get-Prop $p 'steps' @())
            $stepDelayRaw = [int](Get-Prop $p 'stepDelayMs' 50)
            $stepDelayMs = [Math]::Max(0, [Math]::Min(5000, $stepDelayRaw))
            $stopOnError = [bool](Get-Prop $p 'stopOnError' $true)

            $allowedBatchActions = @(
                'focus_window', 'manage_window',
                'mouse_move', 'mouse_click', 'mouse_drag', 'mouse_scroll',
                'key_press', 'key_state', 'key_release_all', 'key_sequence',
                'type_text', 'clipboard_set', 'wait'
            )

            $results = New-Object System.Collections.ArrayList
            $completed = 0
            for ($i = 0; $i -lt $steps.Count; $i++) {
                $step = $steps[$i]
                $stepAction = [string](Get-Prop $step 'action' '')
                $stepParams = Get-Prop $step 'params' $null

                try {
                    if ($allowedBatchActions -notcontains $stepAction) {
                        throw "Unsupported batch step action: '$stepAction'"
                    }
                    $stepRes = Invoke-WorkerAction $stepAction $stepParams
                    [void]$results.Add(@{
                        index = $i
                        action = $stepAction
                        ok = $true
                        result = $stepRes
                    })
                    $completed++
                }
                catch {
                    $stepErr = $_.Exception.Message
                    if ($_.Exception.InnerException -and $_.Exception.InnerException.Message) {
                        $stepErr = $_.Exception.InnerException.Message
                    }
                    [void]$results.Add(@{
                        index = $i
                        action = $stepAction
                        ok = $false
                        error = $stepErr
                    })
                    if ($stopOnError) {
                        break
                    }
                }

                if ($stepDelayMs -gt 0 -and ($i + 1) -lt $steps.Count) {
                    Start-Sleep -Milliseconds $stepDelayMs
                }
            }

            return @{
                completed = $completed
                total = $steps.Count
                results = @($results)
            }
        }
        default {
            throw "Unknown action: $action"
        }
    }
}

Write-JsonLine @{ ready = $true }

try {
    while ($true) {
        $line = [Console]::In.ReadLine()
        if ($null -eq $line) { break }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        $reqId = $null
        try {
            $req = $line | ConvertFrom-Json
            $reqId = Get-Prop $req 'id' $null
            $action = [string](Get-Prop $req 'action' '')
            $p = Get-Prop $req 'params' $null

            $interactiveActions = @(
                'focus_window', 'manage_window', 'mouse_move', 'mouse_click', 'mouse_drag', 'mouse_scroll',
                'key_press', 'key_state', 'key_sequence', 'type_text', 'launch_app', 'batch'
            )
            if ($interactiveActions -contains $action) {
                $ignFs = [bool](Get-Prop $p 'ignoreFailsafe' $false)
                [DesktopWin32]::BeginAutomationAction($action, $ignFs)
                try {
                    $result = Invoke-WorkerAction $action $p
                }
                finally {
                    [DesktopWin32]::EndAutomationAction()
                }
            } else {
                $result = Invoke-WorkerAction $action $p
            }
            Write-JsonLine @{ id = $reqId; ok = $true; result = $result }
        }
        catch {
            $errMsg = $_.Exception.Message
            if ($_.Exception.InnerException -and $_.Exception.InnerException.Message) {
                $errMsg = $_.Exception.InnerException.Message
            }
            Write-JsonLine @{ id = $reqId; ok = $false; error = $errMsg }
        }
    }
}
finally {
    try { [DesktopWin32]::ReleaseAllHeldKeys() | Out-Null } catch {}
    try { [DesktopWin32]::ShutdownInputGuard() } catch {}
}
