# 同花顺期货通 · 文字层下单器
# 分工：填字段走 ValuePattern（后台即可，不抢前台、不用键盘、不碰坐标）
#       只有「点买多/卖空/平仓」那一下需要贴前台；确认框「确定」是 Button，InvokePattern 点
# 铁律（拆成两句，合起来会被误读）：
#       成交与否，只有 app 是真相（它负责执行）；价格离不离谱，只有外部源能回答（app 里没有可读的盘口）。
# 用法:
#   powershell -File act.ps1 -Code MA2701 -Lots 1 -Price 3200 -Action dry
#   powershell -File act.ps1 -Action buy -AutoConfirm
#   powershell -File act.ps1 -Action close -Lots 1 -AutoConfirm
param(
    [string]$Code = '',
    [int]$Lots = 0,
    [string]$Price = '',
    [ValidateSet('dry', 'buy', 'sell', 'close')]
    [string]$Action = 'dry',
    [switch]$AutoConfirm,
    [switch]$KeepFocus,
    [double]$MaxSlippagePct = 0.2,
    [int]$MaxTicks = 3,
    [double]$MaxLimitDevPct = 3,
    [int]$MaxQuoteAgeSec = 5,
    [double]$MaxMarginPct = 10,
    [ValidateSet('test','real')]
    [string]$Mode = 'test',
    [switch]$Limit,
    [switch]$Force,
    [string]$RiskToken = ''
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

function Get-Texts($win) {
    $c = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $c)) {
        try {
            $r = $e.Current.BoundingRectangle
            if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X)) { continue }
            if ($r.Width -le 0) { continue }
            if ($r.X -lt 0 -or $r.Y -lt 0) { continue }
            if ($e.Current.IsOffscreen) { continue }
            $out += [pscustomobject]@{
                Name = $e.Current.Name; X = [int]$r.X; Y = [int]$r.Y; W = [int]$r.Width; H = [int]$r.Height
            }
        } catch { }
    }
    return $out
}

function Get-Edits($win) {
    $c = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $c)) {
        try {
            $r = $e.Current.BoundingRectangle
            if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X)) { continue }
            if ($r.Width -le 0) { continue }
            if ($r.X -lt 0 -or $r.Y -lt 0) { continue }
            $vp = $null
            $val = ''
            if ($e.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { $val = $vp.Current.Value }
            $out += [pscustomobject]@{
                El = $e; X = [int]$r.X; Y = [int]$r.Y; W = [int]$r.Width; H = [int]$r.Height
                Value = $val; Vp = $vp; Enabled = $e.Current.IsEnabled
            }
        } catch { }
    }
    return $out
}

function Find-Panel($texts) {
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

function Set-Value($el, $text) {
    $vp = $null
    if (-not $el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { return $false }
    try { $vp.SetValue($text) } catch { return $false }
    Start-Sleep -Milliseconds 180
    return ($vp.Current.Value -eq $text)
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

# 下单面板上的两个价格（买多/卖空按钮上方），这是 app 自己的盘口
# ⚠️ **这个函数返回的不是盘口**，是面板区域里"最新、最靠上的两个纯数字"——
#    实测就是「买多/卖空」按钮面上印的填单价。名字原来叫 Get-AppBookPrice，
#    骗过调用方，导致 PRICE_CHECK 拿自己的填价校验自己（永远通过）。
#    现在改名 Get-PanelNumbers 并只用于"看面板上现在显示什么"，**不许用来校验价格**。
function Get-PanelNumbers($texts, $panel) {
    $numRe = '^\d+(\.\d+)?$'
    $nums = @($texts | Where-Object {
        $_.Name -match $numRe -and
        $_.Y -gt ($panel.Pin.Y + 40) -and $_.Y -lt ($panel.Pin.Y + 200) -and
        $_.X -ge ($panel.Pin.X - 60) -and $_.X -le ($panel.Pin.X + 480)
    } | Sort-Object X)
    if ($nums.Count -lt 2) { return $null }
    return [pscustomobject]@{ Buy = $nums[0].Name; Sell = $nums[1].Name }
}

. "$PSScriptRoot\ticks.ps1"
. "$PSScriptRoot\risk.ps1"

function Find-ConfirmButton($win, $hwndVal, $procId) {
    $bc = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    # 优先级："确定" 才是提交按钮；"确认" 可能只是标签（实测点了不提交）
    $prefs = @('^确定$', '^确认$', '^是$', '^OK$')
    $scopes = @($win)
    try {
        $pc = New-Object System.Windows.Automation.PropertyCondition($AE::ProcessIdProperty, $procId)
        foreach ($w in $AE::RootElement.FindAll($TS::Children, $pc)) {
            if ($w.Current.NativeWindowHandle -eq $hwndVal) { continue }
            $scopes += $w
        }
    } catch { }
    foreach ($pref in $prefs) {
        foreach ($s in $scopes) {
            try {
                foreach ($b in $s.FindAll($TS::Descendants, $bc)) {
                    if ($b.Current.Name -match $pref -and $b.Current.IsEnabled -and -not $b.Current.IsOffscreen) { return $b }
                }
            } catch { }
        }
    }
    return $null
}

function Invoke-Button($b) {
    $r = $b.Current.BoundingRectangle
    $cx = [int]($r.X + $r.Width / 2); $cy = [int]($r.Y + $r.Height / 2)
    $inv = $null
    if ($b.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$inv)) {
        try { $inv.Invoke(); return "invoke@$cx,$cy" } catch { }
    }
    Click-Real $cx $cy
    return "click@$cx,$cy"
}

# 读某张表的行数（用来做事后回执对比）。找不到表返回 -1，别和"0 行"混。
function Get-GridRowCount($win, [string]$aid) {
    $gc = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
        try {
            if ($g.Current.AutomationId -eq $aid) {
                $gp = $null
                if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) {
                    return [int]$gp.Current.RowCount
                }
                return -1
            }
        } catch { }
    }
    return -1
}

# 找到那个"面板日志"大 Edit（宽度>=300 且高>=20，实测日志框是 482x24）
function Get-LogBox($win) {
    $pe = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
    foreach ($e in $win.FindAll($TS::Descendants, $pe)) {
        try {
            $r = $e.Current.BoundingRectangle
            if ([int]$r.Width -ge 300 -and [int]$r.Height -ge 20) { return $e }
        } catch { }
    }
    return $null
}

