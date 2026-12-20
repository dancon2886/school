import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate, formatDateTime, formatWon } from '../lib/format'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import { currentMonth, currentYear } from '../lib/dues'
import { AdminButton } from '../components/AdminButton'
import { YearPicker } from '../components/YearPicker'
import { downloadCsv } from '../lib/csv'
import { useOrg } from '../lib/org'
import { YearSettlement } from '../components/YearSettlement'

interface Summary {
  year: number
  income: number
  expense: number
  balance: number | null
  months: { month: number; income: number; expense: number }[]
  categories: { direction: 'income' | 'expense'; category: string; amount: number; count: number }[]
  dues: {
    dues_type_id: string
    name: string
    billing_cycle: 'monthly' | 'yearly' | 'once'
    sort_order: number
    period_label: string
    assessed: number
    paid: number
    waived: number
    amount_total: number
    paid_total: number
  }[]
}

/** 만 원 단위 축 눈금 */
function compact(n: number): string {
  if (n >= 100_000_000) return `${+(n / 100_000_000).toFixed(1)}억`
  if (n >= 10_000) return `${+(n / 10_000).toFixed(n >= 1_000_000 ? 0 : 1)}만`
  return n.toLocaleString('ko-KR')
}
function niceMax(v: number): number {
  if (v <= 0) return 10_000
  const p = 10 ** Math.floor(Math.log10(v))
  const steps = [1, 2, 2.5, 5, 10]
  return (steps.find((s) => s * p >= v) ?? 10) * p
}

export function ReportsPage() {
  const org = useOrg()
  const [year, setYear] = useState(currentYear())
  const [sum, setSum] = useState<Summary | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  const load = useCallback(async () => {
    setLoading(true)
    setError(null)
    const { data, error } = await supabase.rpc('get_finance_summary', { p_year: year })
    setLoading(false)
    if (error) {
      setSum(null)
      return setError(/get_finance_summary/.test(error.message)
        ? '통계 기능을 쓰려면 Supabase 에 업데이트 SQL(20261220000100_monthly_dues_and_reports.sql)을 실행해야 합니다.'
        : errorMessage(error))
    }
    setSum(data as Summary)
  }, [year])

  useEffect(() => {
    void load()
  }, [load])

  return (
    <div className="page">
      <div className="toolbar">
        <YearPicker year={year} onChange={setYear} />
        <span className="toolbar-spacer" />
        {sum && <ExportButtons year={year} sum={sum} />}
      </div>
      <h2 className="print-only">{year}년 {org.org_name} 수입·지출 보고</h2>
      <YearSettlement year={year} />
      {error && <div className="alert alert-error">{error}</div>}
      {loading && !sum ? <p className="muted">불러오는 중…</p> : sum && (
        <>
          <div className="stat-grid stat-grid-3">
            <div className="card stat"><span className="stat-label">{year}년 수입</span><span className="stat-value money">{formatWon(sum.income)}</span></div>
            <div className="card stat"><span className="stat-label">{year}년 지출</span><span className="stat-value money">{formatWon(sum.expense)}</span></div>
            <div className="card stat">
              <span className="stat-label">수입 − 지출</span>
              <span className="stat-value money">{sum.income - sum.expense >= 0 ? '+' : '−'}{formatWon(Math.abs(sum.income - sum.expense))}</span>
            </div>
            <div className="card stat"><span className="stat-label">{year === currentYear() ? '현재' : `${year}년 말`} 통장 잔액</span><span className="stat-value money">{sum.balance === null ? '-' : formatWon(sum.balance)}</span></div>
          </div>
          <MonthlyChart key={sum.year} sum={sum} />
          <CategoryBreakdown sum={sum} />
          <DuesRates sum={sum} />
        </>
      )}
      <FiscalPeriods year={year} onChanged={load} />
    </div>
  )
}

