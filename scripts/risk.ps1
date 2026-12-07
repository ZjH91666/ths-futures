# 同花顺期货通 · 下单闸门
# 读 risk.json，任何一条不满足就拒绝执行。改完立即生效，不用重启。
# 用法（脚本里）：
#   . "$PSScriptRoot\risk.ps1"
#   $risk = Get-RiskConfig
#   Assert-RiskGate -Risk $risk -Action $Action -Code $Code -Lots $Lots -Token $RiskToken

$script:RiskFile = Join-Path $PSScriptRoot 'risk.json'

function Get-RiskConfig {
    $d = [pscustomobject]@{
        mode               = 'readonly'
        maxLotsPerOrder    = 5
        maxLotsHeld        = 10
        maxMarginPct       = 10
        maxTicksDev        = 3
        allowContracts     = @()
        tradingHours       = @('09:00-11:30', '13:30-15:00', '21:00-23:00')
        requireAutoConfirm = $true
        token              = ''
    }
    if (-not (Test-Path -LiteralPath $script:RiskFile)) { return $d }
    try {
        $j = Get-Content -LiteralPath $script:RiskFile -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        return $null   # 读坏 = 一张真单都不许放
    }
    foreach ($p in @($d.PSObject.Properties.Name)) {
        $v = $j.$p
        if ($null -ne $v) { $d.$p = $v }
    }
    # JSON 里空数组经 ConvertFrom-Json 可能是 $null
    if ($null -eq $d.allowContracts) { $d.allowContracts = @() }
    if ($null -eq $d.tradingHours) { $d.tradingHours = @() }
    return $d
}

function Test-InTradingHours($ranges) {
    $arr = @($ranges | Where-Object { $_ })
    # fail-closed：**空时段 = 不许下单**。
    # 原来这里是 `return $true`（不限时段），等于"删掉那三段时间"就把闸门拆了，而且不报错。
    # 要"全天不限"就显式写 00:00-23:59。
    if ($arr.Count -eq 0) { return $false }
    $now = (Get-Date).TimeOfDay
    foreach ($r in $arr) {
        if ("$r" -notmatch '^(\d{1,2}):(\d{2})-(\d{1,2}):(\d{2})$') { continue }
        $s = [math]::Round(([timespan]::FromHours([int]$Matches[1]) + [timespan]::FromMinutes([int]$Matches[2])).TotalMinutes)
        $e = [math]::Round(([timespan]::FromHours([int]$Matches[3]) + [timespan]::FromMinutes([int]$Matches[4])).TotalMinutes)
        $n = [math]::Round($now.TotalMinutes)
        if ($s -le $e) {
            if ($n -ge $s -and $n -le $e) { return $true }
        } else {
            if ($n -ge $s -or $n -le $e) { return $true }   # 跨零点
        }
    }
    return $false
}

function Write-RiskLine($msg) { 'RISK {0}' -f $msg }