function Read-LogBox($el) {
    if ($null -eq $el) { return '' }
    try {
        $vp = $null
        if ($el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { return [string]$vp.Current.Value }
    } catch { }
    return ''
}

# ---------------- main ----------------
# 互斥：act 和 stop 都会动面板并点击。两条同时跑 = 一个读到 200 手空仓、另一个已经平掉了，
# 第一条的 close 就变成反向开仓。抢不到锁直接 exit 9（不是警告——是这一轮不跑）。
Enter-ThsLock 'act' | Out-Null

# 所有 exit 都要释放锁：exit 在 try 里会触发 finally（PS 5.1 实测），
# 以前 27 个 exit 只有最后一行放锁，同进程连跑两条会撞 LOCK_BUSY。
try {
$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$h = $a.Handle
$win = $a.El
$hwndVal = $h.Current.NativeWindowHandle
$pid_app = $a.Pid

if ([RealIn]::IsIconic($h)) {
    [RealIn]::ShowWindow($h, 9) | Out-Null
    Start-Sleep -Milliseconds 700
    'ACTION restored_from_minimized'
}

$prevFg = Get-ForegroundHandle
$texts = Get-Texts $win
$edits = Get-Edits $win
if ($edits.Count -eq 0) {
    Start-Sleep -Milliseconds 500
    $texts = Get-Texts $win
    $edits = Get-Edits $win
}
'TEXTS={0} EDITS={1} FG_IS_APP={2}' -f $texts.Count, $edits.Count, ([RealIn]::GetForegroundWindow() -eq $h)

$panel = Find-Panel $texts
if (-not $panel) { 'ERR:PANEL_NOT_FOUND (底部「期货下单」没展开)'; exit 1 }
$ePin = Find-EditBelow $edits $panel.Pin
$eLots = Find-EditBelow $edits $panel.Lots
$ePrice = Find-EditBelow $edits $panel.Price
if (-not $ePin -or -not $eLots -or -not $ePrice) { 'ERR:FIELD_NOT_FOUND'; exit 1 }
$curCode = ''
$vpCur = $null
if ($ePin.El.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vpCur)) { $curCode = ([string]$vpCur.Current.Value).Trim() }

# ---- 铁律：真下单必须显式指定品种 ----
# 下单面板会记住上一次的品种（dry 也会改它），靠"它应该还是刚才那个"会下错合约
if ($Action -ne 'dry' -and $Code -eq '') {
    'ERR:CODE_REQUIRED 真下单必须带 -Code；面板会残留上次的品种（现在是 ' + $curCode + '）'
    'ERR 不显式指定品种，就不下这一单'
    exit 6
}

# ---- 账号白名单：比赛号 100043516878 不许动 ----
$acctName = ''
$btnCond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
foreach ($b in $win.FindAll($TS::Descendants, $btnCond)) {
    try { if ($b.Current.Name -match '^模拟交易') { $acctName = $b.Current.Name; break } } catch { }
}
$acctNum = ''
if ($acctName -match '(\d{6,})') { $acctNum = $Matches[1] }
'ACCOUNT {0}' -f $(if ($acctName) { $acctName } else { '?读不到' })
$allowFile = Join-Path $PSScriptRoot 'account-allow.txt'
$acctIsContest = $false
$allow = @()
if (Test-Path $allowFile) {
    foreach ($line in (Get-Content -LiteralPath $allowFile)) {
        $l = $line.Trim()
        if (-not $l -or $l -match '^#') { continue }
        if ($l -match '^(\d{6,})') {
            $num = $Matches[1]
            $allow += $num
            if ($num -eq $acctNum -and $l -match 'contest') { $acctIsContest = $true }
        }
    }
    if ($allow.Count -gt 0) {
        if (-not $acctNum) {
            'WARN 读不到账号，无法确认是否是允许的号'
        } elseif ($allow -notcontains $acctNum) {
            'ERR:ACCOUNT_NOT_ALLOWED {0} 不在白名单 [{1}]' -f $acctNum, ($allow -join ',')
            'ERR 拒绝：改 account-allow.txt 才能放行'
            exit 5
        } elseif ($acctIsContest) {
            'ACCOUNT_OK {0} [contest 强制全校验，-Force 无效]' -f $acctNum
        } else {
            'ACCOUNT_OK {0}' -f $acctNum
        }
    }
}

# ---- 闸门：risk.json（总开关 + 手数/合约/时段/口令）----
$risk = Get-RiskConfig
if ($risk) {
    if ($Force -and -not $AutoConfirm -and $Action -ne 'dry') {
    'ERR:FORCE_NEEDS_AUTOCONFIRM -Force 必须同时带 -AutoConfirm'
    'ERR 别让它变成顺手加一个参数就静默跳过所有校验'
    exit 4
}
if (-not $PSBoundParameters.ContainsKey('MaxTicks')) { $MaxTicks = [int]$risk.maxTicksDev }
    if (-not $PSBoundParameters.ContainsKey('MaxLimitDevPct') -and $risk.maxLimitDevPct) { $MaxLimitDevPct = [double]$risk.maxLimitDevPct }
    if (-not $PSBoundParameters.ContainsKey('MaxMarginPct')) { $MaxMarginPct = [double]$risk.maxMarginPct }
}
Assert-RiskGate -Risk $risk -Action $Action -Code $Code -Lots $Lots -Token $RiskToken

# ---- 主区页签断言（**dry 也要查**）----
# 主区不在「期货」页时，下单面板虽然还画着，但那块的点击会被父容器（自选表/套利页）吞掉——
# 表现是 CLICK 打了但毫无反应，最后报 ORDER_UNCONFIRMED，人看不出真正原因。
# 实测：自选页下点 712,1354（平仓按钮的位置）完全没反应，持仓和委托都不变。
#
# 判据：「自选」页会额外渲染一排 TabItem（自选/自选板块/多品种同列/板块同列/最近浏览），
# 其中「自选」是选中的。只有自选页才出现这一排。
    # ⚠️ 判据必须**只认顶部主菜单的 RadioButton**（实测 Y=3）。
    # 别用 TabItem —— 「期货」页里面还有一排子页签（自选/自选板块/多品种同列/…，实测 Y=51），
    # 其中也有一个叫「自选」且选中。用 TabItem + Y 区间(30~70)会抓到它，
    # 于是主区明明在期货页也报 MAIN_TAB_NOT_FUTURES——假警报，比 bug 更难受。
    # 实测正确状态：RadioButton '期货' Y=3 sel=True / RadioButton '自选' Y=3 sel=False
    $rbCondMain = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::RadioButton)
    $onWatchPage = $false
    foreach ($t in $win.FindAll($TS::Descendants, $rbCondMain)) {
        try {
            if ($t.Current.Name -eq '自选') {
                $r0 = $t.Current.BoundingRectangle
                $sp0 = $null
                if ([int]$r0.Width -gt 0 -and [int]$r0.Y -ge 0 -and [int]$r0.Y -lt 40) {
                    if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sp0) -and $sp0.Current.IsSelected) { $onWatchPage = $true }
                }
            }
        } catch { }
    }
    if ($onWatchPage) {
    'ERR:MAIN_TAB_NOT_FUTURES 主区在「自选」页，下单面板的点击会被父容器吞掉'
    'ERR 先把主区切到「期货」页（点顶部菜单的「期货」），这一单不发了'
    exit 8
}
'MAIN_TAB ok（不在自选页）'

