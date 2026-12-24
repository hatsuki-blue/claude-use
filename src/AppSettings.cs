using System;
using System.IO;
using System.Security;
using System.Text;
using System.Web.Script.Serialization;
using Microsoft.Win32;

namespace ClaudeUsageMonitor
{
    public sealed class AppSettings
    {
        public static readonly string Folder = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ClaudeUsageMonitor");

        private static readonly string FilePath = Path.Combine(Folder, "settings.json");

        public bool ShowTaskbarWidget { get; set; } = true;
        public int IntervalMinutes { get; set; } = 5;

        /// <summary>通知領域のすぐ左を 0 とし、左へずらした量 (DIP)。</summary>
        public double WidgetOffset { get; set; }

        public string WeeklyMemo { get; set; } = "";

        /// <summary>空なら自動検出。</summary>
        public string ClaudePath { get; set; } = "";

        /// <summary>前回の取得結果。起動直後の表示に使う。</summary>
        public UsageSnapshot? LastUsage { get; set; }

        public static AppSettings Load()
        {
            try
            {
                if (File.Exists(FilePath))
                {
                    return new JavaScriptSerializer().Deserialize<AppSettings>(File.ReadAllText(FilePath, Encoding.UTF8)) ?? new AppSettings();
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
            {
                // 壊れた設定で起動不能にならないよう既定値で続ける。元のファイルはメモの救出用に残す
                try { File.Copy(FilePath, FilePath + ".broken", overwrite: true); }
                catch (Exception c) when (c is IOException or UnauthorizedAccessException) { }
            }
            return new AppSettings();
        }

        /// <returns>保存できたか。</returns>
        public bool Save()
        {
            try
            {
                Directory.CreateDirectory(Folder);
                var temp = FilePath + ".tmp";
                File.WriteAllText(temp, new JavaScriptSerializer().Serialize(this), new UTF8Encoding(false));
                if (File.Exists(FilePath)) File.Replace(temp, FilePath, null);
                else File.Move(temp, FilePath);
                return true;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                return false;
            }
        }
    }

    /// <summary>Windows へのサインイン時の自動起動 (HKCU の Run キー)。</summary>
    public static class AutoStart
    {
        private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string ValueName = "ClaudeUsageMonitor";

        private static string Command => $"\"{System.Reflection.Assembly.GetExecutingAssembly().Location}\"";

        public static bool Enabled
        {
            get
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunKey);
                return key?.GetValue(ValueName) is string;
            }
        }

        /// <returns>変更できたか。組織のポリシーやウイルス対策ソフトに拒否されることがある。</returns>
        public static bool TrySet(bool enabled)
        {
            try
            {
                using var key = Registry.CurrentUser.CreateSubKey(RunKey);
                if (enabled) key.SetValue(ValueName, Command);
                else key.DeleteValue(ValueName, throwOnMissingValue: false);
                return true;
            }
            catch (Exception e) when (e is UnauthorizedAccessException or SecurityException or IOException)
            {
                return false;
            }
        }

        /// <summary>exe を移動したあとも起動できるよう、登録済みならパスを更新する。</summary>
        public static void RefreshPath()
        {
            if (Enabled) TrySet(true);
        }
    }
}
