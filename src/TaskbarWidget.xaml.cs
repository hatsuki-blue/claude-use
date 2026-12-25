using System;
using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace ClaudeUsageMonitor
{
    /// <summary>
    /// 通知領域の左に重ねて表示する小さなウィンドウ。
    /// Windows 11 にはタスクバーへ部品を埋め込む公式の手段がないため、最前面ウィンドウとして追従させる。
    /// </summary>
    public partial class TaskbarWidget : Window
    {
        private const double DragThreshold = 5;

        /// <summary>
        /// 押してからこの時間 (ミリ秒) たたないうちに離したら、動いていてもクリックとみなし、元の位置に戻す。
        /// マウスを動かしながら素早くクリックしたときに、位置がずれたままにならないようにするため。
        /// </summary>
        private const int ClickTime = 200;

        private readonly AppSettings _settings;
        private readonly DispatcherTimer _follow;
        private readonly Native.WinEventProc _onForeground;
        private IntPtr _hook;
        private IntPtr _hwnd;
        private bool _enabled;
        private bool? _lightTheme;

        private bool _pressed;
        private bool _dragging;
        private int _pressedAt;
        private double _dragStartX;
        private double _dragStartOffset;

        public event Action? Clicked;
        public event Action? MenuRequested;

        public TaskbarWidget(AppSettings settings)
        {
            InitializeComponent();
            _settings = settings;
            _follow = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(500) };
            _follow.Tick += (_, _) => Follow();
            // デリゲートはフック中に GC されないようフィールドで保持する
            _onForeground = (_, _, _, _, _, _, _) => Follow();
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            _hwnd = new WindowInteropHelper(this).Handle;
            // クリックしても作業中のウィンドウからフォーカスを奪わない。Alt+Tab にも出さない
            Native.AddExStyle(_hwnd, Native.WsExNoActivate | Native.WsExToolWindow);
        }

        /// <summary>画面上の範囲 (物理ピクセル)。出していなければ null。</summary>
        internal Native.Rect? ScreenBounds => IsVisible && Native.GetWindowRect(_hwnd, out var bounds) ? bounds : null;

        public void SetEnabled(bool enabled)
        {
            _enabled = enabled;
            if (enabled)
            {
                if (_hook == IntPtr.Zero)
                {
                    _hook = Native.SetWinEventHook(Native.EventSystemForeground, Native.EventSystemForeground,
                        IntPtr.Zero, _onForeground, 0, 0, 0);
                }
                _follow.Start();
                Follow();
            }
            else
            {
                _follow.Stop();
                Unhook();
                Hide();
            }
        }

        protected override void OnClosed(EventArgs e)
        {
            _follow.Stop();
            Unhook();
            base.OnClosed(e);
        }

        private void Unhook()
        {
            if (_hook == IntPtr.Zero) return;
            Native.UnhookWinEvent(_hook);
            _hook = IntPtr.Zero;
        }

        public void Render(UsageSnapshot? usage, bool stale)
        {
            var now = DateTime.UtcNow;
            var fiveHour = UsageFormat.Ratio(usage?.FiveHour, now);
            var sevenDay = UsageFormat.Ratio(usage?.SevenDay, now);

            FiveHourText.Text = "5h " + UsageFormat.Percent(usage?.FiveHour, now);
            SevenDayText.Text = "7日間 " + UsageFormat.Percent(usage?.SevenDay, now);
            Bar.Value = fiveHour;
            Bar.Foreground = Palette.ForRatio(fiveHour);
            RingArc.Stroke = Palette.ForRatio(sevenDay);
            RingArc.Data = Arc(11, 11, 9.75, sevenDay);
            Dot.Fill = stale ? Brushes.Gray : (Brush)FindResource("AccentBrush");
            ToolTip = $"5時間: {UsageFormat.Remaining(usage?.FiveHour, now)}\n7日間: {UsageFormat.Remaining(usage?.SevenDay, now)}"
                      + (stale ? "\n(最新の値を取得できていません)" : "");
        }

        private static Geometry Arc(double cx, double cy, double r, double ratio)
        {
            if (ratio <= 0) return Geometry.Empty;
            if (ratio >= 0.999) return new EllipseGeometry(new Point(cx, cy), r, r);
            var a = ratio * 2 * Math.PI;
            var figure = new PathFigure { StartPoint = new Point(cx, cy - r), IsClosed = false };
            figure.Segments.Add(new ArcSegment(new Point(cx + r * Math.Sin(a), cy - r * Math.Cos(a)),
                new Size(r, r), 0, ratio > 0.5, SweepDirection.Clockwise, isStroked: true));
            var geometry = new PathGeometry();
            geometry.Figures.Add(figure);
            return geometry;
        }

        /// <summary>タスクバーの位置・表示状態・Z オーダーに合わせる。</summary>
        private void Follow()
        {
            if (!_enabled) return;
            var bar = Taskbar.Find();
            // 縦置きのタスクバーには幅が足りないので出さない (通知領域のアイコンは使える)
            if (bar == null || !bar.IsShowing || !bar.IsHorizontal)
            {
                if (IsVisible) Hide();
                return;
            }

            ApplyTheme();
            // スタートやクイック設定を開くと、Windows はタスクバーを、ふつうの最前面ウィンドウより上の層に移す。
            // タスクバーを所有者にしておくと一緒に移るので、下に隠れない。エクスプローラーが再起動したら付け直す
            var helper = new WindowInteropHelper(this);
            if (helper.Owner != bar.Handle) helper.Owner = bar.Handle;
            if (!IsVisible) Show();

            var target = Place(bar);
            // DPI の変化などで WPF が大きさを変えることがあるため、前回の指定値ではなく実際の位置と比べる
            if (!Native.GetWindowRect(_hwnd, out var actual) || !target.Equals(actual))
            {
                Native.SetWindowPos(_hwnd, Native.HwndTopmost, target.Left, target.Top, target.Width, target.Height, Native.SwpNoActivate);
            }
            else if (Native.IsAbove(bar.Handle, _hwnd))
            {
                // 所有者を付け直した直後は、まだタスクバーの下にいることがある
                Native.SetWindowPos(_hwnd, Native.HwndTopmost, 0, 0, 0, 0,
                    Native.SwpNoMove | Native.SwpNoSize | Native.SwpNoActivate);
            }
        }

        private Native.Rect Place(Taskbar bar)
        {
            var width = (int)Math.Round(112 * bar.Scale);
            var maxLeft = bar.Tray.Left - width - (int)Math.Round(4 * bar.Scale);
            var left = maxLeft - (int)Math.Round(_settings.WidgetOffset * bar.Scale);
            left = Math.Max(bar.Bounds.Left, Math.Min(maxLeft, left));
            return new Native.Rect { Left = left, Top = bar.Bounds.Top, Right = left + width, Bottom = bar.Bounds.Bottom };
        }

        private void ApplyTheme()
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            var light = key?.GetValue("SystemUsesLightTheme") is int v && v != 0;
            if (light == _lightTheme) return;
            _lightTheme = light;
            FiveHourText.Foreground = light ? Palette.Rgb(0x1A, 0x1A, 0x1A) : Brushes.White;
            SevenDayText.Foreground = light ? Palette.Rgb(0x4A, 0x4A, 0x4A) : Palette.Rgb(0xD0, 0xD0, 0xD0);
            RingTrack.Stroke = light ? Palette.Rgb(0xB8, 0xB8, 0xB8) : Palette.Rgb(0x55, 0x55, 0x55);
        }

        protected override void OnMouseEnter(MouseEventArgs e)
        {
            Frame.Background = new SolidColorBrush(_lightTheme == true ? Color.FromArgb(0x18, 0, 0, 0) : Color.FromArgb(0x18, 255, 255, 255));
        }

        protected override void OnMouseLeave(MouseEventArgs e)
        {
            Frame.Background = new SolidColorBrush(Color.FromArgb(1, 0, 0, 0));
        }

        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            _pressed = true;
            _dragging = false;
            _pressedAt = e.Timestamp;
            _dragStartX = ScreenX(e);
            _dragStartOffset = _settings.WidgetOffset;
            CaptureMouse();
        }

        protected override void OnMouseMove(MouseEventArgs e) => Drag(e);

        private void Drag(MouseEventArgs e)
        {
            if (!_pressed) return;
            var bar = Taskbar.Find();
            if (bar == null) return;
            var moved = (ScreenX(e) - _dragStartX) / bar.Scale;
            if (!_dragging && Math.Abs(moved) < DragThreshold) return;
            _dragging = true;
            var max = (bar.Tray.Left - bar.Bounds.Left) / bar.Scale - 116;
            _settings.WidgetOffset = Math.Max(0, Math.Min(Math.Max(0, max), _dragStartOffset - moved));
            // マウスの 1 回の通知から「動いた」と「離した」が続けて届くことがある。すぐに動かすと、
            // 「離した」の位置を動いたあとの表示から数えて行き過ぎるので、通知の処理が終わってから動かす
            Dispatcher.BeginInvoke(new Action(Follow));
        }

        protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
        {
            if (!_pressed) return;
            // 離す直前の移動は通知されないことがあるので、離した位置も反映する
            Drag(e);
            _pressed = false;
            var released = PointToScreen(e.GetPosition(this));
            ReleaseMouseCapture();
            if (_dragging)
            {
                if (e.Timestamp - _pressedAt >= ClickTime)
                {
                    _settings.Save();
                    return;
                }
                _settings.WidgetOffset = _dragStartOffset;
                Follow();
            }
            // ふつうのボタンと同じく、枠の外で離したら取り消しとみなす。
            // 外で離すと前面に出られず、詳細画面を開いても、ほかの場所のクリックで閉じなくなる
            if (new Rect(RenderSize).Contains(PointFromScreen(released))) Clicked?.Invoke();
        }

        protected override void OnLostMouseCapture(MouseEventArgs e) => _pressed = false;

        protected override void OnMouseRightButtonUp(MouseButtonEventArgs e)
        {
            // 手前に出しておかないと、メニューの外をクリックしても閉じない
            Native.SetForegroundWindow(_hwnd);
            MenuRequested?.Invoke();
        }

        /// <summary>画面上の X 座標 (物理ピクセル)。</summary>
        private double ScreenX(MouseEventArgs e) => PointToScreen(e.GetPosition(this)).X;
    }

    internal static class Palette
    {
        private static readonly Brush Good = Rgb(0x34, 0xD3, 0x99);
        private static readonly Brush Warn = Rgb(0xFB, 0xBF, 0x24);
        private static readonly Brush Bad = Rgb(0xF8, 0x71, 0x71);

        public static Brush ForRatio(double ratio) => ratio >= 0.8 ? Bad : ratio >= 0.5 ? Warn : Good;

        public static Brush Rgb(byte r, byte g, byte b)
        {
            var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
            brush.Freeze();
            return brush;
        }
    }
}
