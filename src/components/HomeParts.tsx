import { useEffect, useMemo, useState } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { formatWon } from '../lib/format'
import {
  currentMonth, currentYear, dueNow, monthRanges, periodMonth,
  type Assessment, type DuesType,
} from '../lib/dues'
import { useBackupDue } from './Backup'
import { DUES_CHANGED } from '../lib/autoDues'

/* =========================================================
   홈 화면 조각들
   - 내 회비 도장판: 낸 달에는 빨간 인주 도장 「납」
   - 다음 모임: 초대장처럼 큰 날짜
   - 총무 할 일: 관리자에게만, 할 일을 한 곳에
   ========================================================= */

export type MonthState = 'paid' | 'waived' | 'partial' | 'due' | 'upcoming' | 'before' | 'none'

export const kstParts = (iso: string) => {
  const d = new Date(iso)
  const get = (o: Intl.DateTimeFormatOptions) => new Intl.DateTimeFormat('ko-KR', { timeZone: 'Asia/Seoul', ...o }).format(d)
  return {
    ymd: d.toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }),
    day: Number(get({ day: 'numeric' }).replace(/\D/g, '')),
    month: Number(get({ month: 'numeric' }).replace(/\D/g, '')),
    weekday: get({ weekday: 'long' }),
    time: get({ hour: 'numeric', minute: '2-digit' }),
  }
}

/** 손으로 찍은 것처럼 달마다 살짝 다른 각도 */
const tilt = (m: number) => ((m * 37) % 15) - 7

/** 한 해 월회비 부과 건 → 12달 도장 상태. before: 가입(회비 시작) 전 달 수 */
export function monthStates(list: Assessment[], year: number, before = 0): { m: number; state: MonthState }[] {
  const now = currentYear() * 100 + currentMonth()
  const byMonth = new Map<number, Assessment[]>()
  for (const a of list) {
    const m = periodMonth(a)
    if (m === null || a.fiscal_year !== year) continue
    if (!byMonth.has(m)) byMonth.set(m, [])
    byMonth.get(m)!.push(a)
  }
  return Array.from({ length: 12 }, (_, i) => {
    const m = i + 1
    const ms = byMonth.get(m) ?? []
    let state: MonthState = m <= before ? 'before' : 'none'
    if (ms.length) {
      if (ms.every((a) => a.status === 'waived')) state = 'waived'
      else if (ms.every((a) => a.status === 'paid' || a.status === 'waived')) state = 'paid'
      else if (year * 100 + m > now) state = 'upcoming'
      else if (ms.some((a) => a.status === 'partial')) state = 'partial'
      else state = 'due'
    }
    return { m, state }
  })
}

/** 12달 도장판. 낸 달에는 「납」 도장 */
export function StampBoard({ cells, label, animate = true }: { cells: { m: number; state: MonthState }[]; label: string; animate?: boolean }) {
  const lastPaid = [...cells].reverse().find((x) => x.state === 'paid')?.m ?? null
  return (
    <ol className="stamp-board" aria-label={label}>
      {cells.map(({ m, state }) => (
        <li key={m} className={`stamp-cell is-${state}`}>
          <span className="stamp-month">{m}월</span>
          <span
            className={`stamp ${animate && state === 'paid' && m === lastPaid ? 'is-latest' : ''}`}
            style={{ '--tilt': `${tilt(m)}deg` } as React.CSSProperties}
            aria-label={`${m}월 ${STATE_LABEL[state]}`}
          >
            {state === 'paid' ? '납' : state === 'waived' ? '면' : state === 'partial' ? '일부' : ''}
          </span>
        </li>
      ))}
    </ol>
  )
}

/** 초대장 같은 날짜 칸(월·큰 일·요일) */
export function DateBlock({ iso, small }: { iso: string; small?: boolean }) {
  const p = kstParts(iso)
  return (
    <span className={`meet-date ${small ? 'is-small' : ''}`} aria-hidden>
      <span className="meet-month">{p.month}월</span>
      <span className="meet-day display">{p.day}</span>
      <span className="meet-week">{p.weekday}</span>
    </span>
  )
}

