import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react'
import { DateBlock } from '../components/HomeParts'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDateTime, formatWon } from '../lib/format'
import { formatEventTime, fromLocalInput, toLocalInput } from '../lib/datetime'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import { AdminButton } from '../components/AdminButton'
import { useMenuSettings } from '../lib/menuSettings'
import { useOrg } from '../lib/org'
import { KakaoTextButton } from '../components/KakaoText'
import { eventText } from '../lib/kakaoTemplates'
import { useScrollToId } from '../lib/useScrollToId'

interface EventRow {
  id: string
  title: string
  description: string | null
  category: string | null
  starts_at: string
  ends_at: string | null
  location: string | null
  fee: number
  capacity: number | null
  rsvp_deadline: string | null
}

type Attendance = 'attending' | 'maybe' | 'not_attending'

interface Attendee {
  event_id: string
  member_id: string
  status: Attendance
  guest_count: number
  note: string | null
}

const STATUS_LABEL: Record<Attendance, string> = { attending: '참석', maybe: '미정', not_attending: '불참' }

export function EventsPage() {
  const { role } = useAuth()
  const [events, setEvents] = useState<EventRow[]>([])
  const [attendees, setAttendees] = useState<Attendee[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [editing, setEditing] = useState<EventRow | 'new' | null>(null)
  const [showPast, setShowPast] = useState(false)
  useScrollToId('event-', !loading)
  const isAdmin = hasPermission(role, 'admin')

  const load = useCallback(async () => {
    setLoading(true)
    const { data, error } = await supabase
      .from('events')
      .select('id, title, description, category, starts_at, ends_at, location, fee, capacity, rsvp_deadline')
      .is('deleted_at', null)
      .order('starts_at', { ascending: true })
    if (error) {
      setLoading(false)
      return setError(errorMessage(error))
    }
    const list = (data as EventRow[]) ?? []
    setEvents(list)
    if (list.length) {
      const { data: att } = await supabase
        .from('event_attendees')
        .select('event_id, member_id, status, guest_count, note')
        .in('event_id', list.map((e) => e.id))
      setAttendees((att as Attendee[]) ?? [])
    } else {
      setAttendees([])
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  const now = Date.now()
  const isPast = (e: EventRow) => new Date(e.ends_at ?? e.starts_at).getTime() + 3 * 3600_000 < now
  const upcoming = events.filter((e) => !isPast(e))
  const past = events.filter(isPast).reverse()

  return (
    <div className="page">
      <div className="toolbar">
        <AdminButton onClick={() => setEditing('new')}>행사 등록</AdminButton>
      </div>

      {editing && (
        <EventForm
          event={editing === 'new' ? null : editing}
          onCancel={() => setEditing(null)}
          onSaved={() => { setEditing(null); void load() }}
        />
      )}
      {error && <div className="alert alert-error">{error}</div>}

      {loading ? <p className="muted">불러오는 중…</p> : (
        <>
          <h3 className="section-title">다가오는 모임·행사</h3>
          {upcoming.length === 0 ? (
            <section className="card"><p className="muted">예정된 행사가 없습니다.</p></section>
          ) : upcoming.map((e) => (
            <EventCard key={e.id} event={e} attendees={attendees.filter((a) => a.event_id === e.id)}
              isAdmin={isAdmin} onChanged={load} onEdit={() => setEditing(e)} onError={setError} />
          ))}

          {past.length > 0 && (
            <>
              <button type="button" className="btn btn-ghost" onClick={() => setShowPast((v) => !v)}>
                {showPast ? '지난 행사 접기' : `지난 행사 보기 (${past.length})`}
              </button>
              {showPast && past.map((e) => (
                <EventCard key={e.id} event={e} attendees={attendees.filter((a) => a.event_id === e.id)}
                  isAdmin={isAdmin} onChanged={load} onEdit={() => setEditing(e)} onError={setError} past />
              ))}
            </>
          )}
        </>
      )}
    </div>
  )
}

function EventCard({
  event: e, attendees, isAdmin, onChanged, onEdit, onError, past,
}: {
  event: EventRow
  attendees: Attendee[]
  isAdmin: boolean
  onChanged: () => void
  onEdit: () => void
  onError: (msg: string) => void
  past?: boolean
}) {
  const { member, role } = useAuth()
  const org = useOrg()
  const names = useMemberNames()
  const [showList, setShowList] = useState(false)
  const [showMoney, setShowMoney] = useState(false)
  const { canView } = useMenuSettings()
  const canSeeMoney = hasPermission(role, 'staff') || canView('finance')
  const [busy, setBusy] = useState(false)
  const mine = attendees.find((a) => a.member_id === member?.id)
  const [guests, setGuests] = useState(mine?.guest_count ?? 0)

  const going = attendees.filter((a) => a.status === 'attending')
  const headcount = going.reduce((s, a) => s + 1 + a.guest_count, 0)
  const maybe = attendees.filter((a) => a.status === 'maybe').length
  const deadlinePassed = !!e.rsvp_deadline && new Date(e.rsvp_deadline).getTime() < Date.now()
  const closed = past || deadlinePassed
  const full = e.capacity != null && headcount >= e.capacity

  const grouped = useMemo(() => {
    const by: Record<Attendance, Attendee[]> = { attending: [], maybe: [], not_attending: [] }
    for (const a of attendees) by[a.status].push(a)
    return by
  }, [attendees])

  async function respond(status: Attendance, guestCount = guests) {
    if (!member) return
    if (status === 'attending' && full && mine?.status !== 'attending' && !confirm('정원이 찼습니다. 그래도 참석으로 신청할까요?')) return
    setBusy(true)
    const { error } = await supabase.from('event_attendees').upsert(
      { event_id: e.id, member_id: member.id, status, guest_count: status === 'attending' ? guestCount : 0 },
      { onConflict: 'event_id,member_id' },
    )
    setBusy(false)
    if (error) return onError(errorMessage(error))
    onChanged()
  }

  async function cancel() {
    if (!member) return
    setBusy(true)
    const { error } = await supabase.from('event_attendees').delete().eq('event_id', e.id).eq('member_id', member.id)
    setBusy(false)
    if (error) return onError(errorMessage(error))
    onChanged()
  }

  async function remove() {
    if (!confirm(`"${e.title}" 행사를 삭제할까요?\n(기록은 보관되고 목록에서만 사라집니다)`)) return
    const { error } = await supabase.from('events').update({ deleted_at: new Date().toISOString() }).eq('id', e.id)
    if (error) return onError(errorMessage(error))
    onChanged()
  }

  return (
    <section id={`event-${e.id}`} className={`card event-card ${past ? 'is-past' : ''}`}>
      <div className="event-head">
        <div className="event-title">
          <DateBlock iso={e.starts_at} small />
          <div>
            {e.category && <span className="badge">{e.category}</span>}
            <h3 className="display">{e.title}</h3>
          </div>
        </div>
        {mine && <span className={`badge badge-rsvp-${mine.status}`}>내 응답: {STATUS_LABEL[mine.status]}</span>}
      </div>

      <dl className="kv">
        <dt>일시</dt><dd>{formatEventTime(e.starts_at)}{e.ends_at && ` ~ ${formatEventTime(e.ends_at)}`}</dd>
        {e.location && (<><dt>장소</dt><dd>{e.location}</dd></>)}
        <dt>참가비</dt><dd>{e.fee ? formatWon(e.fee) : '없음'}</dd>
        <dt>인원</dt>
        <dd>
          참석 <b>{headcount}명</b>{going.length !== headcount && ` (회원 ${going.length} + 동반 ${headcount - going.length})`}
          {maybe > 0 && ` · 미정 ${maybe}명`}
          {e.capacity != null && ` / 정원 ${e.capacity}명`}
          {full && <span className="badge badge-warn"> 정원 마감</span>}
        </dd>
        {e.rsvp_deadline && (<><dt>신청 마감</dt><dd>{formatEventTime(e.rsvp_deadline)}{deadlinePassed && ' (마감됨)'}</dd></>)}
      </dl>
      {e.description && <p className="pre-wrap">{e.description}</p>}

      {!past && (
        closed && !isAdmin ? (
          <p className="muted small">참석 신청이 마감되었습니다.</p>
        ) : (
          <div className="rsvp">
            <div className="segmented" role="group" aria-label="참석 여부">
              {(Object.keys(STATUS_LABEL) as Attendance[]).map((s) => (
                <button key={s} type="button" disabled={busy}
                  className={mine?.status === s ? 'active' : ''} onClick={() => respond(s)}>
                  {STATUS_LABEL[s]}
                </button>
              ))}
            </div>
            {mine?.status === 'attending' && (
              <label className="inline-field">
                동반 인원
                <select value={guests} disabled={busy}
                  onChange={(ev) => { const g = Number(ev.target.value); setGuests(g); void respond('attending', g) }}>
                  {Array.from({ length: 6 }, (_, i) => <option key={i} value={i}>{i}명</option>)}
                </select>
              </label>
            )}
            {mine && <button type="button" className="link-btn small" onClick={cancel} disabled={busy}>응답 취소</button>}
          </div>
        )
      )}

      <div className="btn-row">
        <button type="button" className="btn btn-ghost btn-sm" onClick={() => setShowList((v) => !v)}>
          {showList ? '응답자 접기' : `응답자 보기 (${attendees.length})`}
        </button>
        {!past && <KakaoTextButton build={() => eventText(org.org_name, e, headcount)} title={e.title} label="💬 카톡 안내" />}
        {canSeeMoney && (
          <button type="button" className="btn btn-ghost btn-sm" onClick={() => setShowMoney((v) => !v)}>
            {showMoney ? '정산 접기' : '💰 참석비 정산'}
          </button>
        )}
        {isAdmin && (
          <>
            <AdminButton variant="secondary" className="btn-sm" onClick={onEdit}>수정</AdminButton>
            <AdminButton variant="danger" className="btn-sm" onClick={remove}>삭제</AdminButton>
          </>
        )}
      </div>

      {showList && (
        <div className="attendee-groups">
          {(Object.keys(STATUS_LABEL) as Attendance[]).map((s) => grouped[s].length > 0 && (
            <div key={s}>
              <b className="small">{STATUS_LABEL[s]} {grouped[s].length}명</b>
              <p className="small">
                {grouped[s].map((a) => nameOf(names, a.member_id) + (a.guest_count ? ` (+${a.guest_count})` : '')).join(', ')}
              </p>
            </div>
          ))}
          {attendees.length === 0 && <p className="muted small">아직 응답한 회원이 없습니다.</p>}
        </div>
      )}
      {showMoney && <EventFeeSettlement event={e} isAdmin={isAdmin} onChanged={onChanged} />}
    </section>
  )
}

interface EventTxn {
  id: string
  occurred_at: string
  direction: 'income' | 'expense'
  amount: number
  counterparty_name: string | null
  description: string | null
  event_id: string | null
}

/** 이 행사에 연결된 장부 거래 목록 */
function EventLedger({ event: e, isAdmin }: { event: EventRow; isAdmin: boolean }) {
  const [rows, setRows] = useState<EventTxn[] | null>(null)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    // 행사 전후 1년 안의 거래 중 이 행사에 연결된 것
    const t = new Date(e.starts_at).getTime()
    const day = (ms: number) => new Date(ms + 9 * 3600_000).toISOString().slice(0, 10)
    void supabase.rpc('get_transactions_public', { p_from: day(t - 365 * 86400_000), p_to: day(t + 365 * 86400_000) })
      .then(({ data, error }) => {
        if (error) return setError(errorMessage(error))
        setRows(((data ?? []) as EventTxn[]).filter((x) => x.event_id === e.id)
          .sort((a, b) => a.occurred_at.localeCompare(b.occurred_at)))
      })
  }, [e.id, e.starts_at])

  if (error) return <div className="alert alert-error">{error}</div>
  if (!rows) return <p className="muted small">불러오는 중…</p>
  return (
    <div>
      {rows.length > 0 ? (
        <ul className="list compact">
          {rows.map((r) => (
            <li key={r.id} className="list-item">
              <span className="small">{formatDateTime(r.occurred_at)} · {r.counterparty_name ?? '-'}{r.description ? ` · ${r.description}` : ''}</span>
              <span className={`small txn-amount ${r.direction}`}>{r.direction === 'income' ? '+' : '-'}{formatWon(r.amount)}</span>
            </li>
          ))}
        </ul>
      ) : <p className="muted small">아직 이 행사에 연결된 거래가 없습니다.</p>}
      {isAdmin && <p className="muted small">💡 수입·지출에서 거래를 눌러 「행사 연결」을 고르면 여기에 모입니다.</p>}
    </div>
  )
}

interface FeeSettlement {
  fee: number
  members: number
  headcount: number
  due_total: number
  paid_total: number
  paid_members: number
  unpaid_members: number
  unpaid_total: number
  income: number
  expense: number
  expense_count: number
  people: { member_id: string; name: string; guests: number; due: number; paid: number }[]
  not_attending_paid: { member_id: string; name: string; paid: number }[]
  me: { guests: number; due: number; paid: number } | null
  staff: boolean
}

const up100 = (n: number) => Math.ceil(n / 100) * 100
const down100 = (n: number) => Math.floor(n / 100) * 100

/** 비정기 모임 참석비 자동 정산: 참석자 수 × 참가비 ↔ 실제 지출 */
function EventFeeSettlement({ event: e, isAdmin, onChanged }: { event: EventRow; isAdmin: boolean; onChanged: () => void }) {
  const [d, setD] = useState<FeeSettlement | null>(null)
  const [missing, setMissing] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [info, setInfo] = useState<string | null>(null)
  const [busy, setBusy] = useState<string | null>(null)

  const load = useCallback(async () => {
    const { data, error } = await supabase.rpc('get_event_settlement', { p_event: e.id })
    if (error) {
      if (/get_event_settlement|schema cache|PGRST202/.test(error.message + (error.code ?? ''))) return setMissing(true)
      return setError(errorMessage(error))
    }
    setD(data as FeeSettlement)
  }, [e.id])
  useEffect(() => { void load() }, [load, e.fee])

  if (missing) {
    return (
      <div className="settlement">
        <p className="muted small">참석비 자동 정산은 업데이트 SQL(20270106) 실행 후 쓸 수 있습니다.</p>
        <EventLedger event={e} isAdmin={isAdmin} />
      </div>
    )
  }
  if (error) return <div className="alert alert-error">{error}</div>
  if (!d) return <p className="muted small">불러오는 중…</p>

  const heads = d.headcount
  const perHead = heads > 0 ? d.expense / heads : 0
  const diff = d.due_total - d.expense            // 참가비로 걷을 돈 - 실제 지출
  const ledger = d.income - d.expense             // 장부상 남은 돈

  let verdict: { tone: 'ok' | 'short' | 'info'; title: string; body: string }
  if (heads === 0) verdict = { tone: 'info', title: '참석자가 없습니다', body: '참석 신청이 모이면 자동으로 계산합니다.' }
  else if (d.fee === 0 && d.expense === 0) verdict = { tone: 'info', title: '지출을 연결하면 1인당 금액을 계산합니다', body: '수입·지출에서 이 모임의 지출을 눌러 「행사 연결」을 고르세요.' }
  else if (d.fee === 0) verdict = { tone: 'info', title: `1인당 ${formatWon(up100(perHead))}씩 내면 됩니다`, body: `지출 ${formatWon(d.expense)} ÷ ${heads}명 (100원 단위 올림)` }
  else if (d.expense === 0) verdict = { tone: 'info', title: `참가비 ${formatWon(d.due_total)}를 걷습니다`, body: '지출을 연결하면 남는 돈·모자란 돈을 계산합니다.' }
  else if (diff >= 0) verdict = { tone: 'ok', title: `참가비가 ${formatWon(diff)} 남습니다`, body: diff >= heads * 100 ? `1인당 ${formatWon(down100(diff / heads))}씩 돌려주거나, 회비로 적립하세요.` : '거의 딱 맞습니다.' }
  else verdict = { tone: 'short', title: `${formatWon(-diff)} 모자랍니다`, body: `1인당 ${formatWon(up100(-diff / heads))}씩 더 걷거나, 회비에서 지원하세요.` }

  async function mark(memberId: string, amount: number) {
    setBusy(memberId)
    setError(null)
    const { error } = await supabase.rpc('set_event_fee_paid', { p_event: e.id, p_member: memberId, p_amount: amount })
    setBusy(null)
    if (error) return setError(errorMessage(error))
    void load()
  }
  async function setFee(fee: number) {
    if (!confirm(`참가비를 1인당 ${formatWon(fee)}으로 정할까요?\n참석자 모두의 낼 돈이 이 금액으로 계산됩니다.`)) return
    const { error } = await supabase.from('events').update({ fee }).eq('id', e.id)
    if (error) return setError(errorMessage(error))
    setInfo(`참가비를 ${formatWon(fee)}으로 정했습니다. 이제 사람마다 「받음」을 누르세요.`)
    onChanged()
  }
  async function copy() {
    const lines = [
      `[${e.title} 정산]`,
      `참석 ${heads}명${heads !== d!.members ? ` (회원 ${d!.members} + 동반 ${heads - d!.members})` : ''}`,
      `실제 지출 ${formatWon(d!.expense)}${heads ? ` → 1인당 ${formatWon(up100(perHead))}` : ''}`,
      ...(d!.fee > 0 ? [`참가비 ${formatWon(d!.fee)} × ${heads}명 = ${formatWon(d!.due_total)}`] : []),
      `👉 ${verdict.title}${verdict.tone === 'info' ? '' : ` — ${verdict.body}`}`,
      ...(d!.staff && d!.fee > 0 && d!.unpaid_members > 0
        ? [`아직 안 내신 분: ${d!.people.filter((p) => p.paid < p.due).map((p) => `${p.name}(${formatWon(p.due - p.paid)})`).join(', ')}`]
        : []),
    ]
    try {
      await navigator.clipboard.writeText(lines.join('\n'))
      setInfo('정산 글을 복사했습니다. 카톡방에 붙여 넣으세요.')
    } catch {
      setError('복사하지 못했습니다.')
    }
  }

  return (
    <div className="settlement fee-settlement">
      <h4>🧮 참석비 자동 정산</h4>
      {info && <div className="alert alert-info">{info}</div>}
      <div className={`fee-verdict fee-${verdict.tone}`}>
        <b>{verdict.title}</b>
        <span className="small">{verdict.body}</span>
        {isAdmin && d.fee === 0 && d.expense > 0 && heads > 0 && (
          <button type="button" className="btn btn-primary btn-sm" onClick={() => setFee(up100(perHead))}>1인당 {formatWon(up100(perHead))}을 참가비로 정하기</button>
        )}
      </div>

      <table className="table small fee-table">
        <tbody>
          <tr><th>참석</th><td className="money">{heads}명{heads !== d.members && ` (회원 ${d.members} + 동반 ${heads - d.members})`}</td></tr>
          {d.fee > 0 && <tr><th>걷을 참가비</th><td className="money">{formatWon(d.fee)} × {heads}명 = <b>{formatWon(d.due_total)}</b></td></tr>}
          {d.fee > 0 && <tr><th>받은 참가비</th><td className="money">{formatWon(d.paid_total)} ({d.paid_members}명)</td></tr>}
          {d.fee > 0 && d.unpaid_members > 0 && <tr><th>아직 안 낸 돈</th><td className="money expense">{formatWon(d.unpaid_total)} ({d.unpaid_members}명)</td></tr>}
          <tr><th>실제 지출</th><td className="money">{formatWon(d.expense)} ({d.expense_count}건){heads > 0 && d.expense > 0 && <span className="muted"> · 1인당 {formatWon(Math.round(perHead))}</span>}</td></tr>
          <tr className="fee-ledger"><th>장부 기준 남은 돈</th><td className="money">들어온 {formatWon(d.income)} − 나간 {formatWon(d.expense)} = <b>{ledger < 0 ? '-' : ''}{formatWon(Math.abs(ledger))}</b></td></tr>
        </tbody>
      </table>

      {d.me && d.fee > 0 && (
        <p className="small fee-me">내 참가비 {formatWon(d.me.due)}{d.me.guests > 0 && ` (동반 ${d.me.guests}명 포함)`} — {d.me.paid >= d.me.due ? <b className="ok">✓ 냄</b> : d.me.paid > 0 ? <b>{formatWon(d.me.due - d.me.paid)} 남음</b> : <b className="expense">아직 안 냄</b>}</p>
      )}

      {d.staff && d.fee > 0 && d.people.length > 0 && (
        <details className="fee-people" open={d.unpaid_members > 0}>
          <summary>사람별 참가비 ({d.paid_members}/{d.members}명 냄)</summary>
          <ul className="list compact">
            {d.people.map((p) => (
              <li key={p.member_id} className="list-item">
                <span className="small">{p.name}{p.guests > 0 && ` +${p.guests}`} · {formatWon(p.due)}</span>
                <span className="btn-row">
                  {p.paid >= p.due ? <span className="small ok">✓ 받음</span> : p.paid > 0 ? <span className="small">{formatWon(p.paid)} 받음</span> : <span className="small muted">안 냄</span>}
                  {isAdmin && (p.paid >= p.due
                    ? <button type="button" className="btn btn-ghost btn-sm" disabled={busy === p.member_id} onClick={() => mark(p.member_id, 0)}>취소</button>
                    : <button type="button" className="btn btn-secondary btn-sm" disabled={busy === p.member_id} onClick={() => mark(p.member_id, p.due)}>받음</button>)}
                </span>
              </li>
            ))}
            {d.not_attending_paid.map((p) => (
              <li key={p.member_id} className="list-item">
                <span className="small">{p.name} · <span className="expense">참석 취소했는데 {formatWon(p.paid)} 받음</span></span>
                {isAdmin && <button type="button" className="btn btn-ghost btn-sm" onClick={() => mark(p.member_id, 0)}>표시 지우기</button>}
              </li>
            ))}
          </ul>
          {isAdmin && <p className="muted small">「받음」은 표시일 뿐입니다. 실제 돈은 통장 내역(수입·지출)에서 이 행사에 연결해 주세요.</p>}
        </details>
      )}

      <div className="btn-row">
        <button type="button" className="btn btn-ghost btn-sm" onClick={copy}>💬 정산 글 복사</button>
      </div>
      <details className="small">
        <summary>이 모임에 연결된 거래 보기</summary>
        <EventLedger event={e} isAdmin={isAdmin} />
      </details>
    </div>
  )
}

const CATEGORIES = ['정기총회', '정기모임', '송년회', '신년회', '산행', '골프', '번개', '기타']

function EventForm({ event, onCancel, onSaved }: { event: EventRow | null; onCancel: () => void; onSaved: () => void }) {
  const [f, setF] = useState({
    title: event?.title ?? '',
    category: event?.category ?? '정기모임',
    starts_at: toLocalInput(event?.starts_at),
    ends_at: toLocalInput(event?.ends_at),
    location: event?.location ?? '',
    fee: String(event?.fee ?? 0),
    capacity: event?.capacity != null ? String(event.capacity) : '',
    rsvp_deadline: toLocalInput(event?.rsvp_deadline),
    description: event?.description ?? '',
  })
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const set = (k: keyof typeof f) => (ev: React.ChangeEvent<HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>) =>
    setF((x) => ({ ...x, [k]: ev.target.value }))

  async function onSubmit(ev: FormEvent) {
    ev.preventDefault()
    if (f.ends_at && f.ends_at < f.starts_at) return setError('종료 시각이 시작 시각보다 빠릅니다.')
    setBusy(true)
    setError(null)
    const payload = {
      title: f.title.trim(),
      category: f.category || null,
      starts_at: fromLocalInput(f.starts_at),
      ends_at: fromLocalInput(f.ends_at),
      location: f.location.trim() || null,
      fee: Number(f.fee.replace(/[^0-9]/g, '')) || 0,
      capacity: f.capacity ? Number(f.capacity) : null,
      rsvp_deadline: fromLocalInput(f.rsvp_deadline),
      description: f.description.trim() || null,
    }
    const { error } = event
      ? await supabase.from('events').update(payload).eq('id', event.id)
      : await supabase.from('events').insert(payload)
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>{event ? '행사 수정' : '새 행사'}</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <div className="field-row">
        <label className="field"><span>행사명 *</span><input required value={f.title} onChange={set('title')} /></label>
        <label className="field"><span>분류</span>
          <select value={f.category} onChange={set('category')}>
            {CATEGORIES.map((c) => <option key={c}>{c}</option>)}
          </select>
        </label>
      </div>
      <div className="field-row">
        <label className="field"><span>시작 *</span><input type="datetime-local" required value={f.starts_at} onChange={set('starts_at')} /></label>
        <label className="field"><span>종료</span><input type="datetime-local" value={f.ends_at} onChange={set('ends_at')} /></label>
      </div>
      <label className="field"><span>장소</span><input value={f.location} onChange={set('location')} placeholder="예: 강남역 ○○식당 2층" /></label>
      <div className="field-row">
        <label className="field"><span>참가비(원)</span><input inputMode="numeric" value={f.fee} onChange={set('fee')} /></label>
        <label className="field"><span>정원(명)</span><input type="number" min={1} value={f.capacity} onChange={set('capacity')} placeholder="제한 없음" /></label>
        <label className="field"><span>신청 마감</span><input type="datetime-local" value={f.rsvp_deadline} onChange={set('rsvp_deadline')} /></label>
      </div>
      <label className="field"><span>안내</span><textarea rows={4} value={f.description} onChange={set('description')} /></label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '저장'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
