# 偽の claude.cmd を使ってアプリを実際に起動し、取得結果が保存されるところまで確かめる。
# 使い方: pwsh tests/smoke.ps1 <ClaudeUsageMonitor.exe> <スクリーンショットの出力先フォルダー>
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$OutDir)
$ErrorActionPreference = 'Stop'

$work = Join-Path ([IO.Path]::GetTempPath()) "claude usage smoke"   # 空白入りのパスでも動くことを兼ねて確認
New-Item -ItemType Directory -Force $work, $OutDir | Out-Null
$five = [DateTime]::UtcNow.AddHours(2).AddMinutes(5).ToString('o')
$seven = [DateTime]::UtcNow.AddDays(6).AddHours(3).ToString('o')
$response = '{"type":"control_response","response":{"subtype":"success","request_id":"usage-1","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":37,"resets_at":"' + $five + '"},"seven_day":{"utilization":2,"resets_at":"' + $seven + '"}}}}}'
[IO.File]::WriteAllText("$work\response.json", "$response`r`n")
# 標準入力から要求を 1 行読んで記録してから応答する
[IO.File]::WriteAllText("$work\claude.cmd", @'
@echo off
setlocal EnableDelayedExpansion
set /p REQUEST=
> "%~dp0request.txt" echo(!REQUEST!
type "%~dp0response.json"
'@)

function Save-Screen([string]$name) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = [Drawing.Bitmap]::new($b.Width, $b.Height)
    [Drawing.Graphics]::FromImage($image).CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
    $image.Save("$OutDir\$name.png")
}

Add-Type -Namespace Smoke -Name Win -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
'@

function Get-Rect([IntPtr]$hwnd, [string]$name) {
    if ($hwnd -eq [IntPtr]::Zero -or -not [Smoke.Win]::IsWindowVisible($hwnd)) { throw "$name が表示されていません" }
    $r = [Smoke.Win+Rect]::new()
    [void][Smoke.Win]::GetWindowRect($hwnd, [ref]$r)
    Write-Host "${name}: ($($r.Left), $($r.Top)) - ($($r.Right), $($r.Bottom))"
    $r
}

$settings = "$env:LOCALAPPDATA\ClaudeUsageMonitor\settings.json"
$env:PATH = "$work;$env:PATH"
$app = Start-Process $Exe -PassThru
try {
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Test-Path $settings) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    if ($app.HasExited) { throw "アプリが終了しました (コード $($app.ExitCode))" }
    if (-not (Test-Path $settings)) { throw '使用量が保存されませんでした' }

    $saved = Get-Content $settings -Raw | ConvertFrom-Json
    if ($saved.LastUsage.FiveHour.Percent -ne 37 -or $saved.LastUsage.SevenDay.Percent -ne 2) { throw "値が違います: $(Get-Content $settings -Raw)" }
    if ((Get-Content "$work\request.txt" -Raw) -notmatch '^\{"type":"control_request"') { throw '要求が正しく渡っていません' }
    Start-Sleep 2
    Save-Screen 'taskbar'

    # タスクバーの中、通知領域のすぐ左に収まっているか
    $bar = [Smoke.Win]::FindWindow('Shell_TrayWnd', [NullString]::Value)
    $barRect = Get-Rect $bar 'タスクバー'
    $trayRect = Get-Rect ([Smoke.Win]::FindWindowEx($bar, [IntPtr]::Zero, 'TrayNotifyWnd', [NullString]::Value)) '通知領域'
    $widget = Get-Rect ([Smoke.Win]::FindWindow([NullString]::Value, 'Claude 使用量')) 'ウィジェット'
    if ($widget.Top -ne $barRect.Top -or $widget.Bottom -ne $barRect.Bottom -or
        $widget.Right -gt $trayRect.Left -or $trayRect.Left - $widget.Right -gt 20) { throw 'ウィジェットの位置が違います' }

    # 2 回目の起動は新しいプロセスを残さず、動いている方の画面を開く
    $second = Start-Process $Exe -PassThru
    if (-not $second.WaitForExit(10000)) { throw '二重起動しました' }
    Start-Sleep 3
    Save-Screen 'popup'
    $popup = Get-Rect ([Smoke.Win]::FindWindow([NullString]::Value, 'Claude 利用制限モニター')) 'ポップアップ'
    if ($popup.Bottom -gt $barRect.Top -or $popup.Left -lt 0 -or $popup.Top -lt 0) { throw 'ポップアップの位置が違います' }
    if ($app.HasExited) { throw 'ポップアップ表示後にアプリが終了しました' }
    'OK'
}
finally {
    if (-not $app.HasExited) { $app.Kill() }
}