export function DuesStampCard({ memberId }: { memberId: string }) {
  const year = currentYear()
  const nowMonth = currentMonth()
  const [rows, setRows] = useState<Assessment[] | null>(null)
  const [owed, setOwed] = useState<Assessment[]>([])
  const [types, setTypes] = useState<DuesType[]>([])

  const [reload, setReload] = useState(0)
  useEffect(() => {
    const on = () => setReload((n) => n + 1)
    window.addEventListener(DUES_CHANGED, on)
    return () => window.removeEventListener(DUES_CHANGED, on)
  }, [])

  useEffect(() => {
    let alive = true
    void Promise.all([
      // 올해 내 회비 전부(도장판)
      supabase.from('dues_assessments').select('*').eq('member_id', memberId).eq('fiscal_year', year).is('deleted_at', null),
      // 지난해 것까지 포함한 안 낸 회비(합계)
      supabase.from('dues_assessments').select('*').eq('member_id', memberId).in('status', ['unpaid', 'partial']).is('deleted_at', null),
      supabase.from('dues_types').select('*').is('deleted_at', null),
    ]).then(([a, b, t]) => {
      if (!alive) return
      setRows((a.data as Assessment[]) ?? [])
      setOwed((b.data as Assessment[]) ?? [])
      setTypes((t.data as DuesType[]) ?? [])
    })
    return () => {
      alive = false
    }
  }, [memberId, year, reload])

  const typeName = (id: string) => types.find((t) => t.id === id)?.name ?? '회비'
  const owedTotal = owed.reduce((s, a) => s + dueNow(a), 0)

  const months = useMemo(() => monthStates(rows ?? [], year), [rows, year])

  const hasMonthly = months.some((x) => x.state !== 'none' && x.state !== 'before')
  const dueMonths = months.filter((x) => x.state === 'due' || x.state === 'partial').map((x) => x.m)
  // 지난해에 안 낸 것, 월회비가 아닌 회비(연회비·특별회비 등)
  const otherOwed = owed.filter((a) => dueNow(a) > 0 && (a.fiscal_year !== year || periodMonth(a) === null))

  if (rows === null) return <section className="stamp-card" aria-busy="true"><p className="muted">내 회비를 불러오는 중이에요.</p></section>

  return (
    <section className="stamp-card" aria-labelledby="stamp-title">
      <div className="stamp-head">
        <h2 id="stamp-title" className="display">{year}년 내 회비</h2>
        {owedTotal > 0 ? (
          <p className="stamp-owed"><span>안 낸 돈</span><b className="display">{formatWon(owedTotal)}</b></p>
        ) : rows.length > 0 ? (
          <p className="stamp-owed is-clear"><b className="display">다 냈어요</b></p>
        ) : null}
      </div>

      {hasMonthly && <StampBoard cells={months} label={`${year}년 월회비 납부 도장판`} />}

      <div className="stamp-foot">
        <p>
          {!rows.length && !otherOwed.length
            ? '올해 회비가 아직 정해지지 않았어요.'
            : dueMonths.length
              ? `${monthRanges(dueMonths)} 회비가 남았어요.`
              : hasMonthly
                ? `${nowMonth}월까지 다 냈어요. 고맙습니다.`
                : owedTotal > 0 ? '아래 회비가 남았어요.' : '올해 회비를 다 냈어요. 고맙습니다.'}
          {otherOwed.length > 0 && (
            <span className="stamp-other">
              {otherOwed.slice(0, 3).map((a) => (
                <span key={a.id}>
                  {a.fiscal_year !== year ? `${a.fiscal_year}년 ` : ''}
                  {typeName(a.dues_type_id)}{periodMonth(a) !== null ? ` ${periodMonth(a)}월` : ''} {formatWon(dueNow(a))}
                </span>
              ))}
              {otherOwed.length > 3 && <span>그 밖 {otherOwed.length - 3}건</span>}
            </span>
          )}
        </p>
        <Link to="/dues" className="btn btn-secondary btn-sm">회비 자세히 보기</Link>
      </div>
    </section>
  )
}

const STATE_LABEL: Record<MonthState, string> = {
  paid: '냄', waived: '면제', partial: '일부만 냄', due: '아직 안 냄', upcoming: '아직 때가 안 됨', before: '가입 전', none: '회비 없음',
}

interface EventLite { id: string; title: string; starts_at: string; location: string | null }

const RSVP_TEXT: Record<string, string> = {
  attending: '참석한다고 답했어요',
  maybe: '미정으로 답했어요',
  not_attending: '불참한다고 답했어요',
}