# ---- -Price 格式检查：**无条件**、不依赖行情、不依赖 action ----
# 以前放在 if ($book) 的 elseif 链里，于是行情掉线 / 平仓 / -Force 时根本不查，
# 带空格或千分位的价会静默跳过整个校验、照原样填进价格框。
if ($Price -ne '' -and $Price -notmatch '^\d+(\.\d+)?$') {
    'ERR:PRICE_FORMAT -Price「{0}」不是裸数字（不能带空格/千分位/单位）' -f $Price
    exit 2
}
if ($Action -ne 'dry' -and $risk -and $risk.requireAutoConfirm -and -not $AutoConfirm) {
    'ERR:RISK_CONFIRM risk.json 里 requireAutoConfirm=true，真单必须带 -AutoConfirm'
    exit 77
}

# ---- 第 1 步：指定了合约就先切过去（后面校验要用对的 tick 和盘口）----
$touched = @()
if ($Code -ne '' -and $Code.Trim().ToLower() -ne $curCode.Trim().ToLower()) {
    $contractBefore = Read-TextNear $texts ($panel.Pin.X + 1) ($panel.Pin.Y + 230) 80
    if (-not (Set-Value $ePin.El $Code)) { 'ERR:SET_CODE_FAILED'; exit 1 }
    $touched += "code=$Code"
    Focus-App $h | Out-Null
    Start-Sleep -Milliseconds 150
    # ⚠️ 发 ENTER 前必须确认焦点在**品种输入框**上。
    # ValuePattern 填值不移动焦点；如果焦点还停在「买多」按钮（上一轮点过），
    # 这个 ENTER 就是直接按下了买多 —— 用旧合约旧手数开单，而且发生在所有闸门之前。
    # 更坏的一种：上一轮留下的「委托确认」还开着，ENTER 会替它点「确定」，绕过 -AutoConfirm。
    $fe = $null
    try { $fe = [System.Windows.Automation.AutomationElement]::FocusedElement } catch { }
    $focusOk = $false
    if ($null -ne $fe) {
        try { $focusOk = [System.Windows.Automation.AutomationElement]::Equals($fe, $ePin.El) } catch { }
    }
    if (-not $focusOk) {
        $fgName = if ($null -ne $fe) { $fe.Current.Name } else { '?' }
        'ERR:FOCUS_NOT_ON_CODE 焦点不在品种输入框（当前在「{0}」），拒绝按 ENTER' -f $fgName
        'ERR 按错地方可能直接下单，这一单不发了'
        exit 3
    }
    [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
    $touched += 'pressed_enter'
    # 开盘时 app 加载慢，固定 sleep 不可靠：轮询等 CONTRACT 真的变
      # 轮询"真的切过去了"。
      # ⚠️ 不能只比 CONTRACT 的原始字符串：CONTRACT 是「中文名+月份」（PTA2701），
      # 输入框是代码（TA2701），两者永远不相等；而且 $contractBefore 偶尔会读到输入框的值，
      # 于是切过去了也报 CODE_SWITCH_TIMEOUT。
      # 三个判据任满其一就算加载完：① CONTRACT 变了 ② 输入框已是目标 ③ 月份已对上
      $loaded = $false
      for ($rw = 0; $rw -lt 15; $rw++) {
          Start-Sleep -Milliseconds 400
          $t2 = Get-Texts $win
          $c2 = Read-TextNear $t2 ($panel.Pin.X + 1) ($panel.Pin.Y + 230) 80
          $vpNow = $null
          $inBox = ''
          if ($ePin.El.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vpNow)) { $inBox = ([string]$vpNow.Current.Value).Trim() }
          $c2Month = if ($c2 -match '(\\d{3,4})') { $Matches[1] } else { '' }
          $wantMonth = if ($Code -match '(\\d{3,4})') { $Matches[1] } else { '' }
          $hit = $false
          if ($c2 -and $c2 -ne $contractBefore) { $hit = $true }
          elseif ($inBox -and $inBox -eq $Code -and $c2) { $hit = $true }
          elseif ($c2Month -and $wantMonth -and $c2Month -eq $wantMonth) { $hit = $true }
          if ($hit) { $texts = $t2; $loaded = $true; break }
      }
      if (-not $loaded) {
          # **切合约没完成 = 不许下单**。以前只 WARN 就继续：输入框显示新合约、客户端没加载完，
          # 盘口按新码校验、单子却可能落到旧合约上——而新旧常在白名单里，闸门拦不住。
          $texts = Get-Texts $win
          'ERR:CODE_SWITCH_TIMEOUT 等了 6 秒 CONTRACT 还是「{0}」，没切到 {1}' -f $contractBefore, $Code
          'ERR 面板没切过去就下单 = 可能发到错的合约上，这一单不做了'
          exit 7
      } else {
          'CODE_LOADED {0}' -f (Read-TextNear $texts ($panel.Pin.X + 1) ($panel.Pin.Y + 230) 80)
      }
    $vpCur = $null
    if ($ePin.El.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vpCur)) { $curCode = ([string]$vpCur.Current.Value).Trim() }
}

