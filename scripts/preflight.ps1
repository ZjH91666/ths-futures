# 开工自检 —— 三样全过才动手
#   1 账号对（在 account-allow.txt 里）
#   2 面板在（品种/手数/价格三个框都读到）
#   3 数据新（交易时段内行情 TIME 在 120 秒内；非交易时段只要求能取到）
# 用法: powershell -File preflight.ps1
# 退出码: 0 = PASS, 1 = BLOCKED
param([int]$MaxAgeSec = 120)
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$fails = @()

# ---- 1 账号 ----
$acctName = ''
$a = Get-AppWindow
if (-not $a) {
    $fails += 'ACCOUNT: 找不到同花顺窗口'
} else {
    # 窗口最小化时自己还原，而不是直接判 FAIL。
    # 同一个工具链里 act.ps1 / state.ps1 / position2.ps1 都会自己还原，
    # 只有 preflight 直接判失败——那是两套行为，而且"最小化"根本不是故障。
Remember-WindowState $a.Handle | Out-Null
    if ([RealIn]::IsIconic($a.Handle)) {
        'WINDOW restored_from_minimized'
        [RealIn]::ShowWindow($a.Handle, 9) | Out-Null
        Start-Sleep -Milliseconds 900
        $a = Get-AppWindow
        if (-not $a) { $fails += 'ACCOUNT: 还原后还是找不到窗口'; }
    }
    $win = $a.El
    $bc = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    foreach ($b in $win.FindAll($TS::Descendants, $bc)) {
        try { if ($b.Current.Name -match '^模拟交易') { $acctName = $b.Current.Name; break } } catch { }
    }
    $acctNum = ''
    if ($acctName -match '(\d{6,})') { $acctNum = $Matches[1] }
    $allowFile = Join-Path $PSScriptRoot 'account-allow.txt'
    if (-not $acctNum) {
        $fails += 'ACCOUNT: 读不到账号'
    } elseif (-not (Test-Path $allowFile)) {
        $fails += 'ACCOUNT: 没有 account-allow.txt'
    } else {
        $allow = @()
        $isContest = $false
        foreach ($line in (Get-Content -LiteralPath $allowFile)) {
            $l = $line.Trim()
            if (-not $l -or $l -match '^#') { continue }
            if ($l -match '^(\d{6,})') {
                $allow += $Matches[1]
                if ($Matches[1] -eq $acctNum -and $l -match 'contest') { $isContest = $true }
            }
        }
        if ($allow -notcontains $acctNum) {
            $fails += ('ACCOUNT: {0} 不在白名单 [{1}]' -f $acctNum, ($allow -join ','))
        } else {
            'ACCOUNT OK {0}{1}' -f $acctName, $(if ($isContest) { ' [contest]' } else { '' })
        }
    }
}

# ---- 2 面板 ----
$panelOk = $false
if ($a) {
    $texts = @()
    $c = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    foreach ($e in $a.El.FindAll($TS::Descendants, $c)) {
        try {
            $r = $e.Current.BoundingRectangle
            if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X)) { continue }
            if ($r.Width -le 0 -or $r.X -lt 0 -or $r.Y -lt 0) { continue }
            $texts += [pscustomobject]@{ Name = $e.Current.Name; X = [int]$r.X; Y = [int]$r.Y }
        } catch { }
    }
    $pins = @($texts | Where-Object { $_.Name -eq '品种' })
    foreach ($p in $pins) {
        $lots = $texts | Where-Object { $_.Name -eq '手数' -and [math]::Abs($_.Y - $p.Y) -le 6 -and $_.X -gt $p.X -and ($_.X - $p.X) -lt 400 } | Select-Object -First 1
        if (-not $lots) { continue }
        $price = $texts | Where-Object { $_.Name -eq '价格' -and [math]::Abs($_.Y - $p.Y) -le 6 -and $_.X -gt $lots.X -and ($_.X - $lots.X) -lt 400 } | Select-Object -First 1
        if (-not $price) { continue }
        $panelOk = $true
        break
    }
    if ($panelOk) { 'PANEL OK (品种/手数/价格 三框都在)' }
    else {
        if ([RealIn]::IsIconic($a.Handle)) { $fails += 'PANEL: 窗口是最小化的' }
        else { $fails += 'PANEL: 找不到下单面板（底部「期货下单」没展开？）' }
    }
}

# ---- 3 数据 ----
$q = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'quotes.ps1') -NoSave 2>&1 | ForEach-Object { "$_" }
$srcLine  = @($q | Where-Object { $_ -match '^SRC ' }) | Select-Object -First 1
$staleLine = @($q | Where-Object { $_ -match '^STALE ' }) | Select-Object -First 1
$errLine  = @($q | Where-Object { $_ -match '^ERR:' }) | Select-Object -First 1
if ($errLine) {
    $fails += ('DATA: ' + $errLine)
} elseif (-not $srcLine) {
    $fails += 'DATA: quotes.ps1 没有输出 SRC 行'
} elseif ($staleLine) {
    $fails += ('DATA: ' + $staleLine)
    if ($staleLine -match 'now=([\d:]+)') { }
} else {
    $trading = $srcLine -match 'trading=True'
    if ($trading) { 'DATA OK {0} (交易时段，未过期)' -f $srcLine }
    else { 'DATA OK {0} (非交易时段，不看过期)' -f $srcLine }
}

# ---- 4 界面结构没变（版本指纹）----
# 客户端升级后先跑这个就能知道"我认不认得这套界面"，而不是等下单时才读出错数据。
$cl = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'check-layout.ps1') 2>&1
$clBad = @($cl | Where-Object { "$_" -match '^BAD ' })
if ($LASTEXITCODE -ne 0 -or $clBad.Count -gt 0) {
    foreach ($b in $clBad) { $fails += ('LAYOUT: ' + ($b -replace '^BAD\s+', '')) }
    if ($clBad.Count -eq 0) { $fails += 'LAYOUT: check-layout.ps1 非零退出但没给出原因' }
} else {
    'LAYOUT OK 界面结构和 layout.ps1 对得上'
}

# ---- 55 状态体检（不阻断，只提示）----
# 裸奔（有持仓零止损）、保证金超限这类是**状态**问题，不是"能不能动手"的问题，
# 所以不放进 BLOCKED，只打出来让人看见。
$ck = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'check.ps1') 2>&1
$ckV = @($ck | Where-Object { "$_" -match '^VIOLATION ' })
if ($ckV.Count -gt 0) {
    '----- 状态体检（不影响 PASS/BLOCKED，但你应该看一眼）-----'
    foreach ($v in $ckV) { '  ' + $v }
}

# ---- 结论 ----
''
if ($fails.Count -eq 0) {
    'PASS 三样都过，可以动手'
    Restore-WindowState | Out-Null
    exit 0
} else {
    foreach ($f in $fails) { 'FAIL ' + $f }
    'BLOCKED 有一项没过，只观察不动手'
    Restore-WindowState | Out-Null
    exit 1
}
