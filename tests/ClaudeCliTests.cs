using System;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using ClaudeUsageMonitor;
using Xunit;
using Xunit.Abstractions;

/// <summary>実物の Claude Code が入っている環境でだけ動かす。</summary>
public sealed class ClaudeInstalledFactAttribute : FactAttribute
{
    public ClaudeInstalledFactAttribute()
    {
        if (ClaudeCli.Find(null) == null) Skip = "Claude Code がインストールされていません";
    }
}

public sealed class ClaudeCliTests : IDisposable
{
    private const string Answer =
        "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"usage-1\",\"response\":" +
        "{\"rate_limits_available\":true,\"rate_limits\":{\"five_hour\":{\"utilization\":37,\"resets_at\":null}}}}}";

    private readonly ITestOutputHelper _output;
    private readonly string _folder = Path.Combine(Path.GetTempPath(), "claude usage test " + Guid.NewGuid().ToString("N"));

    public ClaudeCliTests(ITestOutputHelper output)
    {
        _output = output;
        Directory.CreateDirectory(_folder);
    }

    public void Dispose()
    {
        try { Directory.Delete(_folder, recursive: true); }
        catch (IOException) { }
    }

    private string Fake(string script)
    {
        File.WriteAllText(Path.Combine(_folder, "answer.json"), Answer + "\r\n");
        var path = Path.Combine(_folder, "claude.cmd");
        File.WriteAllText(path, "@echo off\r\nset /p REQUEST=\r\n" + script + "\r\n");
        return path;
    }

    [Fact]
    public async Task 応答を読み取る()
    {
        var result = await ClaudeCli.FetchAsync(Fake("type \"%~dp0answer.json\""));
        Assert.Equal(FetchStatus.Ok, result.Status);
        Assert.Equal(37, result.Snapshot!.FiveHour!.Percent);
    }

    [Fact]
    public async Task 子プロセスが出力を握ったまま残っても待たされない()
    {
        var watch = Stopwatch.StartNew();
        var result = await ClaudeCli.FetchAsync(Fake("type \"%~dp0answer.json\"\r\nstart /b ping -n 30 127.0.0.1"));
        Assert.Equal(FetchStatus.Ok, result.Status);
        Assert.InRange(watch.Elapsed.TotalSeconds, 0, 20);
    }

    [Fact]
    public async Task 応答せずに終了したら理由を伝える()
    {
        var result = await ClaudeCli.FetchAsync(Fake("echo unknown option 1>&2\r\nexit /b 1"));
        Assert.Equal(FetchStatus.Failed, result.Status);
        Assert.Contains("unknown option", result.Message);
    }

    [Fact]
    public async Task 指定した場所になければ見つからないと伝える() =>
        Assert.Equal(FetchStatus.ClaudeNotFound, (await ClaudeCli.FetchAsync(Path.Combine(_folder, "none.exe"))).Status);

    [ClaudeInstalledFact]
    public async Task 実物のClaudeCodeに要求が通じる()
    {
        var result = await ClaudeCli.FetchAsync(null);
        _output.WriteLine($"{ClaudeCli.Find(null)} => {result.Status}: {result.Message}");
        // 結果はログインの有無や回線で変わる。Failed は引数や要求の形式が通じていないことを意味する
        Assert.True(result.Status is FetchStatus.Ok or FetchStatus.LoginRequired or FetchStatus.Unavailable, $"{result.Status}: {result.Message}");
        Assert.NotEqual(ClaudeCli.NoResponse, result.Message);
    }
}