# ---- 第 2 步：盘口（只能从外部拿）+ 按 tick 校验价格 ----
#
# 分工拆成两句，别合成一句（合起来就会被反过来误读）：
#   成交与否，只有 app 是真相 —— app 负责执行。
#   价格离不离谱，只有外部源能回答 —— app 里没有可读的盘口（自选表自绘、UIA 读不到）。
#
# ⚠️ 原来的 Get-AppBookPrice 名字骗了调用方：它返回的不是"盘口"，是面板上两个数字
#    （按钮面上印的填单价）。拿它校验 = 拿自己的填价校验自己，永远通过。
#    那个函数已改名成 Get-PanelNumbers 并标注"不是盘口"，新的代码不许再用它做校验。
$book = $null
$bookSrc = 'none'
$quoteRefuse = ''          # 非空表示"盘口不可用，必须拒绝"
try {
      # **给子进程加总超时**：起 PowerShell(~300ms) + 网络(新浪 TimeoutSec 15) 最坏 15+ 秒。
      # 在"波动市靠反应"的场景里，这 0.5~15 秒是实打实的窗口——校验通过那一刻价可能已经穿过。
      # 超时即 QUOTE_TIMEOUT 拒绝，不要拖到 15 秒再拿一个过期的价。
      $qtMs = 6000
      $tmpOut = Join-Path $env:TEMP ('ths-q-{0}.json' -f $PID)
      $tmpErr = Join-Path $env:TEMP ('ths-qe-{0}.txt' -f $PID)
      Remove-Item $tmpOut, $tmpErr -Force -ErrorAction SilentlyContinue
      $sp = Start-Process -FilePath 'powershell' -ArgumentList @(
          '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'quotes.ps1'),
          '-Codes', $curCode, '-NoSave', '-NoRoll', '-Json'
      ) -NoNewWindow -PassThru -RedirectStandardOutput $tmpOut -RedirectStandardError $tmpErr
      $finished = $sp.WaitForExit($qtMs)
      if (-not $finished) {
          try { $sp.Kill() } catch { }
          $quoteRefuse = ('QUOTE_TIMEOUT 子进程超过 {0}ms 没返回' -f $qtMs)
          $qOut = @()
      } else {
          $qOut = @(Get-Content -LiteralPath $tmpOut -Encoding UTF8 -ErrorAction SilentlyContinue)
      }
      Remove-Item $tmpOut, $tmpErr -Force -ErrorAction SilentlyContinue
      $qj = if ($qOut.Count -gt 0) { ($qOut -join "`n") | ConvertFrom-Json } else { $null }
      if (-not $qj) {
          if (-not $quoteRefuse) { $quoteRefuse = 'QUOTE_PARSE_FAILED 子进程没输出可解析的 JSON' }
      } elseif (-not $qj.ok) {

        $quoteRefuse = 'QUOTE_SOURCE_DOWN 外部行情源整体失败'
    } elseif (-not $qj.quotes -or @($qj.quotes).Count -eq 0) {
        $quoteRefuse = 'QUOTE_NO_ROW 外部源没返回这个合约'
    } else {
        $q0 = @($qj.quotes)[0]
        $gotCode = ([string]$q0.contract).ToUpper()
        if ($gotCode -and $gotCode -ne $curCode.ToUpper()) {
            $quoteRefuse = ('QUOTE_CONTRACT_MISMATCH 要 {0}，拿到 {1}' -f $curCode, $q0.contract)
        } elseif (-not [string]::IsNullOrWhiteSpace([string]$q0.source) -and [string]$q0.source -eq 'eastmoney') {
            # ③ 缺失即拒：东财没有 BID/ASK，降级就等于没有盘口
            $quoteRefuse = 'QUOTE_NO_BOOK 降级到东财了（东财不提供买卖盘）'
        } else {
            $age = -1
            $ageOk = [int]::TryParse([string]$q0.ageSec, [ref]$age)
            if (-not $ageOk) {
                # 没有时间戳 = 不知道新不新，不能当"最新"（fail-closed）
                $quoteRefuse = 'QUOTE_NO_AGE 源没给报价时间戳'
            } elseif ($age -gt $MaxQuoteAgeSec) {
                # ② 过期即拒：拿 10 分钟前的价校验现在的单，等于没有校验
                $quoteRefuse = ('QUOTE_STALE 报价是 {0} 秒前的（{1}）' -f $age, $q0.quoteTime)
            } else {
                $bb = 0.0; $ss = 0.0
                [void][double]::TryParse([string]$q0.bid, [ref]$bb)
                [void][double]::TryParse([string]$q0.ask, [ref]$ss)
                if ($bb -gt 0 -and $ss -gt 0) {
                    $book = [pscustomobject]@{ Bid = $bb; Ask = $ss }
                    $bookSrc = 'sina'
                } else {
                    $quoteRefuse = ('QUOTE_ONE_SIDED bid={0} ask={1}' -f $q0.bid, $q0.ask)
                }
            }
        }
    }
} catch {
    $quoteRefuse = ('QUOTE_ERROR {0}' -f $_.Exception.Message)
}

if ($book) {
    'QUOTE bid={0} ask={1} src={2} age={3}s' -f $book.Bid, $book.Ask, $bookSrc, $age
} else {
    'QUOTE unavailable: {0}' -f $quoteRefuse
    # ④ fail-closed：非 dry、有价、没 -Force → 拒绝
    # **不填价也要有盘口**：市价单最需要知道的不就是有没有对手盘么。
    # 以前这里带了 $Price -ne ''，于是不填价的单在行情挂掉时照样发出去。
    # contest 账号即使带 -Force 也不许跳过（与 risk.ps1「contest 强制全校验」一致）
    if ($Action -ne 'dry' -and $Action -ne 'close' -and (-not $Force -or $acctIsContest)) {
        'ERR:{0}' -f $quoteRefuse
        'ERR 拿不到新鲜的双边盘口就没法校验价格——这一单不发（确要发加 -Force）'
        exit 2
    }
    'WARN 盘口不可用，价格校验已跳过（dry / close / -Force 放行）'
}

