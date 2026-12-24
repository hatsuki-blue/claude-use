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
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[StructLayout(LayoutKind.Sequential)] public struct Pt { public int X, Y; }
[StructLayout(LayoutKind.Sequential)] public struct Gui { public int Size, Flags; public IntPtr Active, Focus, Capture, Menu, MoveSize, Caret; public Rect CaretRect; }
[DllImport("user32.dll")] public static extern bool GetCursorPos(out Pt p);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Pt p);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
[DllImport("user32.dll")] public static extern bool GetGUIThreadInfo(uint thread, ref Gui info);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern short GetAsyncKeyState(int key);
public static string Name(IntPtr h) { if (h == IntPtr.Zero) return "-"; var t = new System.Text.StringBuilder(80); var c = new System.Text.StringBuilder(80); GetWindowText(h, t, 80); GetClassName(h, c, 80); var s = c.ToString(); return t + "/" + (s.Length > 24 ? s.Substring(0, 24) : s); }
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

function Set-Response([int]$percent) {
    $five = [DateTime]::UtcNow.AddHours(2).AddMinutes(5).ToString('o')
    $seven = [DateTime]::UtcNow.AddDays(6).AddHours(3).ToString('o')
    $limits = '{"five_hour":{"utilization":' + $percent + ',"resets_at":"' + $five + '"},"seven_day":{"utilization":2,"resets_at":"' + $seven + '"},"limits":[]}'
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

# マウスの左ボタンを押し、動かして、離す。動かさなければクリックになる
function Invoke-Drag([int]$fromX, [int]$toX, [int]$y) {
    [void][Smoke.Win]::SetCursorPos($fromX, $y)
    Start-Sleep -Milliseconds 300
    [Smoke.Win]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 300
    foreach ($i in 1..10) {
        [void][Smoke.Win]::SetCursorPos($fromX + ($toX - $fromX) * $i / 10, $y)
        Start-Sleep -Milliseconds 30
    }
    [Smoke.Win]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep 1
}

function Find-Control($window, [string]$name) {
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name)
    $found = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
    if (-not $found) { throw "「$name」が見つかりません" }
    $found
}

# もう一度起動すると、新しいプロセスは残らず、動いている方の画面が開く
function Open-Popup {
    $second = Start-Process $Exe -PassThru
    if (-not $second.WaitForExit(10000)) { throw '二重起動しました' }
    Start-Sleep 2
    [Windows.Automation.AutomationElement]::FromHandle((Find-Window 'Claude 利用制限モニター'))
}

