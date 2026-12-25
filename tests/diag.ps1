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
Start-Process $Exe
Start-Sleep 8
State '起動直後'
Shot 'start'
$W = 0x5B
$t = [Smoke.Win+Rect]::new()
[void][Smoke.Win]::GetWindowRect([Smoke.Win]::FindWindowEx($bar, [IntPtr]::Zero, 'TrayNotifyWnd', [NullString]::Value), [ref]$t)
Write-Host "tray: $($t.Left)-$($t.Right)"
$y = [int](($t.Top + $t.Bottom) / 2)
$cases = [ordered]@{
    'クイック設定 Win+A' = { Key @($W, 0x41) }
    '通知センター Win+N' = { Key @($W, 0x4E) }
    'スタート Win'       = { Key @($W) }
    '検索 Win+S'         = { Key @($W, 0x53) }
    'ウィジェット Win+W' = { Key @($W, 0x57) }
    'タスクビュー Win+Tab' = { Key @($W, 0x09) }
    '絵文字 Win+.'       = { Key @($W, 0xBE) }
    'キャスト Win+K'     = { Key @($W, 0x4B) }
    'Win+X'              = { Key @($W, 0x58) }
    '^ の位置をクリック' = { Click ($t.Left + 16) $y }
    'ネットワークの位置をクリック' = { Click ($t.Right - 120) $y }
    '時計をクリック'     = { Click ($t.Right - 50) $y }
}
foreach ($name in $cases.Keys) {
    & $cases[$name]
    foreach ($ms in 300, 1200, 1500) { Start-Sleep -Milliseconds $ms; State $name }
    if ($name -match 'クイック|ネットワーク|通知|^\^|時計') { Shot ($name -replace ' ', '_') }
    Key @(0x1B); Start-Sleep -Milliseconds 800; Key @(0x1B); Start-Sleep 1
}
State '最後'
Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue | Stop-Process -Force
