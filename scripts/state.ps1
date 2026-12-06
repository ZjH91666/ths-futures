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

# 只要三个窗口函数。**不 dot-source lib.ps1** —— 那个会编译整套键鼠注入
# （mouse_event / keybd_event / SetCursorPos），而这个脚本对外宣称"只读、不点鼠标"。
#
# ⚠️ SetProcessDPIAware 不能省：原来它是 lib.ps1 在 dot-source 时顺带调的，
# 删掉 lib.ps1 后进程就不再是 DPI-aware，而下面所有像素阈值都是按**物理像素**标定的。
if (-not ('ThsWin32.Native' -as [type])) {
    Add-Type -Namespace ThsWin32 -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
'@
}
try { [ThsWin32.Native]::SetProcessDPIAware() | Out-Null } catch { }

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$script:warns = @()
$script:missing = @()
$script:restored = $false
$script:visError = 0     # 有多少个元素在读属性时抛了异常（读不到 ≠ 不存在）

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
    } catch {
        # 元素在界面重绘时会抛 ElementNotAvailableException。
        # 这条计数很重要：不数的话，"UIA 整体读挂了"和"界面真的没内容"输出一模一样。
        $script:visError++
        return $null
    }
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
function Emit-Result($data, [bool]$ok, [string]$err) {
    if ($Json) {
        $meta = [ordered]@{
            ok             = $ok
            at             = (Now-At)
            source         = 'uia:state'
            windowRestored = $script:restored
            warnings       = @($script:warns)
            missing        = @($script:missing)
            status         = (Get-ResultStatus $ok)
            degraded       = (@($script:warns).Count -gt 0 -and @($script:missing).Count -eq 0)
            why            = (Get-ResultWhy $ok)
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
    account   = [ordered]@{}
    grids     = @()
    indices   = @()
    textCount = 0
    editCount = 0
}

try {
    $a = Get-AppWindow
    if (-not $a) {
        Out-Line 'ERR:NO_WINDOW'
        Emit-Result $data $false 'NO_WINDOW 找不到同花顺期货通窗口（happ.exe 没开或没登录）'
    }
    $h = $a.Handle
    $win = $a.El

    $wasIconic = [bool][ThsWin32.Native]::IsIconic($h)
    if ($wasIconic) {
        [ThsWin32.Native]::ShowWindow($h, 9) | Out-Null
        Start-Sleep -Milliseconds 900
        $script:restored = $true
        $script:warns += '窗口曾最小化，已尝试还原'
        Out-Line 'WINDOW restored_from_minimized'
    }
    # 还原是「尝试」，不是「成功」——重新问一次，别把"我以为"写进结构化数据
    $stillIconic = [bool][ThsWin32.Native]::IsIconic($h)
    if ($wasIconic -and $stillIconic) {
        $script:warns += '还原失败，窗口仍是最小化（读到的可能不全）'
    }

    $r = $win.Current.BoundingRectangle
    $texts = Get-VisualTexts $win
    $edits = Get-VisualEdits $win

    $data.window = [ordered]@{
        iconic  = $stillIconic
        enabled = [bool]$win.Current.IsEnabled
        width   = [int]$r.Width
        height  = [int]$r.Height
        x       = [int]$r.X
        y       = [int]$r.Y
    }
    $data.textCount = $texts.Count
    $data.editCount = $edits.Count
    if ($Full) { $data.texts = @($texts | Sort-Object Y, X | ForEach-Object { [ordered]@{ x = $_.X; y = $_.Y; name = $_.Name } }) }

    Out-Line ('WIN iconic={0} enabled={1} rect={2}x{3} texts={4} edits={5}' -f `
        [int]$stillIconic, [int]$win.Current.IsEnabled, [int]$r.Width, [int]$r.Height, $texts.Count, $edits.Count)

    # 「读挂了」和「界面空白」必须分得开
    if ($script:visError -gt 0) {
        $script:warns += ('{0} 个元素读取时抛异常（界面在重绘/元素已失效）' -f $script:visError)
    }
    if ($texts.Count -eq 0) {
        # 窗口最小化时 FindAll 返回 0 个元素但**不抛异常**，visError 是 0——
        # 所以这里不能靠 visError 判断，空读一律当失败：宁可报错，也别给一个"看着正常"的空状态。
        if ($script:visError -gt 0) { $script:warns += '一个文本都没读到，且伴随读取异常' }
        Out-Line 'ERR:EMPTY_UI 一个文本都没读到'
        Emit-Result $data $false 'EMPTY_UI 一个文本都没读到（窗口最小化/被完全遮挡，或界面没加载完）'
    }

    $panel = Find-Panel $texts
    if (-not $panel) {
        Out-Line 'PANEL none (底部「期货下单」面板没展开，或界面不在下单页)'
        $script:warns += 'PANEL none：下单面板没展开'
    } else {
        $ePin = Find-EditBelow $edits $panel.Pin
        $eLots = Find-EditBelow $edits $panel.Lots
        $ePrice = Find-EditBelow $edits $panel.Price

        # Edit 里可能是**占位文字**（实测价格框会显示「最新价」三个字），不能原样当数据给出去
        $codeRaw = if ($ePin) { [string]$ePin.Value } else { '' }
        $lotsRaw = if ($eLots) { [string]$eLots.Value } else { '' }
        $priceRaw = if ($ePrice) { [string]$ePrice.Value } else { '' }
        $code = if ($codeRaw -match '^[A-Za-z]+\d+$') { $codeRaw } elseif ($codeRaw -eq '') { '?' } else { '' }
        $lots = if ($lotsRaw -match '^\d+$') { $lotsRaw } else { '' }
        $price = if ($priceRaw -match '^\d+(\.\d+)?$') { $priceRaw } else { '' }
        if ($codeRaw -and $code -eq '') { $script:missing += ('面板品种框里是提示文字「{0}」，不是合约' -f $codeRaw) }
        # 价格框空着显示占位「最新价」是**正常状态**（留空 = 按市价），不是缺数据，也**不报 warning**。
        # 改成字段：price=null + priceMode='market'，调用方一眼知道该按市价算。
        $priceMode = if ($price -ne '') { 'limit' } elseif ($priceRaw -eq '' -or $priceRaw -like '*最新价*') { 'market' } else { 'placeholder' }
        if ($lotsRaw -and $lots -eq '') { $priceMode = $priceMode }   # 手数占位不影响 priceMode

        $data.panel = [ordered]@{ code = $code; lots = $lots; price = $(if ($price -ne '') { $price } else { $null }); priceMode = $priceMode }
        Out-Line ('PANEL code={0} lots={1} price={2} mode={3}' -f $code, $lots, $(if ($price) { $price } else { '(市价)' }), $priceMode)

        # 合约名/规格：用**内容锚**，不靠像素带。
        # 实测（150% DPI）：按钮里有 120x2 的空 Text 排在前面，按"带状区间 + 按 Y 取第一个"
        # 会被空串占位、静默跳过；而规格行「*沪金 每手1000克 保证金…」是稳定的文本特征。
        $specText = $texts | Where-Object { $_.Name -match '每手.*保证金' } | Select-Object -First 1
        if ($specText) {
            $data.spec = $specText.Name
            Out-Line ('SPEC {0}' -f $data.spec)
            # 合约名 = 规格正上方、X 对齐的最近一行
            # 注意 @()：单元素管道结果会被展开成标量，标量的 .Count 是 $null，
            # 直接写 `if ($cand.Count -gt 0)` 会永远为假（这个坑真踩到了）
            $cand = @($texts | Where-Object {
                    $_.Name -ne '' -and $_.Name -notmatch '^≤' -and $_.Name -ne '品种' -and
                    [math]::Abs($_.X - $specText.X) -le 8 -and
                    ($specText.Y - $_.Y) -gt 0 -and ($specText.Y - $_.Y) -le 75
                } | Sort-Object { $specText.Y - $_.Y })
            if ($cand.Count -gt 0) {
                $data.contract = $cand[0].Name
                Out-Line ('CONTRACT {0}' -f $data.contract)
            }
        } else {
            $script:missing += '规格行没匹配到「每手…保证金」，合约名也没拿到（面板结构可能变了）'
        }

        # 按钮先找出来，买价/卖价要靠它锚定
        $btnDefs = @(
            @{ Tag = 'buy';   Re = '^(买多|加多)$' },
            @{ Tag = 'sell';  Re = '^(卖空|锁仓|加空)$' },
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

        # 从按钮文字**推断持仓方向**——这不是缺数据，是读到了另一种状态。
        #   平空 / 加空  → 持空单
        #   平多 / 加多  → 持多单
        #   平仓（不带多空）→ 无持仓
        # 有持仓时界面上本来就没有「买多」，所以"买价读不到"不是缺失，是方向决定的结构差异。
        $closeLabel = if ($btns['close']) { $btns['close'].Name } else { '' }
        $boughtLabel = if ($btns['buy']) { $btns['buy'].Name } else { '' }
        $direction = if ($closeLabel -match '空' -or $boughtLabel -match '加空') { 'short' }
        elseif ($closeLabel -match '多' -or $boughtLabel -match '加多') { 'long' }
        elseif ($closeLabel) { 'flat' }
        else { 'unknown' }
        $data.direction = $direction
        Out-Line ('DIRECTION {0}  (close=「{1}」 buy=「{2}」)' -f $direction, $closeLabel, $boughtLabel)

        $buyP = Get-PriceAbove $texts $btns['buy'] 160
        $sellP = Get-PriceAbove $texts $btns['sell'] 160
        $byPos = $false
        if (-not $buyP -and -not $sellP) {
            # 两个锚点都没了（有持仓时按钮会整组改名），才退回「按钮行上方那排数字」按 X 排
            $nums = @($texts | Where-Object {
                $_.Name -match '^\d+(\.\d+)?$' -and
                $_.Y -gt ($panel.Pin.Y + 40) -and $_.Y -lt ($panel.Pin.Y + 200) -and
                $_.X -ge ($panel.Pin.X - 60) -and $_.X -le ($panel.Pin.X + 480)
            } | Sort-Object X)
            if ($nums.Count -ge 2) {
                $buyP = $nums[0].Name
                $sellP = $nums[1].Name
                $byPos = $true
            }
        } elseif (-not $buyP -or -not $sellP) {
            # 只缺一边：不瞎补。补错方向比留空更糟——留空至少看得见"这里没数"
            $miss = if (-not $buyP) { '买价' } else { '卖价' }
            $anchorTag = if (-not $buyP) { 'buy' } else { 'sell' }
            # 方向决定的结构差异：空头持仓下本来就没有「买多」，所以缺买价是**正常**的，不报。
            $expectedGap = ($direction -eq 'short' -and -not $buyP) -or ($direction -eq 'long' -and -not $sellP)
            if ($expectedGap) {
                # 什么都不报——这是 direction 已经表达过的信息
            } elseif ($btns[$anchorTag]) {
                $script:missing += ('{0}（按钮「{1}」在，但它上方没读到数字）' -f $miss, $btns[$anchorTag].Name)
            } else {
                $script:missing += ('{0} 读不到，且没有对应的下单按钮（方向={1}）' -f $miss, $direction)
            }
        }
        if ($byPos) { $script:warns += '买卖价靠位置推断（两个按钮都没了，左右顺序可能不是买左卖右）' }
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

        # 账号：三个号（操作 / 比赛 / 高校）切换时**最容易搞错**的东西，只读脚本也应该报。
        # 和 act.ps1 同一套认法：找名字以「模拟交易」开头的按钮，从里面抠 6 位以上的号。
        $acctName = ''
        $btnCond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
        foreach ($b in $win.FindAll($TS::Descendants, $btnCond)) {
            try { if ($b.Current.Name -match '^模拟交易') { $acctName = $b.Current.Name; break } } catch { }
        }
        $acctNum = ''
        if ($acctName -match '(\d{6,})') { $acctNum = $Matches[1] }
        $data.account.acctName = $acctName
        $data.account.acctNum = $acctNum
        if ($acctName) {
            Out-Line ('ACCOUNT {0}' -f $acctName)
        } else {
            $script:missing += '读不到当前账号（界面上没找到「模拟交易…」按钮）——切号后务必确认'
            Out-Line 'ACCOUNT (读不到)'
        }
    }

    # 资金：两段式。先试「标签和值在同一个 Text 节点」，不中再退回「标签节点 + 右边最近的值」。
    # （WPF 把标签和值渲成两个 Text 很常见，只认第一种会一条都读不到）
    $acctSeen = @{}
    foreach ($t in $texts) {
        if ($acctSeen.Count -ge 3) { break }
        $k = $null; $v = $null; $how = $null
        if ($t.Name -match '^(权益|可用资金|资金使用率)[:：]\s*(.+)$') {
            $k = $Matches[1]; $v = $Matches[2].Trim(); $how = 'inline'
        } elseif ($t.Name -match '^(权益|可用资金|资金使用率)[:：]?$') {
            $k = $Matches[1]
            $near = $texts | Where-Object {
                $_.Y -eq $t.Y -and $_.X -gt $t.X -and $_.X -le ($t.X + 240) -and
                $_.Name -match '^[\d.,%+\-]+$'
            } | Sort-Object X | Select-Object -First 1
            if ($near) { $v = $near.Name; $how = 'nearby' }
        }
        if (-not $k -or -not $v) { continue }
        if ($acctSeen.ContainsKey($k)) { continue }
        $acctSeen[$k] = $true
        $data.account[$k] = $v
        Out-Line ('ACCT {0}: {1}' -f $k, $v)
        if ($how -eq 'nearby') { $script:warns += ('{0} 是标签和值分开读的，值取自同行右侧最近数字' -f $k) }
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
    # 「没读到」不等于「有问题」：窗口没最大化时指数本来就抓不全，别写进 warnings 制造疲劳
    if ($data.indices.Count -eq 0) { $script:missing += '底部指数（窗口可能没最大化，或状态栏被遮）' }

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
