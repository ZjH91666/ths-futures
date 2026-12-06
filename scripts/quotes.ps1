# 自选表行情 —— 绕开自绘表格
# 权威源规则（重要）：
#   本脚本只给「看方向」的眼睛。**下单、判断能不能成交，必须回到 app 的盘口**，
#   快市里两个源能差一两个 tick，拿新浪价去挂单会挂在那儿不成交。
# 实现：
#   1) 双源：新浪为主，东财 push2 兜底；-Source 可强制单源；都失败 -> ERR（绝不静默）
#   2) 过期判定：交易时段内行情时间落后当前时间超过 -MaxAgeSec 秒 -> STALE 报警
#   3) 落盘：每次追加一行到 data\quotes-YYYYMMDD.csv
#   4) 主力检测：同品种向后取 -RollMonths 个月，按持仓量 OI 选最大；换月打 ROLL 提示
# 用法:
#   powershell -File quotes.ps1
#   powershell -File quotes.ps1 -Codes AU2702,AG2702
#   powershell -File quotes.ps1 -Source eastmoney      # 强制东财（验证兜底）
#   powershell -File quotes.ps1 -NoRoll                # 跳过主力检测
param(
    [string[]]$Codes,
    [int]$MaxAgeSec = 120,
    [switch]$NoSave,
    [switch]$AssumeTrading,
    [ValidateSet('auto','sina','eastmoney')]
    [string]$Source = 'auto',
    [switch]$NoRoll,
    [int]$RollMonths = 6,
    [switch]$Json,
    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'

# stdout 强制 UTF-8（中文 Windows 默认 936），否则 -Json 里的中文按 GBK 字节出去
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# 行情档案默认写到用户数据目录，不写进脚本目录：
# 装进 Program Files 之类只读位置时，写脚本目录会直接失败。
if (-not $OutDir) {
    if ($env:LOCALAPPDATA) { $OutDir = Join-Path $env:LOCALAPPDATA 'ths-futures' }
    else { $OutDir = Join-Path $PSScriptRoot 'data' }
}

$script:warns = @()
$script:missing = @()

function W($text) { if (-not $Json) { $text } }

$default = @('AU2702', 'RU2701', 'M2701', 'TA2701', 'I2701', 'RB2701',
             'AG2702', 'MA2701', 'JM2701', 'FG2701', 'EG2701', 'SA2701')
if (-not $Codes -or $Codes.Count -eq 0) { $Codes = $default }
$Codes = @(($Codes -join ',') -split ',' | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ -ne '' })

# ---------- 东财 secid 前缀 ----------
$exPrefix = @{}
foreach ($p in @('AU','AG','RU','RB','CU','AL','ZN','PB','NI','SN','HC','BU','FU','SP','SS','WR')) { $exPrefix[$p] = '113' }
foreach ($p in @('M','I','JM','J','EG','PP','L','V','A','B','C','CS','JD','Y','P','RM','PG','EB','LH','BB','FB')) { $exPrefix[$p] = '114' }
foreach ($p in @('TA','MA','FG','SA','CF','CY','SR','OI','WH','PM','RI','RS','ZC','AP','CJ','UR','SM','SF','PF','PK')) { $exPrefix[$p] = '115' }
foreach ($p in @('SC','NR','LU','BC','EC')) { $exPrefix[$p] = '142' }

function To-EmSecid($code) {
    if ($code -notmatch '^([A-Z]+)(\d+)$') { return $null }
    $p = $Matches[1]; $n = $Matches[2]
    if (-not $exPrefix.ContainsKey($p)) { return $null }
    $pre = $exPrefix[$p]
    if ($pre -eq '115' -and $n.Length -eq 4) { $n = $n.Substring(1) }
    return "$pre.$p$n"
}

function Format-Hms($raw) {
    if ($null -eq $raw -or $raw.Length -lt 5) { return '' }
    $s = $raw.PadLeft(6, '0')
    return '{0}:{1}:{2}' -f $s.Substring(0,2), $s.Substring(2,2), $s.Substring(4,2)
}

