// 鱼鱼玩期货 · 宿主半边
//
// 只做一件事：把同花顺期货通的下单闸门配置文件（risk.json）暴露成一个设置页能读写的小接口。
// 真正的拦截逻辑在 risk.ps1 里，这个插件不参与下单，只负责“改闸门”。
//
//   GET  /dsh-ths/risk   → { ok, path, exists, risk }
//   POST /dsh-ths/risk   → { ok, path, exists, risk }   合并保存，保留文件里的 _注释 字段
//
// 安全：只接受本机回环地址。手机远程连过来的页面改不了闸门。

import { existsSync } from 'node:fs'
import { readFile, writeFile, rename, mkdir, copyFile, unlink } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { homedir } from 'node:os'

export const name = 'ths-risk'
export const inject = ['webServer']

const HERE = dirname(fileURLToPath(import.meta.url))
const HOME = homedir()

// 写操作串行化：单进程插件这就够了，不用锁文件。
// 两个标签页同时点保存时，read→merge→write 交错会让后写的覆盖先写的。
let chain = Promise.resolve()
const serial = (fn) => (chain = chain.then(fn, fn))

// 临时文件名不能只用 pid+毫秒：同一毫秒进来两次会撞同一个名字，
// 两次 writeFile 写同一份、两次 rename，后一个就 ENOENT 了。
let seq = 0

// Windows 上 rename 到"已存在的目标"不是原子替换：目标正被别的进程读
// （risk.ps1 每次启动都读一次这个文件）或被杀软扫描时会抛 EPERM。
//
// 只重试，**不做 copyFile 兜底**：copyFile 也要打开目标写，目标被独占锁时同样失败，
// 却会把"原子替换"降级成"原地覆写"——进程中途死掉就是半截 JSON。
// 宁可直接报错让用户重试，也不能制造一个坏掉的闸门文件。
async function renameWithRetry(from, to) {
  let lastError = null
  for (let i = 0; i < 4; i++) {
    try {
      await rename(from, to)
      return
    } catch (error) {
      lastError = error
      await new Promise((r) => setTimeout(r, 60))
    }
  }
  throw new Error(`写入失败（目标文件可能正被读取，稍后重试）：${lastError && lastError.code}`)
}

// risk.json 按这个顺序找：
//   0. 环境变量 THS_RISK_FILE —— **显式指定，无条件用它**（哪怕还不存在：那是准备新建的路径）
//   1. 插件包同目录              <package>/risk.json
//   2. 仓库根                    <repo>/risk.json        （包在 <repo>/plugin/dsh-ths-risk）
//   3. 用户主目录                ~/ths-futures/risk.json
//   4. 本机默认                  F:\同花顺\risk.json
// 1~4 是「探测」：用第一个**已经存在**的；都不存在就用第一个候选，页面会提示“保存会新建”。
function getRiskPath() {
  // 显式指定就无条件用（哪怕还不存在：那是准备新建的路径）
  if (process.env.THS_RISK_FILE) return process.env.THS_RISK_FILE
  // 运行期配置**不放插件包目录**（升级/重装会被覆盖，而且包里放个样例就会被误改）。
  // 只认这两个"用户自己的"位置。
  const candidates = [
    join(HOME, 'ths-futures', 'risk.json'),
    'F:\\同花顺\\risk.json',
  ]
  for (const p of candidates) {
    if (existsSync(p)) return p
  }
  return candidates[0]
}

const DEFAULTS = {
  mode: 'readonly',
  maxLotsPerOrder: 5,
  maxLotsHeld: 10,
  maxMarginPct: 10,
  maxTicksDev: 3,
  allowContracts: [],
  tradingHours: ['09:00-11:30', '13:30-15:00', '21:00-23:00'],
  requireAutoConfirm: true,
  token: '',
}

const TYPES = {
  mode: 'string',
  maxLotsPerOrder: 'number',
  maxLotsHeld: 'number',
  maxMarginPct: 'number',
  maxTicksDev: 'number',
  allowContracts: 'array',
  tradingHours: 'array',
  requireAutoConfirm: 'boolean',
  token: 'string',
}

function coerce(input, base) {
  const out = { ...base }
  // 文件解析成功但形状不对（null / 字符串 / 数组）时不能往下走：
  // `k in input` 对 null 会抛 TypeError，那就绕过 parseError 又锁死了。
  if (!input || typeof input !== 'object' || Array.isArray(input)) return out
  for (const [k, t] of Object.entries(TYPES)) {
    if (!(k in input)) continue
    const v = input[k]
    if (t === 'number' && typeof v === 'number' && Number.isFinite(v)) out[k] = v
    else if (t === 'string' && typeof v === 'string') out[k] = v
    else if (t === 'boolean' && typeof v === 'boolean') out[k] = v
    else if (t === 'array' && Array.isArray(v)) {
      out[k] = v.filter((x) => typeof x === 'string' && x.trim() !== '').map((x) => x.trim())
    }
  }
  if (out.mode !== 'readonly' && out.mode !== 'auto') out.mode = 'readonly'
  return out
}

