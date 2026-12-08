# check.ps1 —— 状态体检（只读）
#
# 闸门管的是"我要发单的那一刻"，它不管"我现在处于什么状态"：
#   有持仓但一张止损单都没有（裸奔）
#   保证金占比早就超了规矩
#   持仓早平了，昨天设的止损单还挂着（孤儿）
# 这些状态不会阻止任何一次操作——因为你不操作的时候闸门根本不动。
# 这个脚本就是把它们随时能看一眼。
#
# 用法：
#   powershell -File check.ps1
#   powershell -File check.ps1 -Json
param([switch]$Json)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"
. "$PSScriptRoot\risk.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$violations = @()
$infos = @()

function Out-Line($t) { if (-not $Json) { $t } }
# 违规分三档，按"它会不会让你亏钱"排，不是按字母：
#   !!  裸奔/超限——继续拿着就是在裸赌，最先处理
#   !   资金占用过高——还能撑，但一个反抽就可能强平
#   .   提醒——不影响安全
function V([string]$code, [string]$msg, [string]$level = '.') { $script:violations += ('{0} {1} {2}' -f $level, $code, $msg) }

# ---------- 拿规矩 ----------
$risk = Get-RiskConfig
if ($null -eq $risk) {
    'ERR:RISK_FILE_BROKEN risk.json 读不出来'
    Restore-WindowState | Out-Null
    exit 1
}

$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$win = $a.El
Remember-WindowState $a.Handle | Out-Null
if ([RealIn]::IsIconic($a.Handle)) {
    [RealIn]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
}

# ---------- 资金 ----------
$texts = @()
$tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
foreach ($e in $win.FindAll($TS::Descendants, $tc)) {
    try {
        $r = $e.Current.BoundingRectangle
        if ([int]$r.Width -gt 0 -and -not $e.Current.IsOffscreen -and $r.X -gt -30000) {
            $texts += [pscustomobject]@{ Name = $e.Current.Name; X = [int]$r.X; Y = [int]$r.Y }
        }
    } catch { }
}

$equity = -1.0; $avail = -1.0; $useRate = -1.0
foreach ($t in $texts) {
    if ($t.Name -match '^权益[:：]\s*([\d.]+)') { [void][double]::TryParse($Matches[1], [ref]$equity) }
    if ($t.Name -match '^可用资金[:：]\s*([\d.]+)') { [void][double]::TryParse($Matches[1], [ref]$avail) }
    if ($t.Name -match '^资金使用率[:：]\s*([\d.]+)%') { [void][double]::TryParse($Matches[1], [ref]$useRate) }
}
$infos += ('权益={0} 可用={1} 使用率={2}%' -f $equity, $avail, $useRate)

# ---------- 持仓（走 position2，纯 UIA）----------
$posJson = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'position2.ps1') -Json 2>&1
$pos = $null
try { $pos = (($posJson -join "`n") | ConvertFrom-Json) } catch { }
# 注意：`$x = if (...) { @($a) } else { @() }` 会把单元素数组展开成标量，`.Count` 就变 $null。
# 所以先赋空数组再覆盖，不要用 if 表达式直接接数组。
$posRows = @()
$posOk = ($null -ne $pos -and $pos.ok)
if ($posOk -and $null -ne $pos.rows) { $posRows = @($pos.rows) }
$infos += ('持仓 {0} 行' -f $posRows.Count)

if (-not $posOk) {
    V 'POS_UNREADABLE' '持仓读不出来，这次体检不完整'
}

# ---------- 损盈单行数 ----------
$stopRows = -1
if (Select-Tab $win '损盈单') {
    Start-Sleep -Milliseconds 700
    $gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
        try {
            if ($g.Current.AutomationId -eq 'QryStopOrderWidget') {
                $gp = $null
                if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { $stopRows = [int]$gp.Current.RowCount }
            }
        } catch { }
    }
} else {
    V 'STOP_TAB_UNREACHABLE' '切不到损盈单页签，止损状态没检查'
}
$infos += ('损盈单 {0} 张' -f $stopRows)

# ---------- 结构指纹：客户端一升级就先报警，而不是等你读出错数据 ----------
# 记录"这套脚本认得的界面长什么样"：各表格的 AutomationId、持仓表列名序列、关键列数。
# 下次发现对不上 → LAYOUT_CHANGED，那一天你会先看到这条，而不是被一串 WARN 淹没。
$fingerprint = [ordered]@{
    positionGrid = 'QryPositionControl'
    positionCols = @()
    tradeGrid    = 'QryTradeControl'
    stopGrid     = 'QryStopOrderWidget'
}
if ($posOk -and $pos._meta.columns -gt 0 -and $posRows.Count -gt 0) {
    # 只记持仓表的列名序列——它是这套脚本最依赖、也最容易随版本变的东西。
    # 不记"当前哪些表格在树里"：那受页签影响，换个页签就变，会天天误报。
    $fingerprint.positionCols = @($posRows[0].PSObject.Properties.Name | Where-Object { $_ -ne 'row' })
}

