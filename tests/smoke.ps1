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
# 標準入力の要求をそのまま記録してから応答する
[IO.File]::WriteAllText("$work\claude.cmd", "@echo off`r`nfindstr `"^`" > `"%~dp0request.txt`"`r`ntype `"%~dp0response.json`"`r`n")

function Save-Screen([string]$name) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = [Drawing.Bitmap]::new($b.Width, $b.Height)
    [Drawing.Graphics]::FromImage($image).CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
    $image.Save("$OutDir\$name.png")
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

    # 2 回目の起動は新しいプロセスを残さず、動いている方の画面を開く
    $second = Start-Process $Exe -PassThru
    if (-not $second.WaitForExit(10000)) { throw '二重起動しました' }
    Start-Sleep 3
    Save-Screen 'popup'
    if ($app.HasExited) { throw 'ポップアップ表示後にアプリが終了しました' }
    'OK'
}
finally {
    if (-not $app.HasExited) { $app.Kill() }
}
