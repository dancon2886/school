import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate, formatWon } from '../lib/format'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import { useMenuSettings } from '../lib/menuSettings'
import {
  assessmentTitle, byPeriod, currentMonth, currentYear, cycleOf, dueNow, parseWon, periodMonth, remaining, EASY_LABEL, SHOWN_LABEL, monthsBeforeStart, shownStatus, todayKst, type ShownStatus,
  type Assessment, type DuesType,
} from '../lib/dues'
import { AdminButton } from '../components/AdminButton'
import { DuesRules } from '../components/DuesRules'
import { YearPicker } from '../components/YearPicker'
import { downloadCsv } from '../lib/csv'
import { DuesLinkShare } from '../components/DuesLinkShare'
import { DuesReminderMessages, type UnpaidRow } from '../components/DuesReminderMessages'
import { monthStates, StampBoard } from '../components/HomeParts'
import { DuesStartBox } from '../components/DuesStart'
import { PaidGate } from '../components/PlanParts'
import { useDisplay } from '../lib/display'

const ASSESSMENT_COLS = 'id, member_id, dues_type_id, fiscal_year, period_label, amount, paid_amount, status, due_date, waived_reason, note'

export function DuesPage() {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const [view, setView] = useState<'status' | 'rules'>('status')

  return (
    <div className="page">
      {isAdmin && (
        <div className="segmented" role="group" aria-label="보기">
          <button type="button" className={view === 'status' ? 'active' : ''} onClick={() => setView('status')}>납부 현황</button>
          <button type="button" className={view === 'rules' ? 'active' : ''} onClick={() => setView('rules')}>회비 규칙</button>
        </div>
      )}
      {view === 'rules' ? <DuesRules /> : <DuesStatus />}
    </div>
  )
}

