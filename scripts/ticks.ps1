# 最小变动价位（tick size）—— 唯一真源
# specs.ps1 用它写进 CSV，act.ps1 用它做价格校验并把 tick 换算成钱
# 单位与合约报价一致：元/吨、元/克、元/千克
$TickMap = @{
    'AU' = 0.02; 'AG' = 1;    'RU' = 5;    'RB' = 1;    'M'  = 1;    'TA' = 2
    'I'  = 0.5;  'MA' = 1;    'JM' = 0.5;  'FG' = 1;    'EG' = 1;    'SA' = 1
    'CU' = 10;   'AL' = 5;    'ZN' = 5;    'PB' = 5;    'NI' = 10;   'SN' = 10
    'HC' = 1;    'BU' = 1;    'FU' = 1;    'SP' = 2;    'SS' = 5;    'WR' = 1
    'J'  = 0.5;  'A'  = 1;    'B'  = 1;    'C'  = 1;    'CS' = 1;    'Y'  = 2
    'P'  = 2;    'PP' = 1;    'L'  = 1;    'V'  = 1;    'EB' = 1;    'PG' = 1
    'LH' = 5;    'JD' = 1;    'CF' = 5;    'CY' = 5;    'SR' = 1;    'OI' = 1
    'RM' = 1;    'AP' = 1;    'CJ' = 5;    'UR' = 1;    'SM' = 2;    'SF' = 2
    'PK' = 2;    'ZC' = 0.2;  'SC' = 0.1;  'NR' = 5;    'LU' = 1;    'BC' = 10
}

function Get-TickSize($code) {
    # **返回 $null = "不知道"，不是"不限制"**。
    # 期权/组合合约的最小变动价位按价格分档（深度虚值 0.5、实值 5），和期货的 1 不是一回事——
    # 别猜，猜出来的 tick 会让"偏离 2 tick"这种判断通过。
    # 期权/组合的几种写法都要认：g2702-C-8000（连字符）、MA701P（后缀 C/P）、MA701P2500（带行权价）
    if ($code -match '-[CP]-') { return $null }
    if ($code -match '^[A-Za-z]+\d{3,4}[CP]\d*$') { return $null }
    if ($code -match '^([A-Za-z]+)') {
        $p = $Matches[1].ToUpper()
        if ($TickMap.ContainsKey($p)) { return $TickMap[$p] }
    }
    return $null
}

# tick 换算成钱：每手每跳多少元
function Get-TickValue($code, $perLot) {
    $t = Get-TickSize $code
    if (-not $t -or -not $perLot -or $perLot -le 0) { return $null }
    return [math]::Round($t * $perLot, 4)
}
