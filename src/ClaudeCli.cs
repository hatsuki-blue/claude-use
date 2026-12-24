using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace ClaudeUsageMonitor
{
    /// <summary>
    /// インストール済みの Claude Code に使用量を問い合わせる。
    /// 認証情報 (.credentials.json) はこのアプリでは一切読み書きしない。
    /// ログイン状態の保持もトークンの更新も Claude Code 自身が行う。
    /// </summary>
    public static class ClaudeCli
    {
        private const string RequestId = "usage-1";
        private const string UsageRequest =
            "{\"type\":\"control_request\",\"request_id\":\"" + RequestId + "\"," +
            "\"request\":{\"subtype\":\"get_usage\",\"skip_behaviors\":true}}\n";

        // 会話は始めない (モデルを呼ばないので利用枠を消費しない)。
        // フック・プラグイン・MCP サーバーも読み込ませない。
        private const string UsageArguments =
            "-p --input-format stream-json --output-format stream-json --verbose " +
            "--setting-sources \"\" --strict-mcp-config --no-session-persistence";

        private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(60);

        // これらがあるとサブスクリプションではなく API キー等の扱いになったり、使用量の取得が止められたりする
        private static readonly string[] RemovedVariables =
        {
            "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN",
            "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "CLAUDECODE",
        };

        public static string? Find(string? configured)
        {
            if (!string.IsNullOrWhiteSpace(configured)) return File.Exists(configured) ? configured : null;
            return Candidates().FirstOrDefault(File.Exists);
        }

        private static IEnumerable<string> Candidates()
        {
            var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            var roaming = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

            yield return Path.Combine(home, @".local\bin\claude.exe");

            foreach (var entry in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'))
            {
                var dir = entry.Trim().Trim('"');
                // WindowsApps の Claude.exe はデスクトップアプリの起動用エイリアスで、Claude Code ではない
                if (dir.Length == 0 || dir.IndexOf("WindowsApps", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                if (dir.IndexOfAny(Path.GetInvalidPathChars()) >= 0) continue;
                yield return Path.Combine(dir, "claude.exe");
                yield return Path.Combine(dir, "claude.cmd");
            }

            yield return Path.Combine(roaming, @"npm\claude.cmd");
            yield return Path.Combine(local, @"Microsoft\WinGet\Links\claude.exe");

            // Claude デスクトップアプリに同梱されている Claude Code (バージョン別フォルダー)
            var bundled = Path.Combine(roaming, @"Claude\claude-code");
            if (Directory.Exists(bundled))
            {
                foreach (var dir in Directory.GetDirectories(bundled)
                             .OrderByDescending(d => Version.TryParse(Path.GetFileName(d), out var v) ? v : new Version(0, 0)))
                {
                    yield return Path.Combine(dir, "claude.exe");
                }
            }
        }

        public static Task<FetchResult> FetchAsync(string? configuredPath) => Task.Run(() => Fetch(configuredPath));

        private static FetchResult Fetch(string? configuredPath)
        {
            var path = Find(configuredPath);
            if (path == null)
            {
                return FetchResult.Error(FetchStatus.ClaudeNotFound, "Claude Code が見つかりません。インストールするか、設定で場所を指定してください。");
            }
            try
            {
                return Query(path);
            }
            catch (Exception e)
            {
                return FetchResult.Error(FetchStatus.Failed, "Claude Code を実行できません: " + e.Message);
            }
        }

        private static FetchResult Query(string path)
        {
            var start = StartInfo(path, UsageArguments);
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.RedirectStandardInput = true;
            start.RedirectStandardOutput = true;
            start.RedirectStandardError = true;
            start.StandardOutputEncoding = Encoding.UTF8;
            start.StandardErrorEncoding = Encoding.UTF8;
            foreach (var name in RemovedVariables) start.EnvironmentVariables.Remove(name);
            start.EnvironmentVariables["DISABLE_AUTOUPDATER"] = "1";

            using var process = Process.Start(start)!;
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();

            // StreamWriter 経由だと環境によって先頭に BOM が付くため、バイト列で直接書く
            var request = Encoding.ASCII.GetBytes(UsageRequest);
            try
            {
                process.StandardInput.BaseStream.Write(request, 0, request.Length);
                process.StandardInput.Close();
            }
            catch (IOException)
            {
                // 起動直後に終了した場合。原因は下で stderr から拾う
            }

            if (!Task.WaitAll(new Task[] { stdout, stderr }, Timeout))
            {
                KillTree(process.Id);
                return FetchResult.Error(FetchStatus.Unavailable, "Claude Code の応答がありません。自動で再試行します。");
            }
            process.WaitForExit(5000);

            var result = UsageParser.Parse(stdout.Result, RequestId, DateTime.UtcNow);
            if (result != null) return result;

            var reason = stderr.Result.Trim();
            if (reason.Length > 200) reason = reason.Substring(0, 200) + "…";
            return FetchResult.Error(FetchStatus.Failed,
                "使用量を取得できません。Claude Code を最新版に更新してください。" + (reason.Length > 0 ? "\n" + reason : ""));
        }

        /// <summary>Claude Code 公式のログイン画面をコンソールで開き、終わるまで待つ。</summary>
        public static Task LoginAsync(string path) => Task.Run(() =>
        {
            var start = StartInfo(path, "auth login --claudeai");
            start.UseShellExecute = true;
            using var process = Process.Start(start);
            process?.WaitForExit();
        });

        private static ProcessStartInfo StartInfo(string path, string arguments)
        {
            // プロジェクトの設定を拾わないよう、アプリ専用のフォルダーで動かす
            Directory.CreateDirectory(AppSettings.Folder);
            var isExe = path.EndsWith(".exe", StringComparison.OrdinalIgnoreCase);
            return new ProcessStartInfo
            {
                FileName = isExe ? path : Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe",
                Arguments = isExe ? arguments : $"/d /s /c \"\"{path}\" {arguments}\"",
                WorkingDirectory = AppSettings.Folder,
            };
        }

        private static void KillTree(int pid)
        {
            using var killer = Process.Start(new ProcessStartInfo("taskkill.exe", $"/PID {pid} /T /F")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
            });
            killer?.WaitForExit(5000);
        }
    }
}
