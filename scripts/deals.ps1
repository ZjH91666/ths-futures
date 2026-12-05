# deals.ps1 —— 读成交明细（真实成交价 + 单笔手续费）
#
# 为什么能读：成交表 QryTradeControl 是标准 DataGrid，单元格有可读值。
# （持仓表 QryPositionControl 也能读，行是 DataItem、单元格 Name 是显示文本；
#   真正读不到行内容的只有损盈单 QryStopOrderWidget）
#
# ★ 为什么要「读界面」而不是「记本地账」：
#   1. 成交表会被刷——实测一笔 200 手的交易，过一两小时再看只剩 1 条。
#      所以历史只能靠自己定时 -Csv 存档，别指望客户端替你留着。
#   2. 本地账本不可信——下单瞬间抓的权益快照，平仓后可能显示 delta=0 而实际已变。
#   结论：**界面是真相，本地文件只是存档**。要数据就读界面，要历史就定时存档。
#
# 列索引实测映射（2026-12-05 夜盘）：
#   c0 账号  c1 成交编号  c2 时间  c3 品种  c4 合约  c5 买卖  c6 开平
#   c7 成交价  c8 平仓盈亏(逐笔)  c9 手续费  c10 成交量  c11 编号  c12 投保
#   最后一行是「汇总」：c9=总手续费 c10=总手数 c8=总盈亏
#
# 用法：
#   powershell -File deals.ps1                # 全部
#   powershell -File deals.ps1 -Limit 10      # 只看最近 10 笔
#   powershell -File deals.ps1 -Csv           # 另存一份 CSV
param(
    [int]$Limit = 0,
    [switch]$Csv
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$win = $a.El
if ([RealIn]::IsIconic($a.Handle)) {
    'WINDOW 窗口是最小化的，正在自动还原…'
    [RealIn]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
}
Focus-App $a.Handle | Out-Null
Start-Sleep -Milliseconds 400

# ---------- 切到「成交」页签 ----------
$tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
$tabHit = $false
foreach ($e in $win.FindAll($TS::Descendants, $tc)) {
    try {
        if ($e.Current.Name -eq '成交') {
            $r = $e.Current.BoundingRectangle
            if ([int]$r.Y -gt 1140 -and [int]$r.Y -lt 1180) {
                Click-Real ([int]($r.X + $r.Width / 2)) ([int]($r.Y + $r.Height / 2))
                $tabHit = $true
                break
            }
        }
    } catch { }
}
if (-not $tabHit) { 'WARN 没找到「成交」页签，可能已经在上面' }
Start-Sleep -Milliseconds 900

# ---------- 读表 ----------
$gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
$grid = $null
for ($w = 0; $w -lt 6; $w++) {
    foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
        if ($g.Current.AutomationId -eq 'QryTradeControl') { $grid = $g; break }
    }
    if ($grid) { break }
    Start-Sleep -Milliseconds 400
}
if (-not $grid) { 'ERR:NO_TRADE_GRID'; exit 1 }

$gp = $null
if (-not $grid.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { 'ERR:NO_GRIDPATTERN'; exit 1 }
$rows = $gp.Current.RowCount
$cols = $gp.Current.ColumnCount
# (行数统计放到读完后再打)

function Get-Cell($row, $col) {
    try {
        $cell = $gp.GetItem($row, $col)
        $v = ''
        try { $vp = $null; if ($cell.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { $v = $vp.Current.Value } } catch { }
        if (-not $v) { $v = $cell.Current.Name }
        if ($v -match '^Item: System\.Data\.DataRowView') { $v = '' }
        return $v
    } catch { return '' }
}

$list = @()
$summary = $null
$nData = 0; $nSummary = 0; $nEmpty = 0
for ($r = 1; $r -le $rows; $r++) {
    $c2 = Get-Cell $r 2
    $c4 = Get-Cell $r 4
    if ($c4 -eq '汇总') {
        $nSummary++
        $summary = [pscustomobject]@{
            fee = (Get-Cell $r 9); lots = (Get-Cell $r 10); pnl = (Get-Cell $r 8)
        }
        continue
    }
    if (-not $c2 -and -not $c4) { $nEmpty++; continue }
    $nData++
    $list += [pscustomobject]@{
        time  = $c2
        name  = (Get-Cell $r 3)
        code  = $c4
        side  = (Get-Cell $r 5)
        open  = (Get-Cell $r 6)
        price = (Get-Cell $r 7)
        pnl   = (Get-Cell $r 8)
        fee   = (Get-Cell $r 9)
        lots  = (Get-Cell $r 10)
    }
}

if ($Limit -gt 0 -and $list.Count -gt $Limit) { $list = $list | Select-Object -Last $Limit }

'时间      合约      买卖 开平   成交价      手续费      手数'
foreach ($x in $list) {
    '{0,-9} {1,-9} {2,-3} {3,-5} {4,-10} {5,-11} {6}' -f $x.time, $x.code, $x.side, $x.open, $x.price, $x.fee, $x.lots
}
if ($summary) {
    '--- 汇总：手续费 {0}  总手 {1}  逐笔盈亏 {2}' -f $summary.fee, $summary.lots, $summary.pnl
}
'TRADE_ROWS {0} cols={1}  (数据行 {2} / 汇总行 {3} / 空行 {4})' -f $rows, $cols, $nData, $nSummary, $nEmpty
'COUNT {0}' -f $list.Count

if ($Csv -and $list.Count -gt 0) {
    $out = Join-Path $PSScriptRoot ('deals-{0}.csv' -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
    $list | Export-Csv -LiteralPath $out -NoTypeInformation -Encoding UTF8
    'SAVED {0}' -f $out
}
