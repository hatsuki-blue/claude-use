using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Threading;
using System.Windows;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace ClaudeUsageMonitor
{
    public sealed class App : Application
    {
        private const string InstanceName = "ClaudeUsageMonitor-6b1f3c52";

        private readonly AppSettings _settings = AppSettings.Load();
        private readonly RefreshSchedule _schedule = new();
        private readonly DispatcherTimer _tick = new() { Interval = TimeSpan.FromSeconds(10) };
        private TaskbarWidget _widget = null!;
        private PopupWindow _popup = null!;
        private Forms.NotifyIcon _tray = null!;
        private Forms.ContextMenuStrip _menu = null!;

        private UsageSnapshot? _usage;
        private FetchStatus _status = FetchStatus.Ok;
        private string _message = "";
        private bool _busy;
        private bool _loggingIn;

        /// <summary>最後の問い合わせが、利用者の操作によるものだったか。</summary>
        private bool _asked;

        /// <summary>初回の案内 (インストールやログイン) を開いたか。</summary>
        private bool _guided;

        [STAThread]
        public static void Main()
        {
            using var signal = new EventWaitHandle(false, EventResetMode.AutoReset, InstanceName, out var isFirst);
            if (!isFirst)
            {
                // すでに起動中なら、そちらの画面を手前に開いてもらう
                Native.AllowSetForegroundWindow(Native.AnyProcess);
                signal.Set();
                return;
            }

            var app = new App { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            var wait = ThreadPool.RegisterWaitForSingleObject(signal,
                (_, _) => app.Dispatcher.BeginInvoke(new Action(app.OpenPopup)), null, Timeout.Infinite, executeOnlyOnce: false);
            app.Run();
            wait.Unregister(null);
        }

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);
            _usage = _settings.LastUsage;
            AutoStart.RefreshPath();

            _popup = new PopupWindow(this, _settings);
            _widget = new TaskbarWidget(_settings);
            _widget.Clicked += TogglePopup;

            _menu = new Forms.ContextMenuStrip();
            _menu.Items.Add("開く", null, (_, _) => OpenPopup());
            _menu.Items.Add("今すぐ更新", null, (_, _) => RefreshNow());
            _menu.Items.Add("タスクバー表示の位置を戻す", null, (_, _) => { _settings.WidgetOffset = 0; _settings.Save(); });
            _menu.Items.Add("タスクバー表示の ON / OFF", null, (_, _) => ToggleWidget());
            _menu.Items.Add(new Forms.ToolStripSeparator());
            _menu.Items.Add("終了", null, (_, _) => Quit());
            _widget.MenuRequested += () => _menu.Show(Forms.Cursor.Position);

            _tray = new Forms.NotifyIcon { ContextMenuStrip = _menu };
            _tray.MouseClick += (_, a) =>
            {
                // アイコンを押した時点でポップアップは閉じている。閉じるつもりのクリックなら開き直さない
                if (a.Button == Forms.MouseButtons.Left && DateTime.UtcNow - _popup.HiddenAt > TimeSpan.FromMilliseconds(400)) OpenPopup();
            };

            Render();
            _tray.Visible = true;
            _widget.SetEnabled(_settings.ShowTaskbarWidget);

            // スリープ復帰後もすぐ追いつくよう、長いタイマーではなく短い間隔で予定時刻を確認する
            _tick.Tick += (_, _) => OnTick();
            _tick.Start();
            Refresh();
        }

        private void OnTick()
        {
            var now = DateTime.UtcNow;
            if (_schedule.IsDue(_settings.IntervalMinutes, _usage?.AnyExpired(now) == true, now)) Refresh();
            else Render();
        }

        /// <summary>タスクバーの表示の範囲 (物理ピクセル)。出していなければ null。</summary>
        internal Native.Rect? WidgetBounds => _widget.ScreenBounds;

        public void RefreshNow() => Refresh(asked: true);

        public void Reschedule() => OnTick();

        private async void Refresh(bool asked = false)
        {
            if (_busy || _loggingIn) return;
            _busy = true;
            Render();

            var result = (await ClaudeCli.FetchAsync(_settings.ClaudePath)).RejectReplay(_usage);

            _busy = false;
            _asked = asked;
            _schedule.Finished(result.Status, _settings.IntervalMinutes, DateTime.UtcNow);
            _status = result.Status;
            _message = result.Message;
            if (result.Snapshot != null)
            {
                _usage = _settings.LastUsage = result.Snapshot;
                _settings.Save();
            }
            Render();

            // 一度も取得できていないのに操作が必要なときは、気づけるように案内を開く
            if (_usage != null || _guided || _status is not (FetchStatus.LoginRequired or FetchStatus.ClaudeNotFound)) return;
            _guided = true;
            OpenPopup();
        }

        public async void Login()
        {
            if (_loggingIn) return;
            var path = ClaudeCli.Find(_settings.ClaudePath);
            if (path == null)
            {
                RefreshNow();
                return;
            }
            _loggingIn = true;
            _popup.HidePopup();
            try
            {
                await ClaudeCli.LoginAsync(path);
            }
            catch (Exception e)
            {
                MessageBox.Show("ログイン画面を開けませんでした。\n" + e.Message, "Claude 利用制限モニター");
            }
            _loggingIn = false;
            RefreshNow();
        }

        private void TogglePopup()
        {
            if (_popup.IsVisible) _popup.HidePopup();
            else OpenPopup();
        }

        private void OpenPopup()
        {
            Render();
            _popup.ShowPopup();
        }

        public void ToggleWidget()
        {
            _settings.ShowTaskbarWidget = !_settings.ShowTaskbarWidget;
            _settings.Save();
            _widget.SetEnabled(_settings.ShowTaskbarWidget);
        }

        public void Quit()
        {
            _popup.HidePopup();
            _tray.Visible = false;
            _tray.Dispose();
            Shutdown();
        }

        private void Render()
        {
            var late = _usage == null || RefreshSchedule.IsLate(_usage.FetchedAt, _settings.IntervalMinutes, DateTime.UtcNow);
            // 一時的に取れなくても、手元の値が新しいうちは騒がない。更新ボタンを押されたときは結果を伝える
            var quiet = _status == FetchStatus.Unavailable && !late && !_asked;
            _popup.Render(_usage, quiet ? FetchStatus.Ok : _status, _message, _busy, _schedule.Pace(_settings.IntervalMinutes));
            _widget.Render(_usage, stale: late || _status is not (FetchStatus.Ok or FetchStatus.Unavailable));
            RenderTray();
        }

        private void RenderTray()
        {
            var now = DateTime.UtcNow;
            var five = UsageFormat.Percent(_usage?.FiveHour, now);
            var text = $"Claude  5時間 {five} / 7日間 {UsageFormat.Percent(_usage?.SevenDay, now)}";
            if (_tray.Icon != null && _tray.Text == text) return;

            var old = _tray.Icon;
            _tray.Icon = DrawIcon(UsageFormat.Ratio(_usage?.FiveHour, now));
            _tray.Text = text;
            if (old == null) return;
            var handle = old.Handle;
            old.Dispose();
            Native.DestroyIcon(handle);
        }

        /// <summary>5 時間枠の使用率を円グラフにした通知アイコン。</summary>
        private static Icon DrawIcon(double ratio)
        {
            using var bitmap = new Bitmap(32, 32);
            using (var g = Graphics.FromImage(bitmap))
            using (var track = new Pen(Color.FromArgb(0x88, 0x88, 0x88), 5))
            using (var arc = new Pen(ratio >= 0.8 ? Color.FromArgb(0xF8, 0x71, 0x71) : ratio >= 0.5 ? Color.FromArgb(0xFB, 0xBF, 0x24) : Color.FromArgb(0x34, 0xD3, 0x99), 5))
            using (var dot = new SolidBrush(Color.FromArgb(0xD9, 0x77, 0x57)))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.DrawEllipse(track, 4, 4, 24, 24);
                if (ratio > 0) g.DrawArc(arc, 4, 4, 24, 24, -90, (float)(ratio * 360));
                g.FillEllipse(dot, 11, 11, 10, 10);
            }
            return Icon.FromHandle(bitmap.GetHicon());
        }
    }
}
