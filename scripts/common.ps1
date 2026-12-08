# 公共:找同花顺期货通的窗口 + 切页签
#
# stdout 强制 UTF-8：中文 Windows 默认代码页 936，-Json 里的中文（品种、交易类型）会变成
# GBK 字节，按 UTF-8 解析的调用方直接乱码或解析失败。放在这里，dot-source 的脚本都能吃到。
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# 不依赖 MainWindowTitle(它会瞬时变空),直接按 PID 找 UIA 顶层窗口
function Get-AppWindow {
    $p = Get-Process happ -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { return $null }
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
    $wins = $root.FindAll([System.Windows.Automation.TreeScope]::Children, $cond)
    $best = $null; $bigW = -1
    $fallback = $null       # 最小化兜底：优先标题里带"同花顺"的那个（主窗口）
    $fallbackAny = $null    # 再退一步：随便哪个 WPF 顶层窗
    foreach ($w in $wins) {
        $r = $w.Current.BoundingRectangle
        if ($w.Current.ClassName -eq 'Window') {
            $nm = $w.Current.Name
            if ($nm -like '*同花顺*' -and $null -eq $fallback) { $fallback = $w }
            if ($null -eq $fallbackAny) { $fallbackAny = $w }
        }
        if ([double]::IsNaN($r.X)) { continue }
        if ($r.Width -lt 400) { continue }
        if ($r.Width -gt $bigW) { $bigW = $r.Width; $best = $w }
    }
    # 最小化时所有窗口都缩到 -32000，按标题兜底（别随便抓一个弹窗当主窗口）
    if ($null -eq $best) { $best = if ($null -ne $fallback) { $fallback } else { $fallbackAny } }
    if ($null -eq $best) { return $null }
    return @{ Handle = [IntPtr]$best.Current.NativeWindowHandle; El = $best; Pid = $p.Id }
}

# 互斥锁：act / stop / deals / position2 都会动同一个客户端界面，
# 两条同时跑就是"一个读到 200 手空仓、另一个已经把它平了"→ close 变成反向开仓。
# 用文件锁，超时自动失效（脚本被强杀时不会永久锁死）。
$script:ThsLockFile = $null

function Enter-ThsLock {
    param([string]$Who = 'unknown', [int]$TimeoutSec = 60)
    $dir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'ths-futures' } else { $env:TEMP }
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $lock = Join-Path $dir '.ths-lock'
    if (Test-Path -LiteralPath $lock) {
        $age = 9999.0
        try { $age = ((Get-Date) - (Get-Item -LiteralPath $lock).LastWriteTime).TotalSeconds } catch { }
        $who = ''
        try { $who = (Get-Content -LiteralPath $lock -Raw).Trim() } catch { }
        # 锁里带 pid：持有者进程已经没了，就是残留，直接接管——
        # 不用等超时（脚本中途 exit 不会走清理，等 60 秒会白卡后续脚本）
        $holderAlive = $false
        if ($who -match 'pid=(\d+)') {
            $hp = [int]$Matches[1]
            $holderAlive = $null -ne (Get-Process -Id $hp -ErrorAction SilentlyContinue)
        }
        if ($holderAlive -and $age -lt $TimeoutSec) {
            'ERR:LOCK_BUSY 另一个脚本正在操作界面（{0}，{1:N0} 秒前），这一轮不跑' -f $who, $age
            'ERR 两个脚本同时动界面会让"读到的持仓"和"实际持仓"错位'
            'ERR 确认没有别的脚本在跑，就手动删掉：' + $lock
            exit 9
        }
        if (-not $holderAlive) {
            'WARN 锁属于已退出的进程（{0}），接管' -f $who
        } else {
            'WARN 锁已经 {0:N0} 秒（超过 {1} 秒），当成卡死，接管' -f $age, $TimeoutSec
        }
    }
    "$Who pid=$PID at=$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" | Set-Content -LiteralPath $lock -Encoding UTF8
    $script:ThsLockFile = $lock
    return $lock
}

function Exit-ThsLock {
    if ($script:ThsLockFile -and (Test-Path -LiteralPath $script:ThsLockFile)) {
        Remove-Item -LiteralPath $script:ThsLockFile -Force -ErrorAction SilentlyContinue
    }
    $script:ThsLockFile = $null
}

# 切页签（持仓 / 委托 / 成交 / 条件单 / 损盈单 / 资金 …）
#
# 踩过的两个坑：
#   1. TabItem 自己**没有名字**——Name 是 'Flight.Product.Controls.TabItemAnimation Header: Content:'，
#      真正的文字在它的子 Text 节点里，必须往里找一层。
#   2. 别想用坐标判断"哪一排是底部页签"。试过"取 Y 最大的那组"，结果页签行下面还有一组
#      （挂单委托 / 算法拆单，Y 更低），一取就取错，找不到「成交」。
#      所以干脆**全树遍历、按文字精确匹配**——这些页签名字本来就不重名。
function Select-Tab {
    param($Win, [string]$Label)
    $AE = [System.Windows.Automation.AutomationElement]
    $TS = [System.Windows.Automation.TreeScope]
    $ti = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)

    foreach ($t in $Win.FindAll($TS::Descendants, $ti)) {
        try {
            $inner = $t.FindFirst($TS::Descendants, $tc)
            $text = if ($inner) { $inner.Current.Name } else { $t.Current.Name }
            if ($text -ne $Label) { continue }
            $sel = $null
            if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sel)) {
                $sel.Select()
                return $true
            }
        } catch { }
    }
    return $false
}

