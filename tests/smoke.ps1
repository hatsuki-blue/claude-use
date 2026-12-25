# 偽の claude.cmd を使ってアプリを実際に起動し、利用者の操作をひととおり確かめる。CI 用。
# 使い方: pwsh tests/smoke.ps1 <ClaudeUsageMonitor.exe> <スクリーンショットの出力先フォルダー>
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$OutDir)
$ErrorActionPreference = 'Stop'

$settings = "$env:LOCALAPPDATA\ClaudeUsageMonitor\settings.json"
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
function Get-AutoStart { (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).ClaudeUsageMonitor }
if ((Test-Path $settings) -or (Get-AutoStart)) { throw 'アプリを実際に使っている PC では、設定を上書きしてしまうため実行できません' }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type -Namespace Smoke -Name Win -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint process);
[DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
'@

$work = Join-Path ([IO.Path]::GetTempPath()) 'claude usage smoke'   # 空白入りのパスでも動くことを兼ねて確認
New-Item -ItemType Directory -Force $work, $OutDir | Out-Null
Remove-Item "$work\requests.txt" -ErrorAction SilentlyContinue

# 標準入力から要求を 1 行読んで記録してから応答する
[IO.File]::WriteAllText("$work\claude.cmd", @'
@echo off
setlocal EnableDelayedExpansion
set /p REQUEST=
>> "%~dp0requests.txt" echo(!REQUEST!
type "%~dp0response.json"
'@)

# -Refused は、サーバーに断られた Claude Code が手元の値を返すときの応答 (limits が抜ける)
function Set-Response([int]$percent, [switch]$Refused) {
    $five = [DateTime]::UtcNow.AddHours(2).AddMinutes(5).ToString('o')
    $seven = [DateTime]::UtcNow.AddDays(6).AddHours(3).ToString('o')
    $limits = '{"five_hour":{"utilization":' + $percent + ',"resets_at":"' + $five + '"},"seven_day":{"utilization":2,"resets_at":"' + $seven + '"}' + ($Refused ? '' : ',"limits":[]') + '}'
    [IO.File]::WriteAllText("$work\response.json",
        '{"type":"control_response","response":{"subtype":"success","request_id":"usage-1","response":{"rate_limits_available":true,"rate_limits":' + $limits + "}}}`r`n")
}

function Get-RequestCount { @(Get-Content "$work\requests.txt" -ErrorAction SilentlyContinue).Count }
function Get-Saved { Get-Content $settings -Raw | ConvertFrom-Json }
function Get-App { Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue | Where-Object Path -eq $Exe }

function Wait-Until([scriptblock]$condition, [int]$seconds, [string]$message) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while (-not (& $condition)) {
        if ((Get-Date) -gt $deadline) { throw $message }
        Start-Sleep -Milliseconds 300
    }
}

# 使用量の問い合わせが指定の回数になり、画面に反映されるまで待つ
function Wait-Request([int]$count) {
    Wait-Until { (Get-RequestCount) -ge $count } 20 '使用量を問い合わせていません'
    Start-Sleep 2
}

function Save-Screen([string]$name) {
    $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = [Drawing.Bitmap]::new($b.Width, $b.Height)
    [Drawing.Graphics]::FromImage($image).CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
    $image.Save("$OutDir\$name.png")
}

function Find-Window([string]$title) { [Smoke.Win]::FindWindow([NullString]::Value, $title) }

function Get-Rect([IntPtr]$hwnd, [string]$name) {
    if ($hwnd -eq [IntPtr]::Zero -or -not [Smoke.Win]::IsWindowVisible($hwnd)) { throw "$name が表示されていません" }
    $r = [Smoke.Win+Rect]::new()
    [void][Smoke.Win]::GetWindowRect($hwnd, [ref]$r)
    Write-Host "${name}: ($($r.Left), $($r.Top)) - ($($r.Right), $($r.Bottom))"
    $r
}

# 詳細画面が、タスクバーに重ならず、表示の真上にあること
function Assert-PopupAbove($widget) {
    $popup = Get-Rect (Find-Window 'Claude 利用制限モニター') 'ポップアップ'
    if ($popup.Bottom -gt $widget.Top -or $popup.Left -lt 0 -or $popup.Top -lt 0) { throw 'ポップアップの位置が違います' }
    $offset = ($popup.Left + $popup.Right - $widget.Left - $widget.Right) / 2
    if ([Math]::Abs($offset) -gt 1) { throw "ポップアップの中心が $offset px ずれています" }
}

# マウスの左ボタンを押し、動かして、離す。動かさなければクリックになる。
# 実際の操作に近づけるため、最後の移動のあとは待たずに離す。
# -Quick は、動かしながらの素早いクリック。離したあともマウスは動き続ける
function Invoke-Drag([int]$fromX, [int]$toX, [int]$y, [switch]$Quick) {
    $steps, $pause = if ($Quick) { 3, 10 } else { 10, 30 }
    [void][Smoke.Win]::SetCursorPos($fromX, $y)
    Start-Sleep -Milliseconds 300
    [Smoke.Win]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    if (-not $Quick) { Start-Sleep -Milliseconds 300 }
    foreach ($i in 1..$steps) {
        if ($i -gt 1) { Start-Sleep -Milliseconds $pause }
        [void][Smoke.Win]::SetCursorPos($fromX + ($toX - $fromX) * $i / $steps, $y)
    }
    [Smoke.Win]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    if ($Quick) {
        foreach ($i in 1..20) { [void][Smoke.Win]::SetCursorPos($toX - 10 * $i, $y - 10 * $i); Start-Sleep -Milliseconds 5 }
    }
    Start-Sleep 1
}

function Test-Popup { [Smoke.Win]::IsWindowVisible((Find-Window 'Claude 利用制限モニター')) }

function Find-Control($window, [string]$name) {
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name)
    $found = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
    if (-not $found) { throw "「$name」が見つかりません" }
    $found
}

# 名前を付けた文字の内容。表示されていなければ $null
function Get-Text($window, [string]$id) {
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
    $found = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
    if ($found -and -not $found.Current.IsOffscreen) { $found.Current.Name }
}

function Invoke-Button($window, [string]$name) {
    (Find-Control $window $name).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Start-Sleep 1
}

# タスクバーの表示の左端から $dx、縦の中央から $dy の位置の、画面上の色
function Get-Color([int]$dx, [int]$dy) {
    $r = Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット'
    $image = [Drawing.Bitmap]::new(1, 1)
    [Drawing.Graphics]::FromImage($image).CopyFromScreen($r.Left + $dx, [int](($r.Top + $r.Bottom) / 2) + $dy, 0, 0, $image.Size)
    $image.GetPixel(0, 0)
}

# その位置まで使用率の色 (緑・黄・赤) が届いているか。届いていない部分は灰色
function Test-Filled([string]$name, [int]$dx, [int]$dy) {
    $c = Get-Color $dx $dy
    $channels = [int[]]($c.R, $c.G, $c.B) | Measure-Object -Minimum -Maximum
    $filled = $channels.Maximum - $channels.Minimum -gt 60
    Write-Host "${name}: $(if ($filled) { '塗りあり' } else { '塗りなし' }) ($($c.R), $($c.G), $($c.B))"
    $filled
}

# 円の中央の点の色。オレンジなら新しい値、灰色ならしばらく取れていない値
function Assert-Dot([string]$expected) {
    $c = Get-Color 17 -2
    $actual = if ($c.R -gt 180 -and $c.B -lt 120) { 'オレンジ' } elseif ($c.R -eq $c.B) { '灰色' } else { '不明' }
    Write-Host "中央の点: $actual ($($c.R), $($c.G), $($c.B))"
    if ($actual -ne $expected) { throw "中央の点が$($expected)ではありません" }
}

function Send-Keys([byte[]]$keys) {
    foreach ($key in $keys) { [Smoke.Win]::keybd_event($key, 0, 0, [UIntPtr]::Zero) }
    [Array]::Reverse($keys)
    foreach ($key in $keys) { [Smoke.Win]::keybd_event($key, 0, 2, [UIntPtr]::Zero) }
}

function Get-ForegroundProcess {
    $id = [uint32]0
    [void][Smoke.Win]::GetWindowThreadProcessId([Smoke.Win]::GetForegroundWindow(), [ref]$id)
    (Get-Process -Id $id -ErrorAction SilentlyContinue).ProcessName
}

# キーで Windows の画面を開き、閉じるまでのあいだ、タスクバーの表示が一瞬も隠れないこと。
# ウィンドウとしては「表示中」のままタスクバーの下に隠れるので、画面上の色 (円の中央の点) で確かめる
function Assert-StaysVisible([string]$name, [byte[]]$keys, [string[]]$processes) {
    $r = Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット'
    $image = [Drawing.Bitmap]::new(1, 1)
    $graphics = [Drawing.Graphics]::FromImage($image)
    $opened = $false
    $line = ''
    Send-Keys $keys
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.ElapsedMilliseconds -lt 2000) {
        $graphics.CopyFromScreen($r.Left + 17, [int](($r.Top + $r.Bottom) / 2) - 2, 0, 0, $image.Size)
        $c = $image.GetPixel(0, 0)
        $line += if ($c.R -gt 180 -and $c.B -lt 120) { 'o' } else { '-' }
        if ((Get-ForegroundProcess) -in $processes) { $opened = $true }
        Start-Sleep -Milliseconds 40
    }
    Save-Screen $name
    Send-Keys 0x1B
    Start-Sleep 1
    Write-Host "${name}: $line (o は見えている)"
    if (-not $opened) { throw "$name が開きませんでした" }
    if ($line -match '-') { throw "$name を開くと、タスクバーの表示が隠れます" }
}

