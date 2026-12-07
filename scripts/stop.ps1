# stop.ps1 —— 给持仓设止损单（右键持仓 → 止损止盈 → 设置止损单）
#
# 已验证（2026-12-04 闭盘，期权持仓）：
#   右键持仓 → 悬停止损止盈 → 设置止损单 → 对话框 → 填触发价 → 创建 → 损盈单出现
#
# 三条硬约束（都踩过）：
#   1. 方向约束：多头 止损价 < 现价；空头 止损价 > 现价。
#      【12-04 修正】填反了界面“创建”按钮点不了，不会静默替换；
#      但“留空”会默认对手价，所以必须读回校验。
#   2. 子菜单 hover 不稳定：要“抖鼠标”再悬停，最多重试 4 次；滑向子菜单要分步移动。
#   3. 菜单里"撤平仓单+账户清仓"就在"止损止盈"下面 49px，点偏=清仓。所以坐标必须从 UIA 现算。
#
# 用法：
#   powershell -File stop.ps1 -Code MA701P -SL 64              # 只填，不创建
#   powershell -File stop.ps1 -Code MA701P -SL 64 -Confirm     # 真创建
#   powershell -File stop.ps1 -Code MA701P -SL 64 -Lots 900 -Confirm
param(
    [string]$Code = '',
    [double]$SL = 0,
    [int]$Lots = 0,
    [switch]$Confirm,
    [switch]$List,
    [switch]$Cancel,
    [switch]$Abort,
    [switch]$TP,
    [switch]$Replace,
    [switch]$CancelAll,
    [int]$Index = 1,
    [switch]$Force,
    [string]$RiskToken = '',
    [ValidateSet('', 'long', 'short')]
    [string]$Direction = ''
)
$ErrorActionPreference = 'Stop'
# -Force（放开并存）和 -Replace（撤旧再设）语义冲突，同时给必须报错，不能静默取一个。
if ($Force -and $Replace) {
    'ERR:FORCE_CONFLICTS_REPLACE -Force（允许并存）和 -Replace（撤旧再设）不能同时给'
    '要并存用 -Force；要替换用 -Replace'
    exit 1
}
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"
. "$PSScriptRoot\layout.ps1"
. "$PSScriptRoot\risk.ps1"
$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
function Find-MenuItemRect($win, $name) {
    $mc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuItem)
    foreach ($m in $win.FindAll($TS::Descendants, $mc)) {
        try {
            if ($m.Current.Name -eq $name) {
                $r = $m.Current.BoundingRectangle
                if ([int]$r.Width -gt 0) { return $r }
            }
        } catch { }
    }
    return $null
}
function Find-TextRect($win, $name) {
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    foreach ($e in $win.FindAll($TS::Descendants, $tc)) {
        try {
            if ($e.Current.Name -eq $name) {
                $r = $e.Current.BoundingRectangle
                if ([int]$r.Width -gt 0) { return $r }
            }
        } catch { }
    }
    return $null
}

# ---------- 对话框锚点 ----------
#
# **别再拿绝对屏幕坐标认控件**（y1000-1200 / y>900 这些）。
# 窗口一移动、一缩放、换屏，全部失效——而失效的表现是"找不到取消按钮 → 模态框留在屏幕上
# 挡住后面所有操作"，比点错更难查。
#
# 用「创建」按钮当锚：它在树里唯一（对话框里只有这一个），而且和「取消」同一行、
# 和「方向 / 手数 / 有效期 / 止损触发价」都在对话框内，相对位置稳定。
function Get-DialogAnchor {
    $btnCond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    foreach ($b in $win.FindAll($TS::Descendants, $btnCond)) {
        try {
            if ($b.Current.Name -eq '创建') {
                $r = $b.Current.BoundingRectangle
                if ([int]$r.Width -gt 0) { return $r }
            }
        } catch { }
    }
    return $null
}

function Close-Dialog {
    # **自包含**：不依赖调用处的 $bc / $winBottom。
    # 用「创建」按钮当锚找同行的「取消」——不再用绝对坐标。
    $anchor = Get-DialogAnchor
    if (-not $anchor) {
        'WARN:CLOSE_DIALOG_NO_ANCHOR 找不到「创建」按钮，对话框可能没开（或布局变了）'
        return
    }
    $btnCond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    $c = $null
    foreach ($b in $win.FindAll($TS::Descendants, $btnCond)) {
        try {
            $br = $b.Current.BoundingRectangle
            if ($b.Current.Name -eq '取消' -and [int]$br.Width -gt 0 -and [math]::Abs([int]$br.Y - [int]$anchor.Y) -le 12) {
                $c = $br
                break
            }
        } catch { }
    }
    if ($c) {
        Click-Real ([int]($c.X + $c.Width / 2)) ([int]($c.Y + $c.Height / 2))
        Start-Sleep -Milliseconds 600
        'dialog closed'
    } else {
        'WARN:CLOSE_DIALOG_NOT_FOUND 找不到同行「取消」按钮（模态框可能还开着，挡住后面所有操作）'
    }
}



function Get-TextsWithPos($win) {
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $tc)) {
        try {
            $r = $e.Current.BoundingRectangle
            $n = $e.Current.Name
            if ([int]$r.Width -gt 0 -and $n) { $out += [pscustomobject]@{ N = $n; X = [int]$r.X; Y = [int]$r.Y } }
        } catch { }
    }
    return $out
}
function Get-AllText($win) {
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $tc)) {
        try {
            $r = $e.Current.BoundingRectangle
            if ([int]$r.Width -gt 0 -and $e.Current.Name) { $out += $e.Current.Name }
        } catch { }
    }
    return $out
}
# ---------- 闸门：真写操作（-Confirm / -Cancel / -Replace）要 mode=auto ----------
$risk = Get-RiskConfig
if ($Confirm -or $Cancel -or $Replace -or $CancelAll) {
    if ($null -eq $risk) { 'ERR:RISK_FILE_BROKEN risk.json 读不出来，拒绝执行'; exit 77 }
    'RISK mode={0} token={1}' -f $risk.mode, $(if ("$($risk.token)" -ne '') { 'on' } else { 'off' })
    if ($risk.mode -ne 'auto') {
        'ERR:RISK_READONLY mode={0}，止损/撤单是写操作，被拒（要放行就把 risk.json 的 mode 改 auto）' -f $risk.mode
        exit 77
    }
    if ("$($risk.token)" -ne '' -and $RiskToken -ne $risk.token) {
        'ERR:RISK_TOKEN 口令不对（要带 -RiskToken）'
        exit 77
    }
}

