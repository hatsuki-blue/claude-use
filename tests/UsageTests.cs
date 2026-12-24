using System;
using ClaudeUsageMonitor;
using Xunit;

public class UsageTests
{
    private static readonly DateTime Now = new(2026, 12, 24, 5, 11, 11, DateTimeKind.Utc);
    private static readonly TimeZoneInfo Jst = TimeZoneInfo.CreateCustomTimeZone("JST", TimeSpan.FromHours(9), "JST", "JST");

    private static FetchResult? Parse(string usage) => UsageParser.Parse(
        "{\"type\":\"system\",\"subtype\":\"init\"}\nnot json control_response\n" +
        "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"r\",\"response\":" + usage + "}}\r\n",
        "r", Now);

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
    public void 古いバージョンのエラー応答と無応答()
    {
        var error = UsageParser.Parse(
            "{\"type\":\"control_response\",\"response\":{\"subtype\":\"error\",\"request_id\":\"r\",\"error\":\"Unsupported\"}}", "r", Now);
        Assert.Equal(FetchStatus.Failed, error!.Status);
        Assert.Contains("Unsupported", error.Message);
        Assert.Null(UsageParser.Parse("", "r", Now));
    }
}