function DuesStatus() {
  const { member, role } = useAuth()
  const { canView } = useMenuSettings()
  const isStaff = hasPermission(role, 'staff')
  const seeAll = isStaff || canView('dues')
  const { big } = useDisplay()
  const names = useMemberNames()
  const [year, setYearRaw] = useState(currentYear())
  const [month, setMonth] = useState(currentMonth()) // 0 = 1년 전체
  const [types, setTypes] = useState<DuesType[]>([])
  const [mine, setMine] = useState<Assessment[]>([])
  const [all, setAll] = useState<Assessment[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [onlyUnpaid, setOnlyUnpaid] = useState(false)
  const [q, setQ] = useState('')
  const [openMember, setOpenMember] = useState<string | null>(null)
  /** 회원별 회비 시작 달(가입한 달). 다른 회원 것은 운영진만 보인다 */
  const [starts, setStarts] = useState<Map<string, string>>(new Map())

  function setYear(y: number) {
    setYearRaw(y)
    setMonth(y === currentYear() ? currentMonth() : 0)
  }

  const load = useCallback(async () => {
    if (!member) return
    setLoading(true)
    const [t, my, everyone] = await Promise.all([
      supabase.from('dues_types').select('*').is('deleted_at', null).order('sort_order'),
      // 내 회비: 고른 해 + 지난 미납
      supabase.from('dues_assessments').select(ASSESSMENT_COLS).eq('member_id', member.id).is('deleted_at', null)
        .or(`fiscal_year.eq.${year},status.in.(unpaid,partial)`),
      seeAll
        ? supabase.from('dues_assessments').select(ASSESSMENT_COLS).eq('fiscal_year', year).is('deleted_at', null).limit(20000)
        : Promise.resolve({ data: [], error: null }),
    ])
    // 업데이트 SQL 전에는 칸이 없어 오류가 나므로 조용히 넘긴다
    const st = await supabase.from('members').select('id, dues_start_month').not('dues_start_month', 'is', null)
    setStarts(new Map(st.error ? [] : ((st.data ?? []) as { id: string; dues_start_month: string }[]).map((r) => [r.id, r.dues_start_month])))
    setLoading(false)
    const err = t.error ?? my.error ?? everyone.error
    if (err) return setError(errorMessage(err))
    setTypes((t.data as DuesType[]) ?? [])
    setMine((my.data as Assessment[]) ?? [])
    setAll((everyone.data as Assessment[]) ?? [])
    // 그 해 월회비가 하나도 없으면(연회비만 쓰는 경우 등) '1년 전체'로 보여 준다
    const anyMonthly = [...((everyone.data as Assessment[]) ?? []), ...((my.data as Assessment[]) ?? [])]
      .some((a) => a.fiscal_year === year && periodMonth(a) !== null)
    if (!anyMonthly) setMonth(0)
  }, [member, year, seeAll])

  useEffect(() => {
    void load()
  }, [load])

  const typeOf = useCallback((id: string) => types.find((t) => t.id === id), [types])
  const typeName = useCallback((id: string) => typeOf(id)?.name ?? '회비', [typeOf])
  const isMonthly = useCallback((id: string) => cycleOf(typeOf(id)) === 'monthly', [typeOf])
  const sorter = useMemo(() => byPeriod((id) => typeOf(id)?.sort_order ?? 99), [typeOf])

  /** 고른 달에 해당하는 부과 건(전체 보기면 모두, 월 보기면 그 달 월회비만) */
  const inView = useCallback((a: Assessment) => month === 0 || (isMonthly(a.dues_type_id) && Number(a.period_label) === month), [month, isMonthly])
  const viewList = useMemo(() => all.filter(inView), [all, inView])
  const yearTypes = types.filter((t) => viewList.some((a) => a.dues_type_id === t.id))

  // 회원별로 묶기
  const byMember = useMemo(() => {
    const m = new Map<string, Assessment[]>()
    for (const a of all) {
      if (!m.has(a.member_id)) m.set(a.member_id, [])
      m.get(a.member_id)!.push(a)
    }
    let rows = [...m.entries()].map(([id, list]) => {
      list.sort(sorter)
      return { id, name: nameOf(names, id), list, due: list.filter(inView).reduce((s, a) => s + dueNow(a), 0), shown: list.some(inView) }
    }).filter((r) => r.shown)
    if (onlyUnpaid) rows = rows.filter((r) => r.due > 0)
    if (q.trim()) rows = rows.filter((r) => r.name.includes(q.trim()))
    return rows.sort((a, b) => (b.due > 0 ? 1 : 0) - (a.due > 0 ? 1 : 0) || a.name.localeCompare(b.name, 'ko'))
  }, [all, names, onlyUnpaid, q, inView, sorter])

  /** 회비 안내 문구용: 고른 기간에 낼 때가 됐는데 안 낸 회원 */
  const unpaidRows = useMemo<UnpaidRow[]>(() => {
    const m = new Map<string, Assessment[]>()
    for (const a of all) {
      if (!inView(a) || dueNow(a) <= 0) continue
      if (!m.has(a.member_id)) m.set(a.member_id, [])
      m.get(a.member_id)!.push(a)
    }
    return [...m.entries()].map(([id, items]) => ({ id, name: nameOf(names, id), items: items.sort(sorter) }))
      .sort((a, b) => a.name.localeCompare(b.name, 'ko'))
  }, [all, inView, names, sorter])

  /** 납부 현황 엑셀: 회원 한 줄에 월회비 1~12월 + 다른 회비, 남은 금액 */
  function exportStatus() {
    const monthly = types.filter((t) => cycleOf(t) === 'monthly' && all.some((a) => a.dues_type_id === t.id))
    const others = types.filter((t) => cycleOf(t) !== 'monthly' && all.some((a) => a.dues_type_id === t.id))
    const cell = (a?: Assessment) => !a ? '' : a.status === 'partial' ? `일부 ${a.paid_amount}` : SHOWN_LABEL[shownStatus(a)]
    const header = ['이름',
      ...monthly.flatMap((t) => Array.from({ length: 12 }, (_, i) => `${t.name} ${i + 1}월`)),
      ...others.map((t) => t.name), '납부 합계', '지금까지 미납', '앞으로 낼 금액']
    const rows = byMember.map((r) => [
      r.name,
      ...monthly.flatMap((t) => Array.from({ length: 12 }, (_, i) => cell(r.list.find((a) => a.dues_type_id === t.id && Number(a.period_label) === i + 1)))),
      ...others.map((t) => cell(r.list.find((a) => a.dues_type_id === t.id))),
      r.list.reduce((s, a) => s + Math.min(a.paid_amount, a.amount), 0),
      r.list.reduce((s, a) => s + dueNow(a), 0),
      r.list.reduce((s, a) => s + remaining(a) - dueNow(a), 0),
    ])
    downloadCsv(`${year}년_회비_납부현황.csv`, header, rows)
  }

  const mineSorted = [...mine].sort(sorter)
  const myThisYear = mineSorted.filter((a) => a.fiscal_year === year)
  const myPast = mineSorted.filter((a) => a.fiscal_year < year)
  const myDue = mine.reduce((s, a) => s + dueNow(a), 0)
  const myOthers = [...myPast, ...myThisYear.filter((a) => !isMonthly(a.dues_type_id))]
  const myMonthlyTypes = types.filter((t) => cycleOf(t) === 'monthly' && myThisYear.some((a) => a.dues_type_id === t.id))

  return (
    <>
      <div className="toolbar">
        <YearPicker year={year} onChange={setYear} />
      </div>
      {seeAll && <MonthPicker month={month} onChange={setMonth} />}
      {error && <div className="alert alert-error">{error}</div>}

      <section className="card">
        <div className="card-head">
          <h3>내 회비</h3>
          {!loading && <span className={myDue ? 'badge badge-dues-unpaid' : 'badge badge-dues-paid'}>{big ? (myDue ? `안 낸 돈 ${formatWon(myDue)}` : '✅ 다 냈어요') : myDue ? `미납 ${formatWon(myDue)}` : '미납 없음'}</span>}
        </div>
        {loading ? <p className="muted">불러오는 중…</p> : mine.length === 0 ? (
          <p className="muted">{year}년에 부과된 회비가 없습니다.</p>
        ) : (
          <>
            {myMonthlyTypes.map((t) => {
              const list = myThisYear.filter((a) => a.dues_type_id === t.id)
              return (
                <div key={t.id} className="my-monthly">
                  <b>{year}년 {t.name}</b> <span className="muted small">매월 {formatWon(list[0]?.amount ?? 0)}</span>
                  <StampBoard cells={monthStates(list, year, monthsBeforeStart(year, starts.get(member!.id)))} label={`${year}년 ${t.name} 납부 도장판`} />
                </div>
              )
            })}
            {myOthers.length > 0 && <ul className="list">
              {myOthers.map((a) => (
                <li key={a.id} className="list-item">
                  <div>
                    <b>{assessmentTitle(a, typeName(a.dues_type_id))}</b>
                    <div className="muted small">
                      {formatWon(a.amount)}{a.paid_amount > 0 && ` 중 ${formatWon(a.paid_amount)} ${big ? '냄' : '납부'}`}
                      {a.due_date && (big ? ` · ${formatDate(a.due_date)}까지` : ` · 기한 ${formatDate(a.due_date)}`)}
                    </div>
                  </div>
                  <StatusBadge status={shownStatus(a)} />
                </li>
              ))}
            </ul>}
          </>
        )}
      </section>

      {seeAll ? (
        <>
          <section className="card">
            <h3>{year}년 {month ? `${month}월 ` : ''}납부 현황</h3>
            {yearTypes.length === 0 ? (
              <p className="muted">
                {month ? `${month}월에 부과된 월회비가 없습니다.` : `${year}년에 부과된 회비가 없습니다.`}
                {hasPermission(role, 'admin') && <> 위의 <b>회비 규칙</b>에서 금액을 정하고 회원에게 부과하세요.</>}
              </p>
            ) : (
              <div className="dues-summary">
                {yearTypes.map((t) => {
                  const list = viewList.filter((a) => a.dues_type_id === t.id)
                  const total = list.reduce((s, a) => s + (a.status === 'waived' ? 0 : a.amount), 0)
                  const paid = list.reduce((s, a) => s + Math.min(a.paid_amount, a.amount), 0)
                  const done = list.filter((a) => a.status === 'paid' || a.status === 'waived').length
                  const pct = total ? Math.round((paid / total) * 100) : 0
                  return (
                    <div key={t.id} className="dues-summary-item">
                      <div className="card-head"><b>{t.name}{month ? ` ${month}월` : ''}</b><span className="small">{done}/{list.length}건 완납</span></div>
                      <div className="bar" role="img" aria-label={`납부율 ${pct}%`}><div className="bar-fill" style={{ width: `${pct}%` }} /></div>
                      <span className="muted small">{formatWon(paid)} / {formatWon(total)} ({pct}%)</span>
                    </div>
                  )
                })}
              </div>
            )}
            <PaidGate feature="미납 안내" adminOnly>
              {viewList.some((a) => dueNow(a) > 0) && (
                <ReminderButton year={year} month={month} unpaidMembers={new Set(viewList.filter((a) => dueNow(a) > 0).map((a) => a.member_id)).size} />
              )}
              <DuesReminderMessages year={year} month={month} rows={unpaidRows} typeName={typeName} />
            </PaidGate>
          </section>

          {viewList.length > 0 && (
            <section className="card">
              <div className="toolbar">
                <input className="search" type="search" placeholder="이름 검색" value={q} onChange={(e) => setQ(e.target.value)} />
                <label className="checkbox"><input type="checkbox" checked={onlyUnpaid} onChange={(e) => setOnlyUnpaid(e.target.checked)} /><span>미납자만</span></label>
                <span className="toolbar-spacer" />
                <button type="button" className="btn btn-ghost btn-sm" onClick={exportStatus}>📥 엑셀</button>
              </div>
              <ul className="list">
                {byMember.map((r) => {
                  const open = openMember === r.id
                  const monthlyTypes = types.filter((t) => cycleOf(t) === 'monthly' && r.list.some((a) => a.dues_type_id === t.id))
                  return (
                    <li key={r.id} className="list-item list-item-col">
                      <button type="button" className="row-button" onClick={() => setOpenMember(open ? null : r.id)} aria-expanded={open}>
                        <span><b>{r.name}</b> {r.due > 0 && <span className="muted small">미납 {formatWon(r.due)}</span>}</span>
                        {monthlyTypes.map((t) => (
                          <MonthStrip key={t.id} list={r.list.filter((a) => a.dues_type_id === t.id)} highlight={month} label={monthlyTypes.length > 1 ? t.name : undefined} before={monthsBeforeStart(year, starts.get(r.id))} />
                        ))}
                        {month === 0 && (
                          <span className="chip-row">
                            {r.list.filter((a) => !isMonthly(a.dues_type_id)).map((a) => (
                              <StatusBadge key={a.id} status={shownStatus(a)} label={`${typeName(a.dues_type_id)} ${SHOWN_LABEL[shownStatus(a)]}`} />
                            ))}
                          </span>
                        )}
                      </button>
                      {open && <MemberDues list={r.list} memberName={r.name} typeName={typeName} onChanged={load} start={starts.get(r.id) ?? null} />}
                    </li>
                  )
                })}
              </ul>
              {byMember.length === 0 && <p className="muted">해당하는 회원이 없습니다.</p>}
              <StripLegend />
            </section>
          )}
        </>
      ) : (
        <p className="muted small">🔒 다른 회원의 납부 현황은 운영진 설정에 따라 운영진에게만 공개됩니다.</p>
      )}
    </>
  )
}

/** 미납 회원에게 앱 알림 보내기(서버가 12시간 안 재발송을 막는다) */
function ReminderButton({ year, month, unpaidMembers }: { year: number; month: number; unpaidMembers: number }) {
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)
  async function send() {
    const what = month ? `${year}년 ${month}월 월회비` : `${year}년 회비`
    if (!confirm(`${what} 미납 회원 ${unpaidMembers}명에게 앱 알림을 보낼까요?\n(같은 회원에게는 12시간 안에 다시 보내지 않습니다)`)) return
    setBusy(true)
    setMsg(null)
    const { data, error } = await supabase.rpc('send_dues_reminders', { p_year: year, p_month: month || null })
    setBusy(false)
    if (error) {
      return setMsg({ ok: false, text: /send_dues_reminders/.test(error.message)
        ? '이 기능을 쓰려면 Supabase 에 업데이트 SQL(20261220000100_monthly_dues_and_reports.sql)을 실행해야 합니다.'
        : errorMessage(error) })
    }
    const r = data as { sent: number; skipped: number }
    setMsg({ ok: true, text: `${r.sent}명에게 알림을 보냈습니다.${r.skipped ? ` (${r.skipped}명은 12시간 안에 이미 받아서 건너뜀)` : ''}` })
  }
  return (
    <div className="reminder-row">
      <AdminButton variant="secondary" className="btn-sm" onClick={send} disabled={busy}>
        🔔 {busy ? '보내는 중…' : `미납 ${unpaidMembers}명에게 알림 보내기`}
      </AdminButton>
      {msg && <span className={`small ${msg.ok ? 'text-ok' : 'text-danger'}`} role="status">{msg.text}</span>}
    </div>
  )
}

