---
name: "thsqht"
description: "读同花顺期货通（PC 客户端）的状态：持仓全貌、成交明细、资金、行情、主力合约。只读，不下单。当用户问「同花顺里我现在什么仓位 / 持的是什么 / 成本多少 / 今天成交了哪些 / 手续费多少 / 行情多少 / 主力换月了吗」时使用。"
---

# thsqht · 同花顺期货通读取工具

一套 PowerShell 脚本，通过 Windows UI Automation 读同花顺期货通（`happ.exe`）的界面。
**只读 —— 这个包里没有任何下单代码。**

> **只支持「同花顺期货通」这一个软件**（Windows PC 客户端 `happ.exe`）。
> 不支持同花顺主客户端、手机 App、网页版，也不支持文华/博易/快期等其它交易软件。
> 完整说明见 `docs/使用说明.md`。

## 前置条件

- Windows
- 同花顺期货通已启动并登录
- **Windows PowerShell 5.1**（系统自带）。脚本是 UTF-8 with BOM，在 PowerShell 7 上没系统测过，建议就用 5.1
- 窗口不必在前台，但**不能最小化**（最小化时 UIA 读不到）。脚本会尝试自动还原并记进 `_meta.warnings`

## 五个脚本

| 脚本 | 读什么 | 要不要碰窗口 |
|---|---|---|
| `state.ps1` | 账户权益/可用、下单面板、持仓表行数、底部指数 | 只读 |
| `quotes.ps1` | 12 个合约行情（新浪→东财兜底）、主力合约检测 | 完全不碰 |
| `deals.ps1` | 成交明细：时间/合约/买卖/开平/**成交价**/**手续费**/手数 | 抢前台 + 切页签（UIA，不点坐标） |
| `position2.ps1` | 持仓全貌（纯 UIA）：合约/方向/持仓/成本/浮盈/保证金/资金占比 | **不动鼠标** |
| `position.ps1` | **兼容路径**：同上但走右键对话框，只在需要**最新价**时用 | 会右键+开关对话框 |

另有四个不是"入口脚本"的共享文件：`common.ps1`（找窗口/切页签/并发锁）、`lib.ps1`（键鼠注入/前台操作）、`ticks.ps1`（合约 tick 尺寸表）、`layout.ps1`（**和客户端版本绑死的东西全在这里**：表格 AutomationId、成交表列索引、持仓表列名、页签名）。
`position2.ps1` 只引 `common.ps1` 和 `layout.ps1`，不引 `lib.ps1`——它宣称不动鼠标，就不该把 `mouse_event` 那套编译进来。

