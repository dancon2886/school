import { useState } from 'react'
import { supabase } from '../lib/supabase'
import { errorMessage, formatWon } from '../lib/format'
import { currentYear } from '../lib/dues'
import { useOrg } from '../lib/org'
import { AdminButton } from './AdminButton'

/** get_year_settlement() 결과 */
interface Settlement {
  year: number
  from: string
  to: string
  as_of: string
  in_progress: boolean
  opening_balance: number | null
  bank_balance: number | null
  income: number
  expense: number
  income_count: number
  expense_count: number
  categories: { direction: 'income' | 'expense'; category: string; amount: number; count: number }[]
  events: { title: string; starts_at: string; income: number; expense: number }[]
  top_expenses: { occurred_at: string; amount: number; category: string; description: string | null; counterparty: string | null; has_receipt: boolean }[]
  receipts: { expense_count: number; with_receipt: number }
  dues: { assessed_total: number; paid_total: number; unpaid_total: number; members: number; unpaid_members: number }
  lock: { name: string; status: 'open' | 'pending_approval' | 'closed' } | null
}

const LOCK_TEXT: Record<'open' | 'pending_approval' | 'closed', string> = {
  open: '마감 전',
  pending_approval: '감사 확인 대기 (거래 잠김)',
  closed: '마감 확정 (거래 잠김)',
}

/** '2026-03-05' → '3월 5일' */
function md(d: string): string {
  const [, m, day] = d.slice(0, 10).split('-').map(Number)
  return `${m}월 ${day}일`
}
function kstDay(iso: string): string {
  return new Date(iso).toLocaleDateString('ko-KR', { timeZone: 'Asia/Seoul', month: 'numeric', day: 'numeric' })
}
const won = (n: number) => `${n.toLocaleString('ko-KR')}원`

function closing(s: Settlement): number | null {
  return s.opening_balance === null ? null : s.opening_balance + s.income - s.expense
}

/** 카톡·문자에 붙여넣을 글 */
function settlementText(s: Settlement, orgName: string): string {
  const close = closing(s)
  const lines: string[] = [
    `[${s.year}년 ${orgName} 결산 보고]`,
    `기간: ${s.year}년 1월 1일 ~ ${s.in_progress ? `${md(s.as_of)} (진행 중)` : '12월 31일'}`,
    '',
    `전년도 이월금: ${s.opening_balance === null ? '알 수 없음' : won(s.opening_balance)}`,
    `수입: ${won(s.income)} (${s.income_count}건)`,
    ...s.categories.filter((c) => c.direction === 'income').map((c) => ` · ${c.category} ${won(c.amount)}`),
    `지출: ${won(s.expense)} (${s.expense_count}건)`,
    ...s.categories.filter((c) => c.direction === 'expense').map((c) => ` · ${c.category} ${won(c.amount)}`),
    `차기 이월금: ${close === null ? '알 수 없음' : won(close)}`,
  ]
  if (s.bank_balance !== null) {
    const diff = close === null ? null : s.bank_balance - close
    lines.push(`통장 잔액: ${won(s.bank_balance)}${diff === 0 ? ' (장부와 일치)' : diff === null ? '' : ` (장부와 ${won(Math.abs(diff))} 차이)`}`)
  }
  if (s.dues.assessed_total > 0) {
    const pct = Math.round((s.dues.paid_total / s.dues.assessed_total) * 100)
    lines.push('', `회비: ${won(s.dues.assessed_total)} 중 ${won(s.dues.paid_total)} 납부 (${pct}%)`)
    if (s.dues.unpaid_members > 0) lines.push(` · 미납 ${s.dues.unpaid_members}명, ${won(s.dues.unpaid_total)}`)
  }
  if (s.events.length > 0) {
    lines.push('', '행사별')
    for (const e of s.events) lines.push(` · ${e.title}: 수입 ${won(e.income)} / 지출 ${won(e.expense)}`)
  }
  if (s.receipts.expense_count > 0) {
    lines.push('', `지출 증빙: ${s.receipts.expense_count}건 중 영수증 ${s.receipts.with_receipt}건 첨부`)
  }
  return lines.join('\n')
}

