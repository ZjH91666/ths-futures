# layout.ps1 —— 和「同花顺期货通」客户端版本绑死的东西，全部集中在这里
#
# 为什么单独一个文件：这些常量（表格 AutomationId、列索引、列名、列头预期）
# 散在五六个脚本里，客户端一升级就得满仓库找。集中之后，改一个文件就够了。
#
# 改完记得跑：powershell -File check-layout.ps1
# 它会把这里的定义和**实际界面**对一遍，对不上直接报出来。
#
# 实测环境：Windows 11 + 同花顺期货通 PC 客户端（2026-12 月版本，持仓表 21 列）

$Layout = @{
    # ---------- 表格 AutomationId ----------
    PositionGrid = 'QryPositionControl'
    TradeGrid    = 'QryTradeControl'
    StopGrid     = 'QryStopOrderWidget'

    # ---------- 成交表列索引（deals.ps1 用，0 起始）----------
    # 实测映射：c0 账号 c1 成交编号 c2 时间 c3 品种 c4 合约 c5 买卖 c6 开平
    #           c7 成交价 c8 平仓盈亏(逐笔) c9 手续费 c10 成交量 c11 编号 c12 投保
    DealColTime  = 2
    DealColName  = 3
    DealColCode  = 4
    DealColSide  = 5
    DealColOpen  = 6
    DealColPrice = 7
    DealColPnl   = 8
    DealColFee   = 9
    DealColLots  = 10

    # 列头预期（数量对得上时才逐列比对；对不上就跳过，不然会报一堆假警）
    DealExpect = @{ 2 = '时间'; 4 = '合约'; 7 = '成交价'; 9 = '手续费'; 10 = '成交量' }

    # ---------- 持仓表**必需**列（不要求全等）----------
    # 实测：TAS仓位/TAS成本 这两列只在「有持仓且合约支持 TAS」时出现——
    # 比赛号持 i2701 时 21 列，测试号空仓时 19 列，同一个客户端。
    # 所以不能比全等，只能比「关键列必须在」。
    PositionRequired = @('操作','品种','合约号','多空','总仓','保证金','资金占比')

    # ---------- 持仓表列名序列（position2.ps1 用）----------
    # 2026-12-06 下午实测 21 列（前一版 19，新增 TAS仓位 / TAS成本）。
    # 对不上只 warn，**不会错位**：映射按列头 X 动态做，多几列照样对。
    PositionColumns = @(
        '操作', '品种', '合约号', '多空', '总仓', '可用', '今仓', '今可用',
        '开仓均价', '盈利价差', '逐笔浮盈', '浮盈比例', '价值', '保证金',
        '资金占比', '持仓均价', '盯市浮盈', 'TAS仓位', 'TAS成本', '交易类型', '投保'
    )

    # ---------- 窗口识别 ----------
    # 按 pid 找 UIA 顶层窗；最小化时靠标题含这个词兜底
    WindowTitleHint = '同花顺'

    # ---------- 底部页签的显示名 ----------
    TabPosition = '持仓'
    TabTrade    = '成交'
    TabStop     = '损盈单'
}
