using System;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;

namespace ClaudeUsageMonitor
{
    public partial class PopupWindow : Window
    {
        private const string UsagePage = "https://claude.ai/settings/usage";
        private const string SetupPage = "https://code.claude.com/docs/ja/setup";
        private static readonly int[] Intervals = { 1, 3, 5, 10, 15, 30 };

        private readonly App _app;
        private readonly AppSettings _settings;
        private readonly DispatcherTimer _memoSave;
        private readonly bool _ready;
        private FetchStatus _status;
        private bool _dialogOpen;

        /// <summary>最後に隠れた時刻。通知アイコンのクリックで閉じた直後に開き直さないために使う。</summary>
        public DateTime HiddenAt { get; private set; }

        public PopupWindow(App app, AppSettings settings)
        {
            InitializeComponent();
            _app = app;
            _settings = settings;

            _memoSave = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(600) };
            _memoSave.Tick += (_, _) => SaveMemo();

            Memo.Text = settings.WeeklyMemo;
            foreach (var m in Intervals) IntervalBox.Items.Add(m);
            IntervalBox.SelectedIndex = Array.IndexOf(Intervals, settings.IntervalMinutes);
            _ready = true;

            SizeChanged += (_, _) => Reposition();
            DpiChanged += (_, _) => Dispatcher.BeginInvoke(new Action(Reposition));
            Deactivated += (_, _) => { if (!_dialogOpen) HidePopup(); };
        }

        public void ShowPopup()
        {
            AutoStartBox.IsChecked = AutoStart.Enabled;
            RenderSettings();
            // 前回と違う場所に一瞬出ないよう、見せる前にも合わせておく
            Reposition();
            Show();
            Reposition();
            Activate();
        }

        public void HidePopup()
        {
            if (!IsVisible) return;
            if (_memoSave.IsEnabled) SaveMemo();
            HiddenAt = DateTime.UtcNow;
            Hide();
        }

        protected override void OnPreviewKeyDown(KeyEventArgs e)
        {
            if (e.Key == Key.Escape) HidePopup();
            base.OnPreviewKeyDown(e);
        }

        /// <summary>タスクバーの表示の真上に合わせる。表示を出していないときは、通知領域側の角に寄せる。</summary>
        private void Reposition()
        {
            var hwnd = new WindowInteropHelper(this).Handle;
            if (hwnd == IntPtr.Zero) return;
            var bar = Taskbar.Find();
            var monitor = bar?.Monitor ?? Native.MonitorOf(hwnd);
            var scale = bar?.Scale ?? Native.ScaleOf(hwnd);
            var margin = (int)(8 * scale);
            var width = (int)Math.Ceiling(ActualWidth * scale);
            var height = (int)Math.Ceiling(ActualHeight * scale);

            var barOnTop = bar != null && bar.IsHorizontal && bar.Bounds.Top <= monitor.Monitor.Top;
            var barOnLeft = bar != null && !bar.IsHorizontal && bar.Bounds.Left <= monitor.Monitor.Left;
            var right = monitor.Work.Right - width - margin;
            var x = barOnLeft ? monitor.Work.Left + margin
                : _app.WidgetBounds is Native.Rect widget ? (widget.Left + widget.Right - width) / 2
                : right;
            x = Math.Max(monitor.Work.Left + margin, Math.Min(right, x));
            var y = barOnTop ? monitor.Work.Top + margin : Math.Max(monitor.Work.Top, monitor.Work.Bottom - height - margin);
            Native.SetWindowPos(hwnd, IntPtr.Zero, x, y, 0, 0, Native.SwpNoSize | Native.SwpNoZOrder | Native.SwpNoActivate);
        }

        /// <param name="pace">今の更新間隔 (分)。サーバーに断られたあとは、選ばれた間隔より長いことがある。</param>
        public void Render(UsageSnapshot? usage, FetchStatus status, string message, bool busy, int pace)
        {
            var now = DateTime.UtcNow;
            _status = status;

            RenderWindow(usage?.FiveHour, now, FivePercent, FiveBar, FiveRemaining, FiveReset);
            RenderWindow(usage?.SevenDay, now, SevenPercent, SevenBar, SevenRemaining, SevenReset);

            RefreshButton.IsEnabled = !busy;
            UpdatedText.Text = busy ? "更新中…" : usage == null ? "" : "更新 " + UpdatedAt(usage.FetchedAt.ToLocalTime());

            Notice.Visibility = status == FetchStatus.Ok ? Visibility.Collapsed : Visibility.Visible;
            NoticeText.Text = message;
            NoticeButton.Content = status switch
            {
                FetchStatus.LoginRequired => "Claude にログイン",
                FetchStatus.ClaudeNotFound => "インストール方法を開く ↗",
                _ => null,
            };
            NoticeButton.Visibility = NoticeButton.Content == null ? Visibility.Collapsed : Visibility.Visible;

            PaceText.Text = $"回数制限を避けるため、今は約 {pace} 分ごとに更新しています";
            PaceText.Visibility = pace > _settings.IntervalMinutes ? Visibility.Visible : Visibility.Collapsed;
        }