/** 통계 화면 맨 위: 「올해 결산 정리하기」를 누르면 한 해 수입·지출을 총회 보고용으로 정리해서 보여준다 */
export function YearSettlement({ year }: { year: number }) {
  const org = useOrg()
  const [data, setData] = useState<Settlement | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [copied, setCopied] = useState(false)
  const title = year === currentYear() ? '올해 결산' : `${year}년 결산`
  const shown = data && data.year === year ? data : null

  async function make() {
    setBusy(true)
    setError(null)
    setCopied(false)
    const { data, error } = await supabase.rpc('get_year_settlement', { p_year: year })
    setBusy(false)
    if (error) {
      return setError(/get_year_settlement|schema cache|Could not find/i.test(error.message)
        ? '올해 결산은 업데이트 SQL(20261230) 실행 후 쓸 수 있습니다. 관리자 대시보드의 노란 상자를 확인하세요.'
        : errorMessage(error))
    }
    setData(data as Settlement)
  }

  function print() {
    document.body.classList.add('print-year-report')
    const done = () => { document.body.classList.remove('print-year-report'); window.removeEventListener('afterprint', done) }
    window.addEventListener('afterprint', done)
    window.print()
    setTimeout(done, 1000)
  }

  async function copy() {
    if (!shown) return
    try {
      await navigator.clipboard.writeText(settlementText(shown, org.org_name))
      setCopied(true)
    } catch {
      setError('복사하지 못했습니다. 인쇄·PDF를 이용하세요.')
    }
  }

  return (
    <section className="card year-settlement">
      <div className="card-head no-print">
        <h3>📋 {title}</h3>
        <AdminButton requires="staff" className="btn-sm" onClick={make} disabled={busy}>
          {busy ? '정리하는 중…' : shown ? '다시 정리' : `${title} 정리하기`}
        </AdminButton>
      </div>
      {!shown && !error && (
        <p className="muted small no-print">
          누르면 {year}년 수입·지출을 <b>이월금 → 수입 → 지출 → 차기 이월금</b> 순서로 정리하고, 통장 잔액과 맞는지·회비 납부율·행사별 정산·영수증 빠진 지출까지 한 번에 보여줍니다. 총회 보고 자료로 그대로 쓸 수 있습니다.
        </p>
      )}
      {error && <div className="alert alert-error">{error}</div>}
      {shown && <Report s={shown} orgName={org.org_name} />}
      {shown && (
        <div className="btn-row no-print">
          <button type="button" className="btn btn-secondary btn-sm" onClick={print}>🖨️ 인쇄·PDF</button>
          <button type="button" className="btn btn-secondary btn-sm" onClick={copy}>💬 카톡용 글 복사</button>
          {copied && <span className="ok-text small">✓ 복사됨 — 단톡방에 붙여넣기 하세요</span>}
        </div>
      )}
    </section>
  )
}

