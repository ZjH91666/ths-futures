# 同花顺期货通 · 状态读取器（纯文字层：不截图、不抢前台、不点鼠标）
# 用法:
#   powershell -File state.ps1
# 输出: 紧凑 key=value，一次调用就能判断「现在能不能下单、是什么状态」
# 读不到的东西（写在最后一行 NOTE）：左上自选表行情行、K线、五档 —— 自绘
param([switch]$Full)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"

function Test-Visible($el) {
    try {
        $r = $el.Current.BoundingRectangle
        if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X)) { return $null }
        if ($r.Width -le 0 -or $r.Height -le 0) { return $null }
        if ($r.X -lt 0 -or $r.Y -lt 0) { return $null }
        if ($el.Current.IsOffscreen) { return $null }
        return [pscustomobject]@{
            El = $el; Name = $el.Current.Name
            X = [int]$r.X; Y = [int]$r.Y; W = [int]$r.Width; H = [int]$r.Height
        }
    } catch { return $null }
}

function Get-VisualTexts($win) {
    $c = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::Text)
    $out = @()
    foreach ($e in $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, $c)) {
        $v = Test-Visible $e
        if ($null -ne $v) { $out += $v }
    }
    return $out
}

function Get-VisualEdits($win) {
    $c = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::Edit)
    $out = @()
    foreach ($e in $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, $c)) {
        $v = Test-Visible $e
        if ($null -ne $v) {
            $vp = $null
            if ($e.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) {
                $v | Add-Member -NotePropertyName Value -NotePropertyValue $vp.Current.Value
                $v | Add-Member -NotePropertyName Vp -NotePropertyValue $vp
            }
            $out += $v
        }
    }
    return $out
}

function Find-Panel($texts) {
    # 下单面板特征:同一排「品种」「手数」「价格」三个标签，y 接近、x 递增
    $pins = $texts | Where-Object { $_.Name -eq '品种' }
    foreach ($p in $pins) {
        $lots = $texts | Where-Object {
            $_.Name -eq '手数' -and [math]::Abs($_.Y - $p.Y) -le 6 -and
            $_.X -gt $p.X -and ($_.X - $p.X) -lt 400
        } | Select-Object -First 1
        if (-not $lots) { continue }
        $price = $texts | Where-Object {
            $_.Name -eq '价格' -and [math]::Abs($_.Y - $p.Y) -le 6 -and
            $_.X -gt $lots.X -and ($_.X - $lots.X) -lt 400
        } | Select-Object -First 1
        if (-not $price) { continue }
        return [pscustomobject]@{ Pin = $p; Lots = $lots; Price = $price }
    }
    return $null
}

function Find-EditBelow($edits, $label) {
    $cand = $edits | Where-Object {
        [math]::Abs($_.X - $label.X) -le 12 -and
        ($_.Y - $label.Y) -gt 0 -and ($_.Y - $label.Y) -lt 60
    } | Sort-Object { $_.Y - $label.Y }
    if ($cand.Count -eq 0) { return $null }
    return $cand[0]
}

function Read-TextNear($texts, $x, $y, $maxDist) {
    $best = $null; $bestD = 1e9
    foreach ($t in $texts) {
        if ($t.Name -eq '') { continue }
        $d = [math]::Sqrt([math]::Pow($t.X - $x, 2) + [math]::Pow($t.Y - $y, 2))
        if ($d -lt $bestD) { $bestD = $d; $best = $t }
    }
    if ($null -eq $best -or $bestD -gt $maxDist) { return '' }
    return $best.Name
}

# ---------------- main ----------------
$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$h = $a.Handle
$win = $a.El
$r = $win.Current.BoundingRectangle
$iconic = [RealIn]::IsIconic($h)

$texts = Get-VisualTexts $win
$edits = Get-VisualEdits $win