// ---------------------------------------------------------------------
// 인쇄(PDF 저장) · 엑셀(CSV) 내려받기 — 총회 자료용
// ---------------------------------------------------------------------
function ExportButtons({ year, sum }: { year: number; sum: Summary }) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function exportTransactions() {
    setBusy(true)
    setError(null)
    const { data, error } = await supabase.rpc('get_transactions_public', { p_from: `${year}-01-01`, p_to: `${year}-12-31` })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    const rows = ((data ?? []) as { occurred_at: string; direction: string; amount: number; counterparty_name: string | null; category: string | null; description: string | null; balance_after: number | null }[])
      .sort((a, b) => a.occurred_at.localeCompare(b.occurred_at))
      .map((t) => [formatDateTime(t.occurred_at), t.direction === 'income' ? '수입' : '지출', t.direction === 'income' ? t.amount : '', t.direction === 'expense' ? t.amount : '', t.counterparty_name, t.category, t.description, t.balance_after])
    downloadCsv(`${year}년_거래내역.csv`, ['일시', '구분', '수입', '지출', '거래처·입금자', '분류', '메모', '거래후잔액'], rows)
  }

  function exportSummary() {
    const rows: (string | number)[][] = [
      ['합계', '수입', sum.income], ['합계', '지출', sum.expense], ['합계', '수입-지출', sum.income - sum.expense],
      ...(sum.balance === null ? [] : [['합계', '통장 잔액', sum.balance]]),
      ...sum.months.flatMap((m) => [[`${m.month}월`, '수입', m.income], [`${m.month}월`, '지출', m.expense]]),
      ...sum.categories.map((c) => [`분류(${c.direction === 'income' ? '수입' : '지출'})`, c.category, c.amount]),
      ...sum.dues.map((d) => [`회비 ${d.name}${d.billing_cycle === 'monthly' && d.period_label ? ` ${Number(d.period_label)}월` : ''}`, `완납 ${d.paid}/${d.assessed}명`, `${d.paid_total}/${d.amount_total}`]),
    ]
    downloadCsv(`${year}년_결산요약.csv`, ['항목', '구분', '금액'], rows)
  }

  return (
    <span className="export-buttons no-print">
      <button type="button" className="btn btn-ghost btn-sm" onClick={() => window.print()}>🖨️ 인쇄·PDF</button>
      <button type="button" className="btn btn-ghost btn-sm" onClick={exportSummary}>📥 요약 엑셀</button>
      <button type="button" className="btn btn-ghost btn-sm" onClick={exportTransactions} disabled={busy}>📥 {busy ? '준비 중…' : '거래내역 엑셀'}</button>
      {error && <span className="small text-danger">{error}</span>}
    </span>
  )
}

