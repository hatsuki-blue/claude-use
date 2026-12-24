using System;
using System.Runtime.InteropServices;
using System.Text;

namespace ClaudeUsageMonitor
{
    internal static class Native
    {
        [StructLayout(LayoutKind.Sequential)]
        public struct Rect
        {
            public int Left, Top, Right, Bottom;
            public int Width => Right - Left;
            public int Height => Bottom - Top;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MonitorInfo
        {
            public int Size;
            public Rect Monitor;
            public Rect Work;
            public uint Flags;
        }

        public delegate void WinEventProc(IntPtr hook, uint evt, IntPtr hwnd, int objectId, int childId, uint thread, uint time);

        public static readonly IntPtr HwndTopmost = new(-1);

        public const int GwlExStyle = -20;
        public const int WsExToolWindow = 0x80;
        public const int WsExNoActivate = 0x08000000;
        public const uint SwpNoSize = 0x1, SwpNoMove = 0x2, SwpNoZOrder = 0x4, SwpNoActivate = 0x10;
        public const uint EventSystemForeground = 3;
        public const int AnyProcess = -1;
        private const uint GwHwndPrev = 3;
        private const uint MonitorDefaultToNearest = 2;

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr FindWindow(string className, string? title);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string? title);

        [DllImport("user32.dll")]
        public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);

        [DllImport("user32.dll")]
        public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

        [DllImport("user32.dll")]
        public static extern int GetWindowLong(IntPtr hwnd, int index);

        [DllImport("user32.dll")]
        public static extern int SetWindowLong(IntPtr hwnd, int index, int value);

        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hwnd);

        [DllImport("user32.dll")]
        public static extern bool AllowSetForegroundWindow(int processId);

        [DllImport("user32.dll")]
        public static extern bool IsWindowVisible(IntPtr hwnd);

        [DllImport("user32.dll")]
        public static extern bool DestroyIcon(IntPtr icon);

        [DllImport("user32.dll")]
        public static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr module, WinEventProc proc, uint process, uint thread, uint flags);

        [DllImport("user32.dll")]
        public static extern bool UnhookWinEvent(IntPtr hook);

        [DllImport("user32.dll")]
        private static extern uint GetDpiForWindow(IntPtr hwnd);

        [DllImport("user32.dll")]
        private static extern IntPtr GetWindow(IntPtr hwnd, uint cmd);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr hwnd, StringBuilder name, int max);

        [DllImport("user32.dll")]
        private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

        public static string ClassName(IntPtr hwnd)
        {
            var name = new StringBuilder(256);
            GetClassName(hwnd, name, name.Capacity);
            return name.ToString();
        }

        public static double ScaleOf(IntPtr hwnd)
        {
            var dpi = GetDpiForWindow(hwnd);
            return dpi == 0 ? 1 : dpi / 96.0;
        }

        public static MonitorInfo MonitorOf(IntPtr hwnd)
        {
            var info = new MonitorInfo { Size = Marshal.SizeOf(typeof(MonitorInfo)) };
            GetMonitorInfo(MonitorFromWindow(hwnd, MonitorDefaultToNearest), ref info);
            return info;
        }

        /// <summary>other が hwnd より手前にあるか。</summary>
        public static bool IsAbove(IntPtr other, IntPtr hwnd)
        {
            // Z オーダーは走査中にも変わり得るので回数に上限を設ける
            var w = hwnd;
            for (var i = 0; i < 1000 && w != IntPtr.Zero; i++)
            {
                w = GetWindow(w, GwHwndPrev);
                if (w == other) return w != IntPtr.Zero;
            }
            return false;
        }

        public static void AddExStyle(IntPtr hwnd, int style) =>
            SetWindowLong(hwnd, GwlExStyle, GetWindowLong(hwnd, GwlExStyle) | style);
    }

    /// <summary>メインモニターのタスクバーの現在の状態 (座標は物理ピクセル)。</summary>
    internal sealed class Taskbar
    {
        // 画面全体を覆っていても「全画面アプリ」ではないシェルのウィンドウ
        private static readonly string[] ShellClasses =
        {
            "Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Windows.UI.Core.CoreWindow",
            "XamlExplorerHostIslandWindow", "MultitaskingViewFrame", "ForegroundStaging",
        };

        public IntPtr Handle { get; private set; }
        public Native.Rect Bounds { get; private set; }

        /// <summary>通知領域 (^ アイコンや時計) の範囲。</summary>
        public Native.Rect Tray { get; private set; }

        public Native.MonitorInfo Monitor { get; private set; }
        public double Scale { get; private set; }

        public bool IsHorizontal => Bounds.Width >= Bounds.Height;

        /// <summary>自動的に隠れている、または全画面アプリの下にあるとき false。</summary>
        public bool IsShowing { get; private set; }

        public static Taskbar? Find()
        {
            var hwnd = Native.FindWindow("Shell_TrayWnd", null);
            if (hwnd == IntPtr.Zero || !Native.GetWindowRect(hwnd, out var bounds) || bounds.Width <= 0) return null;

            var monitor = Native.MonitorOf(hwnd);
            var tray = Native.FindWindowEx(hwnd, IntPtr.Zero, "TrayNotifyWnd", null);
            if (tray == IntPtr.Zero || !Native.GetWindowRect(tray, out var trayRect) || trayRect.Width <= 0)
            {
                trayRect = bounds;
                trayRect.Left = bounds.Right - bounds.Width / 6;
            }

            var visibleHeight = Math.Min(bounds.Bottom, monitor.Monitor.Bottom) - Math.Max(bounds.Top, monitor.Monitor.Top);
            return new Taskbar
            {
                Handle = hwnd,
                Bounds = bounds,
                Tray = trayRect,
                Monitor = monitor,
                Scale = Native.ScaleOf(hwnd),
                IsShowing = Native.IsWindowVisible(hwnd) && visibleHeight > bounds.Height / 2 && !IsCoveredByFullScreenApp(monitor),
            };
        }

        private static bool IsCoveredByFullScreenApp(Native.MonitorInfo monitor)
        {
            var hwnd = Native.GetForegroundWindow();
            if (hwnd == IntPtr.Zero || !Native.GetWindowRect(hwnd, out var r)) return false;
            var m = monitor.Monitor;
            return r.Left <= m.Left && r.Top <= m.Top && r.Right >= m.Right && r.Bottom >= m.Bottom
                   && Array.IndexOf(ShellClasses, Native.ClassName(hwnd)) < 0;
        }
    }
}