# もう一度起動すると、新しいプロセスは残らず、動いている方の画面が開く
function Open-Popup {
    $second = Start-Process $Exe -PassThru
    if (-not $second.WaitForExit(10000)) { throw '二重起動しました' }
    Start-Sleep 2
    [Windows.Automation.AutomationElement]::FromHandle((Find-Window 'Claude 利用制限モニター'))
}

function Switch-AutoStart($window) {
    Invoke-Button $window '設定'
    (Find-Control $window 'Windows の起動時に自動で開始する').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
    Start-Sleep 1
}

$env:PATH = "$work;$env:PATH"
try {
    Write-Host '== 起動すると使用量を取得して保存する'
    Set-Response 37
    Start-Process $Exe
    Wait-Until { Test-Path $settings } 30 '使用量が保存されませんでした'
    $firstFetch = Get-Date
    Start-Sleep 2
    $usage = (Get-Saved).LastUsage
    if ($usage.FiveHour.Percent -ne 37 -or $usage.SevenDay.Percent -ne 2) { throw "値が違います: $($usage | ConvertTo-Json)" }
    if ((Get-Content "$work\requests.txt" -TotalCount 1) -notmatch '^\{"type":"control_request"') { throw '要求が正しく渡っていません' }

    Write-Host '== タスクバーの中、通知領域のすぐ左に収まる'
    Save-Screen 'taskbar'
    $bar = [Smoke.Win]::FindWindow('Shell_TrayWnd', [NullString]::Value)
    $barRect = Get-Rect $bar 'タスクバー'
    $trayRect = Get-Rect ([Smoke.Win]::FindWindowEx($bar, [IntPtr]::Zero, 'TrayNotifyWnd', [NullString]::Value)) '通知領域'
    $widget = Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット'
    if ($widget.Top -ne $barRect.Top -or $widget.Bottom -ne $barRect.Bottom -or
        $widget.Right -gt $trayRect.Left -or $trayRect.Left - $widget.Right -gt 20) { throw 'ウィジェットの位置が違います' }
    Assert-Dot 'オレンジ'

    Write-Host '== 円は 7 日間 (2%)、下の線は 5 時間 (37%) の使用率を表す'
    if (Test-Filled '円の右端 (25%)' 26 -2) { throw '円が 7 日間の使用率ではありません' }
    if (-not (Test-Filled '下の線の左寄り (20%)' 26 18)) { throw '下の線が 5 時間の使用率ではありません' }

    Write-Host '== クイック設定やスタートを開いても、隠れない'
    Assert-StaysVisible 'クイック設定' 0x5B, 0x41 'ShellHost', 'ShellExperienceHost'
    Assert-StaysVisible 'スタート' 0x5B 'StartMenuExperienceHost', 'SearchHost'

    Write-Host '== クリックすると、詳細画面が表示の真上に開く'
    $x = ($widget.Left + $widget.Right) / 2
    $y = ($widget.Top + $widget.Bottom) / 2
    Invoke-Drag $x $x $y
    Save-Screen 'popup'
    Assert-PopupAbove $widget

    Write-Host '== もう一度クリックすると閉じる'
    Invoke-Drag $x $x $y
    if (Test-Popup) { throw '詳細画面が閉じません' }

    Write-Host '== マウスを動かしながら素早くクリックしても、位置は変わらずに詳細画面が開き、ほかの場所を押せば閉じる'
    Invoke-Drag $x ($x - 40) $y -Quick
    if ((Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット').Left -ne $widget.Left) { throw 'クリックで位置が変わりました' }
    Assert-PopupAbove $widget
    $empty = $barRect.Left + 100
    Invoke-Drag $empty $empty $y
    if (Test-Popup) { throw 'ほかの場所を押しても詳細画面が閉じません' }

    Write-Host '== 押したまま素早く枠の外へ出て離したら、何もしない'
    Invoke-Drag $x ($x - 200) $y -Quick
    if ((Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット').Left -ne $widget.Left) { throw 'クリックで位置が変わりました' }
    if (Test-Popup) { throw '枠の外で離したのに詳細画面が開きました' }

    Write-Host '== 押してすぐに動かしても、遅れずについてくる'
    [void][Smoke.Win]::SetCursorPos($x, $y)
    Start-Sleep -Milliseconds 300
    [Smoke.Win]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    [void][Smoke.Win]::SetCursorPos($x - 50, $y)
    Start-Sleep -Milliseconds 100
    $early = Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット'
    Start-Sleep -Milliseconds 200
    [Smoke.Win]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    if ($widget.Left - $early.Left -ne 50) { throw '押した直後の移動についてきません' }

    Write-Host '== ドラッグすると離した位置まで動き、詳細画面もその真上に開く'
    foreach ($i in 1..3) { Invoke-Drag ($x - 50 * $i) ($x - 50 * ($i + 1)) $y }
    $moved = Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット'
    if ($widget.Left - $moved.Left -ne 200) { throw 'ドラッグした分だけ動いていません' }
    $window = Open-Popup
    Save-Screen 'dragged'
    Assert-PopupAbove $moved

    Write-Host '== 自動起動をオンにできる'
    Switch-AutoStart $window
    $command = Get-AutoStart
    Write-Host "登録された内容: $command"
    if ($command -ne "`"$Exe`"") { throw '自動起動の登録が違います' }

    Write-Host '== 更新間隔を 1 分にすると、約 1 分後に新しい値になる'
    (Find-Control $window '1').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Start-Sleep 1
    Save-Screen 'settings'
    if ((Get-Saved).IntervalMinutes -ne 1) { throw '間隔が保存されていません' }
    Set-Response 41
    Wait-Until { (Get-RequestCount) -ge 2 } 80 '1 分たっても更新されませんでした'
    $gap = ((Get-Date) - $firstFetch).TotalSeconds
    Write-Host ('前回の取得から {0:0} 秒後に更新' -f $gap)
    # Claude Code は 60 秒以内だと手元の値を返すので、それより早く問い合わせていないこと
    if ($gap -lt 60) { throw '早すぎます' }
    Start-Sleep 2
    if ((Get-Saved).LastUsage.FiveHour.Percent -ne 41) { throw '新しい値が反映されていません' }

    Write-Host '== 更新ボタンを押して断られたら、理由を知らせて間隔を延ばす'
    Set-Response 41 -Refused
    $window = Open-Popup
    if (Get-Text $window 'NoticeText') { throw '取れているのに案内が出ています' }
    Invoke-Button $window '今すぐ更新'
    Wait-Request 3
    Save-Screen 'refused'
    Write-Host "案内: $(Get-Text $window 'NoticeText') / $(Get-Text $window 'PaceText')"
    if (-not (Get-Text $window 'NoticeText')) { throw '取れなかったことが分かりません' }
    if ((Get-Text $window 'PaceText') -notmatch '約 2 分') { throw '間隔が延びていません' }
    Assert-Dot 'オレンジ'

    Write-Host '== PC の再起動を想定: 終了したあと、登録されたコマンドで起動する'
    Get-App | Stop-Process -Force
    Wait-Until { -not (Get-App) } 10 '終了しませんでした'
    cmd /c "start `"`" $command"
    Wait-Until { (Get-App) -and [Smoke.Win]::IsWindowVisible((Find-Window 'Claude 使用量')) } 20 '自動起動のコマンドで起動しませんでした'
    Wait-Request 4
    if ((Get-Saved).IntervalMinutes -ne 1) { throw '設定が引き継がれていません' }
    if ((Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット').Left -ne $moved.Left) { throw 'ドラッグした位置が引き継がれていません' }

    Write-Host '== 起動時に断られても、手元の値が新しいうちは騒がない'
    Assert-Dot 'オレンジ'
    if (Get-Text (Open-Popup) 'NoticeText') { throw '値が新しいのに案内が出ています' }

    Write-Host '== しばらく取れていなければ、灰色にして知らせる。取れたら元に戻る'
    Get-App | Stop-Process -Force
    Wait-Until { -not (Get-App) } 10 '終了しませんでした'
    $old = [DateTimeOffset]::UtcNow.AddMinutes(-30).ToUnixTimeMilliseconds()
    [IO.File]::WriteAllText($settings, ((Get-Content $settings -Raw) -replace '(?<="FetchedAt":"\\/Date\()\d+', $old))
    Start-Process $Exe
    Wait-Request 5
    Assert-Dot '灰色'
    $window = Open-Popup
    Save-Screen 'late'
    if (-not (Get-Text $window 'NoticeText')) { throw '取れていないことが分かりません' }
    Set-Response 43
    Invoke-Button $window '今すぐ更新'
    Wait-Request 6
    Assert-Dot 'オレンジ'
    if (Get-Text $window 'NoticeText') { throw '取れたのに案内が残っています' }

    Write-Host '== 自動起動をオフに戻せる'
    Switch-AutoStart $window
    if (Get-AutoStart) { throw '自動起動の登録が残っています' }
    'OK'
}
finally {
    Get-App | Stop-Process -Force
    Remove-ItemProperty $runKey ClaudeUsageMonitor -ErrorAction SilentlyContinue
}
