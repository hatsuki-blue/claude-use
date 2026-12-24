using System;
using System.Collections.Generic;
using System.Globalization;
using System.Web.Script.Serialization;

namespace ClaudeUsageMonitor
{
    /// <summary>1 つの制限枠 (5 時間 / 7 日間) の使用状況。</summary>
    public sealed class UsageWindow
    {
        public double Percent { get; set; }

        /// <summary>UTC。枠がまだ始まっていないときは null。</summary>
        public DateTime? ResetsAt { get; set; }

        /// <summary>取得後にリセット時刻を過ぎた = 手元の値はもう古い。</summary>
        public bool IsExpired(DateTime utcNow) => ResetsAt is DateTime t && t <= utcNow;
    }

    public sealed class UsageSnapshot
    {
        public UsageWindow? FiveHour { get; set; }
        public UsageWindow? SevenDay { get; set; }

        /// <summary>UTC。</summary>
        public DateTime FetchedAt { get; set; }

        /// <summary>応答に limits (全枠の一覧) が含まれていたか。</summary>
        public bool HasLimitList { get; set; }

        /// <summary>
        /// 前回の値の使い回しか。Claude Code は通信に失敗すると、最大 1 時間前の値を断りなく返す。
        /// そのときだけ limits が抜けるので、値が前回と同じことと合わせて見分ける。
        /// </summary>
        public bool IsReplayOf(UsageSnapshot? last) =>
            !HasLimitList && last is { HasLimitList: true } && Same(FiveHour, last.FiveHour) && Same(SevenDay, last.SevenDay);

        private static bool Same(UsageWindow? a, UsageWindow? b)
        {
            if (a == null || b == null) return a == b;
            // 保存した値は 1 秒未満の桁が落ちているので、時刻は幅を持たせて比べる
            return a.Percent == b.Percent && a.ResetsAt.HasValue == b.ResetsAt.HasValue
                   && (a.ResetsAt - b.ResetsAt)?.Duration() is not { TotalSeconds: >= 1 };
        }

        public bool AnyExpired(DateTime utcNow) =>
            FiveHour?.IsExpired(utcNow) == true || SevenDay?.IsExpired(utcNow) == true;
    }

    public enum FetchStatus
    {
        Ok,

        /// <summary>Claude Code が見つからない。</summary>
        ClaudeNotFound,

        /// <summary>未ログイン、またはログインの有効期限切れ。</summary>
        LoginRequired,

        /// <summary>通信エラーや混雑など。時間をおけば直る見込みのもの。</summary>
        Unavailable,

        /// <summary>Claude Code が想定外の応答をした (古いバージョンなど)。</summary>
        Failed,
    }

    public sealed class FetchResult
    {
        private const string Retrying = "最新の使用量を一時的に取得できません。自動で再試行します。";

        public FetchStatus Status { get; private set; }
        public UsageSnapshot? Snapshot { get; private set; }
        public string Message { get; private set; } = "";

        public static FetchResult Success(UsageSnapshot s) => new() { Status = FetchStatus.Ok, Snapshot = s };
        public static FetchResult Error(FetchStatus status, string message) => new() { Status = status, Message = message };
        public static FetchResult Temporary() => Error(FetchStatus.Unavailable, Retrying);

        /// <summary>前回の値の使い回しなら、取得できなかったものとして扱う。</summary>
        public FetchResult RejectReplay(UsageSnapshot? last) => Snapshot?.IsReplayOf(last) == true ? Temporary() : this;
    }

    /// <summary>Claude Code の stream-json 出力から get_usage の応答を取り出す。</summary>
    public static class UsageParser
    {
        /// <summary>要求への応答ではない行なら null。</summary>
        public static FetchResult? ParseLine(string line, string requestId, DateTime utcNow)
        {
            if (!line.Contains("control_response")) return null;

            Dictionary<string, object?>? root;
            try { root = new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.DeserializeObject(line) as Dictionary<string, object?>; }
            catch (ArgumentException) { return null; }

            var envelope = Child(root, "response");
            if (Str(root, "type") != "control_response" || Str(envelope, "request_id") != requestId) return null;

            if (Str(envelope, "subtype") != "success")
            {
                return FetchResult.Error(FetchStatus.Failed,
                    "使用量を取得できません。Claude Code を最新版に更新してください。" + Detail(Str(envelope, "error")));
            }
            return ParseUsage(Child(envelope, "response"), utcNow);
        }