function Switch-AutoStart($window) {
    (Find-Control $window '設定').GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Start-Sleep 1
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

    # 調査用: ドラッグ中のマウスの行き先
    function Show-State([string]$label) {
        $w = Find-Window 'Claude 使用量'; $p = [Smoke.Win+Pt]::new(); [void][Smoke.Win]::GetCursorPos([ref]$p)
        $g = [Smoke.Win+Gui]::new(); $g.Size = [Runtime.InteropServices.Marshal]::SizeOf($g)
        [void][Smoke.Win]::GetGUIThreadInfo([Smoke.Win]::GetWindowThreadProcessId($w, [IntPtr]::Zero), [ref]$g)
        $r = [Smoke.Win+Rect]::new(); [void][Smoke.Win]::GetWindowRect($w, [ref]$r)
        Write-Host ("TRACE {0,-10} x={1} left={2} under=[{3}] fg=[{4}] active=[{5}] capture=[{6}] popup={7} btn={8}" -f $label, $p.X, $r.Left,
            [Smoke.Win]::Name([Smoke.Win]::WindowFromPoint($p)), [Smoke.Win]::Name([Smoke.Win]::GetForegroundWindow()), [Smoke.Win]::Name($g.Active), [Smoke.Win]::Name($g.Capture),
            [Smoke.Win]::IsWindowVisible((Find-Window 'Claude 利用制限モニター')), ([Smoke.Win]::GetAsyncKeyState(1) -band 0x8000))
    }
    function Trace-Drag([string]$title, [int]$dx, [bool]$real) {
        Write-Host "TRACE --- $title (dx=$dx real=$real)"
        $r = [Smoke.Win+Rect]::new(); [void][Smoke.Win]::GetWindowRect((Find-Window 'Claude 使用量'), [ref]$r)
        $x0 = [int](($r.Left + $r.Right) / 2); $yy = [int](($r.Top + $r.Bottom) / 2); $sw = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        function Move-To([int]$tx) {
            if ($real) { [Smoke.Win]::mouse_event(0x8001, [int][Math]::Ceiling($tx * 65536 / $sw.Width), [int][Math]::Ceiling($yy * 65536 / $sw.Height), 0, [UIntPtr]::Zero) }
            else { [void][Smoke.Win]::SetCursorPos($tx, $yy) }
        }
        Move-To $x0; Start-Sleep -Milliseconds 300; Show-State 'before'
        [Smoke.Win]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 300; Show-State 'pressed'
        if ($dx) { foreach ($i in 1..4) { Move-To ($x0 + $dx * $i / 4); Start-Sleep -Milliseconds 60; Show-State "move$i" } }
        [Smoke.Win]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 1000; Show-State 'released'
        Write-Host "TRACE offset=$((Get-Saved).WidgetOffset)"
    }
    Trace-Drag '閉じた状態・SetCursorPos' -60 $false
    Trace-Drag '閉じた状態・実入力' -60 $true
    Trace-Drag 'クリックで開く' 0 $true
    Trace-Drag '開いた状態・SetCursorPos' -60 $false
    Trace-Drag '開いた状態・実入力' -60 $true
    Trace-Drag 'クリック' 0 $true
    Trace-Drag 'クリック' 0 $true
    throw '調査はここまで'

    Write-Host '== クリックすると、詳細画面が表示の真上に開く'
    $x = ($widget.Left + $widget.Right) / 2
    $y = ($widget.Top + $widget.Bottom) / 2
    Invoke-Drag $x $x $y
    Save-Screen 'popup'
    Assert-PopupAbove $widget

    Write-Host '== ドラッグすると、詳細画面も一緒に動く'
    Invoke-Drag $x ($x - 200) $y
    Save-Screen 'dragged'
    $moved = Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット'
    if ([Math]::Abs($widget.Left - $moved.Left - 200) -gt 3) { throw 'ドラッグした分だけ動いていません' }
    Assert-PopupAbove $moved

    Write-Host '== もう一度クリックすると閉じる'
    Invoke-Drag ($x - 200) ($x - 200) $y
    if ([Smoke.Win]::IsWindowVisible((Find-Window 'Claude 利用制限モニター'))) { throw '詳細画面が閉じません' }

    Write-Host '== 自動起動をオンにできる'
    $window = Open-Popup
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

    Write-Host '== PC の再起動を想定: 終了したあと、登録されたコマンドで起動する'
    Get-App | Stop-Process -Force
    Wait-Until { -not (Get-App) } 10 '終了しませんでした'
    cmd /c "start `"`" $command"
    Wait-Until { (Get-App) -and [Smoke.Win]::IsWindowVisible((Find-Window 'Claude 使用量')) } 20 '自動起動のコマンドで起動しませんでした'
    Wait-Until { (Get-RequestCount) -ge 3 } 20 '起動後に使用量を取得していません'
    if ((Get-Saved).IntervalMinutes -ne 1) { throw '設定が引き継がれていません' }
    if ((Get-Rect (Find-Window 'Claude 使用量') 'ウィジェット').Left -ne $moved.Left) { throw 'ドラッグした位置が引き継がれていません' }

    Write-Host '== 自動起動をオフに戻せる'
    Switch-AutoStart (Open-Popup)
    if (Get-AutoStart) { throw '自動起動の登録が残っています' }
    'OK'
}
finally {
    Get-App | Stop-Process -Force
    Remove-ItemProperty $runKey ClaudeUsageMonitor -ErrorAction SilentlyContinue
}