# ---------- 窗口"借还"规则（2026-12-07 按岸的建议加）----------
#
# 原则：**只借，不重摆**。脚本不该替主人决定屏幕长什么样。
#
#   来之前窗口是缩着的  → 跑完缩回去
#   来之前窗口是开着的  → 跑完保持开着
#
# 例外：**写操作绝不能缩**（act / stop 的 -Confirm、-Cancel）。
#   ① 主人可能在看你操作，缩掉等于关掉他观察你的窗口
#   ② 万一有残留对话框（确认框没关干净），缩窗口会把它**藏起来**——藏起来比看见危险
#   ③ 出了单，结果要马上能看
#
# 用法：
#   只读脚本：开头 Save-WindowState，结尾 Restore-WindowState
#   写操作脚本：只开头还原，**结尾不还**
if (-not ('ThsWinComm.Native' -as [type])) {
    Add-Type -Namespace ThsWinComm -Name Native -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);
"@
}
$script:ThsWinHandle = [IntPtr]::Zero
$script:ThsWinWasIconic = $false

function Save-WindowState($h) {
    $script:ThsWinHandle = $h
    $script:ThsWinWasIconic = [ThsWinComm.Native]::IsIconic($h)
    if ($script:ThsWinWasIconic) {
        [ThsWinComm.Native]::ShowWindow($h, 9) | Out-Null    # SW_RESTORE
        Start-Sleep -Milliseconds 900
        'WINDOW restored_from_minimized'
    }
    return $script:ThsWinWasIconic
}

# 只记原状、不动窗口（配合各脚本已有的还原逻辑用，最小侵入）
function Remember-WindowState($h) {
    $script:ThsWinHandle = $h
    $script:ThsWinWasIconic = [ThsWinComm.Native]::IsIconic($h)
    return $script:ThsWinWasIconic
}

function Restore-WindowState {
    # 只读脚本结尾调这个：借完还。写操作**别调**。
    if ($script:ThsWinWasIconic -and $script:ThsWinHandle -ne [IntPtr]::Zero) {
        [ThsWinComm.Native]::ShowWindow($script:ThsWinHandle, 6) | Out-Null   # SW_MINIMIZE
        'WINDOW minimized_back (来之前是缩着的，还回去)'
    }
}

# ---------- 按「身份」找持仓行（2026-12-07 加）----------
#
# 为什么需要：stop.ps1 以前右键持仓是写死的「第一行」（$gr.Y + 56），
# `-Code` 只用于事后校验——多行持仓时会给**错的合约**设止损。
# 根子不是"选错行"，而是**拿坐标当身份**：位置会漂移（行高 39→38/41、滚动、缩放），身份不会。
#
# 所以这里：
#   ① 用 DataItem 元素**自己的 rect**，不推算行高
#   ② 归一化成 (品种, 月份) 二元组比较，不截字符串猜年份
#   ③ 找不到就返回 $null，**绝不退回第一行**

function ConvertTo-ContractKey([string]$code) {
    # 取**后 3 位**，不是后 2 位。
    #   FG701  (27年1月) -> FG|701
    #   FG2701 (27年1月) -> FG|701   同一个合约，两种写法仍然相等
    #   FG2601 (26年1月) -> FG|601   不同年份**分开**
    #
    # 为什么不能取后两位：12 月正好是 2601 和 2701 同时在挂的时候，
    # 只取后两位两边都是 01 -> key 撞车 -> 命中先遍历到的那行 -> 又变成"给错合约设止损"。
    # 后 3 位 = 月份 2 位 + 年份末位，既保住"同年份不同写法等价"，又保住"不同年份分开"。
    $code = ("$code").Trim().ToUpper()
    if (-not $code) { return '' }
    # 期货：品种 + 3~4 位数字
    if ($code -match '^([A-Z]+)(\d{3,4})$') {
        $p = $Matches[1]
        $n = $Matches[2]
        return ($p + '|' + $n.Substring($n.Length - 3))
    }
    # 期权：品种 + 3~4 位数字 + C/P + 行权价（MA2701P、MA701P2500）
    # 以前这种直接 return 原串，导致 MA2701P 永远匹配不到表里的 MA701P。
    if ($code -match '^([A-Z]+)(\d{3,4})([CP])(\d*)$') {
        $p = $Matches[1]; $n = $Matches[2]; $cp = $Matches[3]; $k = $Matches[4]
        return ($p + '|' + $n.Substring($n.Length - 3) + $cp + $k)
    }
    return $code
}

