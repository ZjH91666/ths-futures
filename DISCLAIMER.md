# 免责声明 / Disclaimer

## 中文

### 1. 只在虚拟盘用

本项目（含 `scripts/` 里的只读脚本与 `plugin/` 里的 DSH 设置面板）是**为模拟盘（虚拟盘）写的工具**。

**强烈建议只用于模拟盘。** 如果你决定用于实盘，以下全部由你承担：

- 因界面读错、数据滞后、脚本失效导致的判断失误或错单
- 因客户端版本升级、界面改版导致的自动化失效
- 任何形式的亏损，包括但不限于部分或全部本金损失、爆仓、穿仓
- 因违反你所在交易场所、券商或软件使用条款而产生的责任

### 2. 按现状提供，无任何担保

本软件按「现状」（AS IS）提供，不附带任何明示或默示的担保，包括但不限于适销性、特定用途适用性、无侵权、以及**数据准确性**的担保。

作者不保证：脚本能读到正确数据、界面元素不会变、行情源（新浪/东方财富）永远可用、程序没有缺陷。

### 3. 不是投资建议

本项目**不构成任何投资建议**。它只是读取界面的工具，不分析行情、不给方向、不预测价格。

### 4. 不是官方产品

本项目**与同花顺（浙江核新同花顺网络信息股份有限公司）无关**，未获其授权、认可或背书。

通过 UI Automation 操作客户端，可能违反该软件的使用条款；是否合规由使用者自行判断和承担。

### 5. 只读，但会动界面

`scripts/` 里的脚本不下单、不撤单、不设止损。但 `position.ps1` 会右键持仓行并开关止损对话框来完成读取，`deals.ps1` 会切换页签。运行期间请勿同时操作鼠标。

### 6. 责任限制

在适用法律允许的最大范围内，作者与贡献者不对因使用或无法使用本软件而产生的任何直接、间接、附带、特殊或后果性损害承担责任，即使已被告知该等损害的可能性。

---

## English

### 1. Simulated accounts only

This project (the read-only scripts under `scripts/` and the DSH settings panel under `plugin/`) is built
**for paper / simulated trading accounts**.

**Use it on simulated accounts only.** If you choose to run it against a live account, you accept full
responsibility for every consequence, including but not limited to: misread data, stale quotes, script
breakage after a client update, wrong orders, duplicate closes, and any loss of capital.

### 2. Provided "AS IS"

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT
LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, NON-INFRINGEMENT, AND
ACCURACY OF DATA. The authors do not warrant that the scripts read correct values, that UI elements will
remain stable, that quote providers (Sina / Eastmoney) stay available, or that the software is free of defects.

### 3. Not investment advice

Nothing here is investment advice. This is a UI-reading tool. It does not analyze markets, suggest
directions, or predict prices.

### 4. Not an official product

This project is **not affiliated with, endorsed by, or authorized by 同花顺 (Hithink RoyalFlush)**.
Automating a client's UI may violate that client's terms of service; compliance is the user's responsibility.

### 5. Read-only, but it touches the UI

The scripts under `scripts/` place no orders and create no stop orders. However, `position.ps1` right-clicks
position rows and opens/closes the stop-loss dialog to read them, and `deals.ps1` switches tabs. Do not move
the mouse while they run.

### 6. Limitation of liability

TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, THE AUTHORS AND CONTRIBUTORS SHALL NOT BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, OR CONSEQUENTIAL DAMAGES ARISING FROM THE USE OF OR INABILITY TO USE
THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

---

MIT License — see [LICENSE](LICENSE).