function MonthPicker({ month, onChange }: { month: number; onChange: (m: number) => void }) {
  const ref = useRef<HTMLDivElement>(null)
  // 고른 달(처음엔 이번 달)이 화면 밖에 있으면 옆으로 밀어서 보이게 한다
  useEffect(() => {
    const box = ref.current
    const el = box?.querySelector<HTMLElement>('button.active')
    if (box && el) box.scrollLeft = el.offsetLeft - box.clientWidth / 2 + el.clientWidth / 2
  }, [month])
  return (
    <div className="month-picker" role="group" aria-label="월 선택" ref={ref}>
      <button type="button" className={month === 0 ? 'active' : ''} onClick={() => onChange(0)}>1년 전체</button>
      {Array.from({ length: 12 }, (_, i) => i + 1).map((m) => (
        <button key={m} type="button" className={month === m ? 'active' : ''} onClick={() => onChange(m)}>{m}월</button>
      ))}
    </div>
  )
}

/** 월회비 1~12월 납부 상태 띠. 칸마다 월 숫자를 쓰고, 색 뜻은 아래 범례와 각 칸의 설명으로 알려준다 */
function MonthStrip({ list, highlight, label, before = 0 }: { list: Assessment[]; highlight?: number; label?: string; before?: number }) {
  const words = useDisplay().big ? EASY_LABEL : SHOWN_LABEL
  const byMonth = new Map(list.map((a) => [Number(a.period_label), a]))
  return (
    <span className="month-strip-wrap">
      {label && <span className="muted small">{label}</span>}
      <span className="month-strip">
        {Array.from({ length: 12 }, (_, i) => i + 1).map((m) => {
          const a = byMonth.get(m)
          const st = a ? shownStatus(a) : m <= before ? 'before' : 'none'
          const text = a ? `${m}월 ${words[st as ShownStatus]}${a.status === 'partial' ? ` (${formatWon(a.paid_amount)})` : ''}` : st === 'before' ? `${m}월 가입 전` : `${m}월 부과 안 됨`
          return (
            <span key={m} className={`ms-cell ms-${st} ${highlight === m ? 'ms-current' : ''}`} title={text} aria-label={text}>{m}</span>
          )
        })}
      </span>
    </span>
  )
}

