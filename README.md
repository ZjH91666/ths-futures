# ths-futures

<h3 align="center">⚠️ 仅限模拟盘 / 虚拟盘 ⚠️</h3>

<p align="center"><b>不要用于实盘。错单、爆仓、亏钱、被封号——全部由你自己承担。</b></p>

<p align="center"><img alt="simulation only" src="https://img.shields.io/badge/%E4%BB%85%E9%99%90%E6%A8%A1%E6%8B%9F%E7%9B%98-%E7%A6%81%E6%AD%A2%E5%AE%9E%E7%9B%98-red?style=for-the-badge"></p>

Read the UI state of **同花顺期货通** (THS Futures, `happ.exe`, a WPF client) on Windows via
UI Automation — positions, fills with fees, equity, quotes, **and order placement / stop orders**.

## Supported software — exactly one

| | |
|---|---|
| ✅ **同花顺期货通**（Windows PC 客户端，`happ.exe`） | 本仓库唯一支持的软件 |
| ❌ 同花顺主客户端 / 手机 App / 网页版 | 没测过，几乎肯定不适用 |
| ❌ 文华财经 / 博易大师 / 快期 / 券商自带客户端 | 不支持 |

### ⚠️ 交易账户必须**嵌在行情端里**（不是独立交易客户端）

这是使用前提，不是建议：

| 要求 | 说明 |
|---|---|
| ✅ 交易账户登录在**「同花顺期货通」客户端内** | 行情、下单面板、持仓、委托、成交全在**同一个窗口**里 |
| ❌ 独立的交易客户端（券商版、期货公司版、CTP 独立端） | **完全读不到**——脚本找的是 `happ.exe` 的窗口，别的进程它看不见 |
| ❌ 只在网页/手机上有交易账户 | 同上 |

**为什么**：这套脚本是**文字层**操作——读那个窗口里的文字和控件，点那个窗口里的按钮。
交易账户没嵌在行情端里，就没有"那个窗口"可读可点。

**怎么确认**：客户端底部能看到「模拟交易-你的账号」那一行（带权益/可用/使用率），
并且「持仓 / 委托 / 成交 / 损盈单」几个页签里能看到真实的账户数据 —— 满足这两条就是对的。

THS does ship an official API; this project is the *UI layer* alternative — it works on an
already-logged-in desktop client, needs no API key, and can read things the API does not hand
you directly (per-fill price and commission, position cost basis).

> **Not an official THS product.** Not affiliated with, endorsed by, or authorized by 同花顺.
> Automating a client's UI may violate that client's terms of service — you use this at your own risk.

## ⚠️ 使用前必读

1. **只在虚拟盘（模拟盘）里用。** 这套工具是为模拟盘写的，**不要用于实盘**。非要试实盘：先用模拟盘跑满一周、每次自己核对数据，盈亏与合规责任全部由你承担。完整条款见 [DISCLAIMER.md](DISCLAIMER.md)。
2. **含写操作** —— 这个仓库里有下单（`act.ps1`）、止损（`stop.ps1`）、撤单（`cancel-order.ps1`）的代码。所有写操作默认**拒单**（`risk.json` 里 `mode: "readonly"`），要发真单必须自己改成 `auto` 并填口令。**改之前先读 `docs/风险与参数.md`。**
3. **窗口不能最小化** —— 最小化时 UIA 读不到内容。脚本会尝试自动还原并记一条 `warnings`，但还原可能失败（窗口被别的东西锁住时），失败会明确告诉你「读到的可能不全」。
4. **读持仓默认用 `position2.ps1`**（纯 UIA，不动鼠标）；`position.ps1` 会右键并开关止损对话框，只在需要**最新价**时用，跑的时候别动鼠标。
5. **不构成投资建议** —— 期货有高风险，可能损失全部本金。
6. **界面版本一变就可能失效** —— 只读脚本失效是安全的（找不到元素 / 行数为 0）。**写操作脚本失效时的安全性取决于它停在哪一步**：所有路径都是「不确定就停」，但停之前可能已经点了按钮——所以写操作后**必须看返回的结果码**（`ORDER_OK` / `ORDER_FAILED` / `ORDER_UNCONFIRMED`），`UNCONFIRMED` 绝不代表失败，先对账再动手。

完整中文说明：[docs/使用说明.md](docs/使用说明.md)

---

## 这个仓库不管什么

写清楚，省得两边都费劲：

