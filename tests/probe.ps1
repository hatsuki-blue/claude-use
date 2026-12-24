# 調査用 (一時的): ドラッグで行き過ぎる量を、直す前と直した後で比べる
param([string]$Old, [string]$New)
$ErrorActionPreference = 'Continue'
Add-Type -Namespace P -Name W -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
[StructLayout(LayoutKind.Sequential)] public struct Gui { public int Size, Flags; public IntPtr Active, Focus, Capture, Menu, Move, Caret; public Rect R; }
[StructLayout(LayoutKind.Sequential)] public struct Pt { public int X, Y; }
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
[DllImport("user32.dll")] public static extern bool GetGUIThreadInfo(uint tid, ref Gui info);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
[DllImport("ntdll.dll")] public static extern int NtSuspendProcess(IntPtr process);
[DllImport("ntdll.dll")] public static extern int NtResumeProcess(IntPtr process);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder s, int n);
'@
$work = Join-Path $env:TEMP 'probe'; New-Item -ItemType Directory -Force $work | Out-Null
$t = [DateTime]::UtcNow.AddHours(2).ToString('o')
[IO.File]::WriteAllText("$work\r.json", '{"type":"control_response","response":{"subtype":"success","request_id":"usage-1","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":30,"resets_at":"' + $t + '"},"seven_day":{"utilization":10,"resets_at":"' + $t + '"},"limits":[]}}}}' + "`r`n")
[IO.File]::WriteAllText("$work\claude.cmd", "@type `"%~dp0r.json`"`r`n"); $env:PATH = "$work;$env:PATH"
function Ms([int]$n) { Start-Sleep -Milliseconds $n }
function Move-To([int]$x, [int]$y) { [void][P.W]::SetCursorPos($x, $y) }
function Down { [P.W]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero) }
function Up { [P.W]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero) }
function Name([IntPtr]$h) { if ($h -eq [IntPtr]::Zero) { return '-' }; if ($h -eq $script:widget) { return '表示' }; if ($h -eq $script:popup) { return '詳細' }; $s = [Text.StringBuilder]::new(100); [void][P.W]::GetClassName($h, $s, 100); "$s" }
function Trace([string]$label) {
    $id = 0; $g = [P.W+Gui]::new(); $g.Size = [Runtime.InteropServices.Marshal]::SizeOf($g)
    [void][P.W]::GetGUIThreadInfo([P.W]::GetWindowThreadProcessId($script:widget, [ref]$id), [ref]$g)
    $r = [P.W+Rect]::new(); [void][P.W]::GetWindowRect($script:widget, [ref]$r)
    "    {0,-14} 前面={1,-28} active={2,-4} capture={3,-4} 詳細画面={4} 左端={5}" -f $label, (Name ([P.W]::GetForegroundWindow())), (Name $g.Active), (Name $g.Capture), [P.W]::IsWindowVisible($script:popup), $r.Left
}
function Restart {
    Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue | Stop-Process -Force; Ms 500
    Remove-Item "$env:LOCALAPPDATA\ClaudeUsageMonitor\settings.json" -ErrorAction SilentlyContinue; Move-To 300 300; Start-Process $Exe; Start-Sleep 4
    $script:widget = [P.W]::FindWindow([NullString]::Value, 'Claude 使用量'); $script:popup = [P.W]::FindWindow([NullString]::Value, 'Claude 利用制限モニター')
    $r = [P.W+Rect]::new(); [void][P.W]::GetWindowRect($script:widget, [ref]$r); $script:x = [int](($r.Left + $r.Right) / 2); $script:y = [int](($r.Top + $r.Bottom) / 2)
}
function Left { $r = [P.W+Rect]::new(); [void][P.W]::GetWindowRect($script:widget, [ref]$r); $r.Left }
# 押したまま dx だけ動かして離し、余分に動いた量を返す
function Drag([int]$dx, [string]$mode) {
    $from = Left; $x = $from + 56; Move-To $x $y; Ms 120; Down; Ms 330
    $n = if ($mode -eq '通常') { 10 } else { 5 }
    foreach ($i in 1..$n) {
        if ($mode -eq '停止' -and $i -eq 4) { [void][P.W]::NtSuspendProcess($script:app.Handle) }
        Move-To ($x + [int]($dx * $i / $n)) $y
        if ($mode -eq '通常') { Ms 30 } elseif ($i -lt $n -or $mode -eq '停止') { Ms 20 }
    }
    Up; if ($mode -eq '停止') { Ms 20; [void][P.W]::NtResumeProcess($script:app.Handle) }
    Ms 250; $p = [P.W]::FindWindow([NullString]::Value, 'Claude 利用制限モニター')
    "$(((Left) - $from - $dx) * [Math]::Sign($dx))$(if ($p -ne [IntPtr]::Zero -and [P.W]::IsWindowVisible($p)) { '(詳細画面が開いた)' })"
}
foreach ($v in @('直す前', $Old), @('直した後', $New)) {
    $Exe = $v[1]; Restart; $script:app = Get-Process ClaudeUsageMonitor; [void](Drag (-200) '通常')
    foreach ($mode in 'すぐ離す', '停止', '通常') {
        "== $($v[0]) / ${mode}: 行き過ぎ (px) = " + ((1..10 | ForEach-Object { Drag $(if ($_ % 2) { -100 } else { 100 }) $mode }) -join ', ')
    }
}
Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue | Stop-Process -Force
exit 0