// ---------------------------------------------------------------------
// 월별 수입·지출 (두 계열 묶음 막대 + 범례 + 눌러서 값 보기 + 표 보기)
// ---------------------------------------------------------------------
function MonthlyChart({ sum }: { sum: Summary }) {
  const lastWithData = [...sum.months].reverse().find((m) => m.income || m.expense)?.month
  const [sel, setSel] = useState<number>(lastWithData ?? (sum.year === currentYear() ? currentMonth() : 12))
  const max = niceMax(Math.max(...sum.months.map((m) => Math.max(m.income, m.expense))))
  const ticks = [max, max / 2, 0]
  const s = sum.months.find((m) => m.month === sel)

  return (
    <section className="card viz">
      <div className="card-head">
        <h3>월별 수입·지출</h3>
        <span className="legend small">
          <span><i className="swatch s-income" />수입</span>
          <span><i className="swatch s-expense" />지출</span>
        </span>
      </div>
      <div className="col-chart">
        <div className="col-axis">{ticks.map((t) => <span key={t}>{compact(t)}</span>)}</div>
        <div className="col-plot">
          {ticks.map((t) => <div key={t} className="gridline" style={{ bottom: `${(t / max) * 100}%` }} />)}
          {sum.months.map((m) => (
            <button
              key={m.month}
              type="button"
              className={`col-group ${sel === m.month ? 'selected' : ''}`}
              onClick={() => setSel(m.month)}
              aria-label={`${m.month}월 수입 ${formatWon(m.income)}, 지출 ${formatWon(m.expense)}`}
              title={`${m.month}월 · 수입 ${formatWon(m.income)} · 지출 ${formatWon(m.expense)}`}
            >
              <span className="col s-income" style={{ height: `${(m.income / max) * 100}%` }} />
              <span className="col s-expense" style={{ height: `${(m.expense / max) * 100}%` }} />
            </button>
          ))}
        </div>
        <div />
        <div className="col-labels">{sum.months.map((m) => <span key={m.month} className={sel === m.month ? 'selected' : ''}>{m.month}</span>)}</div>
      </div>
      {s && (
        <p className="viz-readout small">
          <b>{s.month}월</b> · 수입 {formatWon(s.income)} · 지출 {formatWon(s.expense)} · 차액 {s.income - s.expense >= 0 ? '+' : '−'}{formatWon(Math.abs(s.income - s.expense))}
        </p>
      )}
      <details>
        <summary className="small">표로 보기</summary>
        <table className="table small">
          <thead><tr><th>월</th><th>수입</th><th>지출</th><th>차액</th></tr></thead>
          <tbody>
            {sum.months.map((m) => (
              <tr key={m.month}><td>{m.month}월</td><td>{formatWon(m.income)}</td><td>{formatWon(m.expense)}</td><td>{formatWon(m.income - m.expense)}</td></tr>
            ))}
          </tbody>
        </table>
      </details>
    </section>
  )
}

// ---------------------------------------------------------------------
// 분류별 합계 (가로 막대, 끝에 금액 하나)
// ---------------------------------------------------------------------
function CategoryBreakdown({ sum }: { sum: Summary }) {
  const groups: { dir: 'income' | 'expense'; title: string; total: number }[] = [
    { dir: 'income', title: '수입 분류별', total: sum.income },
    { dir: 'expense', title: '지출 분류별', total: sum.expense },
  ]
  return (
    <div className="two-col">
      {groups.map((g) => {
        const rows = sum.categories.filter((c) => c.direction === g.dir).sort((a, b) => b.amount - a.amount)
        const max = Math.max(1, ...rows.map((r) => r.amount))
        return (
          <section key={g.dir} className="card viz">
            <h3>{g.title}</h3>
            {rows.length === 0 ? <p className="muted">거래가 없습니다.</p> : (
              <ul className="hbar-list">
                {rows.map((r) => (
                  <li key={r.category} title={`${r.category} ${formatWon(r.amount)} · ${r.count}건 · ${g.total ? Math.round((r.amount / g.total) * 100) : 0}%`}>
                    <span className="hbar-label">{r.category}</span>
                    <span className="hbar-track">
                      <span className={`hbar s-${g.dir}`} style={{ width: `${(r.amount / max) * 100}%` }} />
                    </span>
                    <span className="hbar-value">{formatWon(r.amount)}</span>
                  </li>
                ))}
              </ul>
            )}
          </section>
        )
      })}
    </div>
  )
}

