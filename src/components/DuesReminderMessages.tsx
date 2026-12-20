import { useEffect, useMemo, useState } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { useOrg } from '../lib/org'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatWon } from '../lib/format'
import { assessmentTitle, dueNow, monthRanges, periodMonth, type Assessment } from '../lib/dues'
import { appUrl, shareOrCopy } from '../lib/share'
import { KakaoTextPanel } from './KakaoText'
import { duesLinkUrl } from './DuesLinkShare'

export interface UnpaidRow { id: string; name: string; items: Assessment[] }
type Tone = 'polite' | 'friendly' | 'short'
const TONE_LABEL: Record<Tone, string> = { polite: '정중하게', friendly: '친근하게', short: '짧게' }

/** 미납 항목을 사람이 읽는 말로: "월회비 3~5월(30,000원), 2026년 연회비(50,000원)" */
function itemsText(items: Assessment[], typeName: (id: string) => string): string[] {
  const byType = new Map<string, Assessment[]>()
  for (const a of items) {
    if (!byType.has(a.dues_type_id)) byType.set(a.dues_type_id, [])
    byType.get(a.dues_type_id)!.push(a)
  }
  const parts: string[] = []
  for (const [typeId, list] of byType) {
    const monthly = list.filter((a) => periodMonth(a) !== null)
    const others = list.filter((a) => periodMonth(a) === null)
    if (monthly.length) {
      const sum = monthly.reduce((s, a) => s + dueNow(a), 0)
      parts.push(`${monthly[0].fiscal_year}년 ${typeName(typeId)} ${monthRanges(monthly.map((a) => a.period_label ?? ''))}(${formatWon(sum)})`)
    }
    for (const a of others) parts.push(`${assessmentTitle(a, typeName(typeId))}(${formatWon(dueNow(a))})`)
  }
  return parts
}

function personalText(p: {
  tone: Tone; org: string; name: string; me: string; items: string[]; total: number; account: string; link: string | null
}): string {
  const bullets = [...p.items.map((t) => `• ${t}`), ...(p.items.length > 1 ? [`• 합계 ${formatWon(p.total)}`] : [])]
  const acct = p.account.trim() ? `💳 ${p.account.trim()}` : null
  const link = p.link ? `📎 내 납부 현황(로그인 없이 열림): ${p.link}` : `📱 앱 → 회비에서도 확인할 수 있어요: ${appUrl('/dues')}`
  if (p.tone === 'short') {
    return [`[${p.org}] ${p.name}님 회비 안내`, `미납 ${formatWon(p.total)} — ${p.items.join(', ')}`, acct, link].filter(Boolean).join('\n')
  }
  if (p.tone === 'friendly') {
    return [
      `${p.name}님, 잘 지내시죠? 😊 ${p.org} 총무 ${p.me}입니다.`,
      `회비가 아직 안 들어온 것 같아서 살짝 알려 드려요.`,
      '',
      ...bullets,
      '',
      acct,
      link,
      '',
      '바쁘시겠지만 시간 날 때 부탁드려요! 이미 보내셨으면 말씀해 주세요 🙏',
    ].filter((l) => l !== null).join('\n')
  }
  return [
    `안녕하세요, ${p.name}님. ${p.org} 총무 ${p.me}입니다.`,
    '회비 중 아직 확인되지 않은 금액이 있어 안내드립니다.',
    '',
    ...bullets,
    '',
    acct,
    link,
    '',
    '이미 내셨다면 말씀해 주세요. 확인이 늦어 죄송합니다. 늘 감사합니다 🙏',
  ].filter((l) => l !== null).join('\n')
}