'WIN iconic={0} enabled={1} rect={2}x{3} texts={4} edits={5}' -f `
    [int]$iconic, [int]$win.Current.IsEnabled, [int]$r.Width, [int]$r.Height, $texts.Count, $edits.Count

$panel = Find-Panel $texts
if (-not $panel) {
    'PANEL none (底部「期货下单」面板没展开，或界面不在下单页)'
} else {
    $ePin = Find-EditBelow $edits $panel.Pin
    $eLots = Find-EditBelow $edits $panel.Lots
    $ePrice = Find-EditBelow $edits $panel.Price

    $code = if ($ePin) { $ePin.Value } else { '?' }
    $lots = if ($eLots) { $eLots.Value } else { '?' }
    $price = if ($ePrice) { $ePrice.Value } else { '?' }
    'PANEL code={0} lots={1} price={2}' -f $code, $lots, $price

    $contract = Read-TextNear $texts ($panel.Pin.X + 1) ($panel.Pin.Y + 230) 80
    $spec = Read-TextNear $texts ($panel.Pin.X + 1) ($panel.Pin.Y + 262) 80
    if ($contract) { 'CONTRACT {0}' -f $contract }
    if ($spec) { 'SPEC {0}' -f $spec }

    # 买多/卖空按钮上的价格（数字），按 x 排序取前两个
    $numRe = '^\d+(\.\d+)?$'
    $nums = $texts | Where-Object {
        $_.Name -match $numRe -and
        $_.Y -gt ($panel.Pin.Y + 40) -and $_.Y -lt ($panel.Pin.Y + 200) -and
        $_.X -ge ($panel.Pin.X - 60) -and $_.X -le ($panel.Pin.X + 480)
    } | Sort-Object X
    if ($nums.Count -ge 2) {
        'QUOTE buy={0} sell={1}' -f $nums[0].Name, $nums[1].Name
    }
    # 可下上限（≤N）
    $caps = $texts | Where-Object {
        $_.Name -match '^≤\d+$' -and $_.Y -gt ($panel.Pin.Y + 150) -and $_.Y -lt ($panel.Pin.Y + 300)
    } | Sort-Object X
    if ($caps.Count -ge 2) {
        'CAP maxBuy={0} maxSell={1}' -f ($caps[0].Name -replace '^≤',''), ($caps[1].Name -replace '^≤','')
    }
    # 下单按钮的实时中心点；有持仓时会改名：买多→加多、卖空→锁仓、平仓→平多
    $btnDefs = @(
        @{ Tag = 'buy';   Re = '^(买多|加多)$' },
        @{ Tag = 'sell';  Re = '^(卖空|锁仓)$' },
        @{ Tag = 'close'; Re = '^(平仓|平多|平空)$' }
    )
    foreach ($bd in $btnDefs) {
        $b = $texts | Where-Object {
            $_.Name -match $bd.Re -and $_.Y -gt ($panel.Pin.Y + 60) -and
            ($_.X - $panel.Pin.X) -ge -60 -and ($_.X - $panel.Pin.X) -le 480
        } | Select-Object -First 1
        if ($b) {
            'BTN {0} label={1} center={2},{3}' -f $bd.Tag, $b.Name, [int]($b.X + $b.W / 2), [int]($b.Y + $b.H / 2)
        } else {
            'BTN {0} MISSING' -f $bd.Tag
        }
    }
}

# 资金
$acctSeen = @{}
foreach ($t in $texts) {
    if ($t.Name -match '^(权益|可用资金|资金使用率)[:：]') {
        if (-not $acctSeen.ContainsKey($t.Name)) {
            $acctSeen[$t.Name] = $true
            'ACCT {0}' -f $t.Name
        }
    }
}

# 持仓 / 委托 表：表头 + 行数（行内容自绘，读不到）
$gcond = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::DataGrid)
try {
foreach ($g in $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, $gcond)) {
    $gr = $g.Current.BoundingRectangle
    $rowCount = '?'
    try {
        $gp = $null
        if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) {
            $rowCount = $gp.Current.RowCount
        }
    } catch { }
    if ($rowCount -eq '?') {
        $ic = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::DataItem)
        $rowCount = $g.FindAll([System.Windows.Automation.TreeScope]::Children, $ic).Count
    }
    $hdr = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::HeaderItem)
    $cols = ($g.FindAll([System.Windows.Automation.TreeScope]::Descendants, $hdr) | ForEach-Object { $_.Current.Name }) -join '/'
    'GRID aid={0} rows={1} cols={2}' -f $g.Current.AutomationId, $rowCount, $cols
}
} catch { 'WARN grid_read_failed (UIA 抖动，重跑一次即可)' }

# 底部指数
$bottom = $texts | Where-Object { $_.Y -gt 1550 -and $_.Y -lt 1595 } | Sort-Object X
if ($bottom.Count -gt 0) {
    $i = 0
    while ($i -lt $bottom.Count) {
        $t = $bottom[$i]
        if ($t.Name -in @('沪指','上证指数','深证成指','创业板指','沪深300','同花顺商品','期货通商品','中证500')) {
            $vals = @()
            $j = $i + 1
            while ($j -lt $bottom.Count -and $j -le $i + 4) { $vals += $bottom[$j].Name; $j++ }
            'IDX {0} {1}' -f $t.Name, ($vals -join ' ')
            $i = $j
        } else { $i++ }
    }
}

if ($Full) {
    '--- ALL TEXTS ---'
    foreach ($t in ($texts | Sort-Object Y, X)) { '{0},{1} {2}' -f $t.Y, $t.X, $t.Name }
}
'NOTE 自选表行情行/K线/五档 读不到(自绘)，要它们得截图或换行情源'
'DONE'