function Report({ s, orgName }: { s: Settlement; orgName: string }) {
  const close = closing(s)
  const diff = close === null || s.bank_balance === null ? null : s.bank_balance - close
  const inc = s.categories.filter((c) => c.direction === 'income')
  const exp = s.categories.filter((c) => c.direction === 'expense')
  const duesPct = s.dues.assessed_total ? Math.round((s.dues.paid_total / s.dues.assessed_total) * 100) : null
  const noReceipt = s.receipts.expense_count - s.receipts.with_receipt

  return (
    <div className="year-report">
      <h2 className="yr-title">{s.year}년 {orgName} 결산 보고</h2>
      <p className="muted small yr-period">
        {s.year}년 1월 1일 ~ {s.in_progress ? <>{md(s.as_of)} <b>(진행 중 — 연말까지 바뀔 수 있음)</b></> : '12월 31일'}
      </p>

      <table className="table yr-ledger">
        <tbody>
          <tr><th>전년도 이월금</th><td className="money">{s.opening_balance === null ? '알 수 없음' : formatWon(s.opening_balance)}</td></tr>
          <tr className="yr-in"><th>＋ 수입 <span className="muted small">{s.income_count}건</span></th><td className="money">{formatWon(s.income)}</td></tr>
          <tr className="yr-out"><th>－ 지출 <span className="muted small">{s.expense_count}건</span></th><td className="money">{formatWon(s.expense)}</td></tr>
          <tr className="yr-close"><th>＝ 차기 이월금</th><td className="money">{close === null ? '알 수 없음' : formatWon(close)}</td></tr>
          {s.bank_balance !== null && (
            <tr>
              <th>통장 잔액 <span className="muted small">{s.in_progress ? '현재' : '12월 31일'}</span></th>
              <td className="money">
                {formatWon(s.bank_balance)}
                {diff !== null && (
                  <div className={`small ${diff === 0 ? 'ok-text' : 'text-danger'}`}>
                    {diff === 0 ? '✓ 장부와 일치' : `⚠ 장부와 ${formatWon(Math.abs(diff))} 차이 — 빠진 거래가 없는지 확인하세요`}
                  </div>
                )}
              </td>
            </tr>
          )}
        </tbody>
      </table>
      {s.opening_balance === null && (
        <p className="muted small">통장 잔액이 적힌 거래가 없어 이월금을 계산하지 못했습니다. 통장 내역을 올리면 자동으로 채워집니다.</p>
      )}

      <div className="two-col">
        <CatTable title="수입 내역" rows={inc} total={s.income} />
        <CatTable title="지출 내역" rows={exp} total={s.expense} />
      </div>

      <h4>회비</h4>
      {duesPct === null ? <p className="muted small">{s.year}년에 부과된 회비가 없습니다.</p> : (
        <>
          <div className="bar" role="img" aria-label={`회비 납부율 ${duesPct}%`}><div className="bar-fill" style={{ width: `${duesPct}%` }} /></div>
          <p className="small">
            부과 {formatWon(s.dues.assessed_total)} 중 <b>{formatWon(s.dues.paid_total)}</b> 납부 (<b>{duesPct}%</b>)
            {s.dues.unpaid_members > 0
              ? <> · 미납 <b>{s.dues.unpaid_members}명</b>, {formatWon(s.dues.unpaid_total)}</>
              : ' · 미납 없음 🎉'}
          </p>
        </>
      )}

      {s.events.length > 0 && (
        <>
          <h4>행사별 정산</h4>
          <table className="table small">
            <thead><tr><th>행사</th><th>수입</th><th>지출</th><th>차액</th></tr></thead>
            <tbody>
              {s.events.map((e) => (
                <tr key={e.title + e.starts_at}>
                  <td>{e.title} <span className="muted">{kstDay(e.starts_at)}</span></td>
                  <td className="money">{formatWon(e.income)}</td>
                  <td className="money">{formatWon(e.expense)}</td>
                  <td className="money">{e.income - e.expense >= 0 ? '+' : '−'}{formatWon(Math.abs(e.income - e.expense))}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </>
      )}

      {s.top_expenses.length > 0 && (
        <>
          <h4>큰 지출 {s.top_expenses.length}건</h4>
          <table className="table small">
            <thead><tr><th>날짜</th><th>내용</th><th>금액</th></tr></thead>
            <tbody>
              {s.top_expenses.map((t, i) => (
                <tr key={i}>
                  <td className="nowrap">{kstDay(t.occurred_at)}</td>
                  <td>{[t.counterparty, t.description].filter(Boolean).join(' · ') || t.category} <span className="muted">({t.category})</span> {t.has_receipt ? '🧾' : ''}</td>
                  <td className="money">{formatWon(t.amount)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </>
      )}

      <h4>확인할 것</h4>
      <ul className="yr-checks small">
        <li>
          {s.receipts.expense_count === 0 ? '지출이 없습니다.'
            : noReceipt === 0 ? `✓ 지출 ${s.receipts.expense_count}건 모두 영수증이 있습니다.`
            : <>🧾 지출 {s.receipts.expense_count}건 중 <b>{noReceipt}건</b>은 영수증이 없습니다. (회계 → 「영수증 없는 지출만」에서 확인)</>}
        </li>
        <li>
          장부 마감: <b>{s.lock ? LOCK_TEXT[s.lock.status] : '마감 전'}</b>
          {(!s.lock || s.lock.status === 'open') && <span className="muted"> — 총회 보고가 끝나면 아래 「장부 마감」으로 잠글 수 있습니다(선택).</span>}
        </li>
      </ul>
    </div>
  )
}

function CatTable({ title, rows, total }: { title: string; rows: Settlement['categories']; total: number }) {
  return (
    <div>
      <h4>{title}</h4>
      {rows.length === 0 ? <p className="muted small">없음</p> : (
        <table className="table small">
          <tbody>
            {rows.map((r) => (
              <tr key={r.category}>
                <td>{r.category} <span className="muted">{r.count}건</span></td>
                <td className="money">{formatWon(r.amount)}</td>
              </tr>
            ))}
            <tr className="yr-sum"><td><b>합계</b></td><td className="money"><b>{formatWon(total)}</b></td></tr>
          </tbody>
        </table>
      )}
    </div>
  )
}
