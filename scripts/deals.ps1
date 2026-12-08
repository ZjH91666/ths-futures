# deals.ps1 —— 读成交明细（真实成交价 + 单笔手续费）
#
# 为什么能读：成交表 QryTradeControl 是标准 WPF DataGrid，单元格有可读值。
#
# ★ 为什么要「读界面」而不是「记本地账」：
#   1. 成交表会被刷——实测一笔 200 手的交易，过一两小时再看只剩 1 条。
#   2. 本地账本不可信——下单瞬间抓的权益快照，平仓后可能显示 delta=0 而实际已变。
#   结论：**界面是真相，本地文件只是存档**。
#
# 两条实测事实（别再猜）：
#   - GridPattern.GetItem 是 **0 起始**，第 0 行就是真实数据，RowCount 不含表头
#   - 成交表 **最新在上面**（row 0 比 row 1 新），所以「最近 N 笔」要用 -First
#
# 列索引实测映射（2026-12-05 夜盘）：
#   c0 账号  c1 成交编号  c2 时间  c3 品种  c4 合约  c5 买卖  c6 开平
#   c7 成交价  c8 平仓盈亏(逐笔)  c9 手续费  c10 成交量  c11 编号  c12 投保
#   最后一行是「汇总」：c9=总手续费 c10=总手数 c8=总盈亏
#
# 用法：
#   powershell -File deals.ps1
#   powershell -File deals.ps1 -Limit 10      # 最近 10 笔
#   powershell -File deals.ps1 -Csv           # 另存一份 CSV
#   powershell -File deals.ps1 -Json          # { ok, _meta, summary, rows } 信封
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
. "$PSScriptRoot\layout.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$script:warns = @()
$script:missing = @()
$script:restored = $false

