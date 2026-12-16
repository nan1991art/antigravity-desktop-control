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

    public static void CheckFailsafe(bool ignoreFailsafe)
    {
        if (ignoreFailsafe)
        {
            return;
        }
        POINT pt;
        if (GetCursorPos(out pt))
        {
            if (pt.X <= 1 && pt.Y <= 1)
            {
                try
                {
                    ReleaseAllHeldKeys();
                }
                catch
                {
                    // Best-effort key release on fail-safe
                }
                throw new InvalidOperationException("Fail-safe triggered: cursor is in top-left corner (" + pt.X + ", " + pt.Y + "). All held virtual keys were released. Move cursor away or pass ignoreFailsafe=true.");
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

    private static POINT ResolvePoint(int x, int y, string coordSpace, long? windowHwnd, string windowTitleContains)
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

        Dictionary<string, object> info = new Dictionary<string, object>();
        info["hwnd"] = hWnd.ToInt64();
        info["title"] = title;
        info["processName"] = procName;
        info["pid"] = (int)pid;
        info["rect"] = RectToDict(rc.Left, rc.Top, rc.Right - rc.Left, rc.Bottom - rc.Top);
        info["isMinimized"] = IsIconic(hWnd);
        info["isMaximized"] = IsZoomed(hWnd);
        info["isForeground"] = (hWnd == fgHwnd);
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
            Dictionary<string, object> m = new Dictionary<string, object>();
            m["index"] = i;
            m["deviceName"] = s.DeviceName;
            m["primary"] = s.Primary;
            m["bounds"] = RectToDict(s.Bounds.X, s.Bounds.Y, s.Bounds.Width, s.Bounds.Height);
            m["workingArea"] = RectToDict(s.WorkingArea.X, s.WorkingArea.Y, s.WorkingArea.Width, s.WorkingArea.Height);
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

    public static Dictionary<string, object> InspectUiTree(
        long? hwndValue, string titleContains,
        string nameContains, string controlTypeFilter,
        int maxDepth, int maxNodes, bool includeOffscreen, int timeoutMs)
    {
        IntPtr target = ResolveTargetWindow(hwndValue, titleContains, true);
        int depthLimit = Math.Max(1, Math.Min(8, maxDepth > 0 ? maxDepth : 4));
        int nodeLimit = Math.Max(1, Math.Min(400, maxNodes > 0 ? maxNodes : 120));
        int timeBudgetMs = Math.Max(200, Math.Min(10000, timeoutMs > 0 ? timeoutMs : 3000));

        string nameFilter = string.IsNullOrWhiteSpace(nameContains) ? null : nameContains.Trim();
        string ctFilter = string.IsNullOrWhiteSpace(controlTypeFilter) ? null : controlTypeFilter.Trim();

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

                        bool matchesName = (nameFilter == null) || (elName.IndexOf(nameFilter, StringComparison.OrdinalIgnoreCase) >= 0);
                        bool matchesCt = (ctFilter == null) || ctName.Equals(ctFilter, StringComparison.OrdinalIgnoreCase);

                        if (matchesName && matchesCt)
                        {
                            int rx = (int)Math.Round(rect.X);
                            int ry = (int)Math.Round(rect.Y);
                            int rw = (int)Math.Round(rect.Width);
                            int rh = (int)Math.Round(rect.Height);

                            Dictionary<string, object> node = new Dictionary<string, object>();
                            node["name"] = elName;
                            node["controlType"] = ctName;
                            node["automationId"] = info.AutomationId ?? string.Empty;
                            node["className"] = info.ClassName ?? string.Empty;
                            node["isEnabled"] = info.IsEnabled;
                            node["depth"] = cur.Depth;
                            node["rect"] = RectToDict(rx, ry, rw, rh);

                            Dictionary<string, object> center = new Dictionary<string, object>();
                            center["x"] = rx + (rw / 2);
                            center["y"] = ry + (rh / 2);
                            node["center"] = center;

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
            SetCursorPos(targetX, targetY);
            return;
        }

        POINT start;
        if (!GetCursorPos(out start))
        {
            SetCursorPos(targetX, targetY);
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
            SetCursorPos(nx, ny);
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
            SetCursorPos(target.X, target.Y);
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

        SetCursorPos(startPt.X, startPt.Y);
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
            SetCursorPos(target.X, target.Y);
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
            $maxDepth = [int](Get-Prop $p 'maxDepth' 4)
            $maxNodes = [int](Get-Prop $p 'maxNodes' 120)
            $includeOffscreen = [bool](Get-Prop $p 'includeOffscreen' $false)
            $timeoutMs = [int](Get-Prop $p 'timeoutMs' 3000)
            return [DesktopWin32]::InspectUiTree($hwnd, $titleContains, $nameContains, $controlType, $maxDepth, $maxNodes, $includeOffscreen, $timeoutMs)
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

            $result = Invoke-WorkerAction $action $p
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
}
