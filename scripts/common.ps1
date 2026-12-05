# 公共:找同花顺期货通的窗口 + 切页签
#
# stdout 强制 UTF-8：中文 Windows 默认代码页 936，-Json 里的中文（品种、交易类型）会变成
# GBK 字节，按 UTF-8 解析的调用方直接乱码或解析失败。放在这里，dot-source 的脚本都能吃到。
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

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

# 切页签（持仓 / 委托 / 成交 / 条件单 / 损盈单 / 资金 …）
#
# 踩过的两个坑：
#   1. TabItem 自己**没有名字**——Name 是 'Flight.Product.Controls.TabItemAnimation Header: Content:'，
#      真正的文字在它的子 Text 节点里，必须往里找一层。
#   2. 别想用坐标判断"哪一排是底部页签"。试过"取 Y 最大的那组"，结果页签行下面还有一组
#      （挂单委托 / 算法拆单，Y 更低），一取就取错，找不到「成交」。
#      所以干脆**全树遍历、按文字精确匹配**——这些页签名字本来就不重名。
function Select-Tab {
    param($Win, [string]$Label)
    $AE = [System.Windows.Automation.AutomationElement]
    $TS = [System.Windows.Automation.TreeScope]
    $ti = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)

    foreach ($t in $Win.FindAll($TS::Descendants, $ti)) {
        try {
            $inner = $t.FindFirst($TS::Descendants, $tc)
            $text = if ($inner) { $inner.Current.Name } else { $t.Current.Name }
            if ($text -ne $Label) { continue }
            $sel = $null
            if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sel)) {
                $sel.Select()
                return $true
            }
        } catch { }
    }
    return $false
}