| | |
|---|---|
| ❌ **不接定制** | 缺什么自己加。代码全在这里，`layout.ps1` 是唯一需要跟着客户端版本改的地方 |
| ❌ **不保证兼容同花顺未来版本** | 界面一变就可能全挂。跑 `scripts/check-layout.ps1` 能诊断出哪几样对不上 |
| ❌ **不接 PR 里的新功能** | 修 bug 的 PR 会看；"能不能加个 XX"这类不接 |
| ❌ **不回答"能不能帮我跑一下"** | 这是本地脚本，跑在你自己的机器上，我没法替你看屏幕 |
| ✅ **欢迎 fork 自己改** | MIT，随便改，改完不用告诉我 |

**为什么是这个态度**：这套东西是**给自己玩的**，开源是顺手。它和同花顺客户端版本绑得很死
（AutomationId、列数、按钮文字、布局锚点），每升一次客户端就可能要修。
把它当成"一个能跑的例子"，而不是"一个会被维护的产品"。

> 坏了怎么办：`powershell -File scripts\check-layout.ps1`，它会告诉你哪几样和界面不一致。
> 通常改 `layout.ps1` 里对应的一行就好。

## 为什么值得存在

同花顺期货通没有开放的个人 API 通道，而且常规手段（截图 OCR、按坐标点）很难稳定拿到表格数据。
这套脚本从 Windows UI Automation 的**文字层**读：

- **成交表** `QryTradeControl` 是标准 WPF DataGrid → 每笔的时间/合约/买卖/开平/**成交价**/**手续费**/手数都能读
- **持仓表** `QryPositionControl` 的行是 `DataItem`，每格是 `ControlType.Custom` 外框 + 子 `Text`，**显示文本在子 Text 的 `Name` 上**（空值格没有 Text）→ 19 列全可读（成本、浮盈、保证金、资金占比…），**不需要右键、不移动鼠标**
- **行情**走新浪（主）→ 东方财富（备），不依赖客户端自选表（那是位图）

持仓有两条路：`position2.ps1` 纯 UIA，毫秒级、不动鼠标（没有最新价）；`position.ps1` 走右键止损对话框，慢且有鼠标动作，但能拿到最新价。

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
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\position2.ps1     # 持仓（默认用这个）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\position.ps1      # 只在要最新价时
```

四个入口都支持 `-Json`，给程序/ai 读。

## 能读什么

| 脚本 | 读什么 | 动不动窗口 |
|---|---|---|
| `state.ps1` | 账户权益/可用、下单面板、持仓表行数、底部指数 | 只读 |
| `quotes.ps1` | 12 个合约行情（新浪→东财兜底）、主力换月检测、过期判定 | 完全不碰 |
| `deals.ps1` | 成交明细：时间/合约/买卖/开平/**成交价**/**手续费**/手数 | 抢前台 + 切页签（UIA，不点坐标） |
| `position2.ps1` | 持仓全貌：合约/方向/手数/成本/浮盈/保证金/资金占比（19 列） | **纯 UIA，不动鼠标** |
| `position.ps1` | 同上，多一个**最新价** | 右键 + 开关止损对话框 |

## 不能做什么

- **写操作默认关着**。`risk.json` 的 `mode` 默认是 `readonly`，要真单必须自己改成 `auto` 并填 `token`。
- 不读自选表行情行、K 线、五档（整块位图，UIA 零节点）。
- 不做技术分析、不给交易建议。

## 仓库里有什么 / 还没放进来什么

**现阶段只放了「看」的那一半。** 下单、止损、撤单、风控闸门这些写操作，**要等全部测试通过之后再开源**——
不是不给，是还没到敢给的时候。交易脚本上留一个没验完的边界，赔的是真钱。

| 类别 | 已经在仓库里 | 测试通过后放进来 |
|---|---|---|
| 读状态 | `state.ps1` `quotes.ps1` `deals.ps1` `position2.ps1` `position.ps1` | |
| 基础设施 | `common.ps1` `lib.ps1` `ticks.ps1` | |
| DSH 设置面板 | `plugin/dsh-ths-risk` | 面板编辑的 `risk.json` 由 `risk.ps1` 读，`risk.ps1` 同批放 |
| 下单 | | `act.ps1`（买多 / 卖空 / 平仓 / 限价单） |
| 止损止盈 | | `stop.ps1`（设置 / 查询 / 撤销 / 替换） |
| 闸门 | | `risk.ps1` + `risk.json`（总开关、手数上限、持仓上限、白名单、时段、口令） |
| 自检与辅助 | | `preflight.ps1` `specs.ps1` `baseline.ps1` `roll-check.ps1` `win.ps1` |

**写操作也在这个仓库里了**（`act.ps1` / `stop.ps1` / `cancel-order.ps1` / `risk.ps1`）。
但它们**默认全是只读模式**（`risk.json` 里 `mode: "readonly"`）——要发真单得自己改成 `auto` 并填口令。
首页那条红字横幅照旧：**只用于模拟盘**。

设置面板是给「自己有下单脚本、想加一道闸门」的人留的接口，现在装着也能用。

## 可选：DSH 设置面板（`plugin/dsh-ths-risk`）

一个 DSH 插件，在设置里加一页「鱼鱼玩期货」，编辑 `risk.json`——下单脚本启动时读的那份闸门配置。

**它没有唤醒功能。** 不设定时器、不监听事件、**不会主动叫醒任何会话**，也不会自己盯盘或到点跑脚本。
你打开设置页它才渲染，点保存才写文件。想要「自动看盘 / 自动下单」，得**自己挂 DSH 的定时任务**让 agent 到点醒来跑脚本——插件只管配置，不管调度。

**这个面板管的就是本仓库自己的写操作**：只要 `risk.json` 里的 `mode` 是 `auto`，
`act.ps1` / `stop.ps1` 每次启动都先读它，不满足就拒绝执行（改完立即生效，不用重启任何东西）。
你自己写的脚本如果也读同一份 `risk.json` 并按字段拒绝，同样能复用这个面板。

装法：

```
plugin_manager install_bundle target=<本仓库>\plugin\dsh-ths-risk
```

详见 [plugin/dsh-ths-risk/README.md](plugin/dsh-ths-risk/README.md)。

## 想定时跑？自己挂调度

这个仓库只提供脚本，**不含任何调度**。要让它在固定时点自己跑，得在外面挂：

**DSH 里**（定时把 agent 叫醒，再由它去调脚本）：

```
schedule_create title="盘中看持仓" target=this_session rrule="DTSTART;TZID=Asia/Shanghai:20261207T090500\nRRULE:FREQ=DAILY"
  prompt="跑 position2.ps1 和 quotes.ps1，把持仓和行情读出来"
