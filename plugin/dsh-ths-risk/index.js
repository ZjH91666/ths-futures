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
import { readFile, writeFile, rename, mkdir } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { homedir } from 'node:os'

export const name = 'ths-risk'
export const inject = ['webServer']

const HERE = dirname(fileURLToPath(import.meta.url))
const HOME = homedir()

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
  try {
    raw = JSON.parse(await readFile(path, 'utf8'))
  } catch (error) {
    if (error && error.code === 'ENOENT') exists = false
    else throw error
  }
  return { raw, risk: coerce(raw, DEFAULTS), path, exists }
}

async function writeRisk(patch) {
  const { raw, risk, path } = await readRisk()
  const next = coerce(patch || {}, risk)
  // 以现有文件为基底，只覆盖我们认识的字段——
  // 不能只保留 _ 注释再把别的键丢掉：脚本可能还在读插件不认识的字段，
  // 丢一个就可能让闸门退化成"没有限制"。
  const merged = { ...raw, ...next, updatedAt: new Date().toISOString().slice(0, 10) }
  const text = JSON.stringify(merged, null, 2) + '\n'
  await mkdir(dirname(path), { recursive: true })
  const tmp = join(dirname(path), `.risk.json.${process.pid}.${Date.now()}.tmp`)
  await writeFile(tmp, text, 'utf8')
  await rename(tmp, path)
  return { raw: merged, risk: coerce(merged, DEFAULTS), path, exists: true }
}

function isLoopback(req) {
  const a = (req.socket && req.socket.remoteAddress) || ''
  return a === '127.0.0.1' || a === '::1' || a === '::ffff:127.0.0.1'
}

// 只回环还不够：你浏览器里随便哪个网页都能向后端发一条"简单请求"
// （text/plain + no-cors 不会被预检拦住），把 mode 改成 auto。
// 所以再卡两道：同源 Origin、以及浏览器的 Sec-Fetch-Site。
function isAllowed(req) {
  if (!isLoopback(req)) return false
  const origin = req.headers.origin
  if (origin) {
    try {
      if (new URL(origin).host !== req.headers.host) return false
    } catch {
      return false
    }
  }
  const site = req.headers['sec-fetch-site']
  if (site === 'cross-site') return false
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
      const { risk, path, exists } = await readRisk()
      return send(res, 200, { ok: true, path, exists, risk })
    }
    if (req.method === 'POST') {
      // 写操作额外要求 JSON content-type：跨站"简单请求"发不了这个类型
      const ctype = String(req.headers['content-type'] || '')
      if (!ctype.includes('application/json')) {
        return send(res, 415, { ok: false, error: '写操作要求 content-type: application/json' })
      }
      try {
        const body = await readBody(req)
        const { risk, path, exists } = await writeRisk(body)
        return send(res, 200, { ok: true, path, exists, risk })
      } catch (error) {
        return send(res, 400, { ok: false, error: String((error && error.message) || error) })
      }
    }
    return send(res, 405, { ok: false, error: 'method not allowed' })
  })
}