# ---------- 账号白名单 ----------
# 互斥：只有**会点击**的路径才抢锁（-Confirm / -Cancel / -Replace）。
# -List / -Abort 这类只读分支不拿锁，否则它们早退时会把锁留在那儿。
# 和 act.ps1 抢同一把锁——两边都会动面板。
$needLock = $Confirm -or $Cancel -or $Replace -or $CancelAll
if ($needLock) { Enter-ThsLock 'stop' | Out-Null }

# 所有 exit 都要释放锁：exit 在 try 里会触发 finally（PS 5.1 实测）。
# 以前 22 个 exit 只有最后一行放锁，同进程连跑两条会撞 LOCK_BUSY。
try {
$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$win = $a.El
$winRect = $win.Current.BoundingRectangle
$winBottom = $winRect.Y + $winRect.Height
if ([RealIn]::IsIconic($a.Handle)) { [RealIn]::ShowWindow($a.Handle, 9) | Out-Null; Start-Sleep -Milliseconds 900 }
$acctName = ''
$bc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
    try { if ($b.Current.Name -match '^模拟交易') { $acctName = $b.Current.Name; break } } catch { }
}
$acctNum = ''
if ($acctName -match '(\d{6,})') { $acctNum = $Matches[1] }
$allowFile = Join-Path $PSScriptRoot 'account-allow.txt'
$isContest = $false
if ((Test-Path $allowFile) -and $acctNum) {
    foreach ($line in (Get-Content -LiteralPath $allowFile)) {
        $l = $line.Trim()
        if (-not $l -or $l -match '^#') { continue }
        if ($l -match '^(\d{6,})') {
            if ($Matches[1] -eq $acctNum) {
                if ($l -match 'contest') { $isContest = $true }
                break
            }
        }
    }
}
'ACCOUNT {0}{1}' -f $acctName, $(if ($isContest) { ' [contest]' } else { '' })
# ================= -List / -Cancel =================
function Switch-Tab($name) {
    # 不筛 Y：以前用 `Y 在 1140-1185` 认定"底部那排"，换个窗口高度就筛不到东西。
    # 这些页签名字本来就不重名，全树按文字精确匹配即可。
    $ti2 = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
    $tc2 = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    foreach ($t in $win.FindAll($TS::Descendants, $ti2)) {
        try {
            if ([int]$t.Current.BoundingRectangle.Width -le 0) { continue }
            foreach ($c in $t.FindAll($TS::Descendants, $tc2)) {
                if ($c.Current.Name -eq $name) {
                    $sel = $null
                    if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sel)) {
                        $sel.Select()
                        Start-Sleep -Milliseconds 900
                        return $true
                    }
                }
            }
        } catch { }
    }
    return $false
}
function Get-StopRows {
    $gc2 = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    foreach ($g in $win.FindAll($TS::Descendants, $gc2)) {
        try {
            if ($g.Current.AutomationId -eq 'QryStopOrderWidget') {
                $gp2 = $null
                if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp2)) { return [int]$gp2.Current.RowCount }
            }
        } catch { }
    }
    return -1
}

if ($Abort) {
    # 只关掉当前开着的止损对话框（内联，避免依赖后面才定义的函数）
    $ab = $null
    $anchorAb = Get-DialogAnchor
    foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
        try { $r = $b.Current.BoundingRectangle; if ($b.Current.Name -eq '取消' -and [int]$r.Width -gt 0 -and $anchorAb -and [math]::Abs([int]$r.Y - [int]$anchorAb.Y) -le 12) { $ab = $r; break } } catch { }
    }
    if ($ab) {
        Click-Real ([int]($ab.X + $ab.Width / 2)) ([int]($ab.Y + $ab.Height / 2))
        Start-Sleep -Milliseconds 600
        'ABORT done（已关闭对话框）'
    } else {
        'ABORT 没有开着的对话框'
    }
    exit 0
}

if ($List) {
    if (-not (Switch-Tab '损盈单')) { 'ERR:NO_STOP_TAB'; exit 1 }
    $rows = Get-StopRows
    'STOP_ORDERS rows={0}' -f $rows
    if ($rows -lt 0) {
        'ERR:STOP_ROWS_UNREADABLE 损盈单行数读不到（-1）'
        'ERR 读不到不等于没有——别据此判断没挂止损'
        exit 4
    }
    if ($rows -gt 0) {
        # 行内容自绘读不到，截一张图给人看
        $shotDir = Join-Path $PSScriptRoot 'shots'
        if (-not (Test-Path $shotDir)) { New-Item -ItemType Directory -Path $shotDir | Out-Null }
        $shot = Join-Path $shotDir ('stoplist-{0}.png' -f (Get-Date).ToString('HHmmss'))
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'grab.ps1') -Out $shot | Out-Null
        'SHOT {0}' -f $shot
        'NOTE 行内容自绘，UIA 读不到；具体触发价/手数看这张图'
    } else {
        '没有挂着的损盈单'
    }
    exit 0
}


