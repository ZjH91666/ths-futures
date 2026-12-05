# position2.ps1 —— 纯 UIA 直接读持仓表（不碰鼠标、不开对话框）
#
# 2026-12-06 发现：持仓表 QryPositionControl 的行**在 UIA 树里是 DataItem 节点**，
# 单元格是 ControlType.Custom 且 Name 是显示文本。所以压根不需要
# "右键 → 止损止盈 → 读对话框 → 取消" 那条路。
#
# 老的 position.ps1 保留：它能顺带拿到"最新价"（对话框里有），但每行要 3~5 秒且会动鼠标。
# 这个版本毫秒级、完全不动鼠标，但**没有最新价**（要用最新价跑 quotes.ps1）。
#
# 用法：
#   powershell -File position2.ps1
#   powershell -File position2.ps1 -Json
param(
    [switch]$Json
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

function Ok($r) {
    if ($null -eq $r) { return $false }
    if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X) -or [double]::IsNaN($r.Width)) { return $false }
    return ($r.Width -gt 0)
}

$script:restored = $false
$script:warns = @()

$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$win = $a.El
if ([RealIn]::IsIconic($a.Handle)) {
    [RealIn]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
    $script:restored = $true
    $script:warns += '窗口曾是最小化，已自动还原'
    'WINDOW restored_from_minimized'
}

$gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
$pos = $win.FindAll($TS::Descendants, $gc) | Where-Object { $_.Current.AutomationId -eq 'QryPositionControl' } | Select-Object -First 1
if (-not $pos) {
    if ($Json) { '[]' } else { 'ERR:NO_POSITION_GRID（先切到「持仓」页签）' }
    exit 1
}

# ---------- 列头 ----------
$hc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::HeaderItem)
$cols = @()
foreach ($hh in $pos.FindAll($TS::Descendants, $hc)) {
    $r = $hh.Current.BoundingRectangle
    if (-not (Ok $r)) { continue }
    $nm = $hh.Current.Name
    if (-not $nm) {
        $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
        $t = $hh.FindFirst($TS::Descendants, $tc)
        if ($t) { $nm = $t.Current.Name }
    }
    if (-not $nm) { continue }
    $cols += [pscustomobject]@{ Name = $nm; X = [int]$r.X; W = [int]$r.Width }
}
$cols = @($cols | Sort-Object X)

# ---------- 行 ----------
$dc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
$items = @($pos.FindAll($TS::Descendants, $dc))

$out = @()
$idx = 0
foreach ($it in $items) {
    $idx++
    $cells = @()
    foreach ($e in $it.FindAll($TS::Descendants, [System.Windows.Automation.Condition]::TrueCondition)) {
        $r = $e.Current.BoundingRectangle
        if (-not (Ok $r)) { continue }
        $n = $e.Current.Name
        if (-not $n) { continue }
        if ($n -like 'Item: System.Data.DataRowView*') { continue }   # 子容器自己，不是单元格
        $cells += [pscustomobject]@{ X = [int]$r.X; W = [int]$r.Width; Name = $n }
    }
    $row = [ordered]@{ row = $idx }
    foreach ($c in $cols) {
        $cell = $cells | Where-Object { $_.X -ge ($c.X - 4) -and $_.X -lt ($c.X + $c.W) } | Select-Object -First 1
        $row[$c.Name] = if ($cell) { $cell.Name } else { '' }
    }
    $out += [pscustomobject]$row
}

if ($cols.Count -gt 0 -and $cols.Count -lt 19) {
    $script:warns += ('只认出 {0} 列（预期 19），界面版本可能变了' -f $cols.Count)
}

$meta = [ordered]@{
    at             = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
    rows           = $out.Count
    source         = 'uia:QryPositionControl'
    columns        = $cols.Count
    windowRestored = $script:restored
    warnings       = @($script:warns)
}

if ($Json) {
    $payload = [pscustomobject]@{ _meta = [pscustomobject]$meta; rows = @($out) }
    ConvertTo-Json -InputObject $payload -Depth 5
    exit 0
}

'POSITION rows={0}  cols={1}  at={2}  (纯 UIA，未动鼠标)' -f $out.Count, $cols.Count, $meta.at
foreach ($w in $script:warns) { 'WARN {0}' -f $w }
if ($out.Count -eq 0) {
    '（没有持仓）'
    'DONE'
    exit 0
}
foreach ($r in $out) {
    '{0} {1} {2} {3}/{4}手  成本 {5}  浮盈 {6} ({7})  保证金 {8}  占比 {9}' -f `
        $r.row, $r.合约号, $r.多空, $r.总仓, $r.可用, $r.开仓均价, $r.逐笔浮盈, $r.浮盈比例, $r.保证金, $r.资金占比
}
'DONE'