if ($book) {
    if ($Action -eq 'close') {
        'PRICE_CHECK skipped (平仓只求出得去，不卡价格)'
    } elseif ($Limit -and $Price -ne '' -and $Price -match '^\d+(\.\d+)?$') {
        # 挂限价单：不按 tick 卡，按"能不能挂上去"卡（百分比粗筛 + 20 tick 上限）
        # ① 方向别搞反：买进看 Ask，卖出看 Bid
        $ref = if ($Action -eq 'sell') { [double]$book.Bid } else { [double]$book.Ask }
        $devL = [math]::Abs([double]$Price - $ref) / $ref * 100
        $tickL = Get-TickSize $curCode
          if (-not $tickL -or $tickL -le 0) {
              'ERR:TICK_UNKNOWN 品种 {0} 没登记 tick size，算不出偏离几个 tick' -f $curCode
              'ERR 不知道 tick 就不许挂限价单——这一单不发了'
              exit 4
          }
          $ticksL = [math]::Abs([double]$Price - $ref) / $tickL
        'LIMIT_CHECK ref={0} 偏离 {1:N2}% ≈ {2:N0} tick' -f $ref, $devL, $ticksL
        if ($devL -gt $MaxLimitDevPct -or ($ticksL -gt 20)) {
            'ERR:LIMIT_TOO_FAR {0} 偏离盘口 {1:N2}% / {2:N0} tick，太远了（百分比上限 {3}%）' -f $Price, $devL, $ticksL, $MaxLimitDevPct
            exit 2
        }
        # ① 买 > Ask 会立即成交；卖 < Bid 会立即成交
        if ($Action -eq 'buy' -and [double]$Price -gt [double]$book.Ask) {
            'WARN:LIMIT_ABOVE 买价高于卖一，会立即成交（不是挂单）'
        }
        if ($Action -eq 'sell' -and [double]$Price -lt [double]$book.Bid) {
            'WARN:LIMIT_BELOW 卖价低于买一，会立即成交（不是挂单）'
        }
    } elseif ($Price -ne '' -and $Price -match '^\d+(\.\d+)?') {
        # 普通单：按 tick 校验（这段之前被误包进 -Limit 分支，导致普通单完全不校验）
        # ① 买进吃 Ask，卖出吃 Bid —— 拿 buy 去比 Bid 会系统性偏一个价差
        $ref = if ($Action -eq 'sell') { [double]$book.Bid } else { [double]$book.Ask }
        $diffAbs = [math]::Abs([double]$Price - $ref)
        $tickSz = Get-TickSize $curCode
          if (-not $tickSz -or $tickSz -le 0) {
              'ERR:TICK_UNKNOWN 品种 {0} 没登记 tick size，没法按 tick 校验价格' -f $curCode
              'ERR 别去查 UIA——该改的是 ticks.ps1 的 TickMap'
              exit 4
          }
          if ($tickSz -gt 0) {
            $ticks = $diffAbs / $tickSz
            $perLot = 0
            $specNow = Read-TextNear $texts ($panel.Pin.X + 1) ($panel.Pin.Y + 262) 80
            if ($specNow -match '每手([\d.]+)') { $perLot = [double]$Matches[1] }
            if ($perLot -gt 0) {
                $money = $ticks * $tickSz * $perLot
                'PRICE_CHECK 差 {0:N2} 个tick = {1:N2} 元/手 ({2} vs 盘口 {3})' -f $ticks, $money, $Price, $ref
            } else {
                'PRICE_CHECK 差 {0:N2} 个tick ({1} vs 盘口 {2})  [缺每手单位，算不出钱]' -f $ticks, $Price, $ref
            }
            if ($ticks -gt $MaxTicks -and (-not $Force -or $acctIsContest)) {
                'ERR:PRICE_OFF_MARKET {0} vs 盘口 {1} = {2:N1} 个tick > {3}' -f $Price, $ref, $ticks, $MaxTicks
                'ERR 拒绝下单：偏离盘口太多，挂出去不会成交。确要这么做加 -Force'
                exit 2
            }
            'PRICE_CHECK ok（{0:N2} tick <= {1}）' -f $ticks, $MaxTicks
        } else {
            # 没有 tick 表时退回百分比（保底，别让校验整块消失）
            $dev = $diffAbs / $ref * 100
            if ($dev -gt $MaxSlippagePct) {
                'ERR:PRICE_OFF_MARKET {0} vs 盘口 {1} 偏离 {2:N2}% > {3}%' -f $Price, $ref, $dev, $MaxSlippagePct
                exit 2
            }
            'PRICE_CHECK tick=unknown 退回百分比 偏离 {0:N2}%' -f $dev
        }
    }
}

# ---- 第 3 步：填手数和价格（ValuePattern，不抢前台）----
if ($Lots -gt 0) {
    if (-not (Set-Value $eLots.El ([string]$Lots))) { 'ERR:SET_LOTS_FAILED'; exit 1 }
    $touched += "lots=$Lots"
}
if ($Price -ne '') {
    if (-not (Set-Value $ePrice.El $Price)) { 'ERR:SET_PRICE_FAILED'; exit 1 }
    $touched += "price=$Price"
} else {
    # 不填价 = **不动价格框**，面板会保留上一轮的值（app 会记住上次）
    $panelPx = ''
    $vpPx = $null
    if ($ePrice.El.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vpPx)) { $panelPx = $vpPx.Current.Value }
    # 不填价 = **用盘口价填进去**。
    # 既不能留着面板上一轮的残留（实测挂 10706 挂住不成交），
    # 也不能清空（清了没价，单子发不出去，实测 ORDER_UNCONFIRMED）。
    if ($Limit) {
        # **-Limit 不带 -Price 是自相矛盾**：挂单必须指定触发价。
        # 以前这里会掉进"用盘口价"的分支 —— 把"我要挂单"静默翻译成"按卖一立即成交"，语义全变了。
        'ERR:LIMIT_NEEDS_PRICE -Limit 必须同时给 -Price'
        'ERR 挂单不指定价格 = 会被当成市价单立即成交，这一单不发了'
        exit 1
    } elseif ($Action -eq 'dry') {
        # dry 只填不点，价格框空着无所谓 —— 不需要盘口
        'PRICE_DRY 不填价（dry 不点按钮）'
        $touched += 'price=(empty,dry)'
    } elseif ($book) {
        $autoPx = if ($Action -eq 'sell') { $book.Bid } else { $book.Ask }
        if (Set-Value $ePrice.El ([string]$autoPx)) {
            'PRICE_AUTO 没给 -Price，用盘口 {0}（{1}）' -f $autoPx, $(if ($Action -eq 'sell') { 'bid' } else { 'ask' })
            $touched += 'price=auto({0})' -f $autoPx
        } else {
            'ERR:SET_AUTO_PRICE_FAILED 填不进盘口价 {0}' -f $autoPx
            exit 1
        }
    } else {
        'ERR:NO_BOOK_FOR_AUTO_PRICE 没给 -Price 又没有盘口，不知道填什么价'
        exit 2
    }
}
'SET {0}' -f ($touched -join ' ')