// ---------------------------------------------------------------------
// 회비 납부율
// ---------------------------------------------------------------------
function DuesRates({ sum }: { sum: Summary }) {
  const types = useMemo(() => {
    const m = new Map<string, Summary['dues']>()
    for (const d of sum.dues) {
      if (!m.has(d.dues_type_id)) m.set(d.dues_type_id, [])
      m.get(d.dues_type_id)!.push(d)
    }
    return [...m.values()]
  }, [sum.dues])

  if (types.length === 0) {
    return <section className="card"><h3>회비 납부율</h3><p className="muted">{sum.year}년에 부과된 회비가 없습니다.</p></section>
  }
  const rate = (rows: Summary['dues']) => {
    const total = rows.reduce((s, r) => s + r.amount_total, 0)
    const paid = rows.reduce((s, r) => s + r.paid_total, 0)
    return { total, paid, pct: total ? Math.round((paid / total) * 100) : 0 }
  }
  return (
    <section className="card viz">
      <h3>회비 납부율</h3>
      <div className="dues-summary">
        {types.map((rows) => {
          const t = rows[0]
          const r = rate(rows)
          return (
            <div key={t.dues_type_id} className="dues-summary-item">
              <div className="card-head"><b>{t.name}</b><span className="small">{r.pct}%</span></div>
              <div className="bar" role="img" aria-label={`${t.name} 납부율 ${r.pct}%`}><div className="bar-fill" style={{ width: `${r.pct}%` }} /></div>
              <span className="muted small">{formatWon(r.paid)} / {formatWon(r.total)}</span>
              {t.billing_cycle === 'monthly' && (
                <div className="rate-cols" role="img" aria-label={`${t.name} 월별 납부율`}>
                  {Array.from({ length: 12 }, (_, i) => i + 1).map((m) => {
                    const row = rows.find((x) => Number(x.period_label) === m)
                    const p = row ? rate([row]).pct : null
                    return (
                      <span key={m} className="rate-col" title={row ? `${m}월 ${p}% (${row.paid}/${row.assessed}명 완납)` : `${m}월 부과 안 됨`}>
                        <span className="rate-track">{p !== null && <span className="rate-fill" style={{ height: `${p}%` }} />}</span>
                        <span className="rate-label">{m}</span>
                      </span>
                    )
                  })}
                </div>
              )}
            </div>
          )
        })}
      </div>
    </section>
  )
}

// ---------------------------------------------------------------------
// 결산: 관리자 요청 → 감사 승인(확정). 요청 시점부터 그 기간 거래가 잠긴다
// ---------------------------------------------------------------------
interface Period {
  id: string
  name: string
  start_date: string
  end_date: string
  status: 'open' | 'pending_approval' | 'closed'
  summary: { income_total: number; expense_total: number; transaction_count: number } | null
  requested_by: string | null
  requested_at: string | null
  approved_by: string | null
  approved_at: string | null
  approval_note: string | null
}

const PERIOD_STATUS: Record<Period['status'], string> = {
  open: '마감 전',
  pending_approval: '감사 확인 대기',
  closed: '마감 확정',
}

