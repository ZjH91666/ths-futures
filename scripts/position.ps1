# position.ps1 —— 持仓快照（合约/方向/成本/手数/盈亏）
#
# 为什么这么绕：持仓表 QryPositionControl 的行是自绘，UIA 读不到单元格。
# 但右键某行 → 止损止盈 → 设置止损单 的对话框里，**有这一行的完整信息**：
#   合约、方向、可用/持仓、成本价、盈亏、最新价
# 所以逐行右键读一遍再取消，就是"程序化的持仓全貌"。
#
# 用法：
#   powershell -File position.ps1
#   powershell -File position.ps1 -Json      # 机器可读
param([switch]$Json)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

function Get-TextsWithPos($win) {
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $tc)) {
        try {
            $r = $e.Current.BoundingRectangle
            if ([int]$r.Width -gt 0 -and $e.Current.Name) { $out += [pscustomobject]@{ N = $e.Current.Name; X = [int]$r.X; Y = [int]$r.Y } }
        } catch { }
    }
    return $out
}
function Find-MenuItemRect($win, $name) {
    $mc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuItem)
    foreach ($m in $win.FindAll($TS::Descendants, $mc)) {
        try { if ($m.Current.Name -eq $name) { $r = $m.Current.BoundingRectangle; if ([int]$r.Width -gt 0) { return $r } } } catch { }
    }
    return $null
}
function Find-TextRect($win, $name) {
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    foreach ($e in $win.FindAll($TS::Descendants, $tc)) {
        try { if ($e.Current.Name -eq $name) { $r = $e.Current.BoundingRectangle; if ([int]$r.Width -gt 0) { return $r } } } catch { }
    }
    return $null
}
function Close-Dialog($win, $bc) {
    $c = $null
    foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
        try { $r = $b.Current.BoundingRectangle; if ($b.Current.Name -eq '取消' -and [int]$r.Width -gt 0 -and [int]$r.Y -gt 1000) { $c = $r; break } } catch { }
    }
    if (-not $c) { return $false }
    Click-Real ([int]($c.X + $c.Width / 2)) ([int]($c.Y + $c.Height / 2))
    Start-Sleep -Milliseconds 700
    return $true
}

# ---------- 窗口 ----------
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

# ---------- 切到「持仓」页签 ----------
$ti = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
$tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
$tabOk = $false
foreach ($t in $win.FindAll($TS::Descendants, $ti)) {
    try {
        $r = $t.Current.BoundingRectangle
        if ([int]$r.Y -gt 1140 -and [int]$r.Y -lt 1185 -and [int]$r.Width -gt 0) {
            foreach ($c in $t.FindAll($TS::Descendants, $tc)) {
                if ($c.Current.Name -eq '持仓') { $sel = $null; if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sel)) { $sel.Select(); $tabOk = $true } }
            }
        }
    } catch { }
}
Start-Sleep -Milliseconds 900

# ---------- 读持仓表 ----------
$gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
$grid = $null
for ($w = 0; $w -lt 6; $w++) {
    foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
        if ($g.Current.AutomationId -eq 'QryPositionControl') { $grid = $g; break }
    }
    if ($grid) { break }
    Start-Sleep -Milliseconds 400
}
if (-not $grid) { 'ERR:NO_POSITION_GRID'; exit 1 }
$gr = $grid.Current.BoundingRectangle
$gp = $null
if (-not $grid.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gp)) { 'ERR:NO_GRIDPATTERN'; exit 1 }
$rowCount = $gp.Current.RowCount
if (-not $Json) { 'POSITION rows={0}' -f $rowCount }
if ($rowCount -lt 1) { if (-not $Json) { '空仓' }; exit 0 }

# ---------- 逐行右键读 ----------
$bc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
$rowH = 39   # 实测行高（11-28 dump 的 DataItem 高度）
$topPad = 36 # 列头
$all = @()