function Out-Line($text) { if (-not $Json) { $text } }
function Now-At { (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz') }

# 列头预期：c2 时间 / c4 合约 / c7 成交价 / c9 手续费 / c10 成交量
$EXPECT_COL = $Layout.DealExpect

# 三态：ok / partial / fail。**"读到了但可能不全"不能只藏在 warnings 里**——
# AI 拿到 ok:true 就当干净的用了，而 warnings 是给人看的字符串。
#   fail    = 读失败（ok:false，rows 为 null）
#   partial = 有 missing（真的缺东西，别当全的用）
#   ok      = 都没问题
# degraded 单独标：有 warnings 但没 missing（数据可用，只是降级了，比如新浪挂了只剩东财）。
function Get-ResultStatus([bool]$Ok) {
    if (-not $Ok) { return 'fail' }
    if (@($script:missing).Count -gt 0) { return 'partial' }
    return 'ok'
}
function Get-ResultWhy([bool]$Ok) {
    if (-not $Ok) { return '' }
    if (@($script:missing).Count -gt 0) { return (@($script:missing) -join '；') }
    if (@($script:warns).Count -gt 0) { return (@($script:warns) -join '；') }
    return ''
}
function Emit-Result($rows, $summary, [bool]$ok, [string]$err) {
    if ($Json) {
        $meta = [ordered]@{
            ok             = $ok
            at             = (Now-At)
            source         = 'uia:QryTradeControl'
            windowRestored = $script:restored
            warnings       = @($script:warns)
            missing        = @($script:missing)
            status         = (Get-ResultStatus $ok)
            degraded       = (@($script:warns).Count -gt 0 -and @($script:missing).Count -eq 0)
            why            = (Get-ResultWhy $ok)
            # rows 会被 -Limit 截断，但 summary 来自全表汇总行——两者口径不同，
            # 不标出来的话，消费方会把 summary.lots 当成"这 N 笔的合计"。
            limited        = $Limit
            totalBeforeLimit = $script:totalDataRows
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
    Restore-WindowState | Out-Null
    exit $(if ($ok) { 0 } else { 1 })
}

function Emit-Fail([string]$code, [string]$msg) {
    $script:warns += ($code + ' ' + $msg)
    Out-Line ('ERR:{0} {1}' -f $code, $msg)
    Emit-Result $null $null $false ($code + ' ' + $msg)
}

# ================= main =================
$list = @()
$summary = $null
$nData = 0; $nSummary = 0; $nEmpty = 0; $nReadFail = 0

try {
    $a = Get-AppWindow
    if (-not $a) { Emit-Fail 'NO_WINDOW' '找不到同花顺期货通窗口（happ.exe 没开或没登录）' }
    $win = $a.El
Remember-WindowState $a.Handle | Out-Null
    if ([RealIn]::IsIconic($a.Handle)) {
        [RealIn]::ShowWindow($a.Handle, 9) | Out-Null
        Start-Sleep -Milliseconds 900
        $script:restored = $true
        Out-Line 'WINDOW 窗口是最小化的，正在自动还原…'
        if ([RealIn]::IsIconic($a.Handle)) {
            $script:warns += '还原失败，窗口仍是最小化（读到的可能不全）'
            Out-Line 'WARN 还原失败，窗口仍是最小化'
        }
    }
    # 不抢前台。Select-Tab 走 SelectionItemPattern，本来就不需要窗口在最前。
    # 这是个只读脚本，把用户正在看的窗口抢走属于"隐式副作用"，跟 act 的设计原则相反。
    Start-Sleep -Milliseconds 400

    # ---------- 切到「成交」页签 ----------
    # 只走 Select-Tab（SelectionItemPattern）。**不做坐标兜底**：写死的屏幕坐标换台机器就是错的，
    # 而且可能点到屏幕上恰好叫"成交"的别的东西。
    $tabHit = $false
    for ($attempt = 0; $attempt -lt 3 -and -not $tabHit; $attempt++) {
        $tabHit = Select-Tab $win '成交'
        if (-not $tabHit) { Start-Sleep -Milliseconds 400 }
    }
    if (-not $tabHit) {
        Out-Line 'WARN 没能切到「成交」页签（可能已经在上面，也可能版式变了）'
        $script:missing += '成交页签没切到'
    }
    Start-Sleep -Milliseconds 900

    # ---------- 读表 ----------
    $gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    $grid = $null
    for ($w = 0; $w -lt 6; $w++) {
        foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
            if ($g.Current.AutomationId -eq $Layout.TradeGrid) { $grid = $g; break }
        }
        if ($grid) { break }
        Start-Sleep -Milliseconds 400
    }
    if (-not $grid) { Emit-Fail 'NO_TRADE_GRID' '找不到成交表（页签就在成交上却读不到，那是界面版本变了）' }

    $gp = $null
    if (-not $grid.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { Emit-Fail 'NO_GRIDPATTERN' '成交表不支持 GridPattern' }
    $rowCount = $gp.Current.RowCount
    $colCount = $gp.Current.ColumnCount

    # 表在、但读到 0 行：要么真没成交，要么页签没切对/表还没渲染。
    # 后者不能报成"今天零成交"。
    if ($rowCount -eq 0 -and -not $tabHit) {
        Emit-Fail 'EMPTY_UNRELIABLE' '成交表 0 行，但页签没切换成功——无法判断是没有成交还是没切对表'
    }

    # 列头校验：只有数量对得上，索引才有可比性
    $hc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::HeaderItem)
    $colNames = @($grid.FindAll($TS::Descendants, $hc) | ForEach-Object { $_.Current.Name })
    if ($colNames.Count -eq 0) {
        $script:missing += '成交表列头没读到（无法校验列位置）'
    } elseif ($colNames.Count -ne $colCount) {
        # 实测经常 14≠15（WPF 会把角头/全选列算进 HeaderItem），此时按索引比对本身就是错的
        # 这是 WPF 把角头算进 ColumnCount 的**已知现象**，不是数据缺失——放 warnings
            # 已知布局差异（WPF 角头算进 ColumnCount），不是数据问题——不报、不进 warnings
    } else {
        # ⚠️ **不能按索引比**：实测 HeaderItem 有 15 个，但只有前 11 个有名字（后面 4 个是空），
        # 而且**列头顺序和数据列顺序不是一一对应**（GetItem(row,2) 返回的其实是时间，不是合约）。
        # 按索引比会每次都报"第 2 列是合约，预期时间"——假警报，数据其实读得对。
        #
        # 2026-12-08 实测：names=[时间|品种|合约|买卖|开平|成交价|平仓盈亏|手续费|成交量|主场号|投保||||]
        # 改成**按名字找**：期望的列名都在表头里出现过就算对；缺了才报。
        $nameSeq = @($colNames | Where-Object { $_ })
        $expectSeq = @($EXPECT_COL.Keys | Sort-Object | ForEach-Object { $EXPECT_COL[$_] })
        $missingNames = @($expectSeq | Where-Object { $nameSeq -notcontains $_ })
        if ($missingNames.Count -gt 0) {
            $script:warns += ('表头里找不到这些列：{0}——列名可能变了，字段可能对错' -f ($missingNames -join '、'))
        }
    }

    # Get-Cell 区分「真空白」和「读失败」——两者混在一起，会把整行读失败当成空行丢掉
    function Get-Cell($row, $col) {
        try {
            $cell = $gp.GetItem($row, $col)
            $v = ''
            try { $vp = $null; if ($cell.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { $v = $vp.Current.Value } } catch { }
            if (-not $v) { $v = $cell.Current.Name }
            if ($v -match '^Item: System\.Data\.DataRowView') { $v = '' }
            return [pscustomobject]@{ Ok = $true; V = $v }
        } catch {
            return [pscustomobject]@{ Ok = $false; V = '' }
        }
    }

    # UIA 的 GridPattern.GetItem 是 **0 起始**；RowCount 不含表头
    for ($r = 0; $r -lt $rowCount; $r++) {
        $c2 = Get-Cell $r $Layout.DealColTime
        $c4 = Get-Cell $r $Layout.DealColCode
        if (-not $c2.Ok -or -not $c4.Ok) { $nReadFail++; continue }   # 读失败≠空行，单独计数

        $t2 = $c2.V
        $t4 = $c4.V
        if ($t4 -and $t4.Trim() -like '*汇总*') {
            $nSummary++
            # 只认**第一个**汇总行。表里若有"按品种小计 + 总计"，以前是最后一个赢，
            # 可能拿到某个品种的小计而不是全表总计。
            if ($null -eq $summary) {
                $sf = Get-Cell $r $Layout.DealColFee
                $sl = Get-Cell $r $Layout.DealColLots
                $sp = Get-Cell $r $Layout.DealColPnl
                if ($sf.Ok -and $sl.Ok -and $sp.Ok) {
                    $summary = [pscustomobject]@{ fee = $sf.V; lots = $sl.V; pnl = $sp.V }
                } else {
                    $script:missing += '汇总行读到了，但其中几格没读出来'
                }
            }
            continue
        }
        if (-not $t2 -and -not $t4) { $nEmpty++; continue }

        # 其余字段也走 Ok 检查：读失败的行整行进"读失败"，不要当成"正常行 + 空字段"混过去
        $fx = @{}
        $cellFail = 0
        foreach ($ci in @($Layout.DealColName, $Layout.DealColSide, $Layout.DealColOpen, $Layout.DealColPrice, $Layout.DealColPnl, $Layout.DealColFee, $Layout.DealColLots)) {
            $got = Get-Cell $r $ci
            if (-not $got.Ok) { $cellFail++ }
            $fx[$ci] = $got.V
        }
        if ($cellFail -gt 0) { $nReadFail++; continue }

        $nData++
        $list += [pscustomobject]@{
            time  = $t2
            name  = $fx[3]
            code  = $t4
            side  = $fx[5]
            open  = $fx[6]
            price = $fx[7]
            pnl   = $fx[8]
            fee   = $fx[9]
            lots  = $fx[10]
        }
    }

    if ($nReadFail -gt 0) {
        $script:warns += ('{0} 行的单元格读取失败（界面在重绘？），这些行没算进结果' -f $nReadFail)
    }

    # 数据合理性抽查：列错位时这里会先炸出来
    if ($list.Count -gt 0) {
        $first = $list[0]
        if ($first.time -notmatch '^\d{1,2}:\d{2}:\d{2}$') { $script:warns += ('第一行的时间字段是「{0}」，不像时间——列可能错位' -f $first.time) }
        if ($first.price -and $first.price -notmatch '^\d+(\.\d+)?$') { $script:warns += ('第一行的成交价是「{0}」，不像数字——列可能错位' -f $first.price) }
    }

    # 成交表最新在上：要「最近 N 笔」取前 N 个
    # 截断前先记下"本来有多少笔"，否则 _meta 里的 totalBeforeLimit 永远是空的
    $script:totalDataRows = $list.Count
    if ($Limit -gt 0 -and $list.Count -gt $Limit) { $list = @($list | Select-Object -First $Limit) }

    Out-Line '时间      合约      买卖 开平   成交价      手续费      手数'
    foreach ($x in $list) {
        Out-Line ('{0,-9} {1,-9} {2,-3} {3,-5} {4,-10} {5,-11} {6}' -f $x.time, $x.code, $x.side, $x.open, $x.price, $x.fee, $x.lots)
    }
    if ($summary) {
        Out-Line ('--- 汇总：手续费 {0}  总手 {1}  逐笔盈亏 {2}' -f $summary.fee, $summary.lots, $summary.pnl)
    } else {
        $script:missing += '汇总行没识别到（总手续费/总手数拿不到）'
    }
    Out-Line ('TRADE_ROWS {0} cols={1}  (数据行 {2} / 汇总行 {3} / 空行 {4} / 读失败 {5})' -f $rowCount, $colCount, $nData, $nSummary, $nEmpty, $nReadFail)
    Out-Line ('COUNT {0}' -f $list.Count)
    foreach ($w in $script:warns) { Out-Line ('WARN {0}' -f $w) }

    if ($Csv -and $list.Count -gt 0) {
        $outDir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'ths-futures' } else { $PSScriptRoot }
        try {
            if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
            $out = Join-Path $outDir ('deals-{0}.csv' -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
            $list | Export-Csv -LiteralPath $out -NoTypeInformation -Encoding UTF8
            Out-Line ('SAVED {0}' -f $out)
        } catch {
            $script:warns += ('save_failed: ' + $_.Exception.Message)
            Out-Line ('WARN save_failed: {0}' -f $_.Exception.Message)
        }
    }

    Emit-Result $list $summary $true ''
} catch {
    # 任何 UIA 异常都不许变成「空 stdout + 退出码 1」——那跟"没跑"分不开
    $msg = $_.Exception.Message
    $script:warns += ('运行中抛错: ' + $msg)
    Out-Line ('ERR:UNEXPECTED {0}' -f $msg)
    Out-Line 'WARN UIA 抖动很常见，直接重跑一次；连续失败再查界面版本'
    Emit-Result $null $null $false ('UNEXPECTED ' + $msg)
}
