# 读取合约规格（每手单位 + 保证金 + 交易所）—— 只有 app 面板有，新浪不给
# 做法：逐个把品种框切到目标合约，回车，读面板下方那行 SPEC，存成静态表
# 输出: specs.csv  (code,contract,per_lot,unit,margin,exchange,hands)
# 用法:
#   powershell -File specs.ps1
#   powershell -File specs.ps1 -Codes AU2702,AG2702
param(
    [string[]]$Codes,
    [switch]$NoRestore
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\lib.ps1"
. "$PSScriptRoot\ticks.ps1"

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$default = @('AU2702', 'RU2701', 'M2701', 'TA2701', 'I2701', 'RB2701',
             'AG2702', 'MA2701', 'JM2701', 'FG2701', 'EG2701', 'SA2701')
if (-not $Codes -or $Codes.Count -eq 0) { $Codes = $default }
$Codes = @(($Codes -join ',') -split ',' | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ -ne '' })

function Get-Texts($win) {
    $c = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $c)) {
        try {
            $r = $e.Current.BoundingRectangle
            if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X)) { continue }
            if ($r.Width -le 0) { continue }
            if ($r.X -lt 0 -or $r.Y -lt 0) { continue }
            $out += [pscustomobject]@{ Name = $e.Current.Name; X = [int]$r.X; Y = [int]$r.Y; W = [int]$r.Width; H = [int]$r.Height }
        } catch { }
    }
    return $out
}

function Get-Edits($win) {
    $c = New-Object System.Windows.Automation.PropertyCondition(
        $AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
    $out = @()
    foreach ($e in $win.FindAll($TS::Descendants, $c)) {
        try {
            $r = $e.Current.BoundingRectangle
            if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X)) { continue }
            if ($r.Width -le 0) { continue }
            if ($r.X -lt 0 -or $r.Y -lt 0) { continue }
            $out += [pscustomobject]@{ El = $e; X = [int]$r.X; Y = [int]$r.Y; W = [int]$r.Width; H = [int]$r.Height }
        } catch { }
    }
    return $out
}

function Find-Panel($texts) {
    $pins = $texts | Where-Object { $_.Name -eq '品种' }
    foreach ($p in $pins) {
        $lots = $texts | Where-Object {
            $_.Name -eq '手数' -and [math]::Abs($_.Y - $p.Y) -le 6 -and $_.X -gt $p.X -and ($_.X - $p.X) -lt 400
        } | Select-Object -First 1
        if (-not $lots) { continue }
        return [pscustomobject]@{ Pin = $p; Lots = $lots }
    }
    return $null
}

function Find-EditBelow($edits, $label) {
    $cand = $edits | Where-Object {
        [math]::Abs($_.X - $label.X) -le 12 -and ($_.Y - $label.Y) -gt 0 -and ($_.Y - $label.Y) -lt 60
    } | Sort-Object { $_.Y - $label.Y }
    if ($cand.Count -eq 0) { return $null }
    return $cand[0]
}