        private static string UpdatedAt(DateTime local) =>
            local.ToString(local.Date == DateTime.Today ? "HH:mm:ss" : "M/d HH:mm");

        private static void RenderWindow(UsageWindow? w, DateTime now, TextBlock percent, ProgressBar bar, TextBlock remaining, TextBlock reset)
        {
            var ratio = UsageFormat.Ratio(w, now);
            percent.Text = UsageFormat.Percent(w, now);
            percent.Foreground = bar.Foreground = Palette.ForRatio(ratio);
            bar.Value = ratio;
            remaining.Text = UsageFormat.Remaining(w, now);
            reset.Text = UsageFormat.Reset(w, now, TimeZoneInfo.Local);
        }

        private void RenderSettings()
        {
            WidgetButton.Content = "タスクバー表示: " + (_settings.ShowTaskbarWidget ? "ON" : "OFF");
            var path = ClaudeCli.Find(_settings.ClaudePath);
            PathText.Text = path ?? "見つかりません";
            PathText.ToolTip = path;
            AutoDetectButton.Visibility = _settings.ClaudePath.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        }

        private void OnMemoChanged(object sender, TextChangedEventArgs e)
        {
            MemoHint.Visibility = Memo.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            if (!_ready) return;
            MemoState.Text = "入力中…";
            _memoSave.Stop();
            _memoSave.Start();
        }

        private void SaveMemo()
        {
            _memoSave.Stop();
            _settings.WeeklyMemo = Memo.Text;
            MemoState.Text = _settings.Save() ? "保存済" : "保存できませんでした";
        }

        private void OnRefresh(object sender, RoutedEventArgs e) => _app.RefreshNow();

        private void OnToggleSettings(object sender, RoutedEventArgs e) =>
            SettingsPanel.Visibility = SettingsPanel.IsVisible ? Visibility.Collapsed : Visibility.Visible;

        private void OnToggleWidget(object sender, RoutedEventArgs e)
        {
            _app.ToggleWidget();
            RenderSettings();
        }

        private void OnAutoStartChanged(object sender, RoutedEventArgs e)
        {
            var wanted = AutoStartBox.IsChecked == true;
            // 画面を開いたときに現在の状態を映すだけでも呼ばれる
            if (wanted == AutoStart.Enabled || AutoStart.TrySet(wanted)) return;
            AutoStartBox.IsChecked = !wanted;
            AutoStartBox.Content = "Windows に自動起動の変更を拒否されました";
        }

        private void OnIntervalChanged(object sender, SelectionChangedEventArgs e)
        {
            if (!_ready || IntervalBox.SelectedIndex < 0) return;
            _settings.IntervalMinutes = Intervals[IntervalBox.SelectedIndex];
            _settings.Save();
            _app.Reschedule();
        }

        private void OnBrowse(object sender, RoutedEventArgs e)
        {
            var dialog = new Microsoft.Win32.OpenFileDialog
            {
                Title = "claude.exe または claude.cmd を選択",
                Filter = "Claude Code|claude.exe;claude.cmd",
            };
            _dialogOpen = true;
            var chosen = dialog.ShowDialog(this) == true;
            _dialogOpen = false;
            if (chosen) SetClaudePath(dialog.FileName);
        }

        private void OnAutoDetect(object sender, RoutedEventArgs e) => SetClaudePath("");

        private void SetClaudePath(string path)
        {
            _settings.ClaudePath = path;
            _settings.Save();
            RenderSettings();
            _app.RefreshNow();
        }

        private void OnNoticeAction(object sender, RoutedEventArgs e)
        {
            if (_status == FetchStatus.LoginRequired) _app.Login();
            else OpenUrl(SetupPage);
        }

        private void OnLogin(object sender, RoutedEventArgs e) => _app.Login();

        private void OnExit(object sender, RoutedEventArgs e) => _app.Quit();

        private void OnOpenUsagePage(object sender, RoutedEventArgs e) => OpenUrl(UsagePage);

        private static void OpenUrl(string url) =>
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose();
    }
}