        private static FetchResult ParseUsage(Dictionary<string, object?>? usage, DateTime utcNow)
        {
            if (usage == null || !usage.TryGetValue("rate_limits_available", out var available))
            {
                return FetchResult.Error(FetchStatus.Failed, "Claude Code の応答形式が変わったため、使用量を読み取れません。");
            }
            if (available is not true)
            {
                return FetchResult.Error(FetchStatus.LoginRequired, "Claude Code にサブスクリプションのアカウントでログインしてください。");
            }

            var limits = Child(usage, "rate_limits");
            var snapshot = new UsageSnapshot
            {
                FiveHour = Window(Child(limits, "five_hour")),
                SevenDay = Window(Child(limits, "seven_day")),
                FetchedAt = utcNow,
                HasLimitList = limits?.ContainsKey("limits") == true,
            };
            return snapshot.FiveHour == null && snapshot.SevenDay == null
                ? FetchResult.Temporary()
                : FetchResult.Success(snapshot);
        }

        private static UsageWindow? Window(Dictionary<string, object?>? w)
        {
            if (w == null || !w.TryGetValue("utilization", out var u) || u == null) return null;
            DateTime? resets = null;
            if (DateTimeOffset.TryParse(Str(w, "resets_at"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var t))
            {
                resets = t.UtcDateTime;
            }
            return new UsageWindow { Percent = Convert.ToDouble(u, CultureInfo.InvariantCulture), ResetsAt = resets };
        }

        private static Dictionary<string, object?>? Child(Dictionary<string, object?>? d, string key) =>
            d != null && d.TryGetValue(key, out var v) ? v as Dictionary<string, object?> : null;

        private static string? Str(Dictionary<string, object?>? d, string key) =>
            d != null && d.TryGetValue(key, out var v) ? v as string : null;

        private static string Detail(string? s) => string.IsNullOrWhiteSpace(s) ? "" : $" ({s})";
    }

    /// <summary>前回の問い合わせが終わってから、次に問い合わせるまでの間隔。</summary>
    public static class RefreshSchedule
    {
        /// <summary>
        /// Claude Code は前回の取得から 60 秒たつまで手元の値を返すので、これより短くしても新しい値にはならない。
        /// </summary>
        public static readonly TimeSpan Shortest = TimeSpan.FromMinutes(1);

        private const double LongestRetryMinutes = 30;

        /// <summary>
        /// 失敗が続くあいだは 1 分から倍々に延ばす。
        /// PC の起動直後などの一時的な切断からは早く復帰し、サーバーの回数制限には負荷をかけないため。
        /// </summary>
        public static TimeSpan Next(int intervalMinutes, int failures) => TimeSpan.FromMinutes(failures == 0
            ? Math.Max(Shortest.TotalMinutes, intervalMinutes)
            : Math.Min(LongestRetryMinutes, Math.Pow(2, Math.Min(failures - 1, 5))));
    }

    /// <summary>画面に出す文字列。</summary>
    public static class UsageFormat
    {
        private static readonly CultureInfo Ja = CultureInfo.GetCultureInfo("ja-JP");

        public static string Percent(UsageWindow? w, DateTime utcNow) =>
            w == null || w.IsExpired(utcNow) ? "--" : Math.Round(w.Percent, MidpointRounding.AwayFromZero).ToString("0") + "%";

        public static double Ratio(UsageWindow? w, DateTime utcNow) =>
            w == null || w.IsExpired(utcNow) ? 0 : Math.Max(0, Math.Min(1, w.Percent / 100));

        public static string Remaining(UsageWindow? w, DateTime utcNow)
        {
            if (w?.ResetsAt is not DateTime t || t <= utcNow) return "残り --";
            var left = t - utcNow;
            if (left.TotalDays >= 1) return $"残り {left.Days}d {left.Hours}h";
            if (left.TotalHours >= 1) return $"残り {left.Hours}h {left.Minutes}m";
            return $"残り {Math.Max(1, (int)Math.Ceiling(left.TotalMinutes))}m";
        }

        public static string Reset(UsageWindow? w, DateTime utcNow, TimeZoneInfo zone)
        {
            if (w == null) return "";
            if (w.ResetsAt is not DateTime t) return "リセット 未設定";
            if (t <= utcNow) return "リセット済み (更新待ち)";
            // 17:59:59.9 のような値が 17:59 と表示されないよう、分単位に丸める
            var local = TimeZoneInfo.ConvertTimeFromUtc(DateTime.SpecifyKind(t.AddSeconds(30), DateTimeKind.Utc), zone);
            var today = TimeZoneInfo.ConvertTimeFromUtc(DateTime.SpecifyKind(utcNow, DateTimeKind.Utc), zone).Date;
            return "リセット " + local.ToString(local.Date == today ? "H:mm" : "M/d(ddd) H:mm", Ja);
        }
    }
}
