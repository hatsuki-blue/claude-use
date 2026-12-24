# 調査用 (一時的): 利用者が動かしたつもりがないのに、表示の位置が変わることがあるかを調べる
param([string]$Exe)
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type -Namespace P -Name W -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
'@
$settings = "$env:LOCALAPPDATA\ClaudeUsageMonitor\settings.json"
$work = Join-Path $env:TEMP 'probe'; New-Item -ItemType Directory -Force $work | Out-Null
$t = [DateTime]::UtcNow.AddHours(2).ToString('o')
[IO.File]::WriteAllText("$work\r.json", '{"type":"control_response","response":{"subtype":"success","request_id":"usage-1","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":30,"resets_at":"' + $t + '"},"seven_day":{"utilization":10,"resets_at":"' + $t + '"},"limits":[]}}}}' + "`r`n")
[IO.File]::WriteAllText("$work\claude.cmd", "@type `"%~dp0r.json`"`r`n")
$env:PATH = "$work;$env:PATH"

function Rect([string]$title) { $h = [P.W]::FindWindow([NullString]::Value, $title); $r = [P.W+Rect]::new(); [void][P.W]::GetWindowRect($h, [ref]$r); $r }
function W { (Rect 'Claude 使用量') }
function Popup { $h = [P.W]::FindWindow([NullString]::Value, 'Claude 利用制限モニター'); [P.W]::IsWindowVisible($h) }
function Offset { if (Test-Path $settings) { (Get-Content $settings -Raw | ConvertFrom-Json).WidgetOffset } }
function Move-To([int]$x, [int]$y) { [void][P.W]::SetCursorPos($x, $y); [P.W]::mouse_event(1, 0, 0, 0, [UIntPtr]::Zero) }
function Down { [P.W]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero) }
function Up { [P.W]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero) }
function Ms([int]$n) { Start-Sleep -Milliseconds $n }
function Report([string]$label) { $r = W; "  $label : 左端=$($r.Left) (最初から $($r.Left - $script:first.Left)) 詳細画面=$(Popup) 保存値=$(Offset)" }
function Restart {
    Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue | Stop-Process -Force; Ms 500
    Remove-Item $settings -ErrorAction SilentlyContinue; Move-To 500 300; Start-Process $Exe; Start-Sleep 5; $script:first = W
    $script:x = [int](($first.Left + $first.Right) / 2); $script:y = [int](($first.Top + $first.Bottom) / 2)
}

"== A. 押したまま枠の外 (上) へ一気に出て離し、そのあと押さずに上を通る"
Restart; Report '最初'
Move-To $x $y; Ms 200; Down; Ms 60; Move-To ($x - 40) ($y - 300); Ms 200; Report '外へ出たとき (押したまま)'
Up; Ms 500; Report '外で離したあと'
foreach ($i in 0..8) { Move-To ($first.Right - 10 - 12 * $i) $y; Ms 40 }; Ms 300; Report '押さずに右から左へ通ったあと'
Move-To 500 300; Ms 700; Report 'マウスを遠ざけたあと'

"== B. 左へ一気に出て離す"
Restart; Move-To $x $y; Ms 200; Down; Ms 60; Move-To ($x - 250) $y; Ms 200; Report '外へ出たとき (押したまま)'; Up; Ms 500; Report '離したあと'

"== C. 動かしながら素早くクリックする (80 ミリ秒で 60 px)"
Restart; Move-To ($x + 30) $y; Ms 200; Down; foreach ($i in 1..4) { Move-To ($x + 30 - 15 * $i) $y; Ms 20 }; Up; Ms 800; Report 'クリックのあと'

"== D. ふつうのクリック"
Restart; Move-To $x $y; Ms 200; Down; Ms 80; Up; Ms 800; Report 'クリックのあと'
Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue | Stop-Process -Force

"== E. 別々のアプリのウィンドウを 25 個開く"
Add-Type -ReferencedAssemblies System.Runtime.InteropServices -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class AppId {
  [StructLayout(LayoutKind.Sequential, Pack = 4)] struct Key { public Guid F; public uint P; }
  [StructLayout(LayoutKind.Sequential)] struct Var { public ushort T; public ushort A, B, C; public IntPtr V; public IntPtr W; }
  [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IStore { void GetCount(out uint c); void GetAt(uint i, out Key k); void GetValue(ref Key k, out Var v); void SetValue(ref Key k, ref Var v); void Commit(); }
  [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr h, ref Guid g, out IStore s);
  public static void Set(IntPtr h, string id) { var g = typeof(IStore).GUID; IStore s; Marshal.ThrowExceptionForHR(SHGetPropertyStoreForWindow(h, ref g, out s));
    var k = new Key { F = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), P = 5 }; var v = new Var { T = 31, V = Marshal.StringToCoTaskMemUni(id) }; s.SetValue(ref k, ref v); s.Commit(); }
}
'@
$A = [Windows.Automation.AutomationElement]
function Tray([string]$label) {
    $bar = [P.W]::FindWindow('Shell_TrayWnd', [NullString]::Value); $r = [P.W+Rect]::new()
    [void][P.W]::GetWindowRect([P.W]::FindWindowEx($bar, [IntPtr]::Zero, 'TrayNotifyWnd', [NullString]::Value), [ref]$r)
    $all = @($A::FromHandle($bar).FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition)) | ForEach-Object { $_.Current }
    $seen = $all | Where-Object { $_.ClassName -like 'SystemTray.*' -and -not $_.IsOffscreen }
    "  $label : TrayNotifyWnd.Left=$($r.Left) 見えている左端=$(($seen | ForEach-Object { $_.BoundingRectangle.Left } | Measure-Object -Minimum).Minimum) アプリのボタン=$(@($all | Where-Object ClassName -like '*TaskListButton*').Count)"
}
Tray '前'
$forms = 1..25 | ForEach-Object { $f = [Windows.Forms.Form]::new(); $f.Text = "app $_"; $f.Width = 200; $f.Height = 100; [AppId]::Set($f.Handle, "probe.app$_"); $f.Show(); $f }
foreach ($i in 1..40) { [Windows.Forms.Application]::DoEvents(); Ms 100 }; Tray '25 個開いたあと'
$forms | ForEach-Object { $_.Close() }; foreach ($i in 1..30) { [Windows.Forms.Application]::DoEvents(); Ms 100 }; Tray '閉じたあと'
exit 0
