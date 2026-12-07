# check-risk.ps1 —— 验证 risk.json 的闸门到底拦不拦得住
#
# 每个场景用一个独立 PowerShell 子进程跑：Assert-RiskGate 里是 `exit 77`，
# 直接在本进程调会连测试脚本一起杀掉。
$root = $PSScriptRoot
$riskPath = Join-Path $root 'risk.ps1'

function Run-Case($label, $setup, $call) {
    $script = @"
`$ErrorActionPreference = 'Stop'
. '$riskPath'
`$r = Get-RiskConfig
$setup
$call
'__PASSED__'
"@
    $tmp = Join-Path $env:TEMP ("riskcase-{0}.ps1" -f ([guid]::NewGuid().ToString('N')))
    try {
        Set-Content -LiteralPath $tmp -Value $script -Encoding UTF8
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $tmp 2>&1
        $ec = $LASTEXITCODE
        $lines = @($out | Where-Object { "$_" -match '^(ERR|WARN|RISK|__PASSED__)' })
        $hit = $lines | Where-Object { "$_" -match '^ERR:' } | Select-Object -First 1
        $verdict = if ($hit) { $hit } elseif ($lines -contains '__PASSED__') { 'PASSED（放行）' } else { ($lines | Select-Object -Last 1) }
        '{0,-24} exit={1,-3} {2}' -f $label, $ec, $verdict
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

$auto = "`$r.mode = 'auto'; `$r.tradingHours = @('00:00-23:59'); `$r.maxLotsPerOrder = 5; `$r.maxLotsHeld = 10; `$r.allowContracts = @(); `$r.token = ''"

Write-Host '=== 基本拦截 ==='
Run-Case 'readonly 下单'      '' "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 1"
Run-Case 'auto 手数超限'       $auto "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 99"
Run-Case 'auto 合约不在白名单'  ($auto + "; `$r.allowContracts = @('MA701')") "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 1"
Run-Case 'auto 时段外'         ($auto + "; `$r.tradingHours = @('09:00-11:30')") "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 1"
Run-Case 'auto 口令错'         ($auto + "; `$r.token = 'abc'") "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 1 -Token 'wrong'"
Run-Case 'auto 持仓超限'       $auto "Assert-RiskHeld -Risk `$r -Action buy -Lots 3 -HeldBefore 9"

Write-Host ''
Write-Host '=== fail-closed（2026-12-06 新规则）==='
Run-Case '空时段 = 不许下单'    ($auto + "; `$r.tradingHours = @()") "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 1"
Run-Case 'maxLots=0 = 配置错'  ($auto + "; `$r.maxLotsPerOrder = 0") "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 1"
Run-Case 'maxHeld=0 = 配置错'  ($auto + "; `$r.maxLotsHeld = 0") "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 1"

Write-Host ''
Write-Host '=== 应当放行 ==='
Run-Case 'auto 全通过'         $auto "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 1; Assert-RiskHeld -Risk `$r -Action buy -Lots 1 -HeldBefore 0"
Run-Case '-1 = 显式不限'       ($auto + "; `$r.maxLotsPerOrder = -1; `$r.maxLotsHeld = -1") "Assert-RiskGate -Risk `$r -Action buy -Code ag2702 -Lots 999; Assert-RiskHeld -Risk `$r -Action buy -Lots 999 -HeldBefore 999"
Run-Case 'dry 任何时候放行'     '' "Assert-RiskGate -Risk `$r -Action dry -Code ag2702 -Lots 1"