```

**Windows 任务计划**（完全不依赖 DSH）：

```powershell
$act = New-ScheduledTaskAction -Execute "powershell.exe" `
  -Argument '-NoProfile -ExecutionPolicy Bypass -File "F:\ths-futures\scripts\deals.ps1" -Csv'
Register-ScheduledTask -TaskName "ths-deals-archive" -Action $act `
  -Trigger (New-ScheduledTaskTrigger -Daily -At "14:50")
```

**脚本自己不会醒，谁叫它它才动。**

## 一条实战经验：界面是真相，本地账本是存档

别把读到的数据当权威存档来用，也别指望客户端会替你留着：

- **成交表会被刷**：实测一笔 200 手的交易，过一两小时再看，只剩 1 条
- **本地记账不可信**：下单瞬间抓的权益快照，平仓后可能显示 delta=0，而实际已经变了

所以正确姿势是：**要数据就读界面**（`deals.ps1` / `position2.ps1`），**要历史就定时 `-Csv` 存档**。
反过来（信任本地文件、把界面当补充）会踩坑。

## 运行时文件写在哪

不写脚本目录（装进 `Program Files` 这类只读位置会直接失败），默认写 `%LOCALAPPDATA%\ths-futures\`：

```
quotes-YYYYMMDD.csv        quotes.ps1 每次运行**每个合约追加一行**（默认 12 个 = 12 行），表头只写一次
main.csv                   主力对照表
deals-YYYYMMDD-HHmmss.csv  deals.ps1 -Csv 的存档
```

`quotes.ps1 -OutDir D:\my-data` 可以换地方。

## 给 AI 用：输出约定（三条硬规矩）

这套脚本的第一用途是**给 agent 装眼睛**——让它能回答「我现在什么仓位」。所以输出格式不是随便定的：
`state.ps1` / `deals.ps1` / `position2.ps1` / `quotes.ps1` **四个都支持 `-Json`**，走同一个信封。

### 1.「没有」和「错」必须分得开

| 情况 | 输出 | 退出码 |
|---|---|---|
| 表在、确实 0 行（没持仓） | `POSITION rows=0  cols=19  at=...  (纯 UIA，未动鼠标)` + 下一行 `（没有持仓）` | 0 |
| 找不到表 / 窗口读不到 / 字段缺失 | `ERR:NO_POSITION_GRID` 之类 | 非 0 |

**绝不返回「空数组」冒充「没有持仓」。** 空数组会让 AI 顺着「我没仓位」往下推理，而真相可能是「我没看见」。
这两种在对话里的后果完全不同。

### 2. 每个结果带 `_meta`（成功失败同一个形状）

```json
{
  "ok": true,
  "_meta": {
    "ok": true,
    "at": "2026-12-06T01:08:06+08:00",
    "rows": 1,
    "columns": 19,
    "pairing": "x-coord",
    "source": "uia:QryPositionControl",
    "windowRestored": false,
    "warnings": [],
    "missing": []
  },
  "rows": [ ... ]
}
```

失败时字段全在，只是值变 null（`at` 照样有）：

```json
{ "ok": false,
  "_meta": { "ok": false, "at": "2026-12-06T01:09:31+08:00", "rows": null, "columns": null,
             "pairing": null, "source": "uia:QryPositionControl", "windowRestored": false,
             "warnings": ["NO_POSITION_GRID ..."], "missing": [] },
  "rows": null }
