# 公共:找同花顺期货通的窗口
# 不依赖 MainWindowTitle(它会瞬时变空),直接按 PID 找 UIA 顶层窗口
function Get-AppWindow {
    $p = Get-Process happ -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { return $null }
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
    $wins = $root.FindAll([System.Windows.Automation.TreeScope]::Children, $cond)
    $best = $null; $bigW = -1; $fallback = $null
    foreach ($w in $wins) {
        $r = $w.Current.BoundingRectangle
        if ($w.Current.ClassName -eq 'Window' -and $null -eq $fallback) { $fallback = $w }
        if ([double]::IsNaN($r.X)) { continue }
        if ($r.Width -lt 400) { continue }
        if ($r.Width -gt $bigW) { $bigW = $r.Width; $best = $w }
    }
    # 最小化时所有窗口都缩到 -32000,按名字兜底
    if ($null -eq $best) { $best = $fallback }
    if ($null -eq $best) { return $null }
    return @{ Handle = [IntPtr]$best.Current.NativeWindowHandle; El = $best; Pid = $p.Id }
}