function Find-PositionItem {
    param($Win, [string]$Code, $Layout, [string]$Direction = '')
    # 返回 @{ El; Rect; Matched; Dir } / @{ Ambiguous; Hits } / $null
    # Direction: '' = 不挑方向；'long' = 只看多单行；'short' = 只看空单行
    # 锁仓（同一合约一多一空）时，不指定方向会命中两行 → 必须由调用方指定，否则拒绝。
    if (-not $Code) { return $null }
    $AE = [System.Windows.Automation.AutomationElement]
    $TS = [System.Windows.Automation.TreeScope]
    $gc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataGrid)
    $tc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $dc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
    $want = ConvertTo-ContractKey $Code

    # **收集全部命中，不只返回第一个**。
    # 就算哪天归一化又出新花样，"匹配到多行"也绝不能变成"随便点一行"——
    # 不确定的时候不许猜，这是这套工具的一条底线。
    $hits = @()
    foreach ($g in $Win.FindAll($TS::Descendants, $gc)) {
        try { if ($g.Current.AutomationId -ne $Layout.PositionGrid) { continue } } catch { continue }
        foreach ($it in $g.FindAll($TS::Descendants, $dc)) {
            try {
                $r = $it.Current.BoundingRectangle
                if ([double]::IsNaN($r.X) -or $r.Width -le 0) { continue }
                foreach ($cell in $it.FindAll($TS::Descendants, $tc)) {
                    $cn = [string]$cell.Current.Name
                    if ($cn -and (ConvertTo-ContractKey $cn) -eq $want) {
                        # 方向判断：**扫完整行**，别在第一个 Text 就 break——
                        # 「多/空」不一定排在最前面（实测第一格是「全平」），
                        # 提前 break 会让 $rowDir 保持空，方向过滤整个失效。
                        $rowDir = ''
                        foreach ($c2 in $it.FindAll($TS::Descendants, $tc)) {
                            $n2 = [string]$c2.Current.Name
                            if ($n2 -eq '多') { $rowDir = 'long' }
                            elseif ($n2 -eq '空') { $rowDir = 'short' }
                        }
                        if ($Direction -and $rowDir -ne $Direction) { break }
                        $hits += [pscustomobject]@{ El = $it; Rect = $r; Matched = $cn; Dir = $rowDir }
                        break
                    }
                }
            } catch { continue }
        }
    }
    if ($hits.Count -eq 0) { return $null }
    if ($hits.Count -gt 1) {
        # 用一个明确的对象表示歧义，调用方必须处理
        return [pscustomobject]@{ Ambiguous = $true; Hits = $hits }
    }
    return $hits[0]
}

# ---------- 按标题找窗口（EnumWindows 版）----------
#
# 为什么不用 UIA 的 RootElement.FindAll：它只返回**顶级 UI 窗口**，
# 而「委托确认」这种模态框虽然 `IsWindowVisible=True`、有独立 HWND，
# 却不在 RootElement 的 Children 里（实测：RootElement 只看到「同花顺期货通」）。
# EnumWindows 能看到它，再用 AutomationElement.FromHandle 拿 UIA 元素。
if (-not ('ThsWinEnum.Native' -as [type])) {
    Add-Type -Namespace ThsWinEnum -Name Native -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, System.IntPtr lParam);
public delegate bool EnumWindowsProc(System.IntPtr hWnd, System.IntPtr lParam);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern int GetWindowTextW(System.IntPtr hWnd, System.Text.StringBuilder text, int count);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr hWnd);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr hWnd, out uint pid);
"@
}

function Find-WindowHandleByTitle([string]$Pattern) {
    # 返回第一个标题匹配的可见 HWND；找不到返回 [IntPtr]::Zero
    $found = [IntPtr]::Zero
    $cb = [ThsWinEnum.Native+EnumWindowsProc]{
        param($hWnd, $lParam)
        $sb = New-Object System.Text.StringBuilder 512
        [void][ThsWinEnum.Native]::GetWindowTextW($hWnd, $sb, 512)
        $t = $sb.ToString()
        if ($t -and $t -match $Pattern -and [ThsWinEnum.Native]::IsWindowVisible($hWnd)) {
            $script:__thsWinFound = $hWnd
            return $false
        }
        return $true
    }
    $script:__thsWinFound = [IntPtr]::Zero
    [void][ThsWinEnum.Native]::EnumWindows($cb, [IntPtr]::Zero)
    return $script:__thsWinFound
}

function Get-WindowElementByTitle([string]$Pattern) {
    $h = Find-WindowHandleByTitle $Pattern
    if ($h -eq [IntPtr]::Zero) { return $null }
    try { return [System.Windows.Automation.AutomationElement]::FromHandle($h) } catch { return $null }
}
