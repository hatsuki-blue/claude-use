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
        WaitForNext(1);
        Finish(FetchStatus.Unavailable, 1);
        Assert.Equal(5, WaitForNext(1));

        // 続けて断られても、待ち時間は変わらない (更新ボタンを何度か押しても、間隔は 1 段しか延びない)
        Finish(FetchStatus.Unavailable, 1);
        Assert.Equal(5, WaitForNext(1));
        Assert.Equal(2, _schedule.Pace(1));

        Finish(FetchStatus.Ok, 1);
        Assert.Equal(2, WaitForNext(1));

        // もう一度断られたら、さらに 1 段延ばす
        Finish(FetchStatus.Unavailable, 1);
        WaitForNext(1);
        Finish(FetchStatus.Ok, 1);
        Assert.Equal(3, WaitForNext(1));

        // 1 時間断られなければ 1 段ずつ戻る
        foreach (var expected in new[] { 2, 1, 1 })
        {
            _now = _now.AddHours(1);
            Finish(FetchStatus.Ok, 1);
            Assert.Equal(expected, WaitForNext(1));
        }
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

    [Fact]
    public void 起動直後などで通信できないときは_早めに再試行する()
    {
        foreach (var expected in new[] { 1, 2, 4, 5, 5 })
        {
            Finish(FetchStatus.Unavailable, 30);
            Assert.Equal(expected, WaitForNext(30));
        }
        Finish(FetchStatus.Ok, 1);
        Assert.Equal(1, WaitForNext(1));
    }

    [Fact]
    public void ログインなどの操作を待つあいだは_間隔を30分まで延ばす()
    {
        foreach (var expected in new[] { 1, 2, 4, 8, 16, 30, 30 })
        {
            Finish(FetchStatus.LoginRequired, 1);
            Assert.Equal(expected, WaitForNext(1));
        }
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
    [InlineData(1, 11, false)]
    [InlineData(1, 12, true)]
    [InlineData(30, 40, false)]
    [InlineData(30, 41, true)]
    public void 予定より10分以上遅れたら_古い値とみなす(int interval, int minutes, bool expected) =>
        Assert.Equal(expected, RefreshSchedule.IsLate(Start, interval, Start.AddMinutes(minutes)));
}