# ---- 铁律第 3 步：回读，确认真的切到目标合约 ----
$texts = Get-Texts $win
$contract = Read-TextNear $texts ($panel.Pin.X + 1) ($panel.Pin.Y + 230) 80

    # **无条件断言**：面板上的合约必须等于 -Code。
    # 为什么不能只依赖"这一轮切换过了"：exit 7（切合约超时）之后输入框里可能已经是新码，
    # 但客户端实际加载的还是旧合约——下一轮 315 行会认为"已经是这个合约"，
    # 跳过整段切换和超时检查，静默走回"盘口按新码、单子下旧码"的老路。
    if ($Code) {
        # **比「品种 + 月份」两样，只比月份会放过跨品种同月**（FG2701 vs ag2701 都归一成 701）。
        # 面板 CONTRACT 文本只有中文名（实测「沪银2702  1手多仓」），所以中文名要查表。
        $CN2CODE = @{
            '沪银' = 'AG'; '白银' = 'AG'; '沪金' = 'AU'; '黄金' = 'AU'
            '玻璃' = 'FG'; '甲醇' = 'MA'; '纯碱' = 'SA'; '乙二醇' = 'EG'
            'PTA' = 'TA'; '螺纹钢' = 'RB'; '螺纹' = 'RB'; '铁矿石' = 'I'
            '焦煤' = 'JM'; '焦炭' = 'J'; '豆粕' = 'M'; '菜粕' = 'RM'
            '棕榈油' = 'P'; '豆油' = 'Y'; '菜籽油' = 'OI'; '白糖' = 'SR'
            '棉花' = 'CF'; '橡胶' = 'RU'; '原油' = 'SC'; '燃油' = 'FU'
            '沥青' = 'BU'; 'PVC' = 'V'; '聚丙烯' = 'PP'; '塑料' = 'L'
            '尿素' = 'UR'; '苹果' = 'AP'; '红枣' = 'CJ'; '花生' = 'PK'
            '铜' = 'CU'; '铝' = 'AL'; '锌' = 'ZN'; '镍' = 'NI'; '锡' = 'SN'
            '铅' = 'PB'; '不锈钢' = 'SS'; '热卷' = 'HC'; '硅铁' = 'SF'; '锰硅' = 'SM'
        }
        $contractCn = ''
        $contractNum = ''
        if ($contract -match '^([A-Za-z\u4e00-\u9fa5]+)(\d{3,4})') { $contractCn = $Matches[1]; $contractNum = $Matches[2] }
        if (-not $contractNum -and ($contract -match '(\d{3,4})')) { $contractNum = $Matches[1] }
        $codeNum = if ($Code -match '(\d{3,4})') { $Matches[1] } else { '' }
        if (-not $contractNum -or -not $codeNum) {
            # **读不到就拒绝**，不许 WARN 放行（断言在最需要它的时候消失 = 没有断言）
            'ERR:CONTRACT_ASSERT_FAILED 读不到合约文本（contract=[{0}] code=[{1}]）' -f $contract, $Code
            'ERR 读不到就不下单——这一单不发了'
            exit 7
        }
        $cn3 = $contractNum.Substring($contractNum.Length - 3)
        $ck3 = $codeNum.Substring($codeNum.Length - 3)
        if ($cn3 -ne $ck3) {
            'ERR:CONTRACT_MISMATCH 面板上是「{0}」（{1}），-Code 要的是「{2}」（{3}）' -f $contract, $cn3, $Code, $ck3
            'ERR 面板合约对不上就下单 = 可能发到错的合约上，这一单不发了'
            exit 7
        }
        $contractProd = if ($contractCn -and $CN2CODE.ContainsKey($contractCn)) { $CN2CODE[$contractCn] } else { '' }
        $codeProd = if ($Code -match '^([A-Za-z]+)') { $Matches[1].ToUpper() } else { '' }
        if ($contractProd -and $codeProd -and $contractProd -ne $codeProd) {
            'ERR:CONTRACT_PRODUCT_MISMATCH 面板品种「{0}」= {1}，-Code 要的是 {2}' -f $contractCn, $contractProd, $codeProd
            'ERR 跨品种了（月份可能相同，光比月份会放过）——这一单不发了'
            exit 7
        }
        if (-not $contractProd) {
            # **映射不到就拒绝**，不许只比月份就继续——同月跨品种是最常见的误下单场景。
            # 加新品种时把这行错误码里的名字填进 $CN2CODE 就行。
            'ERR:CONTRACT_PRODUCT_UNKNOWN 面板品种「{0}」不在映射表里，确认不了品种' -f $contractCn
            'ERR 别只比月份——同月跨品种会放过。把「{0}」加进 act.ps1 的 $CN2CODE' -f $contractCn
            exit 7
        }
        'CONTRACT_ASSERT ok ({0}{1} == {2})' -f $contractProd, $cn3, $Code
    }

$spec = Read-TextNear $texts ($panel.Pin.X + 1) ($panel.Pin.Y + 262) 80
'CONTRACT {0}' -f $contract
'SPEC {0}' -f $spec

# ---- 主力检查：不是主力就警告（不拒绝，有时特意做远月）----
$curCodeNow = ''
$vpCn = $null
if ($ePin.El.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vpCn)) { $curCodeNow = $vpCn.Current.Value }
# main.csv 现在由 quotes.ps1 写到用户数据目录；老的脚本目录位置继续兼容
$mainDir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'ths-futures' } else { $PSScriptRoot }
$mainFile = if (Test-Path -LiteralPath (Join-Path $mainDir 'main.csv')) { Join-Path $mainDir 'main.csv' } else { Join-Path $PSScriptRoot 'main.csv' }
if (Test-Path $mainFile) {
    if ($curCodeNow) {
        try {
            $m = Import-Csv -LiteralPath $mainFile | Where-Object { $_.Code -eq $curCodeNow } | Select-Object -First 1
            if ($m) {
                if ($m.Main -ne $curCodeNow) {
                    'WARN:NOT_MAIN {0} 不是主力，主力是 {1}  (OI {2} vs {3}，{4})' -f $curCodeNow, $m.Main, $m.MyOi, $m.Oi, $m.Ts
                    'WARN 非主力合约成交量可能清淡；确实要做远月可以忽略'
                } else {
                    'MAIN_OK {0} (OI {1})' -f $curCodeNow, $m.Oi
                }
            }
        } catch { 'WARN main.csv 读取失败' }
    }
} else {
    'WARN 没有 main.csv，判断不了是不是主力（先跑一次 quotes.ps1）'
}

# ---- 铁律第 4 步：手数不能超过保证金能撑住的 ----
# ⚠️ 手数**读不到就拒绝**。以前 TryParse 失败时 $lotsNow 留在 0，而后面全是 `-gt` 比较，
# 0 永远不大于任何上限 → 单笔上限、持仓上限、保证金、RISK_HELD 全部静默失效，
# 但面板里实际备着 50 手，点下去就是 50 手。这是"闸门全在睡觉，单子照发"的那条路。
$lotsNow = 0
$lotsRaw = ''
if ($eLots) {
    $vpL = $null
    if ($eLots.El.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vpL)) {
        $lotsRaw = [string]$vpL.Current.Value
    }
}
if (-not $eLots -or -not [int]::TryParse($lotsRaw, [ref]$lotsNow) -or $lotsNow -le 0) {
    if ($Action -eq 'dry') {
        # dry 的目的就是预览"上限会怎么判"，直接退出反而看不到保证金/规则上限的推算。
        $lotsNow = 0
        'WARN:LOTS_UNREADABLE 读不到面板手数（原始值「{0}」）——下面的手数上限检查已跳过' -f $lotsRaw
    } else {
        'ERR:LOTS_UNREADABLE 读不到面板手数（原始值「{0}」），拒绝执行' -f $lotsRaw
        'ERR 风控看不到手数就没法拦，这种单不许发'
        exit 4
    }
}
'LOTS now={0}' -f $lotsNow
$availNow = -1.0
foreach ($tt in $texts) {
    if ($tt.Name -match '^可用资金[:：]\s*([\d.]+)') {
        if ([double]::TryParse($Matches[1], [ref]$availNow)) { break } else { $availNow = -1.0 }
    }
}
$equityNow = -1.0
foreach ($tt in $texts) {
    if ($tt.Name -match '^权益[:：]\s*([\d.]+)') {
        if ([double]::TryParse($Matches[1], [ref]$equityNow)) { break } else { $equityNow = -1.0 }
    }
}
# -1 = 读不到（和"真的是 0"分开）。资金读不到时保证金闸门会整块跳过，
# 以前连一行日志都没有，用户以为"有上限"，其实一次都没跑。
if ($availNow -lt 0 -or $equityNow -lt 0) {
    'MARGIN_CHECK skipped reason=资金没读出来（可用={0} 权益={1}）' -f $availNow, $equityNow
    if ($Action -ne 'dry') {
        'ERR:FUNDS_UNREADABLE 读不到可用资金/权益，保证金上限没法算，拒绝开仓'
        exit 4
    }
}
$heldNow = 0
if ($contract -match '(\d+)\s*手(多仓|空仓)') { $heldNow = [int]$Matches[1] }
'HELD now={0}手' -f $heldNow