## 客户端升级了先跑这个

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\check-layout.ps1
```

它把 `layout.ps1` 的定义和**实际界面**逐项对一遍：

```
OK   持仓表在，列头 21 个
OK   持仓表列名全对
OK   成交表在，列头 11 个
OK   损盈单表在，列头 12 个
LAYOUT_OK 界面上这几样和 layout.ps1 对得上
```

对不上就 `LAYOUT_MISMATCH` + exit 4，并列出**新增/消失了哪些列**。
比"某次读数据读出莫名其妙的结果"早一步知道。

客户端改版了 → 改 `layout.ps1` 一个文件就行，不用满仓库找。

## 用法

```powershell
# 四个入口都支持 -Json，输出同一个信封 { ok, _meta, rows/data }
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\state.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\quotes.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\deals.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\deals.ps1 -Csv -Limit 20
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\position2.ps1     # 首选：毫秒、不动鼠标
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\position.ps1      # 需要最新价时才用
```

常用参数：

| 脚本 | 参数 |
|---|---|
| `state` | `-Json`、`-Full`（附全部文本） |
| `quotes` | `-Codes AU2702,AG2702`、`-MaxAgeSec 120`、`-Source auto\|sina\|eastmoney`、`-RollMonths 6`、`-NoRoll`、`-NoSave`、`-AssumeTrading`、`-OutDir`、`-Json` |
| `deals` | `-Limit N`（最近 N 笔，最新在上）、`-Csv`、`-Json` |
| `position2` | `-Json` |
| `position` | `-Json`、`-Force`（跳过"鼠标正在动"检查） |

**读之前先看 `_meta`**：`ok=false` 表示"我没看见"，不是"没有"；`warnings` 里影响结论，`missing` 里只是没拿到。

运行时文件（行情归档、主力表、成交存档）写在 `%LOCALAPPDATA%\ths-futures\`，不写脚本目录。

## 关键实现说明（改代码前必读）

**1. 哪些表格能读，哪些不能**

| 控件 | 能读吗 | 原因 |
|---|---|---|
| 成交表 `QryTradeControl` | ✅ 单元格有值 | 标准 WPF DataGrid |
| 持仓表 `QryPositionControl` | ✅ **行是 `DataItem`**，单元格是 `ControlType.Custom`，`Name` 就是显示文本 | 2026-12-06 更正：之前以为行是自绘、只能读列头，是**错的** |
| 损盈单 `QryStopOrderWidget` | ❌ 只有行数 | 这个才是真的自绘 |
| 自选表 | ❌ 零节点 | 整块位图 |

**持仓两条路，按需选：**

| 脚本 | 怎么读 | 速度 | 动鼠标 | 有最新价 |
|---|---|---|---|---|
| `position2.ps1` | 纯 UIA 遍历 `DataItem` | 毫秒 | ❌ 不动 | ❌ 没有（用 `quotes.ps1`） |
| `position.ps1` | 右键持仓行 → 止损止盈 → 设置止损单 → 读对话框 → 点取消 | 每行 3~5 秒 | ✅ 会动 | ✅ 有 |

`position2.ps1` 还能顺带读到老版本读不到的东西：保证金、资金占比、逐笔浮盈、浮盈比例、持仓均价、盯市浮盈、交易类型。

**2. 期货和期权的对话框不一样**

| | 期权 | 期货 |
|---|---|---|
| 最新价 | `最新价：78.0` 连写 | `最新价：` + `10920` **两段** |

`position.ps1` 用坐标配对读最新价，两种都认。

**3. 切页签不要用坐标点击**

用 `SelectionItemPattern.Select()`：

```powershell
$t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sel)
$sel.Select()
```

坐标点击经常点不中。

**4. 右键菜单是两级子菜单**

`止损止盈` hover 才展开 `设置止损单/设置止盈单`。
- 悬停后“抖一下鼠标”（+8,+3 再回来）才会展开
- 滑向子菜单要分 10 步移动，瞬移会被判为离开菜单

**5. 成交表会被刷**

软件只保留最近若干条。`deals.ps1` 只读当前列表——**想看历史就得定时 `-Csv` 存档**。

## 读不到的东西（别浪费时间）

- 左上自选表的行情行（整块位图，Ctrl+A/Ctrl+C 也复制不出来）
- K 线、五档
- **损盈单**的行内容（这个是真自绘，只能读到行数）
- 持仓的「最新价」（`position2.ps1` 没有这列，要就跑 `quotes.ps1` 或老的 `position.ps1`）
- 历史成交（列表有上限，过了就没了）

## 这个包现阶段不包含什么

- **写操作**（下单 / 止损 / 闸门）—— 那些要处理确认框、面板残留品种、多张止损单并存，
  风险等级和读完全不是一回事。**等全部测试通过后会和本包放在同一个仓库里**，现在还没放。
- 不处理"多张止损单并存"的风险（那是写操作的事）

## 免责

只读工具，不构成投资建议。界面布局随版本变化，脚本可能失效——失效时表现为找到不元素/行数为 0，不会误操作。

## ⚠️ 仅限模拟盘 / 仅读

**这套工具只用于模拟盘和行情研究。**

- 它**不下单**，所以不会直接造成实盘损失
- 但它的定位是"模拟盘辅助"——拿它做实盘决策前的唯一依据，风险自负
- 界面状态可能滞后、可能读错，**不要用它替代自己的核对**

同花顺期货通的实盘交易有独立的风控体系；本工具与该体系无关，也不代表那套体系。