# 早检查：动作、手数、合约、时段、口令。放在切合约之前。
function Assert-RiskGate {
    param(
        $Risk,
        [string]$Action,
        [string]$Code = '',
        [int]$Lots = 0,
        [string]$Token = '',
        [switch]$IsStop
    )
    if ($null -eq $Risk) {
        if ($Action -eq 'dry') { 'WARN:RISK_FILE_BROKEN risk.json 读不出来（dry 允许继续）'; return }
        'ERR:RISK_FILE_BROKEN risk.json 读不出来，拒绝执行'
        exit 77
    }
    Write-RiskLine ("mode={0} maxLots={1} maxHeld={2} margin%={3}" -f $Risk.mode, $Risk.maxLotsPerOrder, $Risk.maxLotsHeld, $Risk.maxMarginPct)
    if ($Action -eq 'dry') { return }

    # 平仓**只校验口令**，其余全部放开（连 mode=readonly 也不拦）。
    # 理由：「进不来」只是少赚，「出不去」是会爆的。
    # 具体会被误挡的有三处：
    #   · 单笔上限——持 15 手想一次平 15 手，15 > 10 被拒，只能分两次，而平仓恰恰在最急的时候
    #   · 白名单——合约不在名单里就平不掉
    #   · 时段——08:5x / 节假日想跑，跑不掉
    # mode 也放开：readonly 的本意是"别开新仓"，不是"不许逃"。
    # 平仓手数是否超过持仓由 act.ps1 自己管（那个检查是合理的：平超过持仓会变反向开仓）。
    if ($Action -eq 'close') {
        if ("$($Risk.token)" -ne '' -and $Token -ne $Risk.token) {
            'ERR:RISK_TOKEN 口令不对（平仓也要带 -RiskToken）'
            exit 77
        }
        Write-RiskLine 'close 放行（只校验口令；不卡 mode/手数/白名单/时段）'
        return
    }

    if ($Risk.mode -ne 'auto') {
        'ERR:RISK_READONLY mode={0}，只允许 dry 空转。改 risk.json 的 mode 为 auto 才能真单' -f $Risk.mode
        exit 77
    }
    if ("$($Risk.token)" -ne '' -and $Token -ne $Risk.token) {
        'ERR:RISK_TOKEN 口令不对（act.ps1 / stop.ps1 要带 -RiskToken）'
        exit 77
    }

    # fail-closed：0 / 负数当**配置错误**，不是"不限"。
    # 原来 `maxLotsPerOrder > 0` 这个前置条件让 0 变成"随便下"——用户以为 0 最严，实际最松。
    # 要"不限"就显式写 -1。
    if ($Risk.maxLotsPerOrder -eq 0 -or $Risk.maxLotsPerOrder -lt -1) {
        'ERR:RISK_CONFIG maxLotsPerOrder={0} 是非法值（必须 >0；要不限写 -1）' -f $Risk.maxLotsPerOrder
        exit 77
    }
    if ($Risk.maxLotsHeld -eq 0 -or $Risk.maxLotsHeld -lt -1) {
        'ERR:RISK_CONFIG maxLotsHeld={0} 是非法值（必须 >0；要不限写 -1）' -f $Risk.maxLotsHeld
        exit 77
    }
    if ($Lots -gt 0 -and $Risk.maxLotsPerOrder -ne -1 -and $Lots -gt $Risk.maxLotsPerOrder) {
        'ERR:RISK_LOTS 这一笔 {0} 手 > 单笔上限 {1} 手' -f $Lots, $Risk.maxLotsPerOrder
        exit 77
    }
    $allow = @($Risk.allowContracts | Where-Object { $_ })
    if ($allow.Count -gt 0 -and $Code -ne '') {
        if ($allow -notcontains $Code) {
            'ERR:RISK_CONTRACT {0} 不在白名单 [{1}]' -f $Code, ($allow -join ',')
            exit 77
        }
    } elseif ($allow.Count -eq 0) {
        'WARN:RISK_NO_WHITELIST allowContracts 是空的，任何合约都能下（想收紧就填进去）'
    }
    if (-not (Test-InTradingHours $Risk.tradingHours)) {
        'ERR:RISK_HOURS 现在 {0} 不在允许下单的时段 [{1}]' -f (Get-Date).ToString('HH:mm'), (@($Risk.tradingHours) -join ', ')
        exit 77
    }
    return
}

# 晚检查：开仓后总持仓不能超过 maxLotsHeld。$HeldBefore 是现有持仓手数。
function Assert-RiskHeld {
    param($Risk, [string]$Action, [int]$Lots, [int]$HeldBefore = 0)
    if ($Action -eq 'dry' -or $null -eq $Risk) { return }
    if ($Action -eq 'close') { return }   # 平仓是在减仓，不受限
    if ($Risk.maxLotsHeld -eq -1) { return }   # 显式的"不限"
    $after = $HeldBefore + $Lots
    if ($after -gt $Risk.maxLotsHeld) {
        'ERR:RISK_HELD 现在 {0} 手 + 这一笔 {1} 手 = {2} 手 > 持仓上限 {3} 手' -f $HeldBefore, $Lots, $after, $Risk.maxLotsHeld
        exit 77
    }
    return
}