if ($Action -eq 'close') {
    'MARGIN skipped (平仓释放保证金，不按可用资金卡)'
    # ⚠️ 平仓的持仓数**读不到就拒绝**。
    # $posLots 留在 0 时下面整块跳过，而"平仓"在没有持仓时会变成反向开仓——
    # 这是最贵的一种错（自己本来是空仓，平一下变成持多）。
    if ($contract -notmatch '(\d+)\s*手(多仓|空仓)') {
        'ERR:POSITION_UNREADABLE 读不到当前持仓（CONTRACT 是「{0}」），不许平仓' -f $contract
        'ERR 平仓在无持仓时会变成反向开仓，不能猜'
        exit 4
    }
    $posLots = [int]$Matches[1]
    if ($posLots -le 0) {
        'ERR:NO_POSITION 当前持仓 0 手，平仓会变成反向开仓'
        exit 4
    }
    'POSITION {0}手' -f $posLots
    if ($lotsNow -gt $posLots) {
        'ERR:CLOSE_EXCEEDS_POSITION 平{0}手 > 持仓{1}手' -f $lotsNow, $posLots
        exit 4
    }
} elseif ($spec -match '保证金([\d.]+)元') {
    $marginLive = [double]$Matches[1]
    if ($marginLive -gt 0 -and $availNow -gt 0) {
        $handsAcct = [math]::Floor($availNow / $marginLive)
        $handsMine = if ($equityNow -gt 0) { [math]::Floor($equityNow * $MaxMarginPct / 100 / $marginLive) } else { $handsAcct }
        'MARGIN 每手{0}元' -f $marginLive
        '  ACCT_LIMIT 可用{0} -> 账户最多{1}手' -f $availNow, $handsAcct
        '  RULE_LIMIT 权益{0} x {1}% -> 你的规矩最多{2}手' -f $equityNow, $MaxMarginPct, $handsMine
        if ($lotsNow -gt $handsMine) {
            $eqBefore = $equityNow
$avBefore = $availNow
if ($Action -eq 'dry') {
                'WARN:RULE_EXCEEDED 填了{0}手，超过你定的{1}手上限' -f $lotsNow, $handsMine
            } else {
                'ERR:RULE_EXCEEDED {0}手 > 你的规矩{1}手（账户允许{2}手，但规矩更严）' -f $lotsNow, $handsMine, $handsAcct
                exit 4
            }
        } elseif ($lotsNow -gt $handsAcct) {
            $eqBefore = $equityNow
$avBefore = $availNow
if ($Action -eq 'dry') {
                'WARN:MARGIN_OVERRUN 填了{0}手，保证金只撑得住{1}手' -f $lotsNow, $handsAcct
            } else {
                'ERR:NOT_ENOUGH_MARGIN {0}手 > 账户上限{1}手' -f $lotsNow, $handsAcct
                exit 4
            }
        }
    }
}
Assert-RiskHeld -Risk $risk -Action $Action -Lots $lotsNow -HeldBefore $heldNow

    # （APPQUOTE_AFTER 已删：它读的是刚填进去的价，dev 恒约等于 0，是噪音，
    #  还容易让人误以为「面板价已核对」）

$eqBefore = $equityNow
$avBefore = $availNow
if ($Action -eq 'dry') {
    'DRY 只填不点'
} else {
    # 无持仓时是 买多/卖空/平仓；有持仓后会变成 加多/锁仓/平多
    $labelRe = @{ buy = '^(买多|加多)$'; sell = '^(卖空|锁仓)$'; close = '^(平仓|平多|平空)$' }[$Action]
    $btn = $texts | Where-Object {
        $_.Name -match $labelRe -and
        $_.Y -gt ($panel.Pin.Y + 60) -and
        ($_.X - $panel.Pin.X) -ge -60 -and ($_.X - $panel.Pin.X) -le 480
    } | Select-Object -First 1
    if (-not $btn) { 'ERR:BUTTON_NOT_FOUND {0}' -f $labelRe; exit 1 }
    $bx = [int]($btn.X + $btn.W / 2); $by = [int]($btn.Y + $btn.H / 2)
    'CLICK {0} at {1},{2}' -f $btn.Name, $bx, $by
    # 点之前先拍基线：委托表/成交表的行数，**以及整段面板日志**。
    # 日志是在客户端进程里的、跨多次调用持续存在——不存基线的话，
    # 当天第二单起会把上一单的「失败」或「已报」当成这一单的结果。
    $ordBefore = Get-GridRowCount $win 'QryOpenOrderWidget'
    $trdBefore = Get-GridRowCount $win 'QryTradeControl'
    $logBox = Get-LogBox $win
    $logBefore = Read-LogBox $logBox
    'BASELINE orders={0} trades={1} logLen={2}' -f $ordBefore, $trdBefore, $logBefore.Length
    Focus-App $h | Out-Null
    Start-Sleep -Milliseconds 200

    Click-Real $bx $by
    Start-Sleep -Milliseconds 1000

    if ($AutoConfirm) {
        $cb = Find-ConfirmButton $win $hwndVal $pid_app
        if ($cb) {
            'CONFIRM name={0}' -f $cb.Current.Name
            'CONFIRM_CLICKED {0}' -f (Invoke-Button $cb)
            Start-Sleep -Milliseconds 800
        } else {
            'CONFIRM none (可能没确认框，或已直接成交)'
        }
    }
    Start-Sleep -Milliseconds 400
}

