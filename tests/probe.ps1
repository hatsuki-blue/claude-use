# 調査用 (一時的): 素早いクリックで開いた詳細画面が、閉じる操作で閉じるかを記録する
param([string]$Exe)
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
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder s, int n);
'@
$work = Join-Path $env:TEMP 'probe'; New-Item -ItemType Directory -Force $work | Out-Null
$t = [DateTime]::UtcNow.AddHours(2).ToString('o')
[IO.File]::WriteAllText("$work\r.json", '{"type":"control_response","response":{"subtype":"success","request_id":"usage-1","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":30,"resets_at":"' + $t + '"},"seven_day":{"utilization":10,"resets_at":"' + $t + '"},"limits":[]}}}}' + "`r`n")
[IO.File]::WriteAllText("$work\claude.cmd", "@type `"%~dp0r.json`"`r`n"); $env:PATH = "$work;$env:PATH"
function Ms([int]$n) { Start-Sleep -Milliseconds $n }
function Move-To([int]$x, [int]$y) { [void][P.W]::SetCursorPos($x, $y); [P.W]::mouse_event(1, 0, 0, 0, [UIntPtr]::Zero) }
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
function Quick([int]$dx, [switch]$Keep) {
    "  素早いクリック ($dx px)$(if ($Keep) { '、離したあとも動き続ける' })"; Move-To $x $y; Ms 300; Down; foreach ($i in 1..3) { Move-To ($x + [int]($dx * $i / 3)) $y; Ms 10 }; Up
    if ($Keep) { foreach ($i in 1..25) { Move-To ($x + $dx - 8 * $i) ($y - 10 * $i); Ms 5 } }
    Ms 900; $script:popup = [P.W]::FindWindow([NullString]::Value, 'Claude 利用制限モニター'); Trace '1 秒後'
}
function Press([int]$hold, [int]$px, [int]$py, [string]$label) { "  $label ($hold ms 押す)"; Move-To $px $py; Ms 300; Down; Ms $hold; Trace '押している間'; Up; Ms 700; Trace '離したあと' }

"== A. 動かさないクリック → 表示をもう一度押す"; Restart; Trace '最初'; Quick 0; Press 600 $x $y '表示を押す'
"== B. 外で離すクリック → 表示をもう一度押す"; Restart; Quick (-60); Press 600 $x $y '表示を押す'
"== C. 外で離すクリック → 表示を短く押す"; Restart; Quick (-60); Press 80 $x $y '表示を押す'
"== D. 中で離すクリック → 表示をもう一度押す"; Restart; Quick (-30); Press 600 $x $y '表示を押す'
"== E. 外で離すクリック → 関係ない場所を押す"; Restart; Quick (-60); Press 80 300 300 '別の場所を押す'
"== F. 中で離し、動き続ける → 関係ない場所を押す"; Restart; foreach ($n in 1..3) { Quick (-30) -Keep; Press 80 300 300 '別の場所を押す' }
"== G. 遠くで離し、動き続ける → 関係ない場所を押す"; Restart; foreach ($n in 1..3) { Quick (-200) -Keep; Press 80 300 300 '別の場所を押す' }
"== H. 右クリックのメニューを開いて閉じる → クリック → 別の場所"; Restart; Move-To $x $y; Ms 300; [P.W]::mouse_event(8, 0, 0, 0, [UIntPtr]::Zero); Ms 60; [P.W]::mouse_event(16, 0, 0, 0, [UIntPtr]::Zero); Ms 700; Trace 'メニュー'; Press 80 300 300 '別の場所を押す'; Quick 0; Press 80 300 300 '別の場所を押す'
Get-Process ClaudeUsageMonitor -ErrorAction SilentlyContinue | Stop-Process -Force
exit 0