// 保留文件里所有 _ 开头的说明字段由 writeRisk 的 {...raw, ...next} 天然保证

async function readRisk() {
  const path = getRiskPath()
  let raw = {}
  let exists = true
  let parseError = false
  try {
    // **必须剥 BOM**：Windows PowerShell 5.1 的 `Set-Content -Encoding UTF8` 一定会写 BOM，
    // 而 Node 的 readFile('utf8') 不会帮你去掉，`JSON.parse('\uFEFF{...}')` 直接抛
    // "Unexpected token"——于是本机脚本写的好好一个文件，在设置页里永远是"坏的"。
    const text = (await readFile(path, 'utf8')).replace(/^\uFEFF/, '')
    try {
      raw = JSON.parse(text)
    } catch {
      // 文件被写坏过：这是**可恢复的状态**，不是异常。
      // 直接 throw 的话 GET 和 POST 会一起 500，设置页既看不到现状也存不回去，只能手改文件。
      parseError = true
      raw = {}
    }
  } catch (error) {
    if (error && error.code === 'ENOENT') exists = false
    else throw error
  }
  return { raw, risk: coerce(raw, DEFAULTS), path, exists, parseError }
}

async function writeRisk(patch, opts) {
  const allowRebuild = Boolean(opts && opts.rebuild)
  const { raw, risk, path, parseError } = await readRisk()

  // **读不懂就拒绝，不替你重写。**
  // 这是整套工具的原则：读不到 → 拒绝；而不是"我解析不了，所以按默认值覆盖一遍"。
  // 备份能救回来，但备份是事后补救，重建已经动过文件了。
  // 要重建必须显式说 rebuild:true（页面上得点一个"我知道我在干嘛"的按钮）。
  if (parseError && !allowRebuild) {
    return {
      refused: true,
      path,
      error: 'risk.json 解析不了，拒绝写入。先修好文件，或显式要求重建（rebuild: true，会先备份原文件）',
    }
  }

  let backup = ''
  if (parseError) {
    backup = path + '.broken-' + Date.now()
    try { await copyFile(path, backup) } catch { backup = '' }
  }
  const base = parseError ? DEFAULTS : risk
  const next = coerce(patch || {}, base)
  // 保留插件不认识的字段（脚本可能还在读它们，丢一个就退化成"没有限制"）
  const merged = { ...(parseError ? {} : raw), ...next, updatedAt: new Date().toISOString().slice(0, 10) }
  const text = JSON.stringify(merged, null, 2) + '\n'
  await mkdir(dirname(path), { recursive: true })
  const tmp = join(dirname(path), `.risk.json.${process.pid}.${++seq}.tmp`)
  await writeFile(tmp, text, 'utf8')
  await renameWithRetry(tmp, path)
  return {
    raw: merged,
    risk: coerce(merged, DEFAULTS),
    path,
    exists: true,
    rebuilt: parseError,
    backup,
    // 原文解析不了，所以"丢了哪些字段"列不出来——只能明确告诉人备份在哪
    lostFields: parseError ? null : undefined,
    writtenFields: Object.keys(merged),
  }
}

function isLoopback(req) {
  const a = (req.socket && req.socket.remoteAddress) || ''
  return a === '127.0.0.1' || a === '::1' || a === '::ffff:127.0.0.1'
}

// 一道门不够。下面每一条都有它挡不住的东西：
//   - remoteAddress 回环：反代/隧道（cloudflared、jiuling remote 之类）是从本地回连 127.0.0.1 的，
//     远程请求的 TCP 源地址**永远是回环**
//   - Origin 与 Host 同源：隧道访问时两者都等于那个域名，天然相等（自证）
//   - sec-fetch-site：同源页面发请求就是 same-origin
//   - 自定义头触发预检：只对**跨源**成立；远程用户打开的就是隧道域名的同源页面，等于没门槛
//
// 唯一能区分"本机浏览器"和"远方经由隧道"的，是 **Host**：
// 本机打开设置页 → Host 必然是 127.0.0.1:端口；走隧道 → Host 是域名。
const LOCAL_HOST_RE = /^(127\.0\.0\.1\.?|localhost|\[::1\]|\[::ffff:127\.0\.0\.1\])(:\d+)?$/i
const GUARD_HEADER = 'x-ths-risk'

