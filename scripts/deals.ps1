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
#   powershell -File deals.ps1 -Json          # 机器可读，{ ok, _meta, rows } 同一个信封
param(
    [int]$Limit = 0,
    [switch]$Csv,
    [switch]$Json
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$script:warns = @()
$script:missing = @()
$script:restored = $false

function Out-Line($text) { if (-not $Json) { $text } }

# 列头预期：c2 时间 / c4 合约 / c7 成交价 / c9 手续费 / c10 成交量
# 列顺序一变，索引映射就会静默错位——所以先拿列头对一遍
$EXPECT_COL = @{ 2 = '时间'; 4 = '合约'; 7 = '成交价'; 9 = '手续费'; 10 = '成交量' }

function Emit-Result($rows, $summary, [bool]$ok, [string]$err) {
    if ($Json) {
        $meta = [ordered]@{
            ok             = $ok
            at             = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
            source         = 'uia:QryTradeControl'
            windowRestored = $script:restored
            warnings       = @($script:warns)
            missing        = @($script:missing)
        }
        if ($err) { $meta['error'] = $err }
        $payload = [pscustomobject]@{
            ok      = $ok
            _meta   = [pscustomobject]$meta
            summary = $summary
            rows    = if ($ok) { @($rows) } else { $null }
        }
        ConvertTo-Json -InputObject $payload -Depth 6
    }
    exit $(if ($ok) { 0 } else { 1 })
}

function Emit-Fail([string]$code, [string]$msg) {
    $script:warns += ($code + ' ' + $msg)
    Out-Line ('ERR:{0} {1}' -f $code, $msg)
    Emit-Result $null $null $false ($code + ' ' + $msg)
}

$a = Get-AppWindow
if (-not $a) { Emit-Fail 'NO_WINDOW' '找不到同花顺期货通窗口（happ.exe 没开或没登录）' }
$win = $a.El
if ([RealIn]::IsIconic($a.Handle)) {
    [RealIn]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
    $script:restored = $true
    Out-Line 'WINDOW 窗口是最小化的，正在自动还原…'
    if ([RealIn]::IsIconic($a.Handle)) { $script:warns += '还原失败，窗口仍是最小化（可能读不全）' }
}
Focus-App $a.Handle | Out-Null
Start-Sleep -Milliseconds 400

# ---------- 切到「成交」页签 ----------
# 优先 SelectionItemPattern（窗口挪了也不怕），点不到才退回坐标点击。
# 注意：底部页签的 TabItem 自己没名字（Name 是 'Flight.Product.Controls.TabItemAnimation…'），
# 文字在它的子 Text 节点里，所以要往里找一层。
$tabHit = $false
$ti = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
$tcTab = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
foreach ($t in $win.FindAll($TS::Descendants, $ti)) {
    try {
        $tr = $t.Current.BoundingRectangle
        if ([int]$tr.Y -lt 1100 -or [int]$tr.Width -le 0) { continue }
        $label = ''
        $inner = $t.FindFirst($TS::Descendants, $tcTab)
        if ($inner) { $label = $inner.Current.Name }
        if ($label -eq '成交') {
            $sel = $null
            if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sel)) {
                $sel.Select()
                $tabHit = $true
                break
            }
        }
    } catch { }
}
if (-not $tabHit) {
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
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
}
if (-not $tabHit) {
    Out-Line 'WARN 没找到「成交」页签，可能已经在上面'
    $script:missing += '成交页签没点到（可能已经在上面，也可能版式变了）'
}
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
if (-not $grid) { Emit-Fail 'NO_TRADE_GRID' '找不到成交表（先切到「成交」页签；页签就在上面却读不到，那是界面版本变了）' }

$gp = $null
if (-not $grid.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { Emit-Fail 'NO_GRIDPATTERN' '成交表不支持 GridPattern' }
$rowCount = $gp.Current.RowCount
$colCount = $gp.Current.ColumnCount

# 列头校验：只有列头数量和表格列数一致时，索引才有可比性——否则比对本身就是错的（会一口气报五条假警）
$hc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::HeaderItem)
$colNames = @($grid.FindAll($TS::Descendants, $hc) | ForEach-Object { $_.Current.Name })
if ($colNames.Count -eq 0) {
    $script:missing += '成交表列头没读到（无法校验列位置）'
} elseif ($colNames.Count -ne $colCount) {
    $script:missing += ('列头 {0} 个 ≠ 表格 {1} 列，跳过列位置校验（索引对不上，比了也是假警）' -f $colNames.Count, $colCount)
} else {
    foreach ($idx in ($EXPECT_COL.Keys | Sort-Object)) {
        if ($idx -lt $colNames.Count -and $colNames[$idx] -ne $EXPECT_COL[$idx]) {
            $script:warns += ('第 {0} 列是「{1}」，预期「{2}」——列顺序变了，字段可能对错' -f $idx, $colNames[$idx], $EXPECT_COL[$idx])
        }
    }
}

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
for ($r = 1; $r -le $rowCount; $r++) {
    $c2 = Get-Cell $r 2
    $c4 = Get-Cell $r 4
    if ($c4 -eq '汇总') {
        $nSummary++
        $summary = [pscustomobject]@{
            fee  = (Get-Cell $r 9)
            lots = (Get-Cell $r 10)
            pnl  = (Get-Cell $r 8)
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

if ($Limit -gt 0 -and $list.Count -gt $Limit) { $list = @($list | Select-Object -Last $Limit) }

Out-Line '时间      合约      买卖 开平   成交价      手续费      手数'
foreach ($x in $list) {
    Out-Line ('{0,-9} {1,-9} {2,-3} {3,-5} {4,-10} {5,-11} {6}' -f $x.time, $x.code, $x.side, $x.open, $x.price, $x.fee, $x.lots)
}
if ($summary) {
    Out-Line ('--- 汇总：手续费 {0}  总手 {1}  逐笔盈亏 {2}' -f $summary.fee, $summary.lots, $summary.pnl)
}
Out-Line ('TRADE_ROWS {0} cols={1}  (数据行 {2} / 汇总行 {3} / 空行 {4})' -f $rowCount, $colCount, $nData, $nSummary, $nEmpty)
Out-Line ('COUNT {0}' -f $list.Count)
foreach ($w in $script:warns) { Out-Line ('WARN {0}' -f $w) }

if ($Csv -and $list.Count -gt 0) {
    $out = Join-Path $PSScriptRoot ('deals-{0}.csv' -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
    $list | Export-Csv -LiteralPath $out -NoTypeInformation -Encoding UTF8
    Out-Line ('SAVED {0}' -f $out)
}

Emit-Result $list $summary $true ''
