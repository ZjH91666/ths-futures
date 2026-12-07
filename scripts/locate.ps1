# -LocateOnly：只读定位，不点击、不改任何东西
# 目的：先验证「按 -Code 找行」选得对不对，再允许它去点
param(
    [string]$Code = '',
    [switch]$All
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"
. "$PSScriptRoot\layout.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
$tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
$dc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)

$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$win = $a.El
Remember-WindowState $a.Handle | Out-Null
if ([ThsWinComm.Native]::IsIconic($a.Handle)) {
    [ThsWinComm.Native]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
}

# 先切到持仓页签
Select-Tab $win $Layout.TabPosition | Out-Null
Start-Sleep -Milliseconds 700

$grid = $null
foreach ($g in $win.FindAll($TS::Descendants, $gc)) {
    try { if ($g.Current.AutomationId -eq $Layout.PositionGrid) { $grid = $g; break } } catch { }
}
if (-not $grid) { 'ERR:NO_POSITION_GRID'; Restore-WindowState | Out-Null; exit 1 }

$items = @($grid.FindAll($TS::Descendants, $dc))
"POSITION_ITEMS {0}" -f $items.Count
''

# 每行：抽 合约号 + rect（不推算任何东西）
$rows = @()
$i = 0
foreach ($it in $items) {
    $i++
    $code = ''
    try {
        foreach ($cell in $it.FindAll($TS::Descendants, $tc)) {
            $n = [string]$cell.Current.Name
            if ($n -match '^[A-Za-z]{1,2}\d{3,4}[PC]?\d*$') { $code = $n; break }
        }
        $r = $it.Current.BoundingRectangle
        $rows += [pscustomobject]@{ Row = $i; Code = $code; Key = (ConvertTo-ContractKey $code); Rect = $r }
        'ROW {0,2}  code={1,-8} key={2,-8} rect=({3},{4} {5}x{6})' -f $i, $code, (ConvertTo-ContractKey $code), [int]$r.X, [int]$r.Y, [int]$r.Width, [int]$r.Height
    } catch {
        "ROW $i  读取失败"
    }
}

if ($Code) {
    ''
    "--- 定位 -Code $Code （key=$(ConvertTo-ContractKey $Code)）---"
    $hit = $rows | Where-Object { $_.Key -eq (ConvertTo-ContractKey $Code) }
    if (-not $hit) {
        'MISS 找不到匹配的行'
        '这是**正确行为**：找不到就拒绝，不退回第一行'
    } elseif (@($hit).Count -gt 1) {
        "AMBIGUOUS 命中 {0} 行（同一品种同月份出现多次？）" -f @($hit).Count
        $hit | ForEach-Object { '  第 {0} 行 {1}' -f $_.Row, $_.Code }
    } else {
        'HIT 第 {0} 行  code={1}  rect=({2},{3} {4}x{5})' -f $hit.Row, $hit.Code, [int]$hit.Rect.X, [int]$hit.Rect.Y, [int]$hit.Rect.Width, [int]$hit.Rect.Height
        '命中点（不点击，只算出来给你看）= {0},{1}' -f ([int]($hit.Rect.X + $hit.Rect.Width / 2)), ([int]($hit.Rect.Y + $hit.Rect.Height / 2))
    }
}

Restore-WindowState | Out-Null