function groupText(p: { tone: Tone; org: string; me: string; period: string; count: number; account: string }): string {
  const acct = p.account.trim() ? `💳 ${p.account.trim()}` : null
  const app = `📱 내 납부 현황은 앱 → 회비에서: ${appUrl('/dues')}`
  if (p.tone === 'short') return [`[${p.org}] ${p.period} 회비 안내`, `아직 안 내신 분 ${p.count}명`, acct, app].filter(Boolean).join('\n')
  return [
    `💰 [${p.org}] ${p.period} 회비 안내`,
    '',
    p.tone === 'friendly' ? `여러분 안녕하세요! 총무 ${p.me}입니다 😊` : `안녕하세요, 총무 ${p.me}입니다.`,
    `${p.period} 회비를 아직 안 내신 분이 ${p.count}명 계십니다.`,
    p.tone === 'friendly' ? '모임 운영에 꼭 필요한 돈이라 시간 날 때 부탁드려요!' : '원활한 모임 운영을 위해 납부를 부탁드립니다.',
    '',
    acct,
    app,
    '',
    '이미 내신 분은 확인이 늦어 죄송합니다. 감사합니다 🙏',
  ].filter((l) => l !== null).join('\n')
}

/** 회비 → 납부 현황: 미납자에게 보낼 안내 문구(단톡방용 / 개인별) */
export function DuesReminderMessages({ year, month, rows, typeName }: {
  year: number; month: number; rows: UnpaidRow[]; typeName: (id: string) => string
}) {
  const { member, role } = useAuth()
  const org = useOrg()
  const isAdmin = hasPermission(role, 'admin')
  const [open, setOpen] = useState(false)
  const [tone, setTone] = useState<Tone>('polite')
  const [account, setAccount] = useState('')
  const [savedAccount, setSavedAccount] = useState('')
  const [accountMissing, setAccountMissing] = useState(false)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)
  const [editing, setEditing] = useState<{ id: string; text: string } | null>(null)
  const [links, setLinks] = useState<Record<string, string>>({})
  const sentKey = `duesMsgSent:${year}-${month}`
  const [sent, setSent] = useState<Set<string>>(() => new Set(JSON.parse(localStorage.getItem(sentKey) ?? '[]') as string[]))
  const period = month ? `${year}년 ${month}월` : `${year}년`

  useEffect(() => {
    setSent(new Set(JSON.parse(localStorage.getItem(sentKey) ?? '[]') as string[]))
  }, [sentKey])

  useEffect(() => {
    if (!open) return
    void supabase.from('org_private_settings').select('dues_account').maybeSingle().then(({ data, error }) => {
      if (error) return setAccountMissing(true)
      const a = (data as { dues_account: string | null } | null)?.dues_account ?? ''
      setAccount(a)
      setSavedAccount(a)
    })
  }, [open])

  const people = useMemo(() => rows.map((r) => ({
    ...r,
    total: r.items.reduce((s, a) => s + dueNow(a), 0),
    itemText: itemsText(r.items, typeName),
  })).filter((r) => r.total > 0), [rows, typeName])

  if (!isAdmin || people.length === 0) return null

  const me = member?.name ?? ''
  const build = (p: (typeof people)[number]) => personalText({ tone, org: org.org_name, name: p.name, me, items: p.itemText, total: p.total, account, link: links[p.id] ?? null })

  function markSent(id: string) {
    const next = new Set(sent)
    next.add(id)
    setSent(next)
    localStorage.setItem(sentKey, JSON.stringify([...next]))
  }
  async function saveAccount() {
    const { error } = await supabase.from('org_private_settings').update({ dues_account: account.trim() || null }).eq('id', true)
    if (error) return setMsg({ ok: false, text: errorMessage(error) })
    setSavedAccount(account.trim())
    setMsg({ ok: true, text: '회비 계좌를 저장했습니다. 다음부터 자동으로 들어갑니다.' })
  }
  async function addLink(id: string, name: string) {
    if (!confirm(`${name} 님 전용 「내 납부 현황」 링크를 새로 만들어 넣을까요?\n예전에 보낸 링크가 있으면 끊어집니다.`)) return
    const { data, error } = await supabase.rpc('create_dues_link', { p_member_id: id })
    if (error) return setMsg({ ok: false, text: errorMessage(error) })
    const url = duesLinkUrl(data as string)
    setLinks((l) => ({ ...l, [id]: url }))
    if (editing?.id === id) {
      const p = people.find((x) => x.id === id)!
      setEditing({ id, text: personalText({ tone, org: org.org_name, name: p.name, me, items: p.itemText, total: p.total, account, link: url }) })
    }
  }
  async function quickSend(p: (typeof people)[number]) {
    const r = await shareOrCopy(build(p), `${org.org_name} 회비 안내`)
    if (r === 'copied') setMsg({ ok: true, text: `${p.name} 님 문구를 복사했습니다. ${p.name} 님 카톡 대화창에 붙여 넣으세요.` })
    if (r !== 'failed') markSent(p.id)
  }

  if (!open) {
    return (
      <button type="button" className="btn btn-secondary dues-msg-open" onClick={() => setOpen(true)}>
        📨 미납 {people.length}명 카톡 안내 문구 만들기
      </button>
    )
  }

  const groupMsg = groupText({ tone, org: org.org_name, me, period, count: people.length, account })

  return (
    <div className="dues-msg">
      <div className="card-head">
        <b>📨 회비 안내 문구 — {period} 미납 {people.length}명</b>
        <button type="button" className="btn btn-ghost btn-sm" onClick={() => setOpen(false)}>닫기</button>
      </div>
      {msg && <div className={`alert ${msg.ok ? 'alert-info' : 'alert-error'}`}>{msg.text}</div>}

      <div className="segmented" role="group" aria-label="말투">
        {(Object.keys(TONE_LABEL) as Tone[]).map((t) => (
          <button key={t} type="button" className={tone === t ? 'active' : ''} onClick={() => { setTone(t); setEditing(null) }}>{TONE_LABEL[t]}</button>
        ))}
      </div>

      <label className="field"><span>회비 받는 계좌 (문구에 들어감)</span>
        <div className="inline-input">
          <input value={account} maxLength={100} placeholder="예: 농협 302-1234-5678-91 ○○동창회(홍길동)" onChange={(e) => setAccount(e.target.value)} />
          {!accountMissing && account.trim() !== savedAccount && <button type="button" className="btn btn-secondary btn-sm" onClick={saveAccount}>저장</button>}
        </div>
        {accountMissing && <small className="muted">계좌를 저장해 두려면 업데이트 SQL(20270108)을 실행하세요. 지금은 이번에만 들어갑니다.</small>}
      </label>

      <details className="dues-msg-group">
        <summary><b>👥 단톡방에 올릴 글</b> <span className="muted small">(이름 없이 인원만)</span></summary>
        <GroupPanel key={`${tone}-${account}-${people.length}`} text={groupMsg} />
      </details>

      <h4>👤 한 사람씩 보내기</h4>
      <p className="muted small">「보내기」를 누르면 카카오톡 → 그 사람을 고르면 됩니다. 보낸 사람은 ✓ 표시됩니다(이 기기에만).</p>
      <ul className="list">
        {people.map((p) => (
          <li key={p.id} className={`list-item list-item-col ${sent.has(p.id) ? 'is-sent' : ''}`}>
            <div className="dues-msg-row">
              <div>
                <b>{p.name}</b> <span className="money expense">{formatWon(p.total)}</span> {sent.has(p.id) && <span className="badge badge-ok">✓ 보냄</span>}
                <div className="muted small">{p.itemText.join(', ')}</div>
              </div>
              <div className="btn-row">
                <button type="button" className="btn btn-primary btn-sm" onClick={() => quickSend(p)}>보내기</button>
                <button type="button" className="btn btn-ghost btn-sm" onClick={() => setEditing(editing?.id === p.id ? null : { id: p.id, text: build(p) })}>고쳐서 보내기</button>
                {!links[p.id] && <button type="button" className="btn btn-ghost btn-sm" onClick={() => addLink(p.id, p.name)}>📎 링크 넣기</button>}
              </div>
            </div>
            {editing?.id === p.id && (
              <KakaoTextPanel text={editing.text} onChange={(t) => setEditing({ id: p.id, text: t })} title={`${org.org_name} 회비 안내`}
                onClose={() => setEditing(null)} onSent={() => markSent(p.id)} />
            )}
          </li>
        ))}
      </ul>
      {sent.size > 0 && (
        <button type="button" className="link-btn small" onClick={() => { setSent(new Set()); localStorage.removeItem(sentKey) }}>✓ 표시 모두 지우기</button>
      )}
    </div>
  )
}

function GroupPanel({ text: initial }: { text: string }) {
  const [text, setText] = useState(initial)
  return <KakaoTextPanel text={text} onChange={setText} />
}