if ($CancelAll) {
    # 一次清空：很实用，但也是这套工具里最容易"撤完忘了自己没保护"的动作。
    # 三道限制：①必须同时给 -Confirm；②执行前把张数打出来、留 3 秒给人 Ctrl+C；
    #          ③清完回读，行数不为 0 就报 CANCEL_UNCONFIRMED（别报成功）。
    if (-not $Confirm) {
        'ERR:CANCELALL_NEEDS_CONFIRM 一次清空要同时给 -Confirm'
        '用法: stop.ps1 -CancelAll -Confirm'
        exit 1
    }
    if (-not (Switch-Tab '损盈单')) { 'ERR:NO_STOP_TAB'; exit 1 }
    $before = Get-StopRows
    if ($before -lt 0) {
        'ERR:STOP_ROWS_UNREADABLE 损盈单行数读不到（-1），不知道有几张'
        'ERR 读不到不等于没有——fail-closed'
        exit 4
    }
    if ($before -le 0) { '没有可撤的损盈单'; exit 0 }
    'CANCELALL 当前 {0} 张损盈单，即将**全部撤销**' -f $before
    'CANCELALL 3 秒后开始（Ctrl+C 可以中断）'
    Start-Sleep -Seconds 3

    # **保留元素，不只保留 rect**：撤第一行也要用 DataItem 自己的 rect。
    # 以前是 `$sgr.Y + 36 + 19`（几何推算），行高变一点就点偏。
    $gc3 = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    $sgrEl = $null
    foreach ($g in $win.FindAll($TS::Descendants, $gc3)) {
        try { if ($g.Current.AutomationId -eq 'QryStopOrderWidget') { $sgrEl = $g; break } } catch { }
    }
    if (-not $sgrEl) { 'ERR:NO_STOP_GRID'; exit 1 }
    $sgr = $sgrEl.Current.BoundingRectangle
    $dcAll = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)

    for ($round = 0; $round -lt 60; $round++) {
        $now = Get-StopRows
        if ($now -le 0) { break }
        # 永远撤第一行（撤完一行，下面的会顶上来）—— 用那一行自己的 rect
        $curAll = @($sgrEl.FindAll($TS::Descendants, $dcAll))
        if ($curAll.Count -eq 0) { break }
        $r0 = $curAll[0].Current.BoundingRectangle
        Click-Real ([int]($r0.X + $r0.Width / 2)) ([int]($r0.Y + $r0.Height / 2))
        Start-Sleep -Milliseconds 500

        Start-Sleep -Milliseconds 500
        $cancelBtn = $null
        foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
            try {
                $br = $b.Current.BoundingRectangle
                if ($b.Current.Name -eq '取消' -and [int]$br.Width -gt 0 -and
                    [int]$br.Y -gt ([int]$sgr.Y + 200) -and [int]$br.Y -lt ([int]$sgr.Y + 420)) { $cancelBtn = $br; break }
            } catch { }
        }
        if (-not $cancelBtn) { 'ERR:CANCEL_BTN_NOT_FOUND 撤到一半找不到「取消」按钮'; exit 1 }
        Click-Real ([int]($cancelBtn.X + $cancelBtn.Width / 2)) ([int]($cancelBtn.Y + $cancelBtn.Height / 2))
        Start-Sleep -Milliseconds 900
        'CANCELALL 第 {0} 轮，剩 {1} 张' -f ($round + 1), (Get-StopRows)
    }

    $after = Get-StopRows
    if ($after -gt 0) {
        'ERR:CANCEL_UNCONFIRMED 还有 {0} 张没撤掉（可能要确认框，或客户端卡了）' -f $after
        'ERR 别当已经清空'
        exit 6
    }
    'CANCELALL_OK 全部撤完（{0} -> {1}）' -f $before, $after
    'WARN 现在这个账户上**没有任何止损保护**'
    exit 0
}
if ($Cancel) {
    if (-not (Switch-Tab '损盈单')) { 'ERR:NO_STOP_TAB'; exit 1 }
    $before = Get-StopRows
    'STOP_ORDERS before={0}' -f $before
    if ($before -lt 0) {
        'ERR:STOP_ROWS_UNREADABLE 损盈单行数读不到（-1），不知道撤第几行'
        'ERR 读不到不等于没有——fail-closed'
        exit 4
    }
    if ($before -le 0) { '没有可撤的损盈单'; exit 0 }
    # 选中第 $Index 行。
    # **用 DataItem 自己的 rect，不推算行高**——实测行高是 36 不是 39，
    # 推算会选错行（-Cancel -Index 2 撤不掉的原因）。
    $gc3 = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    $sgrEl = $null
    foreach ($g in $win.FindAll($TS::Descendants, $gc3)) {
        try { if ($g.Current.AutomationId -eq 'QryStopOrderWidget') { $sgrEl = $g; break } } catch { }
    }
    if (-not $sgrEl) { 'ERR:NO_STOP_GRID'; exit 1 }
    $sgr = $sgrEl.Current.BoundingRectangle
    $dc3 = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
    $stopItems = @($sgrEl.FindAll($TS::Descendants, $dc3))
    'STOP_ITEMS {0}（要撤第 {1} 行）' -f $stopItems.Count, $Index
    if ($Index -lt 1 -or $Index -gt $stopItems.Count) {
        'ERR:INDEX_OUT_OF_RANGE -Index {0} 超出范围（损盈单 {1} 行）' -f $Index, $stopItems.Count
        exit 1
    }
    $ir = $stopItems[$Index - 1].Current.BoundingRectangle
    'SELECT row={0} rect=({1},{2} {3}x{4})' -f $Index, [int]$ir.X, [int]$ir.Y, [int]$ir.Width, [int]$ir.Height
      Click-Real ([int]($ir.X + $ir.Width / 2)) ([int]($ir.Y + $ir.Height / 2))
      Start-Sleep -Milliseconds 600
      # **回读"选中的是不是这一行"**：点空/点偏就点"取消"会撤掉**另一张**止损，
      # 然后还报 CANCELED ok——静默撤错保护比没撤更危险。
      # 硬校验：能读到 IsSelected 就必须为真；读不到（表自绘、没这个 pattern）就只 WARN——
      # 否则这条改动会让 -Cancel -Index 在自绘表上 100% 拒绝，比"偶尔撤错"更糟。
      $selState = 'unknown'
      try {
          $si = $null
          if ($stopItems[$Index - 1].TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$si)) {
              $selState = if ($si.Current.IsSelected) { 'yes' } else { 'no' }
          }
      } catch { }
      if ($selState -eq 'yes') {
          'SELECT_CONFIRMED row={0}' -f $Index
      } elseif ($selState -eq 'no') {
          'ERR:SELECT_NOT_CONFIRMED 点了第 {0} 行，但没确认它真被选中' -f $Index
          'ERR 不确认就点取消 = 可能撤掉另一张，这一单不撤了'
          exit 6
      } else {
          'WARN:SELECT_UNVERIFIABLE 表不支持 SelectionItemPattern，没法回读选中状态'
          'WARN 只能信点击坐标（DataItem 的 rect 是实测准的），继续'
      }
    $cancelBtn = $null
    foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
        try {
            $br = $b.Current.BoundingRectangle
            # 按钮在损盈单表格下方 200~420px 内（不硬编码绝对 Y，期货/期权 tab 位置不同也不影响）
            if ($b.Current.Name -eq '取消' -and [int]$br.Width -gt 0 -and
                [int]$br.Y -gt ([int]$sgr.Y + 200) -and [int]$br.Y -lt ([int]$sgr.Y + 420)) { $cancelBtn = $br; break }
        } catch { }
    }
    if (-not $cancelBtn) { 'ERR:CANCEL_BTN_NOT_FOUND'; exit 1 }
    Click-Real ([int]($cancelBtn.X + $cancelBtn.Width / 2)) ([int]($cancelBtn.Y + $cancelBtn.Height / 2))
    Start-Sleep -Milliseconds 1200
    $after = Get-StopRows
    'STOP_ORDERS after={0}' -f $after
    if ($after -ge 0 -and $after -lt $before) {
        'CANCELED ok（{0} -> {1}）' -f $before, $after
        exit 0
    } else {
        'ERR:CANCEL_UNCONFIRMED 行数没变（{0} -> {1}），没撤成功' -f $before, $after
        'ERR 别当已经撤了——止损可能还在'
        exit 6
    }
}