function StripLegend() {
  if (useDisplay().big) {
    return (
      <p className="strip-legend small">
        <span><i className="ms-cell ms-paid" /> 냄</span>
        <span><i className="ms-cell ms-partial" /> 일부 냄</span>
        <span><i className="ms-cell ms-unpaid" /> 안 냄</span>
        <span><i className="ms-cell ms-upcoming" /> 아직(다음 달 이후)</span>
        <span><i className="ms-cell ms-waived" /> 면제</span>
        <span><i className="ms-cell ms-before" /> 가입 전</span>
      </p>
    )
  }
  return (
    <p className="strip-legend small">
      <span><i className="ms-cell ms-paid" /> 완납</span>
      <span><i className="ms-cell ms-partial" /> 일부</span>
      <span><i className="ms-cell ms-unpaid" /> 미납</span>
      <span><i className="ms-cell ms-upcoming" /> 예정</span>
      <span><i className="ms-cell ms-waived" /> 면제</span>
      <span><i className="ms-cell ms-before" /> 가입 전</span>
      <span><i className="ms-cell ms-none" /> 부과 안 됨</span>
    </p>
  )
}

function StatusBadge({ status, label }: { status: ShownStatus; label?: string }) {
  const words = useDisplay().big ? EASY_LABEL : SHOWN_LABEL
  return <span className={`badge badge-dues-${status}`}>{label ?? words[status]}</span>
}