for ($row = 1; $row -le $rowCount; $row++) {
    $ry = [int]($gr.Y + $topPad + $rowH * ($row - 1) + [math]::Floor($rowH / 2))
    $rx = [int]($gr.X + 300)
    if (-not $Json) { '  [{0}/{1}] 右键 @{2},{3}' -f $row, $rowCount, $rx, $ry }

    [RealIn]::SetCursorPos($rx, $ry) | Out-Null
    Start-Sleep -Milliseconds 250
    [RealIn]::mouse_event(0x0008, 0, 0, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 70
    [RealIn]::mouse_event(0x0010, 0, 0, 0, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 650

    $mi = Find-MenuItemRect $win '止损止盈'
    if (-not $mi) { if (-not $Json) { '    ERR 菜单没出来，跳过这行' }; continue }
    $hx = [int]($mi.X + $mi.Width / 2); $hy = [int]($mi.Y + $mi.Height / 2)
    $sub = $null
    for ($try = 1; $try -le 4; $try++) {
        [RealIn]::SetCursorPos($hx, $hy) | Out-Null; Start-Sleep -Milliseconds 700
        $sub = Find-TextRect $win '设置止损单'
        if ($sub) { break }
        [RealIn]::SetCursorPos($hx + 8, $hy + 3) | Out-Null; Start-Sleep -Milliseconds 120
        [RealIn]::SetCursorPos($hx, $hy) | Out-Null; Start-Sleep -Milliseconds 350
    }
    if (-not $sub) { if (-not $Json) { '    ERR 子菜单没展开，跳过' }; continue }
    $sx = [int]($sub.X + $sub.Width / 2); $sy = [int]($sub.Y + $sub.Height / 2)
    for ($i = 1; $i -le 10; $i++) {
        [RealIn]::SetCursorPos([int]($hx + ($sx - $hx) * $i / 10), [int]($hy + ($sy - $hy) * $i / 10)) | Out-Null
        Start-Sleep -Milliseconds 40
    }
    Start-Sleep -Milliseconds 200
    [RealIn]::mouse_event(0x0002, 0, 0, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 60
    [RealIn]::mouse_event(0x0004, 0, 0, 0, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 1200

    $twp = Get-TextsWithPos $win
    $joined = ($twp | ForEach-Object { $_.N }) -join ' | '

    $contract = ''
    if ($joined -match '([A-Za-z]{1,2}\d{3,5})\s+([^\s|]+)') { $contract = $Matches[1] + ' ' + $Matches[2] }
    $dir = ''; $avail = ''; $cost = ''; $pnl = ''
    if ($joined -match '方向：\s*(空头|多头)\s+可用/持仓：\s*(\d+/\d+)手\s+成本价：\s*([\d.]+)\s+盈亏：\s*(-?[\d.]+)') {
        $dir = $Matches[1]; $avail = $Matches[2]; $cost = $Matches[3]; $pnl = $Matches[4]
    }
    $last = ''
    $lbl = $twp | Where-Object { $_.N -eq '最新价：' } | Select-Object -First 1
    if ($lbl) {
        $val = $twp | Where-Object { [math]::Abs($_.Y - $lbl.Y) -le 4 -and $_.X -gt $lbl.X } | Sort-Object X | Select-Object -First 1
        if ($val -and $val.N -match '^[\d.]+$') { $last = $val.N }
    }
    if (-not $last -and $joined -match '最新价：\s*([\d.]+)') { $last = $Matches[1] }

    $all += [pscustomobject]@{
        row = $row; contract = $contract; dir = $dir; lots = $avail; cost = $cost; pnl = $pnl; last = $last
    }
    Close-Dialog $win $bc | Out-Null
    Start-Sleep -Milliseconds 400
}

# ---------- 输出 ----------
if ($Json) {
    $all | ConvertTo-Json -Compress
} else {
    ''
    '行 合约                方向 持仓    成本      盈亏        最新'
    foreach ($x in $all) {
        '{0}  {1,-18} {2,-4} {3,-7} {4,-9} {5,-11} {6}' -f $x.row, $x.contract, $x.dir, $x.lots, $x.cost, $x.pnl, $x.last
    }
    'COUNT {0}' -f $all.Count
}