export function NextMeeting({ events, memberId, canCreate }: { events: EventLite[]; memberId: string; canCreate: boolean }) {
  const next = events[0]
  const [rsvp, setRsvp] = useState<string | null | undefined>(undefined)

  useEffect(() => {
    if (!next) return
    let alive = true
    void supabase.from('event_attendees').select('status').eq('event_id', next.id).eq('member_id', memberId).maybeSingle()
      .then(({ data }) => { if (alive) setRsvp((data as { status: string } | null)?.status ?? null) })
    return () => {
      alive = false
    }
  }, [next, memberId])

  if (!next) {
    return (
      <section className="meet meet-empty" aria-label="다음 모임">
        <p>예정된 모임이 없어요.</p>
        <Link to="/events" className="btn btn-ghost btn-sm">{canCreate ? '모임 만들기' : '지난 모임 보기'}</Link>
      </section>
    )
  }

  const p = kstParts(next.starts_at)
  const today = new Date().toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' })
  const dday = Math.round((Date.parse(p.ymd) - Date.parse(today)) / 86400000)
  const when = dday <= 0 ? '오늘' : dday === 1 ? '내일' : `${dday}일 남음`

  return (
    <section className="meet" aria-labelledby="meet-title">
      <h2 className="meet-label">다음 모임 <span className="meet-dday">{when}</span></h2>
      <Link to={`/events?id=${next.id}`} className="meet-body">
        <DateBlock iso={next.starts_at} />
        <span className="meet-info">
          <b id="meet-title" className="meet-title display">{next.title}</b>
          <span>{p.month}월 {p.day}일 {p.weekday} {p.time}</span>
          {next.location && <span>{next.location}</span>}
          {rsvp !== undefined && (
            <span className={`meet-rsvp ${rsvp ? 'is-answered' : ''}`}>{rsvp ? RSVP_TEXT[rsvp] ?? '답했어요' : '아직 참석 여부를 안 정했어요'}</span>
          )}
        </span>
      </Link>
      {rsvp === null && <Link to={`/events?id=${next.id}`} className="btn btn-primary btn-sm meet-cta">참석 여부 답하기</Link>}
      {events.length > 1 && (
        <ul className="meet-more">
          {events.slice(1).map((e) => {
            const q = kstParts(e.starts_at)
            return (
              <li key={e.id}>
                <Link to={`/events?id=${e.id}`}><span className="nowrap">{q.month}월 {q.day}일</span> {e.title}</Link>
              </li>
            )
          })}
        </ul>
      )}
    </section>
  )
}

/** 관리자 할 일 모음. 할 일이 없으면 짧게 */
export function StaffTodo({ pendingCount, duesTodo }: { pendingCount: number | null; duesTodo: string[] }) {
  const backupDays = useBackupDue()
  const items: { key: string; text: React.ReactNode; to: string; action: string }[] = []
  if (pendingCount) items.push({ key: 'pending', text: <>가입 승인을 기다리는 사람이 <b>{pendingCount}명</b> 있어요.</>, to: '/admin', action: '승인하기' })
  for (const t of duesTodo) items.push({ key: t, text: t, to: '/admin?tab=dues', action: '회비 규칙' })
  if (backupDays !== undefined) {
    items.push({
      key: 'backup',
      text: backupDays === null ? '아직 전체 백업을 받은 적이 없어요.' : <>전체 백업을 받은 지 <b>{backupDays}일</b> 지났어요.</>,
      to: '/admin?tab=backup',
      action: '백업 받기',
    })
  }

  return (
    <section className="staff-todo" aria-labelledby="staff-todo-title">
      <h2 id="staff-todo-title">총무 할 일{items.length > 0 && <span className="staff-count">{items.length}</span>}</h2>
      {items.length === 0 ? (
        <p className="muted">지금 처리할 일이 없어요.</p>
      ) : (
        <ul>
          {items.map((it) => (
            <li key={it.key}>
              <span>{it.text}</span>
              <Link to={it.to} className="btn btn-secondary btn-sm">{it.action}</Link>
            </li>
          ))}
        </ul>
      )}
      <div className="staff-links">
        <Link to="/finance?view=import">통장 내역 올리기</Link>
        <Link to="/dues">납부 현황</Link>
        <Link to="/admin?tab=dues">회비 규칙</Link>
      </div>
    </section>
  )
}