if (-not $Code -or $SL -le 0) {
    'ERR: 要么给 -Code + -SL（设止损），要么用 -List / -Cancel'
    exit 1
}

# ---------- 重复止损保护（风险级）----------
# 同合约允许并存多张止损单，触发时会各自平一次；第二张可能变成反向开仓。
# 所以默认：已有任何损盈单就拒绝，必须 -Replace 明确覆盖。
$hadTab = Switch-Tab '损盈单'
if (-not $hadTab) {
    'ERR:STOP_TAB_UNREACHABLE 切不到损盈单页签，重复止损检查做不了'
    'ERR 检查不了就不许建单（fail-closed）'
    exit 4
}
if ($hadTab) {
    $existing = Get-StopRows
    if ($existing -lt 0) {
            Switch-Tab '持仓' | Out-Null
            'ERR:STOP_ROWS_UNREADABLE 损盈单行数读不到（-1），不敢继续'
            'ERR 读不到不是"没有"——fail-closed，这一单不做了'
            exit 4
        }
        if ($existing -gt 0 -and -not $Force) {
        # -Replace 撤的是**全表**（损盈单行自绘读不到合约），多于 1 张时撤全体 = 让别人裸奔。
        if ($Replace -and $existing -gt 1) {
            Switch-Tab '持仓' | Out-Null
            'ERR:REPLACE_AMBIGUOUS 损盈单有 {0} 张，-Replace 会全部撤掉（分不出哪张是哪个合约的）' -f $existing
            'ERR 多于一张时不许用 -Replace：会误撤别人的止损，让那个合约裸奔'
            'ERR 想替换某一张，用 -Cancel -Index N 精确撤，再重设'
            exit 1
        }
        if (-not $Replace -and -not $Force) {
            Switch-Tab '持仓' | Out-Null
            'ERR:STOP_EXISTS 已有 {0} 张损盈单' -f $existing
            'ERR 同合约多张止损可能重复平仓/反向开仓。确要再设，先 -List 看清，或加 -Replace'
            exit 3
        }
        # -Replace：真正撤掉旧的再设新的（不然会并存，两张一起触发就重复平仓）
        'REPLACE 先撤销现有 {0} 张' -f $existing
              # **保留元素，不只保留 rect**——撤旧也要用 DataItem 自己的 rect，
              # 以前是 `$sgrR.Y + 56`（写死第一行），和"给玻璃设止损设到甲醇上"是同一个病。
          $gcR = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
              $sgrElR = $null
              foreach ($g in $win.FindAll($TS::Descendants, $gcR)) {
                  if ($g.Current.AutomationId -eq 'QryStopOrderWidget') { $sgrElR = $g; break }
              }
              $cbtnR = $null
              if ($sgrElR) {
                  $rectR = $sgrElR.Current.BoundingRectangle
                  foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
                      try {
                          $br = $b.Current.BoundingRectangle
                          if ($b.Current.Name -eq '取消' -and [int]$br.Width -gt 0 -and [int]$br.Y -gt ([int]$rectR.Y + 200) -and [int]$br.Y -lt ([int]$rectR.Y + 420)) { $cbtnR = $br; break }
                      } catch { }
                  }
              }
              if ($sgrElR -and $cbtnR) {
                  $dcR = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
                  for ($k = 0; $k -lt $existing; $k++) {
                      $restR = @($sgrElR.FindAll($TS::Descendants, $dcR))
                      if ($restR.Count -eq 0) { break }
                      $r0 = $restR[0].Current.BoundingRectangle
                      Click-Real ([int]($r0.X + $r0.Width / 2)) ([int]($r0.Y + $r0.Height / 2))
                      Start-Sleep -Milliseconds 500
                      Click-Real ([int]($cbtnR.X + $cbtnR.Width / 2)) ([int]($cbtnR.Y + $cbtnR.Height / 2))
                      Start-Sleep -Milliseconds 800
                  }

              # **撤旧必须撤干净才许建新**。只打印不拦 = 旧止损还在 + 新止损建上 = 双止损，
              # 触发时会各自平一次，第二张可能变成反向开仓（这套系统最怕的事）。
              $left = Get-StopRows
              'REPLACE 撤销后剩 {0} 张' -f $left
              if ($left -ne 0) {
                  Switch-Tab '持仓' | Out-Null
                  'ERR:REPLACE_FAILED 想替换，但旧单还剩 {0} 张没撤掉' -f $left
                  'ERR 旧单没撤干净就建新的 = 双止损，触发会重复平仓。这一单不做了'
                  exit 5
              }
          } else {
              Switch-Tab '持仓' | Out-Null
              'ERR:REPLACE_NO_BUTTON 找不到损盈单表格或取消按钮，撤不了旧单'
              'ERR 撤不掉就不许建新的（否则双止损）。这一单不做了'
              exit 5
          }
    }
    Switch-Tab '持仓' | Out-Null
}