function Set-Value($el, $text) {
    $vp = $null
    if (-not $el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { return $false }
    try { $vp.SetValue($text) } catch { return $false }
    Start-Sleep -Milliseconds 200
    return ($vp.Current.Value -eq $text)
}

function Read-TextNear($texts, $x, $y, $maxDist) {
    $best = $null; $bestD = 1e9
    foreach ($t in $texts) {
        if ($t.Name -eq '') { continue }
        $d = [math]::Sqrt([math]::Pow($t.X - $x, 2) + [math]::Pow($t.Y - $y, 2))
        if ($d -lt $bestD) { $bestD = $d; $best = $t }
    }
    if ($null -eq $best -or $bestD -gt $maxDist) { return '' }
    return $best.Name
}

# *沪金 每手1000克 保证金149659.2元 上期所
function Parse-Spec($s) {
    if ($s -match '^(\*?)(\S+)\s+每手([\d.]+)([^\s]+)\s+保证金([\d.]+)元\s*(\S*)$') {
        return [pscustomobject]@{
            Contract = $Matches[2]
            PerLot   = [double]$Matches[3]
            Unit     = $Matches[4]
            Margin   = [double]$Matches[5]
            Exchange = $Matches[6]
        }
    }
    return $null
}

# ---------------- main ----------------
$a = Get-AppWindow
if (-not $a) { 'ERR:NO_WINDOW'; exit 1 }
$h = $a.Handle
$win = $a.El
if ([RealIn]::IsIconic($h)) {
    [RealIn]::ShowWindow($h, 9) | Out-Null
    Start-Sleep -Milliseconds 700
}
$prevFg = Get-ForegroundHandle

$texts = Get-Texts $win
$edits = Get-Edits $win
$panel = Find-Panel $texts
if (-not $panel) { 'ERR:PANEL_NOT_FOUND'; exit 1 }
$ePin = Find-EditBelow $edits $panel.Pin
if (-not $ePin) { 'ERR:FIELD_NOT_FOUND'; exit 1 }
$specX = $panel.Pin.X + 1
$specY = $panel.Pin.Y + 262

# 可用资金（算能下几手）
$avail = 0.0
foreach ($t in $texts) {
    if ($t.Name -match '^可用资金[:：]\s*([\d.]+)') { [void][double]::TryParse($Matches[1], [ref]$avail); break }
}
'AVAIL {0}' -f $avail

$orig = $ePin.El
$origCode = ''
$vp0 = $null
if ($orig.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp0)) { $origCode = $vp0.Current.Value }

$rows = @()
foreach ($c in $Codes) {
    $ok = $false
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        if (-not (Set-Value $ePin.El $c)) { continue }
        Focus-App $h | Out-Null
        Start-Sleep -Milliseconds 120
        [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
        Start-Sleep -Milliseconds 1300
        $t2 = Get-Texts $win
        $spec = Read-TextNear $t2 $specX $specY 90
        $contract = Read-TextNear $t2 $specX ($panel.Pin.Y + 230) 90
        $ps = Parse-Spec $spec
        if ($ps) {
            $hands = if ($ps.Margin -gt 0) { [math]::Floor($avail / $ps.Margin) } else { 0 }
            $tick = Get-TickSize $c
            $tickVal = Get-TickValue $c $ps.PerLot
            $rows += [pscustomobject]@{
                Code = $c; Contract = $ps.Contract; PerLot = $ps.PerLot; Unit = $ps.Unit
                Margin = $ps.Margin; Exchange = $ps.Exchange; Hands = $hands
                Tick = $(if ($tick) { $tick } else { '' })
                TickValue = $(if ($tickVal) { $tickVal } else { '' })
                Ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                Spec = $spec
            }
            '{0,-8} {1,-10} 每手{2}{3}  保证金{4}元  tick={5}  每跳{6}元/手  {7}  可下{8}手' -f $c, $ps.Contract, $ps.PerLot, $ps.Unit, $ps.Margin, $tick, $tickVal, $ps.Exchange, $hands
            $ok = $true
            break
        }
        Start-Sleep -Milliseconds 400
    }
    if (-not $ok) { 'ERR {0} spec_unreadable' -f $c }
    Start-Sleep -Milliseconds 200
}

# 恢复原合约
if (-not $NoRestore -and $origCode -ne '' -and $origCode -match '^[A-Za-z]') {
    if (Set-Value $ePin.El $origCode) {
        Focus-App $h | Out-Null
        Start-Sleep -Milliseconds 120
        [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
        Start-Sleep -Milliseconds 900
        'RESTORED {0}' -f $origCode
    }
}

if ($rows.Count -gt 0) {
    $csv = Join-Path $PSScriptRoot 'specs.csv'
    $rows | Select-Object Code, Contract, PerLot, Unit, Margin, Tick, TickValue, Exchange, Hands, Ts |
        Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    'SAVED {0}  ({1} 条)' -f $csv, $rows.Count
}

if (-not $KeepFocus) { }
if ($prevFg -ne [IntPtr]::Zero -and $prevFg -ne $h -and [RealIn]::GetForegroundWindow() -eq $h) {
    [RealIn]::ForceForeground($prevFg) | Out-Null
    'FOCUS_RESTORED'
}
'DONE'