interface PaymentRow {
  id: string
  assessment_id: string
  amount: number
  transactions: { occurred_at: string; counterparty_name: string | null; source: string } | null
}

/** 회원 한 명의 부과 건: 현금 납부 기록, 면제, 배분 취소(관리자) */
function MemberDues({ list, memberName, typeName, onChanged, start }: {
  list: Assessment[]
  memberName: string
  typeName: (id: string) => string
  onChanged: () => void
  start: string | null
}) {
  const { role } = useAuth()
  const isStaff = hasPermission(role, 'staff')
  const [payments, setPayments] = useState<PaymentRow[]>([])
  const [paying, setPaying] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const ids = list.map((a) => a.id).join(',')

  useEffect(() => {
    if (!isStaff) return
    void supabase.from('payment_allocations')
      .select('id, assessment_id, amount, transactions(occurred_at, counterparty_name, source)')
      .in('assessment_id', ids.split(',')).is('deleted_at', null)
      .then(({ data }) => setPayments((data as unknown as PaymentRow[]) ?? []))
  }, [ids, isStaff])

  async function waive(a: Assessment) {
    if (a.status === 'waived') {
      const { error } = await supabase.from('dues_assessments').update({ waived_at: null, waived_reason: null }).eq('id', a.id)
      if (error) return setError(errorMessage(error))
      return onChanged()
    }
    const reason = prompt(`${memberName} 님의 ${assessmentTitle(a, typeName(a.dues_type_id))}을(를) 면제합니다. 사유를 입력하세요.`)
    if (reason === null) return
    const { error } = await supabase.from('dues_assessments')
      .update({ waived_at: new Date().toISOString(), waived_reason: reason.trim() || '면제' }).eq('id', a.id)
    if (error) return setError(errorMessage(error))
    onChanged()
  }

  async function cancelPayment(p: PaymentRow) {
    if (!confirm(`${formatWon(p.amount)} 납부 기록을 취소할까요?\n(입금 거래는 그대로 남고, 회비 배분만 취소됩니다)`)) return
    const { error } = await supabase.from('payment_allocations').update({ deleted_at: new Date().toISOString() }).eq('id', p.id)
    if (error) return setError(errorMessage(error))
    onChanged()
  }

  return (
    <div className="detail">
      {error && <div className="alert alert-error">{error}</div>}
      <ul className="list">
        {list.map((a) => (
          <li key={a.id} className="list-item list-item-col">
            <div className="card-head">
              <span><b>{assessmentTitle(a, typeName(a.dues_type_id))}</b> {formatWon(a.amount)}</span>
              <StatusBadge status={shownStatus(a)} />
            </div>
            {a.waived_reason && <span className="muted small">면제 사유: {a.waived_reason}</span>}
            {payments.filter((p) => p.assessment_id === a.id).map((p) => (
              <div key={p.id} className="list-item small">
                <span>
                  {formatDate(p.transactions?.occurred_at)} · {p.transactions?.counterparty_name ?? '-'} · {formatWon(p.amount)}
                  {p.transactions?.source === 'manual' && ' (현금 등)'}
                </span>
                <AdminButton variant="secondary" className="btn-sm" onClick={() => cancelPayment(p)}>취소</AdminButton>
              </div>
            ))}
            <div className="btn-row">
              <AdminButton variant="secondary" className="btn-sm" onClick={() => waive(a)} disabled={a.paid_amount > 0 && a.status !== 'waived'}>
                {a.status === 'waived' ? '면제 취소' : '면제'}
              </AdminButton>
            </div>
          </li>
        ))}
      </ul>
      {paying ? (
        <ManualPaymentForm list={list} memberId={list[0].member_id} typeName={typeName}
          onCancel={() => setPaying(false)} onSaved={() => { setPaying(false); onChanged() }} />
      ) : (
        <div className="btn-row">
          <AdminButton onClick={() => setPaying(true)} disabled={list.every((a) => remaining(a) === 0)}>현금 등 납부 기록</AdminButton>
          <Link to="/finance?view=match" className="small">통장 입금은 「수입·지출 → 입금 매칭」에서 연결하세요</Link>
        </div>
      )}
      <DuesStartBox memberId={list[0].member_id} memberName={memberName} start={start} onChanged={onChanged} />
      <PaidGate feature="회비 확인 링크" adminOnly><DuesLinkShare memberId={list[0].member_id} memberName={memberName} /></PaidGate>
    </div>
  )
}

