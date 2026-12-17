export interface DuesType {
  id: string
  code: string
  name: string
  description: string | null
  is_recurring: boolean
  sort_order: number
  is_active: boolean
  /** 업데이트 SQL 적용 전에는 없을 수 있음 */
  billing_cycle?: BillingCycle
}

export type BillingCycle = 'yearly' | 'monthly' | 'once'
export const CYCLE_LABEL: Record<BillingCycle, string> = {
  monthly: '매달 걷는 회비',
  yearly: '매년 걷는 회비',
  once: '필요할 때 걷는 회비',
}
export function cycleOf(t: Pick<DuesType, 'billing_cycle' | 'is_recurring'> | undefined): BillingCycle {
  return t?.billing_cycle ?? (t?.is_recurring ? 'yearly' : 'once')
}

/** '03' → '3월', 그 외 라벨은 그대로 */
export function periodText(label: string | null | undefined): string {
  if (!label) return ''
  return /^\d{2}$/.test(label) ? `${Number(label)}월` : label
}

/** 2027년 3월 월회비 / 2027년 경조회비 */
export function assessmentTitle(a: Pick<Assessment, 'fiscal_year' | 'period_label'>, typeName: string): string {
  const p = periodText(a.period_label)
  return `${a.fiscal_year}년 ${p ? `${p} ` : ''}${typeName}`
}

/** 부과 건 정렬: 연도 → 월 → 회비 종류 */
export function byPeriod(order: (typeId: string) => number) {
  return (a: Assessment, b: Assessment) =>
    a.fiscal_year - b.fiscal_year || a.period_label.localeCompare(b.period_label) || order(a.dues_type_id) - order(b.dues_type_id)
}

export interface DuesPolicy {
  id: string
  dues_type_id: string
  fiscal_year: number
  amount: number
  due_date: string | null
  note: string | null
  change_reason: string | null
  version: number
  due_day?: number | null
  superseded_at: string | null
  created_at: string
}

export type AssessmentStatus = 'unpaid' | 'partial' | 'paid' | 'waived'

export interface Assessment {
  id: string
  member_id: string
  dues_type_id: string
  fiscal_year: number
  period_label: string
  amount: number
  paid_amount: number
  status: AssessmentStatus
  due_date: string | null
  waived_reason: string | null
  note: string | null
}

export const STATUS_LABEL: Record<AssessmentStatus, string> = {
  unpaid: '미납',
  partial: '일부 납부',
  paid: '완납',
  waived: '면제',
}

export const TXN_CATEGORIES = ['회비', '행사비', '경조사비', '운영비', '이자', '기타'] as const

/** 한국 시간 기준 올해 */
export function currentYear(): number {
  return Number(new Date().toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(0, 4))
}

/** 한국 시간 기준 이번 달(1~12) */
export function currentMonth(): number {
  return Number(new Date().toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(5, 7))
}

/** 한국 시간 기준 오늘(YYYY-MM-DD) */
export function todayKst(): string {
  return new Date().toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' })
}

export function remaining(a: Pick<Assessment, 'amount' | 'paid_amount' | 'status'>): number {
  return a.status === 'waived' ? 0 : Math.max(0, a.amount - a.paid_amount)
}

/** "50,000" → 50000 */
export function parseWon(s: string): number | null {
  const t = s.replace(/[^0-9]/g, '')
  return t === '' ? null : Number(t)
}

/** [1,2,3,5,7,8] → "1~3월, 5월, 7~8월" */
export function monthRanges(labels: Iterable<string | number>): string {
  const ms = [...new Set([...labels].map(Number))].filter((n) => n >= 1 && n <= 12).sort((a, b) => a - b)
  const parts: string[] = []
  for (let i = 0; i < ms.length; ) {
    let j = i
    while (j + 1 < ms.length && ms[j + 1] === ms[j] + 1) j++
    parts.push(j > i ? `${ms[i]}~${ms[j]}월` : `${ms[i]}월`)
    i = j + 1
  }
  return parts.join(', ')
}