function isAllowed(req) {
  if (!isLoopback(req)) return false
  const host = String(req.headers.host || '')
  if (!LOCAL_HOST_RE.test(host)) return false
  if (req.headers[GUARD_HEADER] !== '1') return false
  const origin = req.headers.origin
  if (origin) {
    try {
      if (new URL(origin).host !== req.headers.host) return false
    } catch {
      return false
    }
  }
  if (req.headers['sec-fetch-site'] === 'cross-site') return false
  return true
}

function send(res, code, body) {
  res.writeHead(code, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
  res.end(JSON.stringify(body))
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let buf = ''
    let dead = false
    const fail = (err) => {
      if (dead) return
      dead = true
      try { req.destroy() } catch {}
      reject(err)
    }
    req.on('data', (c) => {
      if (dead) return
      buf += c
      if (buf.length > 64 * 1024) fail(new Error('body too large'))
    })
    req.on('end', () => {
      if (dead) return
      try {
        resolve(buf ? JSON.parse(buf) : {})
      } catch (error) {
        reject(error)
      }
    })
    req.on('error', (e) => fail(e))
  })
}

export function apply(ctx) {
  const route = (path, handler) =>
    ctx.effect(() =>
      ctx.webServer.register({
        kind: 'exact',
        path,
        handler: async (req, res) => {
          try {
            await handler(req, res)
          } catch (error) {
            try {
              send(res, 500, { ok: false, error: String((error && error.message) || error) })
            } catch {}
          }
        },
      }),
    )

  route('/dsh-ths/risk', async (req, res) => {
    if (!isAllowed(req)) return send(res, 403, { ok: false, error: '拒绝：只允许本机同源页面' })
    if (req.method === 'GET') {
      const { risk, path, exists, parseError } = await readRisk()
      // **不回显 token**：能拿到这个响应的人本来就能改一切，再把口令明文送回去
      // 等于让「切 auto 要口令」这道门对浏览器完全失效。
      const { token, ...safe } = risk
      return send(res, 200, { ok: true, path, exists, parseError, tokenSet: Boolean(token), risk: safe })
    }
    if (req.method === 'POST') {
      // 写操作额外要求 JSON content-type：跨站"简单请求"发不了这个类型
      const ctype = String(req.headers['content-type'] || '')
      if (!ctype.includes('application/json')) {
        return send(res, 415, { ok: false, error: '写操作要求 content-type: application/json' })
      }
      try {
        const body = await readBody(req)
        // 「变紧的方向花力气，变松的方向不设门槛」：
        // 从 readonly 切到 auto 是最危险的一次点击，如果已经设了口令，就必须带着口令来。
        const current = await readRisk()
        // 「清空口令」也是变松：先 POST {token:''} 清掉、再 POST {mode:'auto'} 就绕过口令了。
        // 页面留空是**不发送** token 字段，所以这里收到显式空串就是"想清空"——直接拒。
        if (current.risk.token && body && Object.prototype.hasOwnProperty.call(body, 'token') && String(body.token) === '') {
          return send(res, 403, { ok: false, error: '不能通过接口清空口令（那等于放开闸门）；要清空请直接改 risk.json' })
        }
        // 「变松的方向要花力气」：从 readonly 切 auto 是最危险的一次点击。
        // 默认 token 是空串——**空口令不许切**，否则这条保护一开始就是关着的。
        // （顺带堵死另一条链：文件被写坏 → readRisk 回落 DEFAULTS → token='' → 免密切 auto。）
        if (body && body.mode === 'auto' && current.risk.mode !== 'auto') {
          const token = String(current.risk.token || '')
          if (!token) {
            return send(res, 403, { ok: false, error: '切到 auto 之前必须先设置口令（token）' })
          }
          if (String(body.token || '') !== token) {
            return send(res, 403, { ok: false, error: '口令不对' })
          }
        }
        const result = await serial(() => writeRisk(body, { rebuild: Boolean(body && body.__rebuild) }))
        if (result.refused) {
          // 409，不是 500，也不是 200——"我没写，因为文件状态不对"
          return send(res, 409, { ok: false, error: result.error, path: result.path })
        }
        // 响应也要脱敏：只脱 GET 不脱 POST，存一次口令又明文回到页面上了
        const { token: _omit, ...safeRisk } = result.risk
        return send(res, 200, {
          ok: true,
          path: result.path,
          exists: result.exists,
          risk: safeRisk,
          tokenSet: Boolean(_omit),
          rebuilt: result.rebuilt,
          backup: result.backup,
          writtenFields: result.writtenFields,
        })
      } catch (error) {
        return send(res, 400, { ok: false, error: String((error && error.message) || error) })
      }
    }
    return send(res, 405, { ok: false, error: 'method not allowed' })
  })
}