# ---------- 先切到「持仓」页签 ----------
# 记一个"创建前的损盈单行数"当基线。没有基线的话，只能判断"至少有一行"——
# 本来就有别的单时，新单没建成也会被当成成功。
$stopBefore = -1
if ($Confirm) {
    if (Switch-Tab '损盈单') {
        Start-Sleep -Milliseconds 600
        $stopBefore = Get-StopRows
        'STOP_BASELINE rows={0}' -f $stopBefore
    } else {
        'WARN 记不到损盈单基线（切不过去），下面只能判"至少有一行"'
    }
    Switch-Tab '持仓' | Out-Null
    Start-Sleep -Milliseconds 500
}
$tcTab = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
foreach ($e in $win.FindAll($TS::Descendants, $tcTab)) {
    try {
        if ($e.Current.Name -eq '持仓') {
            $tr = $e.Current.BoundingRectangle
            if ([int]$tr.Width -gt 0) {
                Click-Real ([int]($tr.X + $tr.Width / 2)) ([int]($tr.Y + $tr.Height / 2))
                Start-Sleep -Milliseconds 700
                break
            }
        }
    } catch { }
}
# ================= -List / -Cancel =================
# ---------- 先切到「持仓」页签 ----------
$gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
$gridEl = $null; $gr = $null
foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
    if ($g.Current.AutomationId -eq 'QryPositionControl') { $gridEl = $g; $gr = $g.Current.BoundingRectangle; break }
}
if (-not $gridEl) { 'ERR:NO_POSITION_GRID'; exit 1 }
$posRows = 0
$gp = $null
if ($gridEl.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { $posRows = $gp.Current.RowCount }
'POSITION rows={0}' -f $posRows
if ($posRows -lt 1) { 'ERR:NO_POSITION (没有持仓，右键菜单里不会有止损止盈)'; exit 1 }
    # ---------- 按 -Code 找到对应持仓行，右键**那一行** ----------
    # 以前这里永远是 `$gr.Y + 56`（第一行），`-Code` 只用于事后校验——
    # 多行持仓时会给错合约设止损（实测：给玻璃设，结果设到了甲醇上）。
    # 持仓表的行内容是可读的（position2 证明了），所以能按 合约号 定位。

    # 用**元素自己的 rect**，不推算行高。
    # 实测行高是 36 不是 39，而且滚动/缩放都会变——推算错一行就点到隔壁合约上。
    # 有身份（DataItem）就用身份，不要退回几何。
    # 定位前**必须**先切到持仓页签——不然 QryPositionControl 不在树里，DataItem 找不到。
    Select-Tab $win $Layout.TabPosition | Out-Null
    Start-Sleep -Milliseconds 600
    'DEBUG code=[{0}] win=[{1}] grid=[{2}]' -f $Code, $(if ($win) { 'ok' } else { 'NULL' }), $Layout.PositionGrid
    $hitItem = Find-PositionItem -Win $win -Code $Code -Layout $Layout -Direction $Direction
    if ($hitItem -and $hitItem.Ambiguous) {
        'ERR:AMBIGUOUS_CONTRACT -Code {0} 匹配到 {1} 行，拒绝执行' -f $Code, @($hitItem.Hits).Count
        @($hitItem.Hits) | ForEach-Object { '  命中: {0} rect=({1},{2})' -f $_.Matched, [int]$_.Rect.X, [int]$_.Rect.Y }
        'ERR 同一合约有多行持仓（锁仓）时，必须用 -Direction long/short 指定方向'
        exit 1
    }
    if (-not $hitItem) {
        'ERR:POSITION_ROW_NOT_FOUND 持仓表里找不到 -Code {0} 对应的行' -f $Code
        'ERR 找不到就拒绝执行，绝不退回第一行——给错合约设止损比不设更危险'
        exit 1
    }
    'TARGET code={0} matched={1} rect=({2},{3} {4}x{5})' -f $Code, $hitItem.Matched, [int]$hitItem.Rect.X, [int]$hitItem.Rect.Y, [int]$hitItem.Rect.Width, [int]$hitItem.Rect.Height
    $px = [int]($hitItem.Rect.X + $hitItem.Rect.Width / 2)
    $py = [int]($hitItem.Rect.Y + $hitItem.Rect.Height / 2)

    Focus-App $a.Handle | Out-Null
    Start-Sleep -Milliseconds 400
    [RealIn]::SetCursorPos($px, $py) | Out-Null
Start-Sleep -Milliseconds 250
  # 右键可能因为窗口没完全到前台而没弹菜单 —— 重试 3 次
  $mi = $null
  for ($rtry = 1; $rtry -le 3; $rtry++) {
      Focus-App $a.Handle | Out-Null
      Start-Sleep -Milliseconds 300
      [RealIn]::SetCursorPos($px, $py) | Out-Null
      Start-Sleep -Milliseconds 250
      [RealIn]::mouse_event(0x0008, 0, 0, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 70
      [RealIn]::mouse_event(0x0010, 0, 0, 0, [IntPtr]::Zero)
      Start-Sleep -Milliseconds 800
      $mi = Find-MenuItemRect $win '止损止盈'
      if ($mi) { 'CONTEXT_MENU ok (try {0})' -f $rtry; break }
      'WARN 右键没弹菜单（第 {0} 次），重试' -f $rtry
      Start-Sleep -Milliseconds 500
  }
  if (-not $mi) { 'ERR:NO_CONTEXT_MENU 右键 3 次都没弹菜单'; Restore-WindowState | Out-Null; exit 1 }

# ---------- 悬停展开子菜单（抖鼠标 + 重试）----------
$hx = [int]($mi.X + $mi.Width / 2); $hy = [int]($mi.Y + $mi.Height / 2)
$sub = $null
for ($try = 1; $try -le 4; $try++) {
    [RealIn]::SetCursorPos($hx, $hy) | Out-Null
    Start-Sleep -Milliseconds 700
    $sub = Find-TextRect $win $(if ($TP) { '设置止盈单' } else { '设置止损单' })
    if ($sub) { break }
    [RealIn]::SetCursorPos($hx + 8, $hy + 3) | Out-Null; Start-Sleep -Milliseconds 120
    [RealIn]::SetCursorPos($hx, $hy) | Out-Null; Start-Sleep -Milliseconds 400
}
if (-not $sub) { 'ERR:SUBMENU_NOT_EXPANDED'; exit 1 }
'SUBMENU ok (try {0})' -f $try
# ---------- 分步滑向「设置止损单」----------
$sx = [int]($sub.X + $sub.Width / 2); $sy = [int]($sub.Y + $sub.Height / 2)
for ($i = 1; $i -le 10; $i++) {
    [RealIn]::SetCursorPos([int]($hx + ($sx - $hx) * $i / 10), [int]($hy + ($sy - $hy) * $i / 10)) | Out-Null
    Start-Sleep -Milliseconds 40
}
Start-Sleep -Milliseconds 200
[RealIn]::mouse_event(0x0002, 0, 0, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 60
[RealIn]::mouse_event(0x0004, 0, 0, 0, [IntPtr]::Zero)
Start-Sleep -Milliseconds 1300
# ---------- 对话框：读方向 / 成本 / 最新价 / 合约 ----------
$texts = Get-AllText $win
$joined = $texts -join ' | '
  # 方向：**从「方向：」下拉的选中项读，不从整窗文本 grep**。
  # 以前 `$joined -match '方向：\s*(空头|多头)'` 会抓到对话框里「持仓详情」那段的第一行（永远是多头），
  # 于是 -Direction short 必然误报 DIALOG_DIR_MISMATCH。实测：右键空单行，下拉默认就是「平空仓」。
  $dir = ''
  $dirLabel = $null
  $anchorDir = Get-DialogAnchor
  $tcDir = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
  foreach ($t in $win.FindAll($TS::Descendants, $tcDir)) {
      try {
          if ($t.Current.Name -eq '方向：') {
              $tr0 = $t.Current.BoundingRectangle
              if ($anchorDir -and [int]$tr0.Y -gt ([int]$anchorDir.Y - 200) -and [int]$tr0.Y -lt ([int]$anchorDir.Y + 50)) { $dirLabel = $tr0; break }
          }
      } catch { }
  }
  if ($dirLabel) {
      $cbDir = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::ComboBox)
      foreach ($el in $win.FindAll($TS::Descendants, $cbDir)) {
          try {
              $er = $el.Current.BoundingRectangle
              if ([int]$er.Y -ge ([int]$dirLabel.Y - 10) -and [int]$er.Y -le ([int]$dirLabel.Y + 45) -and [int]$er.X -gt ([int]$dirLabel.X + 40) -and [int]$er.X -lt ([int]$dirLabel.X + 200)) {
                  $sp = $null
                  if ($el.TryGetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern, [ref]$sp)) {
                      $sel = $sp.Current.GetSelection()
                      if ($sel.Count -gt 0) {
                          $sn = [string]$sel[0].Current.Name
                          if ($sn -match '平空') { $dir = '空头' }
                          elseif ($sn -match '平多') { $dir = '多头' }
                          'DIALOG_DIR_COMBO [{0}] -> {1}' -f $sn, $dir
                      }
                  }
                  break
              }
          } catch { }
      }
  }
  if (-not $dir) {
      if ($joined -match '方向：\s*(空头|多头)') {
          $dir = $Matches[1]
          'WARN:DIALOG_DIR_FALLBACK 下拉没读到，退回整窗文本（可能读到持仓详情那段）'
      }
  }

  # 成本价：**按方向从持仓详情那一段里读**。
  # 原来 `$joined -match '成本价：\s*([\d.]+)'` 抓到的是持仓详情**第一段**（多单），
  # 所以设空单止损时打印的 cost 是多单的成本（实测：dir=空头 cost=10678，空单其实是 10684）。
  $cost = 0.0
  if ($dir) {
      $dirWord = if ($dir -eq '多头') { '多头' } else { '空头' }
      # 持仓详情格式：「方向：多头 ... 成本价：10678 ... ¦方向：空头 ... 成本价：10684」
      if ($joined -match ('方向：' + $dirWord + '[^¦]*?成本价：\s*([\d.]+)')) {
          [void][double]::TryParse($Matches[1], [ref]$cost)
      }
  }
  if ($cost -le 0) {
      if ($joined -match '成本价：\s*([\d.]+)') {
          [void][double]::TryParse($Matches[1], [ref]$cost)
          'WARN:COST_FALLBACK 按方向没找到成本价，退回第一个（可能是另一条腿的）'
      }
  }

$last = 0.0
# 期货的「最新价：」和数值是两个独立 Text，按坐标配对读
$twp = Get-TextsWithPos $win
$lblLast = $twp | Where-Object { $_.N -eq '最新价：' } | Select-Object -First 1
if ($lblLast) {
    $valLast = $twp | Where-Object { [math]::Abs($_.Y - $lblLast.Y) -le 4 -and $_.X -gt $lblLast.X } | Sort-Object X | Select-Object -First 1
    if ($valLast -and $valLast.N -match '^[\d.]+$') { [void][double]::TryParse($valLast.N, [ref]$last) }
}
# 期权是连写：最新价：78.0
if ($last -le 0 -and $joined -match '最新价：\s*([\d.]+)') { [void][double]::TryParse($Matches[1], [ref]$last) }
$null = $null   # 已由坐标法读取
# 对话框标题里的合约
  # 对话框里的合约：**从标题那行读，不用整窗 grep**。
  # 原来 `$joined -match '([A-Z]{1,2}\d{3,4}[PC]?\d*)'` 取的是整窗文本里第一个匹配，
  # 多持仓时可能读到持仓表的合约（现在这条是 exit 2 硬拦，误判 = 误杀正常单）。
  # 对话框标题在 y≈609（实测「ag2702 沪银2702」），持仓表在 y 1200+，按 y 取最小的。
  $dlgCode = ''
  $twpCode = Get-TextsWithPos $win
  # 标题是「代码 + 空格 + 中文品种」（实测 g2702 沪银2702），加这个身份判据，
  # 避免把下单面板/持仓表里的裸合约号当标题。
  $anchorCode = Get-DialogAnchor
  $codeCand = $twpCode | Where-Object { $_.N -match '^([A-Za-z]{1,2}\d{3,4}[PC]?\d*)\s+\S' -and (-not $anchorCode -or [int]$_.Y -lt [int]$anchorCode.Y) } | Sort-Object Y | Select-Object -First 1
  if ($codeCand) {
      # 只取代码部分（$codeCand.N 是整行「ag2702 沪银2702」）
      if ($codeCand.N -match '^([A-Za-z]{1,2}\d{3,4}[PC]?\d*)') { $dlgCode = $Matches[1] } else { $dlgCode = $codeCand.N }
  } else {
      # 标题读不到就退回整窗 grep（标明来源不可靠）
      if ($joined -match '([A-Za-z]{1,2}\d{3,4}[PC]?\d*)') {
          $dlgCode = $Matches[1]
          'WARN:DLGCODE_FALLBACK 标题没读到合约，退回整窗文本（可能读到持仓表）'
      }
  }

'DIALOG dir={0} cost={1} last={2} code={3}' -f $dir, $cost, $last, $dlgCode
    # 指定了 -Direction 时，必须和对话框里选的方向一致——否则止损会设到另一条腿上。
    $wantDir = if ($Direction -eq 'long') { '多头' } elseif ($Direction -eq 'short') { '空头' } else { '' }
    if ($wantDir -and $dir -and $dir -ne $wantDir) {
        'ERR:DIALOG_DIR_MISMATCH 对话框方向是「{0}」，但 -Direction 要的是「{1}」' -f $dir, $wantDir
        'ERR 止损会设到另一条腿上——不做'


        Close-Dialog
        exit 2
    }
if (-not $dir) { 'ERR:CANNOT_READ_DIRECTION 方向下拉读不到'; Close-Dialog; exit 1 }
# 合约校验
    # **读不到合约号就拒绝**：以前 $dlgCode 为空时整段校验被静默跳过（唯一的"读不到却继续干"）。
    # 它自己不会把止损设错合约（选行用身份定位），但叠加"右键点错行 + 标题读不到"就会出问题。
    if ($Code -and -not $dlgCode) {
        'ERR:DIALOG_CODE_UNREADABLE 对话框标题里读不到合约号'
        'ERR 读不到就不做——没法确认这是哪个合约的止损'
        Close-Dialog
        exit 2
    }
    # 用归一化比较（原来的 -like/-match 在正确时也误报、真错时又只 warn——两头不讨好）
    if ($dlgCode -and $Code) {
        if ((ConvertTo-ContractKey $dlgCode) -ne (ConvertTo-ContractKey $Code)) {
            'ERR:DIALOG_CONTRACT_MISMATCH 对话框里是 {0}，但 -Code 是 {1}' -f $dlgCode, $Code
            'ERR 右键可能点错了行——给错合约设止损比不设更危险，不做'
            Close-Dialog
            exit 2
        }
        'CONTRACT_MATCH {0} == {1}' -f $dlgCode, $Code
    }
# 取消对话框的小工具（拒绝/异常时用，别留个开着的框）
# 方向校验（关键）
$ref = $(if ($last -gt 0) { $last } else { $cost })
if ($ref -gt 0) {
    if ($TP) {
        if ($dir -eq '多头' -and $SL -le $ref) {
            'ERR:TP_WRONG_SIDE 多头止盈必须 > {0}，你给的是 {1}' -f $ref, $SL
            Close-Dialog
            exit 2
        }
        if ($dir -eq '空头' -and $SL -ge $ref) {
            'ERR:TP_WRONG_SIDE 空头止盈必须 < {0}，你给的是 {1}' -f $ref, $SL
            Close-Dialog
            exit 2
        }
        'TP_CHECK ok ({0} 止盈 {1} vs 参考价 {2})' -f $dir, $SL, $ref
    } else {
        if ($dir -eq '多头' -and $SL -ge $ref) {
            'ERR:SL_WRONG_SIDE 多头止损必须 < {0}，你给的是 {1}' -f $ref, $SL
            Close-Dialog
            exit 2
        }
        if ($dir -eq '空头' -and $SL -le $ref) {
            'ERR:SL_WRONG_SIDE 空头止损必须 > {0}，你给的是 {1}' -f $ref, $SL
            Close-Dialog
            exit 2
        }
        'SL_CHECK ok ({0} 止损 {1} vs 参考价 {2})' -f $dir, $SL, $ref
    }
} else {
    'WARN 读不到成本/最新价，跳方向校验（谨慎）'
}
# ---------- 填值 ----------
  $anchorEd = Get-DialogAnchor
$pc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
$edits = @()
foreach ($e in $win.FindAll($TS::Descendants, $pc)) {
    try {
        $r = $e.Current.BoundingRectangle
        if ($anchorEd -and [int]$r.Width -gt 0 -and [int]$r.Y -gt ([int]$anchorEd.Y - 400) -and [int]$r.Y -lt ([int]$anchorEd.Y - 60)) {
            $edits += [pscustomobject]@{ El = $e; X = [int]$r.X; Y = [int]$r.Y }
        }
    } catch { }
}
$edits = $edits | Sort-Object Y, X
if ($edits.Count -lt 2) { 'ERR:DIALOG_FIELDS_NOT_FOUND 止损价/手数输入框没找到'; Close-Dialog; exit 1 }
$vpSL = $null; [void]$edits[0].El.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vpSL)
$vpLots = $null; [void]$edits[$edits.Count - 1].El.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vpLots)
$vpSL.SetValue([string]$SL)
Start-Sleep -Milliseconds 300
$edits[0].El.SetFocus()
Start-Sleep -Milliseconds 200
[RealIn]::keybd_event(0x09, 0, 0, [IntPtr]::Zero); [RealIn]::keybd_event(0x09, 0, 2, [IntPtr]::Zero)
Start-Sleep -Milliseconds 400
$readSL = [double]$vpSL.Current.Value
'FILL price: 填 {0} → 读回 {1}' -f $SL, $readSL
if ([math]::Abs($readSL - $SL) -gt 0.0001) {
    # 可能被静默改了
      Close-Dialog   # 统一用锚定版本，不再写第四种判据
    exit 3
}
if ($Lots -gt 0) {
    $vpLots.SetValue([string]$Lots)
    Start-Sleep -Milliseconds 300
    'FILL lots: {0} → 读回 {1}' -f $Lots, $vpLots.Current.Value
}
if (-not $Confirm) {
    'DRY 已填好，没点创建。确认无误后加 -Confirm'
    Close-Dialog
    '（对话框已自动关闭，不会挡住下一次运行）'
    exit 0
}
# ---------- 点创建 ----------
$createBtn = $null
foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
    try { if ($b.Current.Name -eq '创建' -and $b.Current.IsEnabled -and -not $b.Current.IsOffscreen) { $createBtn = $b; break } } catch { }
}
if (-not $createBtn) { 'ERR:CREATE_BTN_NOT_FOUND 找不到创建按钮'; Close-Dialog; exit 1 }
$cr = $createBtn.Current.BoundingRectangle
Click-Real ([int]($cr.X + $cr.Width / 2)) ([int]($cr.Y + $cr.Height / 2))
Start-Sleep -Milliseconds 2200
# ---------- 验证：切到损盈单页签再读行数 ----------
foreach ($e in $win.FindAll($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)))) {
    try {
        if ($e.Current.Name -eq '损盈单') {
            $tr2 = $e.Current.BoundingRectangle
            if ([int]$tr2.Width -gt 0) {
                Click-Real ([int]($tr2.X + $tr2.Width / 2)) ([int]($tr2.Y + $tr2.Height / 2))
                break
            }
        }
    } catch { }
}
Start-Sleep -Milliseconds 900
$stopRows = '?'
foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
    try {
        if ($g.Current.AutomationId -eq 'QryStopOrderWidget') {
            $gpp = $null
            if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gpp)) { $stopRows = $gpp.Current.RowCount }
        }
    } catch { }
}
# ---------- 验证：切到损盈单页签再读行数 ----------
# 用 Select-Tab（UIA），别再点坐标
$tabOk = Switch-Tab '损盈单'
if (-not $tabOk) { 'WARN 没切到「损盈单」页签，下面的行数可能不是损盈单的' }
Start-Sleep -Milliseconds 900
$stopRows = '?'
foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
    try {
        if ($g.Current.AutomationId -eq 'QryStopOrderWidget') {
            $gpp = $null
            if ($g.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gpp)) { $stopRows = $gpp.Current.RowCount }
        }
    } catch { }
}
'STOP_ORDERS rows={0}' -f $stopRows

# ---------- 回执判定 ----------
# 以前不管成没成都打 'DONE' 然后 exit 0。刚创建了一张，损盈单里至少该有一行；
# 一行都没有就是没建成（对话框还开着、按钮点偏、或客户端报错）。
if ($stopRows -eq '?' -or [int]$stopRows -le 0) {
    'ERR:STOP_NOT_CREATED 损盈单里一行都没有，这张止损单可能没建成'
    'ERR 别当成已设：去「损盈单」页签看一眼，或跑 stop.ps1 -List'
    exit 5
}
# 有基线就比基线（本来就有别的单时，这条才是唯一能判断"我这张建成了没"的证据）
if ($stopBefore -ge 0 -and [int]$stopRows -le $stopBefore) {
    'ERR:STOP_UNCONFIRMED 损盈单行数没变（{0} -> {1}），这张止损单可能没设上' -f $stopBefore, $stopRows
    'ERR 别当自己有保护——先跑 stop.ps1 -List 核对'
    exit 6
}
'DONE 止损单触发价应为 {0}，损盈单 {1} -> {2} 行' -f $SL, $stopBefore, $stopRows
} finally {
    if ($needLock) { Exit-ThsLock }
}
