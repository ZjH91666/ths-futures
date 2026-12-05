# 同花顺期货通 · 状态读取器（纯文字层：不截图、不抢前台、不点鼠标）
#
# 用法:
#   powershell -File state.ps1
#   powershell -File state.ps1 -Json     # 机器可读：{ ok, _meta, ... } 同一个信封
#   powershell -File state.ps1 -Full     # 附上全部文本（调试用）
#
# 输出约定（与 position2.ps1 一致）：
#   - 读到了 → ok=true，exit 0
#   - 找不到窗口 / 运行中抛错 → ok=false，exit 1
#   - -Json 模式下 stdout 只有那一个 JSON
#   - 最小化会自己还原（并记进 _meta.warnings），不再默默 texts=0
param([switch]$Full, [switch]$Json)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$script:warns = @()
$script:restored = $false

function Now-At { (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz') }

function Out-Line($text) {
    if (-not $Json) { $text }
}

function Test-Visible($el) {
    try {
        $r = $el.Current.BoundingRectangle
        if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X)) { return $null }
        if ($r.Width -le 0 -or $r.Height -le 0) { return $null }
        # 最小化的窗口缩到 -32000 那个魔数；但副屏在主屏左边时 X 本来就是负的，
        # 所以不能拿 "X<0" 当过滤条件。
        if ($r.X -le -30000 -or $r.Y -le -30000) { return $null }
        if ($el.Current.IsOffscreen) { return $null }
        return [pscustomobject]@{
            El = $el; Name = $el.Current.Name
            X = [int]$r.X; Y = [int]$r.Y; W = [int]$r.Width; H = [int]$r.Height
        }
    } catch { return $null }
}

function Get-VisualTexts($win) {
    $c = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $c)) {
        $v = Test-Visible $e
        if ($null -ne $v) { $out += $v }
    }
    return $out
}