# ---- 事后：资金 / 表格行数 / 面板日志 ----
$texts = Get-Texts $win
# 交易记录落盘（复盘算成本用）：委托价能读到，成交价/手续费读不到（成交表行自绘）
if ($Action -ne 'dry') {
    try {
        $eqAfter = 0.0; $avAfter = 0.0
        foreach ($tt in $texts) {
            if ($tt.Name -match '^权益[:：]\s*([\d.]+)') { [void][double]::TryParse($Matches[1], [ref]$eqAfter) }
            if ($tt.Name -match '^可用资金[:：]\s*([\d.]+)') { [void][double]::TryParse($Matches[1], [ref]$avAfter) }
        }
        # 存档也写到用户数据目录（脚本目录可能只读，装 Program Files 时会写失败）
        $outDir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'ths-futures' } else { $PSScriptRoot }
        if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
        $tradesFile = Join-Path $outDir 'trades.csv'
        $rec = [pscustomobject]@{
            ts            = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            account       = $acctNum
            mode          = $Mode
            action        = $Action
            code          = $curCodeNow
            lots          = $lotsNow
            order_price   = $(if ($Price) { $Price } else { 'latest' })
            mkt_bid       = $(if ($book) { $book.Bid } else { '' })
            mkt_ask       = $(if ($book) { $book.Ask } else { '' })
            equity_before = $eqBefore
            equity_after  = $eqAfter
            equity_delta  = [math]::Round($eqAfter - $eqBefore, 2)
            avail_before  = $avBefore
            avail_after   = $avAfter
            note          = '手续费/滑点无法单独读(成交表行自绘)'
        }
        $rec | Export-Csv -LiteralPath $tradesFile -Append -NoTypeInformation -Encoding UTF8
        'TRADE_RECORDED delta={0}' -f $rec.equity_delta
    } catch {
        'WARN trade_record_failed: {0}' -f $_.Exception.Message
    }
}
$seen = @{}
foreach ($t in $texts) {
    if ($t.Name -match '^(权益|可用资金|资金使用率)[:：]' -and -not $seen.ContainsKey($t.Name)) {
        $seen[$t.Name] = $true
        'ACCT {0}' -f $t.Name
    }
}
$gcond = New-Object System.Windows.Automation.PropertyCondition(
    $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
foreach ($g in $win.FindAll($TS::Descendants, $gcond)) {
    $rows = '?'
    try {
        $gp = $null
        if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { $rows = $gp.Current.RowCount }
    } catch { }
    'GRID {0} rows={1}' -f $g.Current.AutomationId, $rows
}
# ---- 事后回执：点下去到底成没成 ----
# 判据必须分开看：
#   表行数是**差分**证据（只信本次增长，-1 表示读不到、一律不算涨）
#   日志是**新增行**证据（基线之后才出现的）
if ($Action -ne 'dry') {
    # 面板日志：只输出这一次新增的部分（整段打印会灌满调用方上下文，还会把旧回执当新回执）
    $logAfter = Read-LogBox $logBox
    $newLog = ''
    if ($logAfter.Length -gt $logBefore.Length -and $logAfter.StartsWith($logBefore)) {
        $newLog = $logAfter.Substring($logBefore.Length)
    } elseif ($logAfter -ne $logBefore) {
        # 日志框滚动了（只保留最后 N 行）——拿不到干净的新增段，就整体当新增、保守处理
        $newLog = $logAfter
        'WARN 日志框内容不是纯追加（可能滚动了），按整段判断'
    }
    foreach ($ln in @($newLog -split "`r?`n" | Where-Object { $_.Trim() -ne '' })) {
        'LOG_NEW {0}' -f $ln.Trim()
    }

    $ordAfter = Get-GridRowCount $win 'QryOpenOrderWidget'
    $trdAfter = Get-GridRowCount $win 'QryTradeControl'
    'AFTER orders={0} trades={1}' -f $ordAfter, $trdAfter

    # -1 = 读不到，不许当成"增长了"（-1 -> 2 会被误判成我下的单）
    $tableGrew = $false
    if ($ordBefore -ge 0 -and $ordAfter -ge 0 -and $ordAfter -gt $ordBefore) { $tableGrew = $true }
    if ($trdBefore -ge 0 -and $trdAfter -ge 0 -and $trdAfter -gt $trdBefore) { $tableGrew = $true }

    $logFail = ($newLog -match '失败|拒绝|错误|废单|无效|不足')
    $logGood = ($newLog -match '已报|成交|委托成功|提交成功')

    # **成交证据优先于失败字样**：表涨了 = 确实有一条新委托/成交落地。
    # 以前 $logFail 排在前面，成交了但日志混进别的失败字样就会谎报"没成" → 人重发 → 双份仓位。
    if ($logFail -and -not $tableGrew -and -not $logGood) {
        'ORDER_FAILED 新增日志里出现失败字样，这一单没成'
        if (-not $KeepFocus -and $prevFg -ne [IntPtr]::Zero) { [RealIn]::ForceForeground($prevFg) | Out-Null }
        exit 5
    } elseif ($tableGrew -or $logGood) {
        'ORDER_OK 委托/成交表有变化或日志有回执，单子确实发出去了'

        # 平仓之后的孤儿止损单：平掉了持仓，但针对它的止损单还挂着。
        # 那张单触发时已经没有持仓可平 → 变成**反向开仓**，而且是客户端发的，risk.ps1 看不见。
        if ($Action -eq 'close') {
            if (Select-Tab $win '损盈单') {
                Start-Sleep -Milliseconds 700
                $orphan = Get-GridRowCount $win 'QryStopOrderWidget'
                if ($orphan -gt 0) {
                    'WARN:ORPHAN_STOP 损盈单里还有 {0} 张，平完仓它们就没人管了' -f $orphan
                    'WARN 如果其中有针对刚平掉这个合约的，触发时会变成反向开仓'
                    'WARN 去「损盈单」看一眼，或者跑 stop.ps1 -List / -Cancel 清掉'
                } else {
                    'STOP_ORDERS rows={0}（没有残留）' -f $orphan
                }
                Select-Tab $win '持仓' | Out-Null
            } else {
                $script:warns += '平仓后没切到损盈单页签，孤儿止损单没检查'
            }
        }
    } else {
        'ORDER_UNCONFIRMED 委托表和成交表都没变化，也没有新日志——不报成功，请手动核对'
        'ORDER_HINT 可能的原因：确认框没点到、下单按钮点偏、客户端弹了别的窗口'
        'ORDER_HINT 这一条绝不代表失败：可能已经发出去了，别重试，先对账'
        if (-not $KeepFocus -and $prevFg -ne [IntPtr]::Zero) { [RealIn]::ForceForeground($prevFg) | Out-Null }
        exit 6
    }
}

if (-not $KeepFocus -and $prevFg -ne [IntPtr]::Zero -and $prevFg -ne $h -and [RealIn]::GetForegroundWindow() -eq $h) {
    [RealIn]::ForceForeground($prevFg) | Out-Null
    'FOCUS_RESTORED'
}
} finally {
    Exit-ThsLock
}
'DONE'
