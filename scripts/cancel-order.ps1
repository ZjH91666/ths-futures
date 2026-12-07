# cancel-order.ps1 —— 撤掉挂着没成交的委托单
# 用法：-List 只看 / -Cancel -Confirm 撤
param([switch]$List, [switch]$Cancel, [switch]$Confirm, [string]$RiskToken = '')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"
. "$PSScriptRoot\layout.ps1"
. "$PSScriptRoot\risk.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

if ($Cancel) {
    $risk = Get-RiskConfig
    if ($null -eq $risk) { 'ERR:RISK_FILE_BROKEN'; exit 77 }
    if ($risk.mode -ne 'auto') { 'ERR:RISK_READONLY mode={0}' -f $risk.mode; exit 77 }
    if ("$($risk.token)" -ne '' -and $RiskToken -ne $risk.token) { 'ERR:RISK_TOKEN 口令不对（撤单也要带 -RiskToken）'; exit 77 }
}

Enter-ThsLock 'cancel-order' | Out-Null
$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; Exit-ThsLock; exit 1 }
$win = $a.El
Remember-WindowState $a.Handle | Out-Null
if ([ThsWinComm.Native]::IsIconic($a.Handle)) {
    [ThsWinComm.Native]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
}
Focus-App $a.Handle | Out-Null
Start-Sleep -Milliseconds 300

if (-not (Select-Tab $win '委托')) { 'ERR:NO_ORDER_TAB'; Exit-ThsLock; exit 1 }
Start-Sleep -Milliseconds 800

$gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
$tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
$dc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
$bc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)

$grid = $null
foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
    try { if ($g.Current.AutomationId -eq 'QryOrderControl') { $grid = $g; break } } catch { }
}
if (-not $grid) { 'ERR:NO_ORDER_GRID'; Exit-ThsLock; exit 1 }

function Get-OrderItems { @($grid.FindAll($TS::Descendants, $dc)) }

$items = Get-OrderItems
'ORDER_ROWS {0}' -f $items.Count
$i = 0
foreach ($it in $items) {
    $i++
    $vals = @()
    try { foreach ($cell in $it.FindAll($TS::Descendants, $tc)) { $n = [string]$cell.Current.Name; if ($n) { $vals += $n } } } catch { }
    '  {0}. {1}' -f $i, ($vals -join ' | ')
}

if ($items.Count -eq 0) { '没有挂着的委托'; Restore-WindowState | Out-Null; Exit-ThsLock; exit 0 }
if ($List -or -not $Cancel) { Restore-WindowState | Out-Null; Exit-ThsLock; exit 0 }

if (-not $Confirm) {
    'ERR:CANCEL_ORDER_NEEDS_CONFIRM 撤 {0} 张挂单要加 -Confirm' -f $items.Count
    Restore-WindowState | Out-Null; Exit-ThsLock; exit 1
}
'CANCEL_ORDER 即将撤掉 {0} 张挂单' -f $items.Count
Start-Sleep -Seconds 2

# 撤单按钮（委托页签底部）
$cancelBtn = $null
foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
    try {
        $br = $b.Current.BoundingRectangle
        if ($b.Current.Name -eq '撤单' -and [int]$br.Width -gt 0) { $cancelBtn = $br; break }
    } catch { }
}
if (-not $cancelBtn) { 'ERR:CANCEL_BTN_NOT_FOUND'; Restore-WindowState | Out-Null; Exit-ThsLock; exit 1 }

# 点「撤单」→ 会弹**独立顶层窗口**「委托确认」，遍历所有顶层窗找它
function Click-ConfirmDialog {
    # 「委托确认」是独立 HWND，但**不在 UIA 的 RootElement.Children 里**（实测只看到主窗口）。
    # 所以走 EnumWindows 找 HWND，再 FromHandle。
    $dlg = $null
    for ($w = 0; $w -lt 15; $w++) {
        $dlg = Get-WindowElementByTitle '委托确认'
        if ($dlg) { break }
        Start-Sleep -Milliseconds 300
    }
    if (-not $dlg) { return 'NO_DIALOG' }
    $btns = @()
    try { $btns = @($dlg.FindAll($TS::Descendants, $bc)) } catch { }
    foreach ($b in $btns) {
        try {
            if ($b.Current.Name -eq '确定') {
                $ip = $null
                if ($b.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$ip)) {
                    $ip.Invoke()
                    return 'CONFIRMED'
                }
            }
        } catch { }
    }
    return 'DIALOG_NO_BUTTON'
}
$before = $items.Count
for ($k = 0; $k -lt $before; $k++) {
    $cur = Get-OrderItems
    if ($cur.Count -eq 0) { break }
    # 选中第一行（点击）
    $r = $cur[0].Current.BoundingRectangle
    Click-Real ([int]($r.X + $r.Width / 2)) ([int]($r.Y + $r.Height / 2))
    Start-Sleep -Milliseconds 500
    # 点撤单
    Click-Real ([int]($cancelBtn.X + $cancelBtn.Width / 2)) ([int]($cancelBtn.Y + $cancelBtn.Height / 2))
    Start-Sleep -Milliseconds 700
    # 处理确认框
    $prevCount = $cur.Count
    $r2 = Click-ConfirmDialog
    # **等刷新**：点完「确定」后委托表不会立刻更新，直接读会误判成"没减少"。
    # 最多重试 6 次 × 500ms = 3 秒。
    Start-Sleep -Milliseconds 600
    $nowCount = $prevCount
    for ($w = 0; $w -lt 6; $w++) {
        $nowCount = (Get-OrderItems).Count
        if ($nowCount -lt $prevCount) { break }
        Start-Sleep -Milliseconds 500
    }
    # **进度检测**：数量没减少就 fail-fast，别在同一行上空转到最后把后面的单全耽误了
    if ($nowCount -ge $prevCount) {
        'ERR:CANCEL_ORDER_STALLED 第 {0} 轮没减少（{1} -> {2}），停止' -f ($k + 1), $prevCount, $nowCount
        'HINT 最可能是有残留的「委托确认」弹框挡着——先看一眼屏幕并手动关掉'
        Exit-ThsLock
        exit 6
    }
    Start-Sleep -Milliseconds 500
}

$after = (Get-OrderItems).Count
if ($after -gt 0) {
    'ERR:CANCEL_ORDER_UNCONFIRMED 还有 {0} 张没撤掉' -f $after
    Exit-ThsLock; exit 6
}
'CANCEL_ORDER_OK 全部撤完（{0} -> 0）' -f $before
# 写操作不还原窗口（见 common.ps1 的借还规则）
Exit-ThsLock
