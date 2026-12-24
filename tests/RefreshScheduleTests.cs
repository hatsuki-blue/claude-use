using System;
using ClaudeUsageMonitor;
using Xunit;

public class RefreshScheduleTests
{
    private static readonly DateTime Start = new(2026, 12, 24, 5, 0, 0, DateTimeKind.Utc);
    private readonly RefreshSchedule _schedule = new();
    private DateTime _now = Start;

    /// <summary>次の問い合わせが必要になるまで時計を進め、かかった分数を返す。</summary>
    private double WaitForNext(int interval, bool expired = false)
    {
        var from = _now;
        while (!_schedule.IsDue(interval, expired, _now)) _now = _now.AddSeconds(10);
        return (_now - from).TotalMinutes;
    }

    private void Finish(FetchStatus status, int interval) => _schedule.Finished(status, interval, _now);

    [Theory]
    [InlineData(1)]
    [InlineData(5)]
    [InlineData(30)]
    public void 取れているあいだは選んだ間隔で更新する(int interval)
    {
        Assert.Equal(0, WaitForNext(interval));
        for (var i = 0; i < 3; i++)
        {
            Finish(FetchStatus.Ok, interval);
            Assert.Equal(interval, WaitForNext(interval));
        }
    }

    [Fact]
    public void 断られたら5分待ち_しばらく間隔を延ばしてから戻す()
    {
        Finish(FetchStatus.Ok, 1);
        foreach (var expected in new[] { 2, 3, 5, 5 })
        {
            WaitForNext(1);
            Finish(FetchStatus.Unavailable, 1);
            Assert.Equal(5, WaitForNext(1));
            Finish(FetchStatus.Ok, 1);
            Assert.Equal(expected, _schedule.Pace(1));
        }

        // 3 時間断られなければ 1 段ずつ戻る
        foreach (var expected in new[] { 3, 2, 1, 1 })
        {
            _now = _now.AddHours(3);
            Finish(FetchStatus.Ok, 1);
            Assert.Equal(expected, WaitForNext(1));
        }
    }

    [Fact]
    public void 断られ続けるあいだは_待ち時間を15分まで延ばす()
    {
        Finish(FetchStatus.Ok, 1);
        WaitForNext(1);
        foreach (var expected in new[] { 5, 5, 10, 15, 15 })
        {
            Finish(FetchStatus.Unavailable, 1);
            Assert.Equal(expected, WaitForNext(1));
        }
        Assert.Equal(2, _schedule.Pace(1));
    }

    [Fact]
    public void 更新ボタンを続けて押しても_待ち時間や間隔はほとんど延びない()
    {
        Finish(FetchStatus.Ok, 1);
        for (var i = 0; i < 10; i++)
        {
            _now = _now.AddSeconds(10);
            Finish(FetchStatus.Unavailable, 1);
        }
        Assert.Equal(5, WaitForNext(1));
        Assert.Equal(2, _schedule.Pace(1));
    }

    [Theory]
    [InlineData(3, 5)]
    [InlineData(5, 5)]
    [InlineData(30, 30)]
    public void 選んだ間隔より短くはならない(int interval, int expected)
    {
        Finish(FetchStatus.Ok, interval);
        _now = _now.AddMinutes(5);
        Finish(FetchStatus.Unavailable, interval);
        WaitForNext(interval);
        Finish(FetchStatus.Ok, interval);
        Assert.Equal(expected, WaitForNext(interval));
    }

    [Theory]
    [InlineData(FetchStatus.Unavailable)]
    [InlineData(FetchStatus.LoginRequired)]
    public void 起動直後から取れないときは_早めに再試行し_15分まで延ばす(FetchStatus status)
    {
        foreach (var expected in new[] { 1, 1, 2, 4, 8, 15, 15 })
        {
            Finish(status, 30);
            Assert.Equal(expected, WaitForNext(30));
        }
        Finish(FetchStatus.Ok, 1);
        Assert.Equal(1, WaitForNext(1));
    }

    [Fact]
    public void リセット時刻を過ぎたら_選んだ間隔を待たない()
    {
        Finish(FetchStatus.Ok, 30);
        Assert.Equal(1, WaitForNext(30, expired: true));
    }

    [Fact]
    public void 時計が戻されても止まらない()
    {
        Finish(FetchStatus.Ok, 5);
        Assert.True(_schedule.IsDue(5, false, _now.AddHours(-9)));
    }

    [Theory]
    [InlineData(1, 16, false)]
    [InlineData(1, 17, true)]
    [InlineData(30, 45, false)]
    [InlineData(30, 46, true)]
    public void 予定より15分以上遅れたら_古い値とみなす(int interval, int minutes, bool expected) =>
        Assert.Equal(expected, RefreshSchedule.IsLate(Start, interval, Start.AddMinutes(minutes)));
}
