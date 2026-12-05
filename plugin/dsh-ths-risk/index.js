// 鱼鱼玩期货 · 宿主半边
//
// 只做一件事：把同花顺期货通的下单闸门配置文件（risk.json）暴露成一个设置页能读写的小接口。
// 真正的拦截逻辑在 risk.ps1 里，这个插件不参与下单，只负责“改闸门”。
//
//   GET  /dsh-ths/risk   → { ok, path, risk }
//   POST /dsh-ths/risk   → { ok, path, risk }   合并保存，保留文件里的 _注释 字段
//
// 安全：只接受本机回环地址。手机远程连过来的页面改不了闸门。

import { readFile, writeFile, rename } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

export const name = 'ths-risk'
export const inject = ['webServer']

const HERE = dirname(fileURLToPath(import.meta.url))
const RISK_PATH = process.env.THS_RISK_FILE || 'F:\\同花顺\\risk.json'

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

// 保留文件里所有 _ 开头的说明字段：用户手写的注释不能丢
function pickComments(raw) {
  const keep = {}
  for (const [k, v] of Object.entries(raw || {})) {
    if (k.startsWith('_')) keep[k] = v
  }
  return keep
}

async function readRisk() {
  let raw = {}
  try {
    raw = JSON.parse(await readFile(RISK_PATH, 'utf8'))
  } catch (error) {
    if (error && error.code !== 'ENOENT') throw error
  }
  return { raw, risk: coerce(raw, DEFAULTS) }
}

async function writeRisk(patch) {
  const { raw, risk } = await readRisk()
  const next = coerce(patch || {}, risk)
  const merged = { ...pickComments(raw), ...next, updatedAt: new Date().toISOString().slice(0, 10) }
  const text = JSON.stringify(merged, null, 2) + '\n'
  const tmp = join(dirname(RISK_PATH), `.risk.json.${process.pid}.tmp`)
  await writeFile(tmp, text, 'utf8')
  await rename(tmp, RISK_PATH)
  return { raw: merged, risk: coerce(merged, DEFAULTS) }
}

function isLoopback(req) {
  const a = (req.socket && req.socket.remoteAddress) || ''
  return a === '127.0.0.1' || a === '::1' || a === '::ffff:127.0.0.1'
}

function send(res, code, body) {
  res.writeHead(code, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
  res.end(JSON.stringify(body))
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let buf = ''
    req.on('data', (c) => {
      buf += c
      if (buf.length > 64 * 1024) reject(new Error('body too large'))
    })
    req.on('end', () => {
      try {
        resolve(buf ? JSON.parse(buf) : {})
      } catch (error) {
        reject(error)
      }
    })
    req.on('error', reject)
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
    if (!isLoopback(req)) return send(res, 403, { ok: false, error: '只允许本机访问' })
    if (req.method === 'GET') {
      const { risk } = await readRisk()
      return send(res, 200, { ok: true, path: RISK_PATH, risk })
    }
    if (req.method === 'POST') {
      try {
        const body = await readBody(req)
        const { risk } = await writeRisk(body)
        return send(res, 200, { ok: true, path: RISK_PATH, risk })
      } catch (error) {
        return send(res, 400, { ok: false, error: String((error && error.message) || error) })
      }
    }
    return send(res, 405, { ok: false, error: 'method not allowed' })
  })
}
