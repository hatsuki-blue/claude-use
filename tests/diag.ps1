# 一時的な調査用。原因が分かったら消す
param([Parameter(Mandatory)][string]$Exe)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Smoke -Name Win -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
[DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
[DllImport("user32.dll")] public static extern bool GetWindowBand(IntPtr h, out uint band);
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("shell32.dll")] public static extern int SHQueryUserNotificationState(out int state);
[DllImport("user32.dll")] public static extern IntPtr SetParent(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int cx, int cy, uint f);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
'@
$work = Join-Path ([IO.Path]::GetTempPath()) 'diag'
New-Item -ItemType Directory -Force $work | Out-Null
[IO.File]::WriteAllText("$work\claude.cmd", "@echo off`r`nset /p REQUEST=`r`ntype `"%~dp0response.json`"`r`n")
$five = [DateTime]::UtcNow.AddHours(2).ToString('o'); $seven = [DateTime]::UtcNow.AddDays(6).ToString('o')
[IO.File]::WriteAllText("$work\response.json", '{"type":"control_response","response":{"subtype":"success","request_id":"usage-1","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":37,"resets_at":"' + $five + '"},"seven_day":{"utilization":2,"resets_at":"' + $seven + '"},"limits":[]}}}}' + "`r`n")
$env:PATH = "$work;$env:PATH"

function Describe([IntPtr]$h) {
    if ($h -eq [IntPtr]::Zero) { return 'なし' }
    $s = [Text.StringBuilder]::new(256); [void][Smoke.Win]::GetClassName($h, $s, 256)
    $r = [Smoke.Win+Rect]::new(); [void][Smoke.Win]::GetWindowRect($h, [ref]$r)
    $id = [uint32]0; [void][Smoke.Win]::GetWindowThreadProcessId($h, [ref]$id)
    $band = [uint32]0; [void][Smoke.Win]::GetWindowBand($h, [ref]$band)
    "$s [$((Get-Process -Id $id -ErrorAction SilentlyContinue).ProcessName)] ($($r.Left),$($r.Top))-($($r.Right),$($r.Bottom)) band=$band ex=0x$([Smoke.Win]::GetWindowLong($h, -20).ToString('X'))"
}
function Is-Above([IntPtr]$other, [IntPtr]$h) {
    for ($i = 0; $i -lt 1000 -and $h -ne [IntPtr]::Zero; $i++) { $h = [Smoke.Win]::GetWindow($h, 3); if ($h -eq $other) { return $h -ne [IntPtr]::Zero } }
    $false
}
function Key([byte[]]$keys) {
    foreach ($k in $keys) { [Smoke.Win]::keybd_event($k, 0, 0, [UIntPtr]::Zero) }
    [Array]::Reverse($keys)
    foreach ($k in $keys) { [Smoke.Win]::keybd_event($k, 0, 2, [UIntPtr]::Zero) }
}
function Click([int]$x, [int]$y) {
    [void][Smoke.Win]::SetCursorPos($x, $y); Start-Sleep -Milliseconds 200
    [Smoke.Win]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [Smoke.Win]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}
$bar = [Smoke.Win]::FindWindow('Shell_TrayWnd', [NullString]::Value)
function State([string]$name) {
    $w = [Smoke.Win]::FindWindow([NullString]::Value, 'Claude 使用量')
    $q = 0; [void][Smoke.Win]::SHQueryUserNotificationState([ref]$q)
    # 円の中央の点が実際に画面に見えているか
    $r = [Smoke.Win+Rect]::new(); [void][Smoke.Win]::GetWindowRect($w, [ref]$r)
    $p = [Drawing.Bitmap]::new(1, 1)
    [Drawing.Graphics]::FromImage($p).CopyFromScreen($r.Left + 17, [int](($r.Top + $r.Bottom) / 2) - 2, 0, 0, $p.Size)
    $c = $p.GetPixel(0, 0)
    Write-Host "[$name] 前面: $(Describe ([Smoke.Win]::GetForegroundWindow()))"
    Write-Host "    表示=$([Smoke.Win]::IsWindowVisible($w)) 点の色=$($c.R),$($c.G),$($c.B) バーが手前=$(Is-Above $bar $w) QUNS=$q bar=$(Describe $bar)"
}
function Shot([string]$name) {
    $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = [Drawing.Bitmap]::new($b.Width, $b.Height)
    [Drawing.Graphics]::FromImage($image).CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
    $m = [IO.MemoryStream]::new(); $image.Save($m, [Drawing.Imaging.ImageFormat]::Jpeg)
    Write-Host "SHOT $name $([Convert]::ToBase64String($m.ToArray()))"
}

function Widget {
    $w = [Smoke.Win]::FindWindow([NullString]::Value, 'Claude 使用量')
    if ($w -eq [IntPtr]::Zero) { $w = [Smoke.Win]::FindWindowEx([Smoke.Win]::FindWindow('Shell_TrayWnd', [NullString]::Value), [IntPtr]::Zero, [NullString]::Value, 'Claude 使用量') }
    $w
}
# 開いてからの 1.6 秒間、実際に画面に見えていた割合
function Watch([string]$name) {
    $clock = [Diagnostics.Stopwatch]::StartNew(); $line = ''; $bands = @{}
    $w = Widget
    $r = [Smoke.Win+Rect]::new(); [void][Smoke.Win]::GetWindowRect($w, [ref]$r)
    $p = [Drawing.Bitmap]::new(1, 1); $g = [Drawing.Graphics]::FromImage($p)
    while ($clock.ElapsedMilliseconds -lt 1600) {
        $g.CopyFromScreen($r.Left + 17, [int](($r.Top + $r.Bottom) / 2) - 2, 0, 0, $p.Size)
        $c = $p.GetPixel(0, 0)
        $line += if ($c.R -gt 180 -and $c.B -lt 120) { 'o' } else { '-' }
        $b = [uint32]0; [void][Smoke.Win]::GetWindowBand($bar, [ref]$b); $v = [uint32]0; [void][Smoke.Win]::GetWindowBand($w, [ref]$v)
        $bands["$b/$v"] = 1
        Start-Sleep -Milliseconds 40
    }
    Write-Host "RESULT [$name] $line band(バー/表示)=$($bands.Keys -join ' ') 前面=$(Describe ([Smoke.Win]::GetForegroundWindow()))"
}
Start-Process $Exe
Start-Sleep 7
$W = 0x5B
$tr = [Smoke.Win+Rect]::new()
[void][Smoke.Win]::GetWindowRect([Smoke.Win]::FindWindowEx($bar, [IntPtr]::Zero, 'TrayNotifyWnd', [NullString]::Value), [ref]$tr)
$y = [int](($tr.Top + $tr.Bottom) / 2)

[void](Add-Type -Namespace Smoke -Name Msg -PassThru -MemberDefinition '[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);')
if ($env:DIAG_MODE -eq 'taskview') {
    foreach ($n in 1..3) {
        Key @($W, 0x09)
        $clock = [Diagnostics.Stopwatch]::StartNew(); $last = ''
        while ($clock.ElapsedMilliseconds -lt 3500) {
            $w = Widget; $r = [Smoke.Win+Rect]::new(); [void][Smoke.Win]::GetWindowRect($w, [ref]$r)
            $p = [Drawing.Bitmap]::new(1, 1); [Drawing.Graphics]::FromImage($p).CopyFromScreen($r.Left + 17, [int](($r.Top + $r.Bottom) / 2) - 2, 0, 0, $p.Size)
            $c = $p.GetPixel(0, 0)
            $now = "色=$($c.R),$($c.G),$($c.B) 表示=$([Smoke.Win]::IsWindowVisible($w)) 位置=$($r.Left),$($r.Top) 前面=$(Describe ([Smoke.Win]::GetForegroundWindow())) 表示の状態=$(Describe $w) バー=$(Describe $bar)"
            if ($now -ne $last) { Write-Host "RESULT $n $($clock.ElapsedMilliseconds)ms $now"; $last = $now }
            Start-Sleep -Milliseconds 30
        }
        Shot "taskview$n"
        Key @(0x1B); Start-Sleep 1
    }
}
else {
    $before = Widget
    Write-Host "RESULT 前: $before $(Describe $before)"
    # エクスプローラーを正常に終了させる (タスクバーのウィンドウは DestroyWindow で壊される)
    [void][Smoke.Msg]::PostMessage($bar, 0x5B4, [IntPtr]::Zero, [IntPtr]::Zero)
    foreach ($i in 1..4) { Start-Sleep 1; Write-Host "RESULT ${i}秒後: explorer=$(@(Get-Process explorer -ErrorAction SilentlyContinue).Count) アプリ=$(@(Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue).Count) 表示=$(Widget) $(Describe (Widget))" }
    Start-Process explorer
    Start-Sleep 6
    $bar = [Smoke.Win]::FindWindow('Shell_TrayWnd', [NullString]::Value)
    Write-Host "RESULT 後: $(Widget) $(Describe (Widget)) バー=$(Describe $bar)"
    Watch '正常終了のあと'
    Key @($W); Watch 'スタート'; Key @(0x1B)
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddMinutes(-3) } -ErrorAction SilentlyContinue | Where-Object Message -match 'ClaudeUsage' | ForEach-Object { Write-Host "RESULT イベント: $($_.Message)" }
}
Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue | Stop-Process -Force
exit 0