function Get-VisualEdits($win) {
    $c = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $c)) {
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

# 买价/卖价：锚定在「买多」「卖空」按钮**正上方**的数字，而不是"区域内前两个数字"。
# （那个矩形里还会落着涨跌幅、昨结算、均价，一混进来买卖价就悄悄对调了）
function Get-PriceAbove($texts, $btn, $maxDy) {
    if ($null -eq $btn) { return '' }
    $cx = $btn.X + $btn.W / 2.0
    $nums = $texts | Where-Object {
        $_.Name -match '^\d+(\.\d+)?$' -and
        $_.Y -lt $btn.Y -and ($btn.Y - $_.Y) -le $maxDy -and
        [math]::Abs(($_.X + $_.W / 2.0) - $cx) -le 140
    } | Sort-Object { $btn.Y - $_.Y }
    if ($nums.Count -gt 0) { return $nums[0].Name }
    return ''
}

function Emit-Result($data, [bool]$ok, [string]$err) {
    if ($Json) {
        $meta = [ordered]@{
            ok             = $ok
            at             = (Now-At)
            source         = 'uia:state'
            windowRestored = $script:restored
            warnings       = @($script:warns)
        }
        if ($err) { $meta['error'] = $err }
        $payload = [pscustomobject]@{ ok = $ok; _meta = [pscustomobject]$meta; data = $data }
        ConvertTo-Json -InputObject $payload -Depth 8
    }
    exit $(if ($ok) { 0 } else { 1 })
}

# ================= main =================
$data = [ordered]@{
    window   = $null
    panel    = $null
    contract = ''
    spec     = ''
    quote    = $null
    cap      = $null
    buttons  = [ordered]@{}
    account  = [ordered]@{}
    grids    = @()
    indices  = @()
    texts    = $null
    edits    = $null
}

try {
    $a = Get-AppWindow
    if (-not $a) {
        Out-Line 'ERR:NO_WINDOW'
        Emit-Result $data $false 'NO_WINDOW 找不到同花顺期货通窗口（happ.exe 没开或没登录）'
    }
    $h = $a.Handle
    $win = $a.El

    if ([RealIn]::IsIconic($h)) {
        [RealIn]::ShowWindow($h, 9) | Out-Null
        Start-Sleep -Milliseconds 900
        $script:restored = $true
        $script:warns += '窗口曾是最小化，已自动还原'
        Out-Line 'WINDOW restored_from_minimized'
    }

    $r = $win.Current.BoundingRectangle
    $texts = Get-VisualTexts $win
    $edits = Get-VisualEdits $win

    $data.window = [ordered]@{
        iconic = $false
        enabled = [bool]$win.Current.IsEnabled
        width  = [int]$r.Width
        height = [int]$r.Height
        x      = [int]$r.X
        y      = [int]$r.Y
    }
    $data.texts = $texts.Count
    $data.edits = $edits.Count

    Out-Line ('WIN iconic=0 enabled={0} rect={1}x{2} texts={3} edits={4}' -f `
        [int]$win.Current.IsEnabled, [int]$r.Width, [int]$r.Height, $texts.Count, $edits.Count)

    $panel = Find-Panel $texts
    if (-not $panel) {
        Out-Line 'PANEL none (底部「期货下单」面板没展开，或界面不在下单页)'
        $script:warns += 'PANEL none：下单面板没展开'
    } else {
        $ePin = Find-EditBelow $edits $panel.Pin
        $eLots = Find-EditBelow $edits $panel.Lots
        $ePrice = Find-EditBelow $edits $panel.Price

        $code = if ($ePin) { $ePin.Value } else { '?' }
        $lots = if ($eLots) { $eLots.Value } else { '?' }
        $price = if ($ePrice) { $ePrice.Value } else { '?' }
        $data.panel = [ordered]@{ code = $code; lots = $lots; price = $price }
        Out-Line ('PANEL code={0} lots={1} price={2}' -f $code, $lots, $price)

        # 合约名/规格：不再用固定像素偏移（+230 / +262），改成在「品种」标签下方按 Y 找前两段
        $below = $texts | Where-Object {
            $_.X -ge ($panel.Pin.X - 80) -and $_.X -le ($panel.Pin.X + 320) -and
            ($_.Y - $panel.Pin.Y) -ge 120 -and ($_.Y - $panel.Pin.Y) -le 420
        } | Sort-Object Y
        if ($below.Count -gt 0 -and $below[0].Name -ne '') {
            $data.contract = $below[0].Name
            Out-Line ('CONTRACT {0}' -f $data.contract)
        }
        if ($below.Count -gt 1 -and $below[1].Name -ne '') {
            $data.spec = $below[1].Name
            Out-Line ('SPEC {0}' -f $data.spec)
        }

        # 按钮先找出来，买价/卖价要靠它锚定
        $btnDefs = @(
            @{ Tag = 'buy';   Re = '^(买多|加多)$' },
            @{ Tag = 'sell';  Re = '^(卖空|锁仓)$' },
            @{ Tag = 'close'; Re = '^(平仓|平多|平空)$' }
        )
        $btns = @{}
        foreach ($bd in $btnDefs) {
            $b = $texts | Where-Object {
                $_.Name -match $bd.Re -and $_.Y -gt ($panel.Pin.Y + 60) -and
                ($_.X - $panel.Pin.X) -ge -60 -and ($_.X - $panel.Pin.X) -le 480
            } | Select-Object -First 1
            $btns[$bd.Tag] = $b
            if ($b) {
                $data.buttons[$bd.Tag] = [ordered]@{
                    label = $b.Name
                    cx    = [int]($b.X + $b.W / 2)
                    cy    = [int]($b.Y + $b.H / 2)
                }
                Out-Line ('BTN {0} label={1} center={2},{3}' -f $bd.Tag, $b.Name, [int]($b.X + $b.W / 2), [int]($b.Y + $b.H / 2))
            } else {
                # 有持仓时按钮会改名/消失（空头持仓下就没有「买多」，只有锁仓/加空/平空），
                # 这不算错误，所以不进 warnings
                Out-Line ('BTN {0} MISSING' -f $bd.Tag)
            }
        }

        $buyP = Get-PriceAbove $texts $btns['buy'] 160
        $sellP = Get-PriceAbove $texts $btns['sell'] 160
        $byPos = $false
        if (-not $buyP -or -not $sellP) {
            # 有持仓时按钮会改名或消失（空头持仓下就没有「买多」），锚点没了。
            # 退回「面板按钮行上方那排数字」按 X 排序补，并如实记一条 warning。
            $nums = @($texts | Where-Object {
                $_.Name -match '^\d+(\.\d+)?$' -and
                $_.Y -gt ($panel.Pin.Y + 40) -and $_.Y -lt ($panel.Pin.Y + 200) -and
                $_.X -ge ($panel.Pin.X - 60) -and $_.X -le ($panel.Pin.X + 480)
            } | Sort-Object X)
            if ($nums.Count -ge 2) {
                if (-not $buyP) { $buyP = $nums[0].Name; $byPos = $true }
                if (-not $sellP) { $sellP = $nums[1].Name; $byPos = $true }
            }
        }
        if ($byPos) { $script:warns += '部分买卖价按位置推断（当前持仓下按钮改名，没有名字可锚定）' }
        if ($buyP -or $sellP) {
            $data.quote = [ordered]@{ buy = $buyP; sell = $sellP }
            Out-Line ('QUOTE buy={0} sell={1}' -f $buyP, $sellP)
        } else {
            $script:warns += '读不到买/卖价'
        }

        $caps = $texts | Where-Object {
            $_.Name -match '^≤\d+$' -and $_.Y -gt ($panel.Pin.Y + 150) -and $_.Y -lt ($panel.Pin.Y + 300)
        } | Sort-Object X
        if ($caps.Count -ge 2) {
            $data.cap = [ordered]@{
                maxBuy  = ($caps[0].Name -replace '^≤', '')
                maxSell = ($caps[1].Name -replace '^≤', '')
            }
            Out-Line ('CAP maxBuy={0} maxSell={1}' -f $data.cap.maxBuy, $data.cap.maxSell)
        }
    }

    # 资金
    $acctSeen = @{}
    foreach ($t in $texts) {
        if ($t.Name -match '^(权益|可用资金|资金使用率)[:：]\s*(.+)$') {
            $k = $Matches[1]
            if (-not $acctSeen.ContainsKey($k)) {
                $acctSeen[$k] = $true
                $data.account[$k] = $Matches[2].Trim()
                Out-Line ('ACCT {0}' -f $t.Name)
            }
        }
    }

    # 持仓 / 委托 表：表头 + 行数
    $gcond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    foreach ($g in $win.FindAll($TS::Descendants, $gcond)) {
        $rowCount = $null
        try {
            $gp = $null
            if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { $rowCount = $gp.Current.RowCount }
        } catch { }
        if ($null -eq $rowCount) {
            $ic = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
            $rowCount = $g.FindAll($TS::Children, $ic).Count
        }
        $hdr = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::HeaderItem)
        $colNames = @($g.FindAll($TS::Descendants, $hdr) | ForEach-Object { $_.Current.Name })
        $data.grids += [pscustomobject]@{
            id      = $g.Current.AutomationId
            rows    = $rowCount
            columns = $colNames
        }
        Out-Line ('GRID aid={0} rows={1} cols={2}' -f $g.Current.AutomationId, $rowCount, ($colNames -join '/'))
    }

    # 底部指数：不用绝对 Y，按"窗口底部往上 40px"那条带
    $winBottom = $r.Y + $r.Height
    $bottom = $texts | Where-Object { $_.Y -gt ($winBottom - 70) -and $_.Y -lt ($winBottom + 10) } | Sort-Object X
    if ($bottom.Count -gt 0) {
        $i = 0
        while ($i -lt $bottom.Count) {
            $t = $bottom[$i]
            if ($t.Name -in @('沪指', '上证指数', '深证成指', '创业板指', '沪深300', '同花顺商品', '期货通商品', '中证500')) {
                $vals = @()
                $j = $i + 1
                while ($j -lt $bottom.Count -and $j -le $i + 4) { $vals += $bottom[$j].Name; $j++ }
                $data.indices += [pscustomobject]@{ name = $t.Name; values = $vals }
                Out-Line ('IDX {0} {1}' -f $t.Name, ($vals -join ' '))
                $i = $j
            } else { $i++ }
        }
    }
    if ($data.indices.Count -eq 0) { $script:warns += '底部指数一条都没读到' }

    if ($Full) {
        Out-Line '--- ALL TEXTS ---'
        foreach ($t in ($texts | Sort-Object Y, X)) { Out-Line ('{0},{1} {2}' -f $t.Y, $t.X, $t.Name) }
    }

    Out-Line 'NOTE 自选表行情行/K线/五档 读不到(自绘)，要它们得截图或换行情源'
    Out-Line 'DONE'
    Emit-Result $data $true ''
} catch {
    $msg = $_.Exception.Message
    $script:warns += ('运行中抛错: ' + $msg)
    Out-Line ('ERR:UNEXPECTED {0}' -f $msg)
    Out-Line 'WARN UIA 抖动很常见，直接重跑一次；连续失败再查界面版本'
    Emit-Result $data $false ('UNEXPECTED ' + $msg)
}