function FiscalPeriods({ year, onChanged }: { year: number; onChanged: () => void }) {
  const { role } = useAuth()
  const names = useMemberNames()
  const isAuditor = role === 'auditor'
  const [rows, setRows] = useState<Period[]>([])
  const [error, setError] = useState<string | null>(null)
  const [creating, setCreating] = useState(false)

  const load = useCallback(async () => {
    const { data, error } = await supabase.from('fiscal_periods').select('*').order('start_date', { ascending: false })
    if (error) return setError(errorMessage(error))
    setRows((data as Period[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  async function act(fn: string, args: Record<string, unknown>, confirmText?: string) {
    if (confirmText && !confirm(confirmText)) return
    setError(null)
    const { error } = await supabase.rpc(fn, args)
    if (error) return setError(errorMessage(error))
    void load()
    onChanged()
  }

  return (
    <section className="card">
      <div className="card-head">
        <h3>🔒 장부 마감 <span className="muted small">(선택)</span></h3>
        <AdminButton variant="secondary" className="btn-sm" onClick={() => setCreating((v) => !v)}>마감할 기간 만들기</AdminButton>
      </div>
      <p className="muted small">
        총회 보고가 끝난 뒤, 그 해 장부를 <b>아무도 고칠 수 없게 잠그는</b> 기능입니다. 쓰지 않아도 됩니다.
        관리자가 <b>마감 요청</b>을 하면 그 기간 거래가 잠기고, <b>감사</b>가 확인 후 <b>승인</b>하면 마감이 확정됩니다.
        마감된 기간에서 틀린 것을 찾으면 옛 기록을 고치지 않고 올해 날짜로 정정 거래를 남깁니다.
      </p>
      {error && <div className="alert alert-error">{error}</div>}
      {creating && <PeriodForm year={year} onCancel={() => setCreating(false)} onSaved={() => { setCreating(false); void load() }} />}
      {rows.length === 0 ? <p className="muted small">아직 마감한 기간이 없습니다.</p> : (
        <ul className="list">
          {rows.map((p) => (
            <li key={p.id} className="list-item list-item-col">
              <div className="card-head">
                <span><b>{p.name}</b> <span className={`badge badge-period-${p.status}`}>{PERIOD_STATUS[p.status]}</span></span>
                <span className="muted small">{formatDate(p.start_date)} ~ {formatDate(p.end_date)}</span>
              </div>
              {p.summary && (
                <p className="small">
                  마감 요청 때 합계: 수입 {formatWon(p.summary.income_total)} · 지출 {formatWon(p.summary.expense_total)} · 거래 {p.summary.transaction_count}건
                </p>
              )}
              {p.requested_at && <span className="muted small">요청: {nameOf(names, p.requested_by)} · {formatDateTime(p.requested_at)}</span>}
              {p.approved_at && <span className="muted small">승인: {nameOf(names, p.approved_by)} · {formatDateTime(p.approved_at)}</span>}
              {p.approval_note && <span className="small">메모: {p.approval_note}</span>}
              <div className="btn-row">
                {p.status === 'open' && (
                  <AdminButton className="btn-sm" onClick={() => act('request_fiscal_close', { p_period_id: p.id },
                    `"${p.name}" 장부 마감을 요청할까요?\n요청하면 ${p.start_date} ~ ${p.end_date} 거래를 더 이상 추가·수정할 수 없습니다(감사가 반려하면 풀립니다).`)}>
                    마감 요청
                  </AdminButton>
                )}
                {p.status === 'pending_approval' && (
                  <>
                    <AdminButton requires="auditor" className="btn-sm" onClick={() => {
                      const note = prompt('승인 메모(선택)')
                      if (note === null) return
                      void act('approve_fiscal_close', { p_period_id: p.id, p_note: note }, '확정하면 되돌릴 수 없습니다. 승인할까요?')
                    }}>승인(확정)</AdminButton>
                    {(isAuditor || hasPermission(role, 'admin')) && (
                      <button type="button" className="btn btn-ghost btn-sm" onClick={() => {
                        const reason = prompt(isAuditor ? '반려 사유를 입력하세요.' : '요청 취소 사유(선택)')
                        if (reason === null) return
                        void act('cancel_fiscal_close', { p_period_id: p.id, p_reason: reason })
                      }}>{isAuditor ? '반려' : '요청 취소'}</button>
                    )}
                  </>
                )}
              </div>
            </li>
          ))}
        </ul>
      )}
    </section>
  )
}

function PeriodForm({ year, onCancel, onSaved }: { year: number; onCancel: () => void; onSaved: () => void }) {
  const [name, setName] = useState(`${year}년 장부 마감`)
  const [start, setStart] = useState(`${year}-01-01`)
  const [end, setEnd] = useState(`${year}-12-31`)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const { error } = await supabase.from('fiscal_periods').insert({ name: name.trim(), start_date: start, end_date: end })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved()
  }

  return (
    <form className="inline-form" onSubmit={onSubmit}>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>이름</span><input required value={name} onChange={(e) => setName(e.target.value)} /></label>
      <div className="field-row">
        <label className="field"><span>시작일</span><input type="date" required value={start} onChange={(e) => setStart(e.target.value)} /></label>
        <label className="field"><span>종료일</span><input type="date" required value={end} onChange={(e) => setEnd(e.target.value)} /></label>
      </div>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '만들기'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
