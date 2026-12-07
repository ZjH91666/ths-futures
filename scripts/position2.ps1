# position2.ps1 —— 纯 UIA 直接读持仓表（不碰鼠标、不开对话框）
#
# 2026-12-06 发现：持仓表 QryPositionControl 的行**在 UIA 树里是 DataItem 节点**，
# 每个单元格是「Custom 外框 + Text 值」，值就是 Text 的 Name。
# 所以压根不需要 "右键 → 止损止盈 → 读对话框 → 取消" 那条路。
#
# 老的 position.ps1 保留：它能顺带拿到"最新价"（对话框里有），但每行要 3~5 秒且会动鼠标。
# 这个版本毫秒级、完全不动鼠标，但**没有最新价**（要用最新价跑 quotes.ps1 或 position.ps1）。
#
# 输出约定（给 AI 用，成败同一个信封）：
#   { ok, _meta: { at, rows, columns, pairing, source, windowRestored, warnings }, rows }
#   - 表在、0 行        → ok=true,  rows=0,  exit 0   （"确实没有持仓"）
#   - 找不到表/列头异常  → ok=false, rows=null, exit 1（"我没看见"，不是"没有"）
#   - -Json 模式下 stdout 只有那一个 JSON，别的日志都不许混进去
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
. "$PSScriptRoot\layout.ps1"

# 只要两个窗口函数。不 dot-source lib.ps1 —— 那个会把整套键鼠注入（mouse_event / keybd_event）都编译进来，
# 这个脚本宣称"不动鼠标"，就别把那些东西带进来。
if (-not ('ThsWin32.Native' -as [type])) {
    Add-Type -Namespace ThsWin32 -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);
'@
}

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

# 客户端当前版本的列顺序。加/换列就是这里对不上——比数个数准。
# 2026-12-06 下午实测 21 列（前一版 19，新增 TAS仓位/TAS成本）。
# 对不上只 warn + 记 missing，**不会错位**：映射按列头 X 动态做，多几列照样对。
$EXPECTED_COLUMNS = @($Layout.PositionColumns)

$script:warns = @()
$script:missing = @()
$script:restored = $false

function Now-At { (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz') }

function Ok($r) {
    if ($null -eq $r) { return $false }
    if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X) -or [double]::IsNaN($r.Width)) { return $false }
    return ($r.Width -gt 0)
}

# 成功失败共用一个 _meta 形状，消费方不用写两套字段假设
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
function New-Meta {
    param($Columns, $Pairing, $RowCount, [bool]$Ok)
    [pscustomobject]([ordered]@{
            ok             = $Ok
            at             = (Now-At)
            rows           = $RowCount
            columns        = $Columns
            pairing        = $Pairing
            source         = 'uia:QryPositionControl'
            windowRestored = $script:restored
            warnings       = @($script:warns)
            missing        = @($script:missing)
            status         = (Get-ResultStatus $Ok)
            degraded       = (@($script:warns).Count -gt 0 -and @($script:missing).Count -eq 0)
            why            = (Get-ResultWhy $Ok)
        })
}

function Emit-Fail([string]$code, [string]$msg) {
    $script:warns += ($code + ' ' + $msg)
    if ($Json) {
        $p = [pscustomobject]@{
            ok    = $false
            _meta = New-Meta -Columns $null -Pairing $null -RowCount $null -Ok $false
            rows  = $null
        }
        ConvertTo-Json -InputObject $p -Depth 6
    } else {
        'ERR:{0} {1}' -f $code, $msg
    }
    exit 1
}

$a = Get-AppWindow
if (-not $a) { Emit-Fail 'NO_WINDOW' '找不到同花顺期货通窗口（happ.exe 没开或没登录）' }
$win = $a.El
Remember-WindowState $a.Handle | Out-Null
if ([ThsWin32.Native]::IsIconic($a.Handle)) {
    [ThsWin32.Native]::ShowWindow($a.Handle, 9) | Out-Null
    Start-Sleep -Milliseconds 900
    $script:restored = $true
    $script:warns += '窗口曾是最小化，已自动还原'
    if (-not $Json) { 'WINDOW restored_from_minimized' }   # JSON 模式下 stdout 只许有那一个 JSON
}

$gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
$pos = $win.FindAll($TS::Descendants, $gc) | Where-Object { $_.Current.AutomationId -eq $Layout.PositionGrid } | Select-Object -First 1

# 当前页签可能停在「成交」或「委托」上（别的脚本切走过）——先自己切回「持仓」再找。
# Select-Tab 在 common.ps1 里（底部 TabItem 没名字，文字在子 Text 上，别在别处再抄一遍）。
if (-not $pos) {
    for ($attempt = 0; $attempt -lt 3 -and -not $pos; $attempt++) {
        if (Select-Tab $win '持仓') { Start-Sleep -Milliseconds 800 }
        $pos = $win.FindAll($TS::Descendants, $gc) | Where-Object { $_.Current.AutomationId -eq $Layout.PositionGrid } | Select-Object -First 1
        if (-not $pos) { Start-Sleep -Milliseconds 400 }
    }
}
if (-not $pos) { Emit-Fail 'NO_POSITION_GRID' '找不到持仓表（自动切到「持仓」页签后仍然没有；界面版本可能变了）' }

