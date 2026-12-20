import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { errorMessage, formatDateTime, formatWon } from '../lib/format'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import type { AppRole } from '../lib/types'
import { notifyNotificationsChanged } from '../lib/notifications'

export interface Handover {
  id: string
  from_member: string
  to_member: string
  role: AppRole
  step_down: boolean
  note: string | null
  snapshot: Snapshot | null
  status: 'pending' | 'accepted' | 'declined' | 'cancelled'
  decided_at: string | null
  decided_note: string | null
  created_at: string
}
interface Snapshot {
  taken_at: string
  year: number
  balance: number | null
  income: number
  expense: number
  unpaid_members: number
  unpaid_total: number
  pending_members: number
  upcoming_events: number
  expenses_without_receipt: number
  approved_members: number
}

export const HANDOVER_ROLE: Record<AppRole, string> = {
  super_admin: '최고관리자(회장)',
  admin: '일반관리자(총무)',
  auditor: '감사',
  member: '일반회원',
}
const STATUS: Record<Handover['status'], string> = {
  pending: '확인 기다리는 중',
  accepted: '인수 완료',
  declined: '거절됨',
  cancelled: '취소됨',
}

const NOTE_TEMPLATE = `■ 통장·카드: (은행 이름, 통장·체크카드는 누가 보관하는지)
■ 매달·매년 나가는 돈: (예: 문자 요금, 회의실 사용료)
■ 진행 중인 일: (예: 송년회 장소 예약금 입금 완료, 잔금 남음)
■ 연락할 곳: (식당·단체·협력업체 연락처)
■ 그 밖에 당부할 것:
`

