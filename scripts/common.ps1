# 公共:找同花顺期货通的窗口 + 切底部页签
# 不依赖 MainWindowTitle(它会瞬时变空),直接按 PID 找 UIA 顶层窗口
function Get-AppWindow {
    $p = Get-Process happ -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { return $null }
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
    $wins = $root.FindAll([System.Windows.Automation.TreeScope]::Children, $cond)
    $best = $null; $bigW = -1
    $fallback = $null       # 最小化兜底：优先标题里带"同花顺"的那个（主窗口）
    $fallbackAny = $null    # 再退一步：随便哪个 WPF 顶层窗
    foreach ($w in $wins) {
        $r = $w.Current.BoundingRectangle
        if ($w.Current.ClassName -eq 'Window') {
            $nm = $w.Current.Name
            if ($nm -like '*同花顺*' -and $null -eq $fallback) { $fallback = $w }
            if ($null -eq $fallbackAny) { $fallbackAny = $w }
        }
        if ([double]::IsNaN($r.X)) { continue }
        if ($r.Width -lt 400) { continue }
        if ($r.Width -gt $bigW) { $bigW = $r.Width; $best = $w }
    }
    # 最小化时所有窗口都缩到 -32000，按标题兜底（别随便抓一个弹窗当主窗口）
    if ($null -eq $best) { $best = if ($null -ne $fallback) { $fallback } else { $fallbackAny } }
    if ($null -eq $best) { return $null }
    return @{ Handle = [IntPtr]$best.Current.NativeWindowHandle; El = $best; Pid = $p.Id }
}

# 切底部那排页签（持仓 / 委托 / 成交 / 条件单 / 损盈单 / 资金 …）
#
# 两个坑，都踩过：
#   1. TabItem 自己**没有名字**——Name 是 'Flight.Product.Controls.TabItemAnimation Header: Content:'，
#      真正的文字在它的子 Text 节点里，必须往里找一层。
#   2. 不能写死 Y 判断"底部那排"。屏幕分辨率/窗口尺寸一变就失效，而且失效现象是
#      "自动切页签莫名其妙不生效"，很难联想到坐标。
#      这里改成：取所有 TabItem 里 Y 最大的那一组（Y 差 60 内）当底部排。
function Select-Tab {
    param($Win, [string]$Label)
    $AE = [System.Windows.Automation.AutomationElement]
    $TS = [System.Windows.Automation.TreeScope]
    $ti = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)

    $all = @()
    foreach ($t in $Win.FindAll($TS::Descendants, $ti)) {
        try {
            $r = $t.Current.BoundingRectangle
            if ([double]::IsNaN($r.Y) -or [int]$r.Width -le 0) { continue }
            $all += [pscustomobject]@{ El = $t; Y = [int]$r.Y; W = [int]$r.Width }
        } catch { }
    }
    if ($all.Count -eq 0) { return $false }
    $maxY = ($all | Measure-Object -Property Y -Maximum).Maximum
    $bottomRow = @($all | Where-Object { $_.Y -ge ($maxY - 60) })

    foreach ($item in $bottomRow) {
        try {
            $inner = $item.El.FindFirst($TS::Descendants, $tc)
            $text = if ($inner) { $inner.Current.Name } else { $item.El.Current.Name }
            if ($text -ne $Label) { continue }
            $sel = $null
            if ($item.El.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sel)) {
                $sel.Select()
                return $true
            }
        } catch { }
    }
    return $false
}
