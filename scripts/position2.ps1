# position2.ps1 —— 纯 UIA 直接读持仓表（不碰鼠标、不开对话框）
#
# 2026-12-06 发现：持仓表 QryPositionControl 的行**在 UIA 树里是 DataItem 节点**，
# 单元格是 ControlType.Custom 且 Name 是显示文本。所以压根不需要
# "右键 → 止损止盈 → 读对话框 → 取消" 那条路。
#
# 老的 position.ps1 保留：它能顺带拿到"最新价"（对话框里有），但每行要 3~5 秒且会动鼠标。
# 这个版本毫秒级、完全不动鼠标，但**没有最新价**（要用最新价跑 quotes.ps1 或 position.ps1）。
#
# 输出约定（给 AI 用）：
#   - 表在、0 行  → rows=0，exit 0      （"确实没有持仓"）
#   - 找不到表/列头异常 → ok=false，rows=null，exit 1（"我没看见"，不是"没有"）
#   - JSON 一律走同一个信封 { ok, _meta, rows }，失败时也带 _meta
#
# 用法：
#   powershell -File position2.ps1
#   powershell -File position2.ps1 -Json
param(
    [switch]$Json
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"

# 只要两个窗口函数。不 dot-source lib.ps1 —— 那个会把整套键鼠注入（mouse_event / keybd_event）都编译进来，
# 这个脚本宣称"不动鼠标"，就别把那些东西带进来。
if (-not ('ThsWin32' -as [type])) {
    Add-Type -Namespace ThsWin32 -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);
'@
}

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$script:warns = @()
$script:restored = $false

function Ok($r) {
    if ($null -eq $r) { return $false }
    if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X) -or [double]::IsNaN($r.Width)) { return $false }
    return ($r.Width -gt 0)
}

function Emit-Fail([string]$code, [string]$msg) {
    if ($Json) {
        $p = [pscustomobject]@{
            ok    = $false
            _meta = [pscustomobject]@{
                at       = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
                rows     = $null
                source   = 'uia:QryPositionControl'
                warnings = @(($code + ' ' + $msg))
            }
            rows  = $null
        }
        ConvertTo-Json -InputObject $p -Depth 5
    } else {
        'ERR:{0} {1}' -f $code, $msg
    }
    exit 1
}

$a = Get-AppWindow
if (-not $a) { Emit-Fail 'NO_WINDOW' '找不到同花顺期货通窗口（happ.exe 没开或没登录）' }
$win = $a.El
if ([ThsWin32.Native]::IsIconic($a.Handle)) {
    [ThsWin32.Native]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
    $script:restored = $true
    $script:warns += '窗口曾是最小化，已自动还原'
    'WINDOW restored_from_minimized'
}

$gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
$pos = $win.FindAll($TS::Descendants, $gc) | Where-Object { $_.Current.AutomationId -eq 'QryPositionControl' } | Select-Object -First 1
if (-not $pos) { Emit-Fail 'NO_POSITION_GRID' '找不到持仓表（先切到「持仓」页签；如果页签就在持仓上，那是界面版本变了）' }

# ---------- 列头 ----------
$hc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::HeaderItem)
$cols = @()
foreach ($hh in $pos.FindAll($TS::Descendants, $hc)) {
    $r = $hh.Current.BoundingRectangle
    if (-not (Ok $r)) { continue }
    $nm = $hh.Current.Name
    if (-not $nm) {
        $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
        $t = $hh.FindFirst($TS::Descendants, $tc)
        if ($t) { $nm = $t.Current.Name }
    }
    if (-not $nm) { continue }
    $cols += [pscustomobject]@{ Name = $nm; X = [int]$r.X; W = [int]$r.Width }
}
$cols = @($cols | Sort-Object X)

# 列头一个都没读到 = 拿不到任何字段名，硬输出就是一堆空值，直接算失败
if ($cols.Count -eq 0) { Emit-Fail 'NO_COLUMNS' '持仓表在，但列头一个都读不到（界面结构变了）' }
if ($cols.Count -ne 19) {
    $script:warns += ('认出 {0} 列（预期 19），界面版本可能变了，字段可能对不上' -f $cols.Count)
}

# ---------- 横向滚动检测 ----------
# 单元格是按列头 X 坐标配对的，表横向滚动后列头不动、单元格会移，配出来就串位
$sp = $null
try {
    if ($pos.TryGetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern, [ref]$sp)) {
        if ($sp.Current.HorizontallyScrollable -and $sp.Current.HorizontalScrollPercent -gt 0) {
            $script:warns += ('持仓表已横向滚动（{0:N0}%），列可能错位——先滚回最左再读' -f $sp.Current.HorizontalScrollPercent)
        }
    }
} catch { }

# ---------- 行 ----------
$dc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
$items = @($pos.FindAll($TS::Descendants, $dc))

$out = @()
$idx = 0
foreach ($it in $items) {
    $idx++
    # 一个单元格在 UIA 里是「Custom 外框 + Text 值」两层；空值格只有外框、没有 Text。
    # 值一律在 Text 上，所以只收 Text：既不会重复，也不会把空外框当成值。
    # （操作列有两个 Text：全平 / 反手，按 X 取最左那个）
    $cells = @()
    foreach ($e in $it.FindAll($TS::Descendants, [System.Windows.Automation.Condition]::TrueCondition)) {
        if ($e.Current.ControlType -ne [System.Windows.Automation.ControlType]::Text) { continue }
        $n = $e.Current.Name
        if (-not $n) { continue }
        $r = $e.Current.BoundingRectangle
        if (-not (Ok $r)) { continue }
        $cells += [pscustomobject]@{ X = [int]$r.X; W = [int]$r.Width; Name = $n }
    }

    $row = [ordered]@{ row = $idx }
    foreach ($c in $cols) {
        # 同一列可能匹配到多个 Custom，取 X 最小的那个（最贴近列头起点）
        $hit = @($cells | Where-Object { $_.X -ge ($c.X - 4) -and $_.X -lt ($c.X + $c.W) } | Sort-Object X)
        $row[$c.Name] = if ($hit.Count -gt 0) { $hit[0].Name } else { '' }
    }
    $out += [pscustomobject]$row
}

$meta = [ordered]@{
    ok             = $true
    at             = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
    rows           = $out.Count
    columns        = $cols.Count
    pairing        = 'x-coord'
    source         = 'uia:QryPositionControl'
    windowRestored = $script:restored
    warnings       = @($script:warns)
}

if ($Json) {
    $payload = [pscustomobject]@{ ok = $true; _meta = [pscustomobject]$meta; rows = @($out) }
    ConvertTo-Json -InputObject $payload -Depth 5
    exit 0
}

'POSITION rows={0}  cols={1}  at={2}  (纯 UIA，未动鼠标)' -f $out.Count, $cols.Count, $meta.at
foreach ($w in $script:warns) { 'WARN {0}' -f $w }
if ($out.Count -eq 0) {
    '（没有持仓）'
    'DONE'
    exit 0
}
foreach ($r in $out) {
    '{0} {1} {2} {3}/{4}手  成本 {5}  浮盈 {6} ({7})  保证金 {8}  占比 {9}' -f `
        $r.row, $r.合约号, $r.多空, $r.总仓, $r.可用, $r.开仓均价, $r.逐笔浮盈, $r.浮盈比例, $r.保证金, $r.资金占比
}
'DONE'