# ---------- 横向滚动：自己滚回最左，而不是带着错位数据继续读 ----------
$sp = $null
try {
    if ($pos.TryGetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern, [ref]$sp)) {
        if ($sp.Current.HorizontallyScrollable -and $sp.Current.HorizontalScrollPercent -gt 0) {
            $script:warns += ('持仓表原本横向滚动在 {0:N0}%，已自动滚回最左' -f $sp.Current.HorizontalScrollPercent)
            try { $sp.SetScrollPercent(0, -1) } catch { $script:warns += '自动滚回失败，本次列可能错位' }
            Start-Sleep -Milliseconds 250
        }
    }
} catch { }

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

# 列头一个都读不到 = 拿不到任何字段名，硬输出就是一堆空值，直接算失败
if ($cols.Count -eq 0) { Emit-Fail 'NO_COLUMNS' '持仓表在，但列头一个都读不到（界面结构变了）' }

# 列头点过排序后会带箭头（「品种↓」）——那是 UI 状态，不是界面变更，先剥掉再比
$gotNames = @($cols | ForEach-Object { ($_.Name -replace '[\u2193\u2191\u25B2\u25BC]\s*$', '').Trim() })
if (($gotNames -join '|') -ne ($EXPECTED_COLUMNS -join '|')) {
    $script:warns += ('列名/列数与预期不符——预期 [{0}]，实际 [{1}]' -f ($EXPECTED_COLUMNS -join ','), ($gotNames -join ','))
    # 少一列/改个名，那列的值会静默落空——得让调用方知道缺了什么
    $missingCols = @($EXPECTED_COLUMNS | Where-Object { $gotNames -notcontains $_ })
    if ($missingCols.Count -gt 0) { $script:missing += ('持仓表缺列：' + ($missingCols -join '、')) }
}

# ---------- 行 ----------
$dc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
$items = @($pos.FindAll($TS::Descendants, $dc))

# 行虚拟化检测：GridPattern 说有几行，但实体化的 DataItem 更少 —— 说明只读到了可见部分
$declaredRows = $null
try {
    $gridP = $null
    if ($pos.TryGetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern, [ref]$gridP)) { $declaredRows = $gridP.Current.RowCount }
} catch { }
if ($null -ne $declaredRows -and $items.Count -lt $declaredRows) {
    $script:warns += ('表格声明 {0} 行，实际只取到 {1} 个行对象——可能只读到可见部分（行虚拟化）' -f $declaredRows, $items.Count)
    $script:missing += '可能有被虚拟化隐藏的持仓行'
}
# 声明有行、却一个行对象都没有 = 没渲染完/读取失败，**不是"没有持仓"**。
# 对交易助手来说这个方向最贵：它会让人以为空仓。
if ($null -ne $declaredRows -and $declaredRows -gt 0 -and $items.Count -eq 0) {
    Emit-Fail 'ROWS_UNREADABLE' ('表格声明有 {0} 行，但一个行对象都没取到（界面还没渲染完？）' -f $declaredRows)
}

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
    $filled = 0
    foreach ($c in $cols) {
        # 按**左边界**归属，不按中心。
        # 为什么：拿到的是 Text 节点的 rect，宽度是**文本本身的宽度**——
        # 同一列里 "ag2702" 和 "ag2702-2602-C-8000" 这种长短不一时，中心会水平漂移，长文本能漂到隔壁列去。
        # 而列头是从左边起算的，Text 的左边界不管文本多长都不动。
        # 下界不放宽、上界严格，所以列交界处不会被两列各认领一次。
        $hit = @($cells |
                Where-Object { $_.X -ge $c.X -and $_.X -lt ($c.X + $c.W) } |
                Sort-Object X)
        $v = if ($hit.Count -gt 0) { $hit[0].Name } else { '' }
        if ($v -ne '') { $filled++ }
        $row[$c.Name] = $v
    }

    # 半张表比全空更难发现：列头在、值却大面积读不到（被遮挡/还没渲染完）
    if ($cols.Count -gt 0 -and $filled -lt [math]::Ceiling($cols.Count / 2)) {
        $script:warns += ('第 {0} 行只读到 {1}/{2} 个有值的格，可能没渲染完或被遮挡' -f $idx, $filled, $cols.Count)
    }
    $out += [pscustomobject]$row
}

$meta = New-Meta -Columns $cols.Count -Pairing 'x-coord' -RowCount $out.Count -Ok $true

if ($Json) {
    $payload = [pscustomobject]@{ ok = $true; _meta = $meta; rows = @($out) }
    ConvertTo-Json -InputObject $payload -Depth 6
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

# 只读脚本：借完还（来之前是缩着的就缩回去）
Restore-WindowState | Out-Null
