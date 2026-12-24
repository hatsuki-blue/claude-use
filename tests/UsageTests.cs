using System;
using ClaudeUsageMonitor;
using Xunit;

public class UsageTests
{
    private static readonly DateTime Now = new(2026, 12, 24, 5, 11, 11, DateTimeKind.Utc);
    private static readonly TimeZoneInfo Jst = TimeZoneInfo.CreateCustomTimeZone("JST", TimeSpan.FromHours(9), "JST", "JST");

    private static FetchResult? ParseLine(string line) => UsageParser.ParseLine(line, "r", Now);

    private static FetchResult? Parse(string usage) =>
        ParseLine("{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"r\",\"response\":" + usage + "}}");

    [Fact]
    public void 使用量を読み取る()
    {
        var r = Parse("{\"rate_limits_available\":true,\"rate_limits\":{" +
                      "\"five_hour\":{\"utilization\":37.5,\"resets_at\":\"2026-12-24T07:15:30.104Z\"}," +
                      "\"seven_day\":{\"utilization\":2,\"resets_at\":\"2026-12-30T18:00:00+09:00\"},\"seven_day_opus\":null}}")!;
        Assert.Equal(FetchStatus.Ok, r.Status);
        Assert.Equal(37.5, r.Snapshot!.FiveHour!.Percent);
        Assert.Equal(new DateTime(2026, 12, 30, 9, 0, 0, DateTimeKind.Utc), r.Snapshot.SevenDay!.ResetsAt);
        Assert.Equal("38%", UsageFormat.Percent(r.Snapshot.FiveHour, Now));
        Assert.Equal("残り 2h 4m", UsageFormat.Remaining(r.Snapshot.FiveHour, Now));
        Assert.Equal("リセット 16:16", UsageFormat.Reset(r.Snapshot.FiveHour, Now, Jst));
        Assert.Equal("残り 6d 3h", UsageFormat.Remaining(r.Snapshot.SevenDay, Now));
        Assert.Equal("リセット 12/30(水) 18:00", UsageFormat.Reset(r.Snapshot.SevenDay, Now, Jst));
    }

    [Fact]
    public void 枠が始まっていないときは未設定と表示する()
    {
        var w = Parse("{\"rate_limits_available\":true,\"rate_limits\":{\"five_hour\":{\"utilization\":0,\"resets_at\":null}}}")!.Snapshot!.FiveHour;
        Assert.Equal("0%", UsageFormat.Percent(w, Now));
        Assert.Equal("残り --", UsageFormat.Remaining(w, Now));
        Assert.Equal("リセット 未設定", UsageFormat.Reset(w, Now, Jst));
    }

    [Fact]
    public void リセット時刻を過ぎた値は表示しない()
    {
        var w = new UsageWindow { Percent = 90, ResetsAt = Now.AddSeconds(-1) };
        Assert.Equal("--", UsageFormat.Percent(w, Now));
        Assert.Equal(0, UsageFormat.Ratio(w, Now));
    }

    [Theory]
    [InlineData("{\"rate_limits_available\":false,\"rate_limits\":null}", FetchStatus.LoginRequired)]
    [InlineData("{\"rate_limits_available\":true,\"rate_limits\":null}", FetchStatus.Unavailable)]
    [InlineData("{\"something_else\":1}", FetchStatus.Failed)]
    public void 取得できない理由を区別する(string usage, FetchStatus expected) =>
        Assert.Equal(expected, Parse(usage)!.Status);

    [Fact]
    public void 通信失敗時に使い回された古い値を更新とみなさない()
    {
        FetchResult Answer(int percent, string extra) => Parse(
            "{\"rate_limits_available\":true,\"rate_limits\":{\"five_hour\":{\"utilization\":" + percent +
            ",\"resets_at\":\"2026-12-24T07:59:59.943648+00:00\"},\"seven_day\":{\"utilization\":0,\"resets_at\":null}" + extra + "}}")!;
        const string limits = ",\"limits\":[]";

        var last = Answer(37, limits).Snapshot!;
        // アプリを再起動すると、保存した値はミリ秒までになる
        last.FiveHour!.ResetsAt = new DateTime(2026, 12, 24, 7, 59, 59, 943, DateTimeKind.Utc);

        Assert.Equal(FetchStatus.Unavailable, Answer(37, "").RejectReplay(last).Status);
        Assert.Equal(FetchStatus.Ok, Answer(37, limits).RejectReplay(last).Status);
        Assert.Equal(FetchStatus.Ok, Answer(38, "").RejectReplay(last).Status);
        Assert.Equal(FetchStatus.Ok, Answer(37, "").RejectReplay(null).Status);
        // limits を返さない環境では見分けられないので、そのまま受け入れる
        Assert.Equal(FetchStatus.Ok, Answer(37, "").RejectReplay(Answer(37, "").Snapshot).Status);
    }

    [Theory]
    [InlineData(1, 0, 1)]
    [InlineData(5, 0, 5)]
    [InlineData(0, 0, 1)]
    [InlineData(5, 1, 1)]
    [InlineData(5, 2, 2)]
    [InlineData(1, 5, 16)]
    [InlineData(1, 6, 30)]
    [InlineData(30, 1000, 30)]
    public void 次の問い合わせまでの間隔(int intervalMinutes, int failures, int expectedMinutes) =>
        Assert.Equal(TimeSpan.FromMinutes(expectedMinutes), RefreshSchedule.Next(intervalMinutes, failures));

    [Fact]
    public void 古いバージョンのエラー応答()
    {
        var error = ParseLine("{\"type\":\"control_response\",\"response\":{\"subtype\":\"error\",\"request_id\":\"r\",\"error\":\"Unsupported\"}}");
        Assert.Equal(FetchStatus.Failed, error!.Status);
        Assert.Contains("Unsupported", error.Message);
    }

    [Theory]
    [InlineData("")]
    [InlineData("{\"type\":\"system\",\"subtype\":\"init\"}")]
    [InlineData("not json control_response")]
    [InlineData("{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"other\",\"response\":{}}}")]
    public void 応答以外の行は読み飛ばす(string line) => Assert.Null(ParseLine(line));
}
