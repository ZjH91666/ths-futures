// 鱼鱼玩期货 · 客户端半边（设置左侧栏一项「鱼鱼玩期货」）
//
// 只做闸门的编辑：读写 F:\同花顺\risk.json。
// 真正拦单的是 risk.ps1，这个页面改的就是它读的那份文件。
window.__ModuleLoader__.load({
  id: 'dsh-ths-risk',
  factory: (require) => {
    var module = { exports: {} }
    var exports = module.exports

    const React = require('react')
    const h = React.createElement
    const inject = ['slots']
    const B = '/dsh-ths'

    const S = {
      wrap: { padding: '16px 6px', fontSize: 13, lineHeight: 1.8, maxWidth: 780 },
      h1: { fontSize: 15, fontWeight: 600, margin: '0 0 4px' },
      h2: { fontSize: 13, fontWeight: 600, margin: '22px 0 6px' },
      dim: { color: 'var(--dsw-alias-label-tertiary, #8a8a8a)', fontSize: 12 },
      sub: { color: 'var(--dsw-alias-label-secondary, #666)', fontSize: 12, margin: '2px 0 0' },
      row: { display: 'flex', flexWrap: 'wrap', gap: 10, rowGap: 6, alignItems: 'center', margin: '7px 0' },
      cell: { display: 'flex', alignItems: 'center', gap: 6 },
      label: { minWidth: 92, color: 'var(--dsw-alias-label-secondary, #666)' },
      inp: {
        width: 88,
        padding: '3px 7px',
        borderRadius: 5,
        border: '1px solid var(--dsw-alias-border-l2, rgba(128,128,128,.35))',
        background: 'transparent',
        color: 'var(--dsw-alias-label-primary, inherit)',
        fontSize: 12.5,
        fontFamily: 'inherit',
      },
      area: {
        width: '100%',
        boxSizing: 'border-box',
        padding: '6px 8px',
        borderRadius: 6,
        border: '1px solid var(--dsw-alias-border-l2, rgba(128,128,128,.35))',
        background: 'transparent',
        color: 'var(--dsw-alias-label-primary, inherit)',
        fontSize: 12.5,
        lineHeight: 1.7,
        fontFamily: 'inherit',
        resize: 'vertical',
      },
      btn: {
        padding: '4px 12px',
        borderRadius: 6,
        border: '1px solid var(--dsw-alias-border-l2, rgba(128,128,128,.35))',
        background: 'transparent',
        color: 'inherit',
        cursor: 'pointer',
        fontSize: 12.5,
      },
      btnOn: {
        padding: '4px 12px',
        borderRadius: 6,
        border: '1px solid var(--dsw-alias-brand-primary, #5b8fd6)',
        background: 'rgba(91,143,214,.16)',
        color: 'inherit',
        cursor: 'pointer',
        fontSize: 12.5,
        fontWeight: 600,
      },
      btnWarn: {
        padding: '5px 16px',
        borderRadius: 6,
        border: '1px solid #c0392b',
        background: '#c0392b',
        color: '#fff',
        cursor: 'pointer',
        fontSize: 13,
        fontWeight: 600,
      },
      btnSave: {
        padding: '5px 16px',
        borderRadius: 6,
        border: '1px solid var(--dsw-alias-brand-primary, #5b8fd6)',
        background: 'var(--dsw-alias-brand-primary, #5b8fd6)',
        color: '#fff',
        cursor: 'pointer',
        fontSize: 13,
      },
      card: {
        margin: '10px 0',
        padding: '10px 12px',
        borderRadius: 8,
        background: 'rgba(128,128,128,.10)',
        border: '1px solid rgba(128,128,128,.20)',
      },
      warn: {
        margin: '10px 0',
        padding: '10px 12px',
        borderRadius: 8,
        background: 'rgba(200,120,120,.12)',
        border: '1px solid rgba(200,120,120,.40)',
        fontSize: 12.5,
        lineHeight: 1.7,
      },
      ok: { color: 'var(--dsw-alias-state-success-primary, #4a9e6f)' },
      bad: { color: 'var(--dsw-alias-state-error-primary, #c05050)' },
    }

    const 数字项 = [
      ['maxLotsPerOrder', '单笔最多手数', '一笔最多能下几手（含平仓）'],
      ['maxLotsHeld', '总持仓上限', '开仓后的总手数上限；平仓不受限'],
      ['maxMarginPct', '保证金比例 %', '最多用权益的百分之几做保证金'],
      ['maxTicksDev', '价格偏离 tick', '开仓价偏离盘口超过这么多 tick 就拒'],
    ]

    function line(text, style) {
      return h('div', { style: style || S.dim }, text)
    }

    function Page() {
      const [risk, setRisk] = React.useState(null)
      const [msg, setMsg] = React.useState('')
      const [isErr, setIsErr] = React.useState(false)
      const [busy, setBusy] = React.useState(false)
      const [needRebuild, setNeedRebuild] = React.useState(false)
      const [path, setPath] = React.useState('')
      const [tokenSet, setTokenSet] = React.useState(false)

      const load = () => {
        fetch(B + '/risk', { cache: 'no-store', headers: { 'x-ths-risk': '1' } })
          .then((r) => r.json())
          .then((j) => {
            if (!j.ok) {
              setIsErr(true)
              setMsg(j.error || '读取失败')
              return
            }
            setRisk(j.risk)
            setPath(j.path || '')
            setTokenSet(!!j.tokenSet)
            if (j.parseError) {
              setIsErr(true)
              setNeedRebuild(true)
              setMsg('⚠ risk.json 现在是坏的（解析不了）。**不会替你重建** —— 先修好文件；真要重建，按下面的「重建并保存」按钮，它会先把原文件备份一份。')
            }
            if (j.exists === false) {
              setIsErr(false)
              setMsg('没找到 risk.json，保存会在下面这个路径新建一份：' + (j.path || ''))
            }
          })
          .catch((e) => {
            setIsErr(true)
            setMsg(String((e && e.message) || e))
          })
      }

      React.useEffect(load, [])

      if (!risk) {
        return h('div', { style: S.wrap }, line(msg || '读取 risk.json 中…'))
      }

      const set = (k, v) => setRisk(Object.assign({}, risk, { [k]: v }))

      const save = () => {
        setBusy(true)
        setMsg('')
        // 口令不回显（GET 不返回 token）。输入框留空 = 不改动；只有真填了才覆盖。
        const body = Object.assign({}, risk)
        if (!body.token) delete body.token
        // 文件坏了时，普通"保存"会被后端 409 拒掉；按下"重建并保存"才带这个标记
        if (needRebuild) body.__rebuild = true
        fetch(B + '/risk', {
          method: 'POST',
          headers: { 'content-type': 'application/json', 'x-ths-risk': '1' },
          body: JSON.stringify(body),
        })
          .then((r) => r.json())
          .then((j) => {
            setBusy(false)
            if (!j.ok) {
              setIsErr(true)
              setMsg(j.error || '保存失败')
              return
            }
            setRisk(j.risk)
            setIsErr(false)
            setMsg(j.rebuilt ? ('已重建并保存。原文件备份在 ' + (j.backup || '(备份失败)')) : '已保存，脚本下次启动就会读到')
            setNeedRebuild(false)
          })
          .catch((e) => {
            setBusy(false)
            setIsErr(true)
            setMsg(String((e && e.message) || e))
          })
      }

      const isAuto = risk.mode === 'auto'

      return h(
        'div',
        { style: S.wrap },
        h('div', { style: S.h1 }, '鱼鱼玩期货'),
        h(
          'p',
          { style: S.sub },
          '同花顺期货通的下单闸门。act.ps1 / stop.ps1 每次启动先读这份配置，不满足就 exit 77，不碰面板。',
        ),
        h('div', { style: S.dim }, '文件：' + (path || 'F:\\同花顺\\risk.json')),

        h(
          'div',
          { style: S.card },
          h('div', { style: S.row }, h('span', { style: S.label }, '开关')),
          h(
            'div',
            { style: S.row },
            h(
              'button',
              { style: isAuto ? S.btn : S.btnOn, onClick: () => set('mode', 'readonly') },
              isAuto ? '切回只读' : '● 只读（当前）',
            ),
            h(
              'button',
              { style: isAuto ? S.btnOn : S.btn, onClick: () => set('mode', 'auto') },
              isAuto ? '● 可下单（当前）' : '改成可下单',
            ),
          ),
          isAuto
            ? h(
                'div',
                { style: S.warn },
                '现在处于「可下单」。脚本可以在满足下面所有条件时直接开仓、平仓、设止损，不会再问你。',
                h('br'),
                '如果不想让它自己按下去：切回只读，或者把口令填上——之后不带口令的调用一律拒绝。',
              )
            : h(
                'div',
                { style: S.dim },
                '只读时 act.ps1 只允许 dry 空转，真单、止损单的创建和撤销全部拒绝。',
              ),
        ),

        h('div', { style: S.h2 }, '上限'),
        h(
          'div',
          {},
          数字项.map(([k, label, hint]) =>
            h(
              'div',
              { style: S.row, key: k },
              h('span', { style: S.label }, label),
              h('input', {
                style: S.inp,
                type: 'number',
                value: String(risk[k] == null ? '' : risk[k]),
                onChange: (e) => set(k, Number(e.target.value)),
              }),
              h('span', { style: S.dim }, hint),
            ),
          ),
        ),

        h(
          'div',
          { style: S.row },
          h('span', { style: S.label }, '自动点确认'),
          h('input', {
            type: 'checkbox',
            checked: !!risk.requireAutoConfirm,
            onChange: (e) => set('requireAutoConfirm', e.target.checked),
          }),
          h('span', { style: S.dim }, '开：真单必须带 -AutoConfirm，否则拒绝（防止只点按钮不点确认，卡在半截）'),
        ),

        h('div', { style: S.h2 }, '合约白名单'),
        h('div', { style: S.dim }, '一行一个，或用逗号分隔。留空 = 不限制任何合约。'),
        h('textarea', {
          style: S.area,
          rows: 3,
          value: (risk.allowContracts || []).join('\n'),
          onChange: (e) =>
            set(
              'allowContracts',
              e.target.value
                .split(/[\s,，]+/)
                .map((s) => s.trim())
                .filter(Boolean),
            ),
        }),

        h('div', { style: S.h2 }, '允许下单的时段'),
        h('div', { style: S.dim }, '每行一段，写成 09:00-11:30。跨零点写成两段（21:00-23:59 和 00:00-02:30）。'),
        h('textarea', {
          style: S.area,
          rows: 3,
          value: (risk.tradingHours || []).join('\n'),
          onChange: (e) =>
            set(
              'tradingHours',
              e.target.value
                .split(/[\s,，]+/)
                .map((s) => s.trim())
                .filter(Boolean),
            ),
        }),

        h('div', { style: S.h2 }, '口令'),
        h('div', { style: S.dim }, '填了之后，act.ps1 / stop.ps1 必须带 -RiskToken 同一串才算数。留空 = 不校验。'),
        h('input', {
          style: Object.assign({}, S.inp, { width: 240 }),
          type: 'text',
          value: risk.token || '',
          placeholder: tokenSet ? '已设置（不回显；留空 = 不改动）' : '（空）',
          onChange: (e) => set('token', e.target.value),
        }),

        h(
          'div',
          { style: { margin: '22px 0 8px', display: 'flex', alignItems: 'center', gap: 12 } },
          h('button', { style: needRebuild ? S.btnWarn : S.btnSave, onClick: save, disabled: busy },
            busy ? '保存中…' : (needRebuild ? '重建并保存（会先备份）' : '保存')),
          h('button', { style: S.btn, onClick: load, disabled: busy }, '重新读取'),
          msg ? h('span', { style: isErr ? S.bad : S.ok }, msg) : null,
        ),

        h(
          'p',
          { style: S.dim },
          '这些只限制脚本。你自己在同花顺里手点的单，脚本管不到。',
        ),
      )
    }

    function apply(ctx) {
      const slots = ctx.get('slots')
      if (slots === undefined) return
      slots.inject('settings.section', () =>
        slots.register(
          {
            name: 'settings.section',
            id: 'ths-risk',
            order: 12,
            label: () => '鱼鱼玩期货',
          },
          () => h(Page),
        ),
      )
    }

    exports.apply = apply
    exports.inject = inject
    return module.exports
  },
})