function Parse-QTime($dateStr, $hms) {
    if (-not $hms) { return $null }
    try { return [datetime]::ParseExact("$dateStr $hms", 'yyyy-MM-dd HH:mm:ss', $null) } catch { return $null }
}

function Test-TradingHours($now) {
    # 周末休市（周五夜盘会延续到周六凌晨 02:30，所以周六 03:00 后才算全休）
    if ($now.DayOfWeek -eq 'Sunday') { return $false }
    if ($now.DayOfWeek -eq 'Saturday' -and $now.TimeOfDay -ge [timespan]::Parse('03:00')) { return $false }
    $t = $now.TimeOfDay
    # 夜盘收尾到 02:30（黄金/白银等）。这里宁可多算：多算的代价是"交易时段内报 STALE"，
    # 少算的代价是"真行情停了却不报警"——后者更糟。
    $ranges = @(@('09:00','10:15'), @('10:30','11:30'), @('13:30','15:00'), @('21:00','23:59'), @('00:00','02:30'))
    foreach ($r in $ranges) {
        if ($t -ge [timespan]::Parse($r[0]) -and $t -le [timespan]::Parse($r[1])) { return $true }
    }
    return $false
}

# 同品种向后/向前各推几个月（AU2702 -> AU2701..AU2708），用于找主力。
# 郑商所的 3 位码（MA701 = 2027年1月）单独处理——以前这里只认 4 位，
# 3 位码直接原样返回、换月检测整段静默失效。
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
function Get-Variants($code, $months) {
    $list = @()
    if ($code -match '^([A-Z]+)(\d{2})(\d{2})$') {
        $p = $Matches[1]; $yy = [int]$Matches[2]; $mm = [int]$Matches[3]
        for ($i = -2; $i -le $months; $i++) {
            if ($i -eq 0) { continue }
            $m = $mm + $i; $y = $yy
            while ($m -gt 12) { $m -= 12; $y++ }
            while ($m -lt 1) { $m += 12; $y-- }
            $list += ('{0}{1:00}{2:00}' -f $p, $y, $m)
        }
        return @($code) + $list
    }
    if ($code -match '^([A-Z]+)(\d)(\d{2})$') {
        $p = $Matches[1]; $y = [int]$Matches[2]; $mm = [int]$Matches[3]
        for ($i = -2; $i -le $months; $i++) {
            if ($i -eq 0) { continue }
            $m = $mm + $i; $yy = $y
            while ($m -gt 12) { $m -= 12; $yy++ }
            while ($m -lt 1) { $m += 12; $yy-- }
            $list += ('{0}{1}{2:00}' -f $p, $yy, $m)
        }
        return @($code) + $list
    }
    return @($code)
}