function ManualPaymentForm({ list, memberId, typeName, onCancel, onSaved }: {
  list: Assessment[]
  memberId: string
  typeName: (id: string) => string
  onCancel: () => void
  onSaved: () => void
}) {
  const open = list.filter((a) => remaining(a) > 0)
  const [picked, setPicked] = useState<Record<string, string>>(
    // 가장 오래된 미납 건만 미리 채운다(필요한 달은 직접 금액 입력)
    Object.fromEntries(open.map((a, i) => [a.id, i === 0 ? remaining(a).toLocaleString('ko-KR') : ''])),
  )
  const [date, setDate] = useState(todayKst())
  const [memo, setMemo] = useState('현금 납부')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const total = Object.values(picked).reduce((s, v) => s + (parseWon(v) ?? 0), 0)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (total <= 0) return setError('금액을 입력하세요.')
    setBusy(true)
    setError(null)
    const { error } = await supabase.rpc('record_manual_payment', {
      p_member_id: memberId,
      p_amount: total,
      p_occurred_at: `${date}T12:00:00+09:00`,
      p_description: memo,
      p_allocations: Object.entries(picked)
        .map(([id, v]) => ({ assessment_id: id, amount: parseWon(v) ?? 0 }))
        .filter((x) => x.amount > 0),
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved()
  }

  return (
    <form className="inline-form" onSubmit={onSubmit}>
      <b>통장 밖 납부 기록</b>
      <p className="muted small">현금으로 받은 회비 등. 수입 거래가 함께 기록됩니다.</p>
      {error && <div className="alert alert-error">{error}</div>}
      {open.map((a) => (
        <label key={a.id} className="field"><span>{assessmentTitle(a, typeName(a.dues_type_id))} (남은 금액 {formatWon(remaining(a))})</span>
          <input inputMode="numeric" value={picked[a.id] ?? ''}
            onChange={(e) => { const n = parseWon(e.target.value); setPicked({ ...picked, [a.id]: n === null ? '' : n.toLocaleString('ko-KR') }) }} />
        </label>
      ))}
      <div className="field-row">
        <label className="field"><span>받은 날짜</span><input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
        <label className="field"><span>메모</span><input value={memo} onChange={(e) => setMemo(e.target.value)} /></label>
      </div>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : `${formatWon(total)} 기록`}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