export function HandoverPage() {
  const { member, role, refresh } = useAuth()
  const names = useMemberNames()
  const [rows, setRows] = useState<Handover[]>([])
  const [loading, setLoading] = useState(true)
  const [missing, setMissing] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [info, setInfo] = useState<string | null>(null)

  const load = useCallback(async () => {
    const { data, error } = await supabase.from('role_handovers').select('*').order('created_at', { ascending: false }).limit(30)
    setLoading(false)
    if (error) {
      if (/role_handovers/.test(error.message)) return setMissing(true)
      return setError(errorMessage(error))
    }
    setRows((data as Handover[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  if (!member) return null
  if (missing) {
    return <div className="page"><section className="card"><h3>운영진 넘겨주기</h3><p>업데이트 SQL(20270103) 실행 후 쓸 수 있습니다. 관리자 홈 화면 맨 위 노란 상자를 확인하세요.</p></section></div>
  }

  const received = rows.filter((r) => r.status === 'pending' && r.to_member === member.id)
  const sent = rows.find((r) => r.status === 'pending' && r.from_member === member.id)
  const history = rows.filter((r) => r.status !== 'pending' || (r.to_member !== member.id && r.from_member !== member.id))
  const isStaff = !!role && role !== 'member'

  async function accept(h: Handover) {
    if (!confirm(`${HANDOVER_ROLE[h.role]} 역할을 받을까요?\n받으면 바로 운영진 메뉴를 쓸 수 있습니다.`)) return
    setError(null)
    const { data, error } = await supabase.rpc('accept_handover', { p_id: h.id })
    if (error) return setError(errorMessage(error))
    if (data === 'cancelled') setError('넘기는 사람의 역할이 그새 바뀌어 이 요청은 자동으로 취소되었습니다.')
    else setInfo(`${HANDOVER_ROLE[h.role]} 역할을 받았습니다. 앞으로 잘 부탁드립니다!`)
    await refresh()
    notifyNotificationsChanged()
    void load()
  }
  async function decline(h: Handover) {
    const reason = prompt('거절 사유(선택)')
    if (reason === null) return
    const { error } = await supabase.rpc('decline_handover', { p_id: h.id, p_reason: reason })
    if (error) return setError(errorMessage(error))
    setInfo('거절했습니다. 넘기는 분에게 알림이 갑니다.')
    void load()
  }
  async function cancel(h: Handover) {
    if (!confirm('넘겨주기를 취소할까요?')) return
    const { error } = await supabase.rpc('cancel_handover', { p_id: h.id })
    if (error) return setError(errorMessage(error))
    void load()
  }

  return (
    <div className="page">
      {error && <div className="alert alert-error">{error}</div>}
      {info && <div className="alert alert-info">{info}</div>}

      {received.map((h) => (
        <section key={h.id} className="card handover-received">
          <h3>📨 인수인계서가 도착했습니다</h3>
          <HandoverSheet h={h} names={names} />
          <div className="btn-row">
            <button type="button" className="btn btn-primary" onClick={() => accept(h)}>인수 확인 (역할 받기)</button>
            <button type="button" className="btn btn-ghost" onClick={() => decline(h)}>거절</button>
          </div>
        </section>
      ))}

      {isStaff && (sent ? (
        <section className="card">
          <h3>🤝 넘겨주기 진행 중</h3>
          <p><b>{nameOf(names, sent.to_member)}</b> 님이 인수인계서를 확인하고 「인수 확인」을 누르면 역할이 넘어갑니다.</p>
          <HandoverSheet h={sent} names={names} />
          <button type="button" className="btn btn-ghost btn-sm" onClick={() => cancel(sent)}>넘겨주기 취소</button>
        </section>
      ) : (
        <StartForm myRole={role as AppRole} onDone={() => { setInfo('보냈습니다. 받는 분이 확인하면 역할이 넘어갑니다.'); void load() }} />
      ))}

      {!isStaff && received.length === 0 && (
        <section className="card">
          <h3>운영진 넘겨주기</h3>
          <p className="muted">임기가 끝난 총무·감사·회장이 다음 분에게 역할과 인수인계서를 한 번에 넘기는 곳입니다. 운영진만 보낼 수 있고, 받을 분에게는 알림이 갑니다.</p>
        </section>
      )}

      {history.length > 0 && (
        <section className="card">
          <h3>지난 넘겨주기</h3>
          <ul className="list">
            {history.map((h) => (
              <li key={h.id} className="list-item list-item-col">
                <span><b>{nameOf(names, h.from_member)}</b> → <b>{nameOf(names, h.to_member)}</b> · {HANDOVER_ROLE[h.role]} <span className="badge">{STATUS[h.status]}</span></span>
                <span className="muted small">{formatDateTime(h.created_at)}{h.decided_note && ` · ${h.decided_note}`}</span>
                <details className="small"><summary>인수인계서 보기</summary><HandoverSheet h={h} names={names} /></details>
              </li>
            ))}
          </ul>
        </section>
      )}
      {loading && <p className="muted">불러오는 중…</p>}
    </div>
  )
}

function HandoverSheet({ h, names }: { h: Handover; names: Map<string, string> }) {
  const s = h.snapshot
  return (
    <div className="handover-sheet">
      <dl className="kv">
        <dt>넘기는 사람</dt><dd>{nameOf(names, h.from_member)}{h.step_down ? ' (넘긴 뒤 일반회원)' : ' (그대로 남음)'}</dd>
        <dt>받는 사람</dt><dd>{nameOf(names, h.to_member)}</dd>
        <dt>역할</dt><dd><b>{HANDOVER_ROLE[h.role]}</b></dd>
        <dt>보낸 날</dt><dd>{formatDateTime(h.created_at)}</dd>
      </dl>
      {s && (
        <>
          <h4>보낼 때 장부 상황</h4>
          <table className="table small">
            <tbody>
              <tr><th>통장 잔액</th><td className="money">{s.balance === null ? '-' : formatWon(s.balance)}</td></tr>
              <tr><th>{s.year}년 수입</th><td className="money">{formatWon(s.income)}</td></tr>
              <tr><th>{s.year}년 지출</th><td className="money">{formatWon(s.expense)}</td></tr>
              <tr><th>회비 미납</th><td className="money">{s.unpaid_members}명 · {formatWon(s.unpaid_total)}</td></tr>
              <tr><th>영수증 없는 지출({s.year}년)</th><td className="money">{s.expenses_without_receipt}건</td></tr>
              <tr><th>가입 승인 대기</th><td className="money">{s.pending_members}명</td></tr>
              <tr><th>다가오는 행사</th><td className="money">{s.upcoming_events}건</td></tr>
              <tr><th>승인 회원</th><td className="money">{s.approved_members}명</td></tr>
            </tbody>
          </table>
        </>
      )}
      <h4>인수인계 메모</h4>
      {h.note ? <p className="handover-note">{h.note}</p> : <p className="muted small">메모 없음</p>}
      <p className="muted small">※ 통장 명의·카드·인터넷뱅킹 변경은 은행에서 따로 해야 합니다. 비밀번호는 앱에 적지 말고 직접 전달하세요.</p>
    </div>
  )
}

function StartForm({ myRole, onDone }: { myRole: AppRole; onDone: () => void }) {
  const [candidates, setCandidates] = useState<{ id: string; name: string; cohort: string | null }[]>([])
  const [to, setTo] = useState('')
  const [note, setNote] = useState(NOTE_TEMPLATE)
  const [stay, setStay] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    // 운영진은 회원 표를 볼 수 있다: 앱에 가입해 승인된 일반회원만 후보
    void supabase.from('members')
      .select('id, name, cohort, user_id, membership_roles!membership_roles_member_id_fkey(role)')
      .eq('status', 'approved').is('deleted_at', null).not('user_id', 'is', null).order('name')
      .then(({ data }) => {
        const rows = (data ?? []) as unknown as { id: string; name: string; cohort: string | null; membership_roles: { role: AppRole } | null }[]
        setCandidates(rows.filter((r) => (r.membership_roles?.role ?? 'member') === 'member'))
      })
  }, [])

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (!to) return setError('받을 사람을 골라 주세요.')
    const who = candidates.find((c) => c.id === to)?.name
    if (!confirm(`${who} 님에게 「${HANDOVER_ROLE[myRole]}」 역할을 넘길까요?\n${myRole === 'super_admin' && stay ? '나는 최고관리자로 그대로 남습니다.' : '상대가 확인하면 나는 일반회원이 됩니다.'}`)) return
    setBusy(true)
    setError(null)
    const cleaned = note.split('\n').filter((l) => !/^■ [^:]+: \(.*\)$/.test(l.trim())).join('\n').trim()
    const { error } = await supabase.rpc('start_handover', { p_to: to, p_note: cleaned || null, p_step_down: !(myRole === 'super_admin' && stay) })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onDone()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>🤝 운영진 넘겨주기</h3>
      <p className="small">임기가 끝나면 지금 내 역할(<b>{HANDOVER_ROLE[myRole]}</b>)을 다음 분에게 넘깁니다. 보내면 지금 장부 상황(잔액·미납·행사 등)이 인수인계서에 자동으로 붙고, 받는 분이 「인수 확인」을 누르면 역할이 넘어갑니다.</p>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>받을 사람 (앱에 가입한 일반회원)</span>
        <select value={to} onChange={(e) => setTo(e.target.value)} required>
          <option value="">골라 주세요</option>
          {candidates.map((c) => <option key={c.id} value={c.id}>{c.name}{c.cohort ? ` (${c.cohort})` : ''}</option>)}
        </select>
      </label>
      <label className="field"><span>인수인계 메모 (괄호 안 예시는 지우고 쓰세요)</span>
        <textarea rows={9} value={note} maxLength={5000} onChange={(e) => setNote(e.target.value)} />
        <small className="muted">통장·인터넷뱅킹 비밀번호는 여기에 쓰지 마세요.</small>
      </label>
      {myRole === 'super_admin' && (
        <label className="checkbox small">
          <input type="checkbox" checked={stay} onChange={(e) => setStay(e.target.checked)} />
          <span>나도 최고관리자로 그대로 남기 (최고관리자를 한 명 더 두기)</span>
        </label>
      )}
      <button className="btn btn-primary" disabled={busy}>{busy ? '보내는 중…' : '인수인계서 보내기'}</button>
    </form>
  )
}

/** 홈 화면: 나에게 온 인수인계서가 있으면 알려 준다 */
export function HandoverNotice() {
  const { member } = useAuth()
  const [count, setCount] = useState(0)
  useEffect(() => {
    if (!member) return
    void supabase.from('role_handovers').select('id', { count: 'exact', head: true })
      .eq('to_member', member.id).eq('status', 'pending')
      .then(({ count, error }) => { if (!error) setCount(count ?? 0) })
  }, [member])
  if (!count) return null
  return (
    <section className="card handover-received">
      <h3>📨 인수인계서가 도착했습니다</h3>
      <p className="small">운영진 역할을 넘겨받을지 확인해 주세요.</p>
      <Link to="/handover" className="btn btn-primary">인수인계서 보기</Link>
    </section>
  )
}