# ---------- 源 1：新浪（批量，分批 30）----------
function Get-SinaQuotes($codes) {
    $hdr = @{ 'Referer' = 'https://finance.sina.com.cn'; 'User-Agent' = 'Mozilla/5.0' }
    $out = @{}
    $arr = @($codes)
    for ($i = 0; $i -lt $arr.Count; $i += 30) {
        $end = [math]::Min($i + 29, $arr.Count - 1)
        $batch = $arr[$i..$end]
        $list = ($batch | ForEach-Object { 'nf_' + $_ }) -join ','
        $r = Invoke-WebRequest -Uri "https://hq.sinajs.cn/list=$list" -Headers $hdr -UseBasicParsing -TimeoutSec 15
        $body = [System.Text.Encoding]::GetEncoding('GB18030').GetString($r.RawContentStream.ToArray())
        foreach ($line in ($body -split "`n")) {
            if ($line -notmatch 'hq_str_nf_([A-Z0-9]+)="(.*)";') { continue }
            $code = $Matches[1]
            $f = $Matches[2] -split ','
            if ($f.Count -lt 28) { continue }
            $last = 0.0; $prev = 0.0; $avg = 0.0; $oi = 0.0
            $lastOk = [double]::TryParse($f[8], [ref]$last) -and $last -gt 0
            $prevOk = [double]::TryParse($f[10], [ref]$prev) -and $prev -gt 0
            $avgOk = [double]::TryParse($f[27], [ref]$avg) -and $avg -gt 0
            $oiOk = [double]::TryParse($f[13], [ref]$oi) -and $oi -gt 0
            $hms = Format-Hms $f[1]
            # 期货价格恒 > 0。解析失败/停牌/无成交时 TryParse 会把 $last 留在 0，
            # 以前就带着 0 当真实价输出（还配一个 -100% 的涨跌幅）。
            # 置成 $null：显示为空、JSON 为 null，任何拿它算数的调用方会当场炸，而不是悄悄算出 0 元。
            $lastVal = if ($lastOk) { $last } else { $null }
            $chgVal = if ($lastOk -and $prevOk) { [math]::Round(($last - $prev) / $prev * 100, 2) } else { $null }
            $avgVal = if ($avgOk) { [math]::Round($avg, 3) } else { $null }
            $oiVal = if ($oiOk) { [math]::Round($oi, 0) } else { $null }
            # 持仓量读不到 → 主力换月检测会静默跳过这个品种，得说一声
            if (-not $oiOk) { $script:warns += ('{0} 的持仓量读不到（原始「{1}」），换月检测会跳过它' -f $code, $f[13]) }
            $out[$code] = [pscustomobject]@{
                Code = $code; Name = $f[0]; Last = $lastVal
                Chg = $chgVal; Bid = $f[6]; Ask = $f[7]; Avg = $avgVal; OI = $oiVal; Vol = $f[14]
                Time = $hms; Date = $f[17]; QTime = (Parse-QTime $f[17] $hms); Src = 'sina'
            }
        }
        Start-Sleep -Milliseconds 120
    }
    return $out
}

# ---------- 源 2：东财 push2（逐条）----------
function Get-EmQuote($code) {
    $sid = To-EmSecid $code
    if (-not $sid) { return $null }
    $u = "https://push2.eastmoney.com/api/qt/stock/get?secid=$sid&fields=f43,f57,f58,f59,f60,f169,f170,f47,f48,f86"
    $r = Invoke-RestMethod -Uri $u -TimeoutSec 10 -Headers @{ 'User-Agent' = 'Mozilla/5.0' }
    if ($null -eq $r.data) { return $null }
    $d = $r.data
    $scale = [math]::Pow(10, [int]$d.f59)
    $last = 0.0
    if ($null -ne $d.f43 -and $d.f43 -ne '-') { $last = [double]$d.f43 / $scale }
    $chg = 0.0
    if ($null -ne $d.f170 -and $d.f170 -ne '-') { $chg = [double]$d.f170 / 100 }
    $qt = $null; $hms = ''; $ds = ''
    if ($null -ne $d.f86 -and $d.f86 -gt 0) {
        $qt = [datetimeoffset]::FromUnixTimeSeconds([long]$d.f86).ToLocalTime().DateTime
        $hms = $qt.ToString('HH:mm:ss'); $ds = $qt.ToString('yyyy-MM-dd')
    }
    return [pscustomobject]@{
        Code = $code; Name = $d.f58; Last = [math]::Round($last, 4); Chg = [math]::Round($chg, 2)
        Bid = ''; Ask = ''; Avg = ''; OI = ''; Vol = $d.f47
        Time = $hms; Date = $ds; QTime = $qt; Src = 'eastmoney'
    }
}

# ---------- 取数 ----------
$now = Get-Date
$errs = @()
$all = @{}
$want = @($Codes)

# 主力检测要先广搜候选（仅 sina 批量时值得；eastmoney 逐条太慢）
$rollEnabled = (-not $NoRoll) -and ($Source -ne 'eastmoney')
if ($rollEnabled) {
    $cand = @{}
    foreach ($c in $Codes) { foreach ($v in (Get-Variants $c $RollMonths)) { $cand[$v] = $true } }
    $want = @($cand.Keys)
}

