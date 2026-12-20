import { useMemo, useState } from 'react'
import { formatWon } from '../lib/format'
import { appUrl } from '../lib/share'
import { useOrg } from '../lib/org'
import { KakaoTextPanel } from './KakaoText'

export interface ReportTxn {
  occurred_at: string
  direction: 'income' | 'expense'
  amount: number
  balance_after: number | null
  category: string | null
  source: string
  receipt_count?: number
}

const monthOf = (iso: string) => Number(new Date(iso).toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(5, 7))
const dayText = (iso: string) => {
  const d = new Date(iso).toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' })
  return `${Number(d.slice(5, 7))}월 ${Number(d.slice(8, 10))}일`
}
const signed = (n: number) => `${n > 0 ? '+' : n < 0 ? '-' : ''}${formatWon(Math.abs(n))}`

/** 분류별 합계(큰 금액 순). 너무 많으면 5개 + 기타 */
function byCategory(list: ReportTxn[]): string[] {
  const m = new Map<string, { sum: number; n: number }>()
  for (const t of list) {
    const k = t.category?.trim() || '미분류'
    const v = m.get(k) ?? { sum: 0, n: 0 }
    v.sum += t.amount
    v.n += 1
    m.set(k, v)
  }
  const sorted = [...m.entries()].sort((a, b) => b[1].sum - a[1].sum)
  const top = sorted.slice(0, 5)
  const rest = sorted.slice(5)
  const lines = top.map(([k, v]) => `  - ${k} ${formatWon(v.sum)}${v.n > 1 ? ` (${v.n}건)` : ''}`)
  if (rest.length) lines.push(`  - 그 밖 ${rest.length}개 분류 ${formatWon(rest.reduce((s, [, v]) => s + v.sum, 0))}`)
  return lines
}

/**
 * 월 회계 보고 문구. 이름은 넣지 않고 분류별 합계만 쓴다(단톡방에 올려도 안전하게).
 * rows: 그 해 거래(어떤 순서든 상관없음)
 */
export function buildFinanceReport(org: string, year: number, month: number, rows: ReportTxn[]): string {
  const sorted = [...rows].sort((a, b) => a.occurred_at.localeCompare(b.occurred_at))
  const inMonth = sorted.filter((t) => monthOf(t.occurred_at) === month)
  const before = sorted.filter((t) => monthOf(t.occurred_at) < month)
  const inc = inMonth.filter((t) => t.direction === 'income')
  const exp = inMonth.filter((t) => t.direction === 'expense')
  const incSum = inc.reduce((s, t) => s + t.amount, 0)
  const expSum = exp.reduce((s, t) => s + t.amount, 0)

  const lastWithBalance = (list: ReportTxn[]) => [...list].reverse().find((t) => t.balance_after !== null) ?? null
  const endTxn = lastWithBalance(inMonth)
  const startTxn = lastWithBalance(before)

  const lines: string[] = [`📊 [${org}] ${year}년 ${month}월 회계 보고`, '']
  if (!inMonth.length) {
    lines.push(`${month}월에는 수입·지출 거래가 없었습니다.`)
  } else {
    lines.push(`■ 수입 ${formatWon(incSum)}${inc.length ? ` (${inc.length}건)` : ''}`)
    lines.push(...byCategory(inc))
    lines.push(`■ 지출 ${formatWon(expSum)}${exp.length ? ` (${exp.length}건)` : ''}`)
    lines.push(...byCategory(exp))
    lines.push(`■ 이번 달 남은 돈 ${signed(incSum - expSum)}`)
  }
  if (endTxn?.balance_after != null) {
    const from = startTxn?.balance_after != null ? `${formatWon(startTxn.balance_after)} → ` : ''
    lines.push(`■ 통장 잔액 ${from}${formatWon(endTxn.balance_after)} (${dayText(endTxn.occurred_at)} 기준)`)
  }
  const realExp = exp.filter((t) => t.source !== 'correction')
  if (realExp.length && realExp.every((t) => t.receipt_count !== undefined)) {
    const withReceipt = realExp.filter((t) => (t.receipt_count ?? 0) > 0).length
    lines.push('', `🧾 영수증: 지출 ${realExp.length}건 중 ${withReceipt}건 첨부${withReceipt === realExp.length ? ' (모두 첨부)' : ''}`)
  }
  lines.push('', `👉 자세한 내역·영수증: ${appUrl('/finance')}`, '궁금한 점은 언제든 말씀해 주세요. 감사합니다 🙏')
  return lines.join('\n')
}

/** 장부 화면: 「💬 월 회계 보고 문구」 */
export function FinanceReportButton({ year, rows }: { year: number; rows: ReportTxn[] }) {
  const org = useOrg()
  const months = useMemo(() => [...new Set(rows.map((r) => monthOf(r.occurred_at)))].sort((a, b) => a - b), [rows])
  const defaultMonth = () => {
    const now = new Date()
    const thisYear = Number(now.toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(0, 4))
    const thisMonth = Number(now.toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(5, 7))
    if (year !== thisYear) return months[months.length - 1] ?? 12
    // 월초(10일까지)에는 지난달 보고가 보통이다
    const day = Number(now.toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(8, 10))
    return day <= 10 && thisMonth > 1 ? thisMonth - 1 : thisMonth
  }
  const [month, setMonth] = useState<number | null>(null)
  const [text, setText] = useState<string | null>(null)

  const open = (m: number) => {
    setMonth(m)
    setText(buildFinanceReport(org.org_name, year, m, rows))
  }

  if (!rows.length) return null
  return (
    <div className="finance-report">
      <button type="button" className="btn btn-ghost btn-sm" aria-expanded={text !== null}
        onClick={() => (text === null ? open(defaultMonth()) : setText(null))}>
        💬 월 회계 보고 문구
      </button>
      {text !== null && month !== null && (
        <>
          <label className="month-pick">
            <span>보고할 달</span>
            <select value={month} onChange={(e) => open(Number(e.target.value))}>
              {Array.from({ length: 12 }, (_, i) => i + 1).map((m) => (
                <option key={m} value={m}>{year}년 {m}월{months.includes(m) ? '' : ' (거래 없음)'}</option>
              ))}
            </select>
          </label>
          <KakaoTextPanel text={text} onChange={setText} title={`${year}년 ${month}월 회계 보고`} onClose={() => setText(null)} />
        </>
      )}
    </div>
  )
}