```

- `at` —— 数据是**几点的**。界面会滞后，十分钟前的持仓不等于现在
- `rows` —— 读到几行（失败是 `null`，不是 0）
- `warnings` —— 会影响结论的事：窗口还原失败、列名对不上、某行只读到半张表、价格靠位置推断
- `missing` —— 只是"没读到"，不代表出错（指数没抓到、某一边的价锚不到）。**不进 warnings**，免得看多了麻木
- `-Json` 模式下 **stdout 只有那一个 JSON**，日志一律不进

**最小公共集**（`state` / `quotes` / `deals` / `position2` 四个信封脚本都有）：`ok` `at` `source` `windowRestored` `warnings` `missing`。
其余按脚本补：`position2.ps1` 加 `rows` `columns` `pairing`；`state.ps1` 的数据在 `data` 里。

> `position.ps1 -Json` 是**旧格式**：直接输出一个裸数组，没有 `ok`/`_meta`，失败时只打一行 `ERR:...` 文本。它是兼容路径，没跟上这套信封。

文本模式也会打一行 `POSITION rows=1  cols=19  at=...  (纯 UIA，未动鼠标)`（双空格是原样）。

### 3. 眼睛不该有手（幂等）

读操作必须让软件**回到原样**：不点、不切页签、不留对话框。

- `position2.ps1` ✅ 纯 UIA，不开对话框、不点鼠标。**但它会切到「持仓」页签且不切回，还会把持仓表的横向滚动条归零**——不是"什么都没变"
- `position.ps1` ⚠️ 右键 + 开关对话框，所以只在「需要最新价」时才用，而且跑之前会先确认鼠标空闲

## 前提

- Windows + 同花顺期货通已启动并登录
- **Windows PowerShell 5.1**（脚本是 UTF-8 with BOM）。PowerShell 7 **没系统测过**，建议就用 5.1
- 窗口**不能最小化**：最小化时 UIA 读不到内容。会碰窗口的四个脚本都会 `ShowWindow` 尝试自动还原，但**只有 `state` 和 `deals` 会还原后再确认一次状态**并把失败记进 `warnings`；`position2` 是"尝试了就当还原了"，`position` 连 `_meta` 都没有。

## 关键实现说明（改代码前必读）

**1. 哪些表格能读**

| 控件 | 能读吗 | 原因 |
|---|---|---|
| 成交表 `QryTradeControl` | ✅ 单元格有值 | 标准 WPF DataGrid |
| 持仓表 `QryPositionControl` | ✅ 行是 `DataItem`，单元格 `Name` 是显示文本 | 2026-12-06 实测更正 |
| 损盈单 `QryStopOrderWidget` | ❌ 只有行数 | 这个才是真自绘 |
| 自选表 | ❌ 零节点 | 整块位图 |

**2. 期货和期权的止损对话框不一样**：期权 `最新价：78.0` 连写，期货 `最新价：` + `10920` 两段。
`position.ps1` 用坐标配对读，两种都认。

**3. 切页签不要用坐标点击**，用 `SelectionItemPattern.Select()`——坐标经常点不中。

**4. 右键菜单是两级子菜单**：`止损止盈` 悬停才展开 `设置止损单/设置止盈单`；
悬停后要"抖一下鼠标"（+8,+3 再回来），滑向子菜单要分步移动，瞬移会被判为离开菜单。

**5. 成交表会被刷**：客户端只保留最近若干条。要看历史只能定时 `deals.ps1 -Csv` 存档；
实测一笔 200 手的交易，过一两小时再看只剩 1 笔。

## 免责

不构成投资建议。界面布局随版本变化，脚本可能失效——只读脚本失效时表现为找不到元素或行数为 0；
**写操作脚本失效时安全性取决于停在哪一步**：所有路径都是「不确定就停」，但停之前可能已经点了按钮。
所以每次写操作后必须看结果码，`ORDER_UNCONFIRMED` 绝不代表失败，先对账再动手。

## ⚠️ 仅限模拟盘

**这套工具只用于模拟盘和行情研究。**

- 它不下单，不会直接造成实盘损失
- 但界面状态可能滞后或读错，**不要用它替代自己的核对**
- 拿它做实盘决策的唯一依据 = 风险自负

## License

MIT — 见 [LICENSE](LICENSE)。