if ($Source -ne 'eastmoney') {
    try {
        $sina = Get-SinaQuotes $want
        foreach ($k in $sina.Keys) { $all[$k] = $sina[$k] }
    } catch { $errs += 'sina: ' + $_.Exception.Message }
}

if ($Source -ne 'sina') {
    foreach ($c in $Codes) {
        if ($all.ContainsKey($c)) { continue }
        try {
            $q = Get-EmQuote $c
            if ($q) { $all[$c] = $q } else { $errs += ("eastmoney[{0}]: empty" -f $c) }
        } catch { $errs += ("eastmoney[{0}]: {1}" -f $c, $_.Exception.Message) }
    }
}

$rows = @()
foreach ($c in $Codes) {
    if ($all.ContainsKey($c)) { $rows += $all[$c] }
    else { $errs += ("no data: {0}" -f $c) }
}

if ($rows.Count -eq 0) {
    $errs | ForEach-Object { $script:warns += $_ }
    if ($Json) {
        $payload = [pscustomobject]@{
            ok    = $false
            _meta = [pscustomobject][ordered]@{
                ok             = $false
                at             = $now.ToString('yyyy-MM-ddTHH:mm:sszzz')
                source         = 'quotes:sina+eastmoney'
                trading        = $null
                stale          = @()
                batchStalled   = $false
                windowRestored = $false
                warnings       = @($script:warns)
                missing        = @($script:missing)
                error          = 'NO_DATA 所有源都没取到'
            }
            main   = @()
            quotes = @()
            saved  = ''
        }
        ConvertTo-Json -InputObject $payload -Depth 6
    } else {
        'ERR:NO_DATA  所有源都没取到'
        $errs | ForEach-Object { '  ' + $_ }
    }
    exit 1
}
if ($errs.Count -gt 0) {
    $errs | ForEach-Object { $script:warns += $_ }
    $errs | ForEach-Object { W ('WARN ' + $_) }
}

# ---------- 主力检测 ----------
$mainRows = @()
if ($rollEnabled) {
    foreach ($c in $Codes) {
        if ($c -notmatch '^([A-Z]+)\d') { continue }
        $p = $Matches[1]
        # 郑商所 3 位写法：价格能取到（走东财），但新浪不认这种写法、拿不到持仓量，
        # 换月检测必然会静默失效。与其让人以为算过了，不如直接说清楚。
        if ($c -match '^[A-Z]+\d{3}$') {
            $script:warns += ('{0} 是郑商所 3 位写法：价格能取，但查不到持仓量，换月检测对它无效——换成 4 位写法（如 MA2701）再跑' -f $c)
            continue
        }
        # 3 位（郑商所）和 4 位合约都要能配对
        $group = @($want | Where-Object { $_ -match ('^' + $p + '\d{3,4}$') -and $all.ContainsKey($_) })
        if ($group.Count -eq 0) { continue }
        $best = $null
        foreach ($g in $group) {
            $oi = 0.0
            [void][double]::TryParse([string]$all[$g].OI, [ref]$oi)
            if ($null -eq $best -or $oi -gt $best.Oi) { $best = [pscustomobject]@{ Code = $g; Oi = $oi } }
        }
        if ($null -eq $best -or $best.Oi -le 0) { continue }
        $curOi = 0.0
        if ($all.ContainsKey($c)) { [void][double]::TryParse([string]$all[$c].OI, [ref]$curOi) }
        $mainRows += [pscustomobject]@{
            Code = $c; Main = $best.Code; Oi = [int]$best.Oi; MyOi = [int]$curOi; Ts = $now.ToString('yyyy-MM-dd HH:mm:ss')
        }
        if ($best.Code -ne $c) {
            W ('ROLL {0} -> {1}   主力已换月  OI {2} -> {3}  (自选里这个不是主力，成交可能清淡)' -f $c, $best.Code, [int]$curOi, [int]$best.Oi)
        } else {
            W ('MAIN {0} OI={1}   (自选即主力)' -f $c, [int]$best.Oi)
        }
    }
    if ($mainRows.Count -gt 0) {
        if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
        $mainCsv = Join-Path $OutDir 'main.csv'
        $mainRows | Export-Csv -LiteralPath $mainCsv -NoTypeInformation -Encoding UTF8
        W ('MAIN_SAVED {0}' -f $mainCsv)
    }
} else {
    $script:missing += '主力换月没算（单源模式 / -NoRoll 会跳过）'
}

