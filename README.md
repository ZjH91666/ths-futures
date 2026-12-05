# ths-futures

Read the UI state of **同花顺期货通** (THS Futures, `happ.exe`, a WPF client) on Windows via
UI Automation — positions, fills with fees, equity, quotes. **Read-only: no order code in this repo.**

## Supported software — exactly one

| | |
|---|---|
| ✅ **同花顺期货通**（Windows PC 客户端，`happ.exe`） | 本仓库唯一支持的软件 |
| ❌ 同花顺主客户端 / 手机 App / 网页版 | 没测过，几乎肯定不适用 |
| ❌ 文华财经 / 博易大师 / 快期 / 券商自带客户端 | 不支持 |

THS does ship an official API; this project is the *UI layer* alternative — it works on an
already-logged-in desktop client, needs no API key, and can read things the API does not hand
you directly (per-fill price and commission, position cost basis).

> **Not an official THS product.** Not affiliated with, endorsed by, or authorized by 同花顺.
> Automating a client's UI may violate that client's terms of service — you use this at your own risk.

## ⚠️ 使用前必读

1. **只在虚拟盘（模拟盘）里用。** 这套工具是为模拟盘写的，**不要用于实盘**。非要试实盘：先用模拟盘跑满一周、每次自己核对数据，盈亏与合规责任全部由你承担。完整条款见 [DISCLAIMER.md](DISCLAIMER.md)。
2. **只读** —— 这个仓库里没有下单、没有止损、没有撤单的代码。
3. **窗口不能最小化** —— 最小化时 UIA 读出来是残数据，比不读更危险。
4. **`position.ps1` 会动鼠标** —— 右键持仓行 → 打开/关闭止损对话框，跑的时候别动鼠标。
5. **不构成投资建议** —— 期货有高风险，可能损失全部本金。
6. **界面版本一变就可能失效** —— 失效是安全的（找不到元素 / 行数为 0），不会误操作。

完整中文说明：[docs/使用说明.md](docs/使用说明.md)

---

## 为什么值得存在

同花顺期货通没有开放的个人 API 通道可用（官方 API 需申请与权限），且它的**持仓表、损盈单行是自绘控件**，
常规自动化工具（UIA 树、截图 OCR）都拿不到结构化数据。这套脚本从 Windows UI Automation 的**文字层**读：

- **成交表** `QryTradeControl` 是标准 WPF DataGrid → 每笔的时间/合约/买卖/开平/**成交价**/**手续费**/手数都能读
- **持仓表**是自绘 → 绕道「右键持仓行 → 止损止盈 → 设置止损单 → 读对话框 → 取消」，从对话框里取到该行的合约/方向/成本/盈亏/最新价
- **行情**走新浪（主）→ 东方财富（备），不依赖客户端自选表（那是位图）

## 安装

### 方式 A：作为 DSH skill

把整个目录复制进 DSH 的 skills 目录，重启 DSH：

```
<skills 根目录>/thsqht/     ← 目录名随意，SKILL.md 里 name 是 thsqht
```

之后 `skill(name="thsqht")` 就能加载用法。

### 方式 B：直接跑脚本

不需要 DSH，装了 Windows PowerShell 5.1 就行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\state.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\quotes.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\deals.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\deals.ps1 -Csv    # 存档为 csv
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\position.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\position.ps1 -Json
```

## 能读什么

| 脚本 | 读什么 | 动不动窗口 |
|---|---|---|
| `state.ps1` | 账户权益/可用、下单面板、持仓表行数、底部指数 | 只读 |
| `quotes.ps1` | 12 个合约行情（新浪→东财兜底）、主力换月检测、过期判定 | 完全不碰 |
| `deals.ps1` | 成交明细：时间/合约/买卖/开平/**成交价**/**手续费**/手数 | 只切页签 |
| `position.ps1` | 持仓全貌：合约/方向/手数/成本/盈亏/最新价 | **右键 + 开关对话框** |

## 不能做什么

- **不下单、不设止损**。这个包里没有任何写操作代码。
- 不读自选表行情行、K 线、五档（整块位图，UIA 零节点）。
- 不做技术分析、不给交易建议。

## 可选：DSH 设置面板（`plugin/dsh-ths-risk`）

一个 DSH 插件，在设置里加一页「鱼鱼玩期货」，编辑 `risk.json`——下单脚本启动时读的那份闸门配置。

**它没有唤醒功能。** 不设定时器、不监听事件、**不会主动叫醒任何会话**，也不会自己盯盘或到点跑脚本。
你打开设置页它才渲染，点保存才写文件。想要「自动看盘 / 自动下单」，得**自己挂 DSH 的定时任务**让 agent 到点醒来跑脚本——插件只管配置，不管调度。

**本仓库不含下单脚本**（`act.ps1` / `stop.ps1` 没开源），所以这个面板对纯只读用法没有作用。它是留给「自己有下单脚本、想给脚本加一道闸门」的人的：只要你的脚本读同一份 `risk.json` 并按字段拒绝，面板就能用。

装法：

```
plugin_manager install_bundle target=<本仓库>\plugin\dsh-ths-risk
```

详见 [plugin/dsh-ths-risk/README.md](plugin/dsh-ths-risk/README.md)。

## 前提

- Windows + 同花顺期货通已启动并登录
- **Windows PowerShell 5.1**（脚本是 UTF-8 with BOM；pwsh 7 也能跑但没系统测过）
- 窗口**不能最小化**（最小化时 UIA 元素不可用，会抛 `ElementNotEnabledException`）

## 关键实现说明（改代码前必读）

**1. 哪些表格能读**

| 控件 | 能读吗 | 原因 |
|---|---|---|
| 成交表 `QryTradeControl` | ✅ 单元格有值 | 标准 WPF DataGrid |
| 持仓表 `QryPositionControl` | ❌ 只有列头 | 行是自绘 |
| 损盈单 `QryStopOrderWidget` | ❌ 只有行数 | 行是自绘 |
| 自选表 | ❌ 零节点 | 整块位图 |

**2. 期货和期权的止损对话框不一样**：期权 `最新价：78.0` 连写，期货 `最新价：` + `10920` 两段。
`position.ps1` 用坐标配对读，两种都认。

**3. 切页签不要用坐标点击**，用 `SelectionItemPattern.Select()`——坐标经常点不中。

**4. 右键菜单是两级子菜单**：`止损止盈` 悬停才展开 `设置止损单/设置止盈单`；
悬停后要"抖一下鼠标"（+8,+3 再回来），滑向子菜单要分步移动，瞬移会被判为离开菜单。

**5. 成交表会被刷**：客户端只保留最近若干条。要看历史只能定时 `deals.ps1 -Csv` 存档；
实测一笔 200 手的交易，过一两小时再看只剩 1 笔。

## 免责

只读工具，不构成投资建议。界面布局随版本变化，脚本可能失效——失效时表现为找不到元素或行数为 0，
**不会误操作**（因为没有任何写操作）。

## ⚠️ 仅限模拟盘

**这套工具只用于模拟盘和行情研究。**

- 它不下单，不会直接造成实盘损失
- 但界面状态可能滞后或读错，**不要用它替代自己的核对**
- 拿它做实盘决策的唯一依据 = 风险自负

## License

MIT — 见 [LICENSE](LICENSE)。
