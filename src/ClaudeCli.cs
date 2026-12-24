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

        public const string NoResponse = "Claude Code の応答がありません。自動で再試行します。";

        // 会話は始めない (モデルを呼ばないので利用枠を消費しない)。
        // フック・プラグイン・MCP サーバーも読み込ませない。
        private const string UsageArguments =
            "-p --input-format stream-json --output-format stream-json --verbose " +
            "--setting-sources \"\" --strict-mcp-config --no-session-persistence";

        private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(60);
        private static readonly TimeSpan ExitGrace = TimeSpan.FromSeconds(10);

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

            // Claude デスクトップアプリに同梱されている Claude Code (バージョン別フォルダー)。
            // ストア形式 (MSIX) で入れた場合、AppData への書き込みは Packages の下へ振り替えられる
            var bundles = new[]
            {
                Path.Combine(roaming, @"Claude\claude-code"),
                Path.Combine(local, @"Packages\Claude_pzs8sxrjxfjjc\LocalCache\Roaming\Claude\claude-code"),
            };
            foreach (var dir in bundles.Where(Directory.Exists).SelectMany(b => Directory.GetDirectories(b))
                         .OrderByDescending(d => Version.TryParse(Path.GetFileName(d), out var v) ? v : new Version(0, 0)))
            {
                yield return Path.Combine(dir, "claude.exe");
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
            // 数分おきの問い合わせで余計な通信をしない。上で外した DISABLE_NONESSENTIAL_TRAFFIC の意図もこれで保つ
            foreach (var name in new[] { "DISABLE_AUTOUPDATER", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING" })
            {
                start.EnvironmentVariables[name] = "1";
            }

            using var process = Process.Start(start)!;
            var stderr = process.StandardError.ReadToEndAsync();
            var answer = ReadAnswer(process.StandardOutput);

            // StreamWriter 経由だと環境によって先頭に BOM が付くため、バイト列で直接書く
            var request = Encoding.ASCII.GetBytes(UsageRequest);
            try
            {
                process.StandardInput.BaseStream.Write(request, 0, request.Length);
                process.StandardInput.BaseStream.Flush();
            }
            catch (IOException)
            {
                // 起動直後に終了した場合。原因は下で stderr から拾う
            }

            if (!answer.Wait(Timeout))
            {
                KillTree(process.Id);
                return FetchResult.Error(FetchStatus.Unavailable, NoResponse);
            }

            // 標準入力を閉じると Claude Code は自分で終了する
            try { process.StandardInput.Close(); }
            catch (IOException) { }
            if (!process.WaitForExit((int)ExitGrace.TotalMilliseconds)) KillTree(process.Id);

            if (answer.Result != null) return answer.Result;

            var reason = stderr.Wait(1000) ? stderr.Result.Trim() : "";
            if (reason.Length > 200) reason = reason.Substring(0, 200) + "…";
            return FetchResult.Error(FetchStatus.Failed,
                "使用量を取得できません。Claude Code を最新版に更新してください。" + (reason.Length > 0 ? "\n" + reason : ""));
        }

        /// <summary>
        /// 使用量の応答を待つ。応答のないまま出力が終わったら null。
        /// 裏で動く子プロセスが出力を握ったまま残ることがあるので、出力の終わりではなく応答の行を待つ。
        /// </summary>
        private static Task<FetchResult?> ReadAnswer(StreamReader stdout)
        {
            var answer = new TaskCompletionSource<FetchResult?>();
            Task.Run(() =>
            {
                try
                {
                    // 応答のあとも最後まで読む (パイプが詰まると相手が終了できない)
                    while (stdout.ReadLine() is string line)
                    {
                        var result = UsageParser.ParseLine(line, RequestId, DateTime.UtcNow);
                        if (result != null) answer.TrySetResult(result);
                    }
                    answer.TrySetResult(null);
                }
                catch (Exception e)
                {
                    answer.TrySetException(e);
                }
            });
            return answer.Task;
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