# ---------- 过期判定 ----------
$trading = if ($AssumeTrading) { $true } else { Test-TradingHours $now }
$stale = @()
foreach ($x in $rows) {
    if ($null -eq $x.QTime) {
        # 没有时间戳：**非交易时段不算过期**，否则周末/收盘后每条降级行都会进 STALE，
        # 把下面的 NOTRADING 分支彻底堵死。
        if ($trading) { $stale += ($x.Code + '(无时间戳)') } else { $script:missing += ($x.Code + ' 源没给时间戳') }
        continue
    }
    $age = ($now - $x.QTime).TotalSeconds
    $x | Add-Member -NotePropertyName AgeSec -NotePropertyValue ([int]$age) -Force
    if ($trading -and $age -gt $MaxAgeSec) { $stale += ('{0}({1}s)' -f $x.Code, [int]$age) }
}

# ---------- 输出 ----------
W 'CODE     NAME          LAST        CHG%      BID          ASK          AVG         OI           TIME       SRC'
foreach ($x in $rows) {
    W (('{0,-8} {1,-12} {2,-11} {3,7}  {4,-12} {5,-12} {6,-11} {7,-12} {8,-10} {9}' -f `
        $x.Code, $x.Name, $x.Last, $x.Chg, $x.Bid, $x.Ask, $x.Avg, $x.OI, $x.Time, $x.Src))
}

$srcStat = ($rows | Group-Object Src | ForEach-Object { '{0}={1}' -f $_.Name, $_.Count }) -join ' '
W ('SRC {0}  ({1} 条)  now={2}  trading={3}' -f $srcStat, $rows.Count, $now.ToString('HH:mm:ss'), $trading)

# ---------- 过期判定：不只看时钟，也看数据自己怎么说 ----------
# 如果每个合约的最新 tick 都停在**同一个时刻**，那不是个别合约延迟，是「整批停推」——
# 收盘了，或者数据源挂了。这两种都不该报成逐条 STALE。
$uniqTimes = @($rows | Where-Object { $null -ne $_.QTime } | ForEach-Object { $_.QTime.ToString('yyyy-MM-dd HH:mm') } | Sort-Object -Unique)
$agesAll = @($rows | Where-Object { $null -ne $_.QTime } | ForEach-Object { [int]$_.AgeSec })
$maxAge = if ($agesAll.Count -gt 0) { ($agesAll | Measure-Object -Maximum).Maximum } else { 0 }
# 只"同一分钟"不算停推——盘中同一分钟里 12 个合约时间一致很正常。
# 必须**又一致又超过 10 分钟**才算整批停推，否则这个字段会天天是 true。
# 而且要**交易时段内**才有意义：周末/收盘后所有合约停在同一时刻是正常现象，
# 不加这个门就会在休市时报"数据源断了"，还把 NOTRADING 挤掉。
$batchStalled = ($trading -and $uniqTimes.Count -eq 1 -and $rows.Count -gt 1 -and $maxAge -gt 600)

if ($stale.Count -gt 0 -or $batchStalled) {
    # 「整批停推」必须排在逐条 STALE 前面：
    # 全部 >10 分钟时逐条也全都 >120 秒，先判 STALE 的话 STALLED 永远打不出来。
    if ($batchStalled) {
        # 别直接取 $rows[0] —— 第一条可能是没时间戳的东财降级行，取 .QTime 会空引用
        $stamp = @($rows | Where-Object { $null -ne $_.QTime }) | Select-Object -First 1
        $when = if ($stamp) { $stamp.QTime.ToString('HH:mm') } else { '(无时间戳)' }
        W ('STALLED 全部 {0} 个合约都停在 {1}（整批停推：不是收盘就是数据源断了，别当成实时价）' -f $rows.Count, $when)
        $script:warns += '整批停推（所有合约同一时刻，且已超过 10 分钟）'
    }
    if ($stale.Count -gt 0) {
        W ('STALE 行情过期: ' + ($stale -join ', '))
    }
} else {
    $ages = $rows | Where-Object { $null -ne $_.QTime } | ForEach-Object { [int]$_.AgeSec } | Sort-Object
    if ($ages.Count -gt 0) {
        if (-not $trading) {
            # 非交易时段数据本来就停在上一场收盘，说 "FRESH" 是误导
            W ('NOTRADING 非交易时段，不判过期（最新一条 {0}s 前，即上一场收盘）' -f $ages[-1])
        } else {
            W ('FRESH max_age={0}s (阈值 {1}s)' -f $ages[-1], $MaxAgeSec)
        }
    }
}

W 'RULE 本数据只用于看方向；填价/判成交请以 app 盘口为准'

$sinaN = @($rows | Where-Object { $_.Src -eq 'sina' }).Count
if ($sinaN -eq 0) {
    W 'DEGRADED 新浪全挂，现在只有东财（无 BID/ASK/OI）—— 可以看方向，禁止下单'
} elseif ($sinaN -lt $rows.Count) {
    W ('DEGRADED {0} 条降级到东财，无盘口' -f ($rows.Count - $sinaN))
}

# warnings 必须**打出来**：以前只往 _meta.warnings 里塞，文本模式永远看不见，
# 等于"提醒"只在 JSON 消费方那边存在。
foreach ($w in $script:warns) { W ('WARN ' + $w) }
foreach ($m in $script:missing) { W ('MISS ' + $m) }

# ---------- 落盘 ----------
$savedPath = ''
if (-not $NoSave) {
    try {
        if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
        $csv = Join-Path $OutDir ("quotes-{0}.csv" -f $now.ToString('yyyyMMdd'))
        $objs = $rows | ForEach-Object {
            [pscustomobject]@{
                ts = $now.ToString('yyyy-MM-dd HH:mm:ss')
                code = $_.Code; name = $_.Name; last = $_.Last; chg = $_.Chg
                bid = $_.Bid; ask = $_.Ask; avg = $_.Avg; oi = $_.OI; vol = $_.Vol
                qtime = ('{0} {1}' -f $_.Date, $_.Time).Trim()
                src = $_.Src
            }
        }
        $objs | Export-Csv -LiteralPath $csv -Append -NoTypeInformation -Encoding UTF8
        $savedPath = $csv
        W ('SAVED {0}' -f $csv)
    } catch {
        $script:warns += ('save_failed: ' + $_.Exception.Message)
        W ('WARN save_failed: {0}' -f $_.Exception.Message)
    }
}

# ---------- JSON 信封（跟 state / deals / position2 同一个形状）----------
if ($Json) {
    $payload = [pscustomobject]@{
        ok    = $true
        _meta = [pscustomobject][ordered]@{
            ok             = $true
            at             = $now.ToString('yyyy-MM-ddTHH:mm:sszzz')
            source         = 'quotes:sina+eastmoney'
            trading        = $trading
            stale          = @($stale)
            batchStalled   = $batchStalled
            windowRestored = $false
            warnings       = @($script:warns)
            missing        = @($script:missing)
            status         = (Get-ResultStatus $true)
            degraded       = (@($script:warns).Count -gt 0 -and @($script:missing).Count -eq 0)
            why            = (Get-ResultWhy $true)
        }
        main   = @($mainRows)
        quotes = @($rows | ForEach-Object {
            [ordered]@{
                contract  = $_.Code
                name      = $_.Name
                last      = $_.Last
                chgPct    = $_.Chg
                bid       = $_.Bid
                ask       = $_.Ask
                avg       = $_.Avg
                oi        = $_.OI
                quoteTime = $_.Time
                source    = $_.Src
                ageSec    = $_.AgeSec
            }
        })
        saved  = $savedPath
    }
    ConvertTo-Json -InputObject $payload -Depth 6
    exit 0
}
