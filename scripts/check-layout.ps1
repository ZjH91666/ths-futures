# check-layout.ps1 —— 把 layout.ps1 里的定义和**实际界面**对一遍（只读）
#
# 客户端升级后先跑这个：哪一项对不上，直接报出来，
# 而不是等某次读数据读出莫名其妙的结果。
#
# 用法：
#   powershell -File check-layout.ps1
param([switch]$Json)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"
. "$PSScriptRoot\layout.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$bad = @()
$good = @()

function Out-Line($t) { if (-not $Json) { $t } }
function Bad([string]$msg) { $script:bad += $msg }
function Good([string]$msg) { $script:good += $msg }

$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$win = $a.El
Remember-WindowState $a.Handle | Out-Null
if ([RealIn]::IsIconic($a.Handle)) {
    [RealIn]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
}

function Get-GridByAid($aid) {
    $gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
        try { if ($g.Current.AutomationId -eq $aid) { return $g } } catch { }
    }
    return $null
}

function Get-GridCols($g) {
    $hc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::HeaderItem)
    # 两件事必须做对：
    #   ① 过滤空列头——UI 里常有一个没名字的（角头/占位列），它不是真的数据列
    #   ② **剥掉排序箭头**——点过某列排序后，列头会变成「品种↓」，那是 UI 状态不是界面变更，
    #      不剥的话每次点过排序都会报 LAYOUT_MISMATCH，把真正的问题淹掉（这坑真踩了）
    return @($g.FindAll($TS::Descendants, $hc) |
            ForEach-Object { ($_.Current.Name -replace '[↓↑▲▼◀▶]\s*$', '').Trim() } |
            Where-Object { $_ -ne '' })
}

# ---------- 1) 持仓表（切到持仓页签）----------
if (Select-Tab $win $Layout.TabPosition) {
    Start-Sleep -Milliseconds 700
    $g = Get-GridByAid $Layout.PositionGrid
    if (-not $g) {
        Bad ('持仓表 {0} 找不到' -f $Layout.PositionGrid)
    } else {
        $cols = @(Get-GridCols $g)
        Good ('持仓表在，列头 {0} 个' -f $cols.Count)
        # **只查必需列在不在，不要求全等**。
        # TAS仓位/TAS成本 只在「有持仓且合约支持 TAS」时出现：比赛号持 i2701 时 21 列，
        # 测试号空仓时 19 列，同一个客户端。比全等会天天误报。
        $required = @($Layout.PositionRequired)
        $gone = @($required | Where-Object { $cols -notcontains $_ })
        if ($gone.Count -gt 0) {
            Bad ('持仓表缺关键列：{0}（实际 {1} 列：{2}）' -f ($gone -join ','), $cols.Count, ($cols -join ','))
        } else {
            $extra = @($cols | Where-Object { $required -notcontains $_ })
            Good ('持仓表关键列都在（共 {0} 列；可选列：{1}）' -f $cols.Count, $(if ($extra.Count -gt 0) { $extra -join ',' } else { '无' }))
        }
    }
} else {
    Bad ('切不到「{0}」页签' -f $Layout.TabPosition)
}

# ---------- 2) 成交表（切到成交页签）----------
if (Select-Tab $win $Layout.TabTrade) {
    Start-Sleep -Milliseconds 700
    $g = Get-GridByAid $Layout.TradeGrid
    if (-not $g) {
        Bad ('成交表 {0} 找不到' -f $Layout.TradeGrid)
    } else {
        $cols = @(Get-GridCols $g)
        Good ('成交表在，列头 {0} 个' -f $cols.Count)
        $gp = $null
        $colCount = -1
        try { if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { $colCount = [int]$gp.Current.ColumnCount } } catch { }
          # ⚠️ **不能按索引比**：列头顺序和数据列顺序不是一一对应。
          # 实测：HeaderItems 15 个但只有前 11 个有名字（后面 4 个空），
          # 而 GetItem(row,2) 返回的其实是时间——按索引比会报"第 2 列是合约，预期时间"的假警报。
          # 2026-12-08 客户端把「账号」「成交编号」去掉，HeaderItems 13→11，左移更明显。
          # 改成**按名字找**：期望的列名都在表头里出现过就算对。
          $nameSeq = @($cols | Where-Object { $_ })
          $expectSeq = @($Layout.DealExpect.Keys | Sort-Object | ForEach-Object { $Layout.DealExpect[$_] })
          $missingNames = @($expectSeq | Where-Object { $nameSeq -notcontains $_ })
          if ($missingNames.Count -gt 0) {
              Bad ('成交表缺这些列：{0}（实际：{1}）' -f ($missingNames -join ','), ($nameSeq -join ','))
          } else {
              Good ('成交表列都在（共 {0} 个；表格 {1} 列）' -f $nameSeq.Count, $colCount)
          }
    }
} else {
    Bad ('切不到「{0}」页签' -f $Layout.TabTrade)
}

# ---------- 3) 损盈单表（切到损盈单页签）----------
if (Select-Tab $win $Layout.TabStop) {
    Start-Sleep -Milliseconds 700
    $g = Get-GridByAid $Layout.StopGrid
    if (-not $g) {
        Bad ('损盈单表 {0} 找不到' -f $Layout.StopGrid)
    } else {
        $cols = @(Get-GridCols $g)
        Good ('损盈单表在，列头 {0} 个' -f $cols.Count)
    }
} else {
    Bad ('切不到「{0}」页签' -f $Layout.TabStop)
}

Select-Tab $win $Layout.TabPosition | Out-Null

# ---------- 输出 ----------
if ($Json) {
    $payload = [pscustomobject]@{
        ok    = ($bad.Count -eq 0)
        at    = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
        good  = @($good)
        bad   = @($bad)
    }
    ConvertTo-Json -InputObject $payload -Depth 4
    Restore-WindowState | Out-Null
    exit $(if ($bad.Count -eq 0) { 0 } else { 4 })
}

foreach ($g in $good) { Out-Line ('OK   {0}' -f $g) }
foreach ($b in $bad) { Out-Line ('BAD  {0}' -f $b) }
if ($bad.Count -eq 0) {
    Out-Line 'LAYOUT_OK 界面上这几样和 layout.ps1 对得上'
    Restore-WindowState | Out-Null
    exit 0
}
'LAYOUT_MISMATCH {0} 项对不上——客户端可能升级了，改 layout.ps1' -f $bad.Count
Restore-WindowState | Out-Null
exit 4
