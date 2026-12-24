# 調査用 (一時的): 通知領域のウィンドウの範囲と、実際に見えている部品の範囲がずれることがあるかを調べる
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Namespace P -Name W -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder s, int n);
'@
$v = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
"OS: $($v.ProductName) $($v.DisplayVersion) $($v.CurrentBuild).$($v.UBR)"

function Show-Children([IntPtr]$parent, [string]$indent) {
    $h = [IntPtr]::Zero
    while (($h = [P.W]::FindWindowEx($parent, $h, [NullString]::Value, [NullString]::Value)) -ne [IntPtr]::Zero) {
        $r = [P.W+Rect]::new(); [void][P.W]::GetWindowRect($h, [ref]$r)
        $s = [Text.StringBuilder]::new(200); [void][P.W]::GetClassName($h, $s, 200)
        "$indent$s ($($r.Left),$($r.Top))-($($r.Right),$($r.Bottom)) 表示=$([P.W]::IsWindowVisible($h))"
        if ($indent.Length -lt 8) { Show-Children $h "$indent  " }
    }
}

$A = [Windows.Automation.AutomationElement]
function Measure-Tray([string]$label, [switch]$Full) {
    $bar = [P.W]::FindWindow('Shell_TrayWnd', [NullString]::Value)
    $tray = [P.W]::FindWindowEx($bar, [IntPtr]::Zero, 'TrayNotifyWnd', [NullString]::Value)
    $r = [P.W+Rect]::new(); [void][P.W]::GetWindowRect($tray, [ref]$r)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $cache = [Windows.Automation.CacheRequest]::new()
    foreach ($p in $A::ClassNameProperty, $A::AutomationIdProperty, $A::NameProperty, $A::BoundingRectangleProperty, $A::IsOffscreenProperty) { $cache.Add($p) }
    $on = $cache.Activate()
    try { $all = @($A::FromHandle($bar).FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition)) } finally { $on.Dispose() }
    $ms = $watch.ElapsedMilliseconds
    $items = $all | ForEach-Object { $c = $_.Cached; [pscustomobject]@{ Class = $c.ClassName; Id = $c.AutomationId; Name = ($c.Name -replace '\s+', ' '); L = $c.BoundingRectangle.Left; R = $c.BoundingRectangle.Right; Off = $c.IsOffscreen } }
    $seen = @($items | Where-Object { $_.Class -like 'SystemTray.*' -and -not $_.Off -and $_.R -gt $_.L })
    $left = ($seen | Measure-Object L -Minimum).Minimum
    "[$label] TrayNotifyWnd.Left=$($r.Left) Right=$($r.Right) / 見えている左端=$left / 差=$($left - $r.Left) / 部品=$($all.Count) 個 $ms ms"
    if ($Full) { $items | ForEach-Object { "    $($_.Class) | $($_.Id) | $($_.Name) | $($_.L)-$($_.R) | 画面外=$($_.Off)" } }
}

"== タスクバーの中のウィンドウ"; Show-Children ([P.W]::FindWindow('Shell_TrayWnd', [NullString]::Value)) '  '
Measure-Tray '最初' -Full

# 通知領域のアイコンを 5 個出すプロセス。stop ファイルができたら片付けて終わる
$dir = Join-Path $env:TEMP 'probe'; New-Item -ItemType Directory -Force $dir | Out-Null
[IO.File]::WriteAllText("$dir\icons.ps1", @'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$icons = 1..5 | ForEach-Object { $n = [Windows.Forms.NotifyIcon]::new(); $n.Icon = [Drawing.SystemIcons]::Information; $n.Text = "probe $_"; $n.Visible = $true; $n }
$end = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $end -and -not (Test-Path "$PSScriptRoot\stop")) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
$icons | ForEach-Object { $_.Visible = $false; $_.Dispose() }
'@)
$icons = Start-Process pwsh -ArgumentList '-NoProfile', '-File', "$dir\icons.ps1" -PassThru -WindowStyle Hidden
Start-Sleep 5
Measure-Tray 'アイコン 5 個 (隠れた状態)'
$keys = @(Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction SilentlyContinue | Where-Object { (Get-ItemProperty $_.PSPath).ExecutablePath -like '*pwsh*' })
"登録されたアイコン: $($keys.Count)"
$keys | ForEach-Object { Set-ItemProperty $_.PSPath IsPromoted 1 -Type DWord }
foreach ($s in 1, 3) { Start-Sleep $s; Measure-Tray "アイコン 5 個 (常に表示) +$s 秒" }
Measure-Tray 'アイコン 5 個 (常に表示)' -Full
New-Item "$dir\stop" | Out-Null; $icons.WaitForExit(5000) | Out-Null
foreach ($s in 1, 3) { Start-Sleep $s; Measure-Tray "アイコンを片付けたあと +$s 秒" }

Remove-Item "$dir\stop"; $icons = Start-Process pwsh -ArgumentList '-NoProfile', '-File', "$dir\icons.ps1" -PassThru -WindowStyle Hidden
Start-Sleep 5; Measure-Tray 'もう一度 5 個'
$icons | Stop-Process -Force
foreach ($s in 1, 4) { Start-Sleep $s; Measure-Tray "強制終了したあと +$s 秒" }

# 別々のアプリに見えるように名前を変えて、たくさん開く
$apps = 1..25 | ForEach-Object { Copy-Item "$env:WINDIR\System32\charmap.exe" "$dir\app$_.exe"; Start-Process "$dir\app$_.exe" -PassThru }
foreach ($s in 5, 5) { Start-Sleep $s; Measure-Tray "アプリを 25 個開いたあと +$s 秒" }
Measure-Tray 'アプリ 25 個' -Full
$apps | Stop-Process -Force -ErrorAction SilentlyContinue
foreach ($s in 2, 4) { Start-Sleep $s; Measure-Tray "アプリを閉じたあと +$s 秒" }

Set-WinUserLanguageList -LanguageList en-US, ja-JP -Force
foreach ($s in 3, 5) { Start-Sleep $s; Measure-Tray "入力言語を 2 つにしたあと +$s 秒" }
Set-WinUserLanguageList -LanguageList en-US -Force
foreach ($s in 3, 5) { Start-Sleep $s; Measure-Tray "入力言語を戻したあと +$s 秒" }
Measure-Tray '最後' -Full
exit 0