$fpFile = Join-Path $PSScriptRoot 'layout-fingerprint.json'
$oldFp = $null
if (Test-Path -LiteralPath $fpFile) {
    try { $oldFp = Get-Content -LiteralPath $fpFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
}

if ($null -eq $oldFp) {
    ($fingerprint | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $fpFile -Encoding UTF8
    $infos += '首次记录结构指纹'
} else {
    $diffs = @()
    $oldCols = @($oldFp.positionCols | Where-Object { $_ })
    $newCols = @($fingerprint.positionCols)
    if ($oldCols.Count -gt 0 -and ($oldCols -join '|') -ne ($newCols -join '|')) {
        $added = @($newCols | Where-Object { $oldCols -notcontains $_ })
        $gone = @($oldCols | Where-Object { $newCols -notcontains $_ })
        $diffs += ('持仓表列变了（{0} -> {1} 列；新增 [{2}]；消失 [{3}]）' -f `
                $oldCols.Count, $newCols.Count, ($added -join ','), ($gone -join ','))
    }
    if ($diffs.Count -gt 0) {
        foreach ($d in $diffs) { V 'LAYOUT_CHANGED' $d }
        # 变了就更新指纹，否则以后每次都报同一条
        ($fingerprint | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $fpFile -Encoding UTF8
        $infos += '结构指纹已更新到新界面'
    }
}

# ---------- 逐项体检 ----------
# ① 裸奔：有持仓，一张止损单都没有
if ($posOk -and $posRows.Count -gt 0 -and $stopRows -eq 0) {
    V 'BARE_POSITION' ('有 {0} 行持仓，但一张止损单都没有——现在没有任何保护' -f $posRows.Count) '!!'
}

# ② 孤儿：没有持仓，损盈单还挂着（它们触发时会变成反向开仓）
if ($posOk -and $posRows.Count -eq 0 -and $stopRows -gt 0) {
    V 'ORPHAN_STOPS' ('没有持仓，但有 {0} 张损盈单挂着——触发时会变成反向开仓；跑 stop.ps1 -CancelAll -Confirm 清掉' -f $stopRows)
}

# ③ 保证金占比超规矩
if ($useRate -ge 0 -and $risk.maxMarginPct -gt 0 -and $useRate -gt $risk.maxMarginPct) {
    V 'MARGIN_HIGH' ('资金使用率 {0}% > 规矩 {1}%' -f $useRate, $risk.maxMarginPct) '!'
}

# ④ 持仓手数超上限（按合约号求和）
if ($posOk -and $risk.maxLotsHeld -ne -1 -and $risk.maxLotsHeld -gt 0) {
    $byCode = @{}
    foreach ($row in $posRows) {
        $code = [string]$row.'合约号'
        $lotsRaw = [string]$row.'总仓'
        $n = 0
        if ([int]::TryParse($lotsRaw, [ref]$n)) {
            if (-not $byCode.ContainsKey($code)) { $byCode[$code] = 0 }
            $byCode[$code] += $n
        }
    }
    foreach ($k in $byCode.Keys) {
        if ($byCode[$k] -gt $risk.maxLotsHeld) {
            V 'HELD_OVER_LIMIT' ('{0} 持 {1} 手 > 持仓上限 {2} 手' -f $k, $byCode[$k], $risk.maxLotsHeld) '!!'
        }
    }
}

# ⑤ 闸门现在是关着的（不是违规，但要说）
if ($risk.mode -ne 'auto') {
    $infos += ('闸门 mode={0}（真单会被拒）' -f $risk.mode)
}

# ---------- 输出 ----------
if ($Json) {
    $payload = [pscustomobject]@{
        ok         = ($violations.Count -eq 0)
        at         = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
        infos      = @($infos)
        violations = @($violations)
        account    = [pscustomobject]@{ equity = $equity; avail = $avail; useRatePct = $useRate }
        positions  = $posRows.Count
        stops      = $stopRows
        riskMode   = $risk.mode
    }
    ConvertTo-Json -InputObject $payload -Depth 5
    Restore-WindowState | Out-Null
    exit $(if ($violations.Count -eq 0) { 0 } else { 4 })
}

'CHECK {0}' -f (($infos) -join '  |  ')
if ($posRows.Count -gt 0) {
    foreach ($row in $posRows) {
        Out-Line ('  {0} {1} {2}手 成本{3} 浮盈{4}' -f $row.'合约号', $row.'多空', $row.'总仓', $row.'开仓均价', $row.'逐笔浮盈')
    }
}
if ($violations.Count -eq 0) {
    Out-Line 'OK 没有发现状态违规'
    Restore-WindowState | Out-Null
    exit 0
}
foreach ($v in $violations) { Out-Line ('VIOLATION {0}' -f $v) }
'VIOLATIONS {0}' -f $violations.Count
Restore-WindowState | Out-Null
exit 4
