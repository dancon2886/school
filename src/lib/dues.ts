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
  /** 매월 1일 자동 부과(업데이트 SQL 20270110 전에는 없음) */
  auto_monthly?: boolean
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

/** 월회비 부과 건이면 그 달(1~12), 아니면 null */
export function periodMonth(a: Pick<Assessment, 'period_label'>): number | null {
  return /^[0-9]{2}$/.test(a.period_label ?? '') ? Number(a.period_label) : null
}

/**
 * 지금 낼 때가 된 부과 건인가. 월회비는 이번 달까지(미리 부과해 둔 다음 달 이후는 '예정'),
 * 그 밖의 회비는 부과되면 바로 낼 대상.
 */
export function isDueNow(a: Pick<Assessment, 'fiscal_year' | 'period_label'>): boolean {
  const m = periodMonth(a)
  if (m === null) return true
  return a.fiscal_year * 100 + m <= currentYear() * 100 + currentMonth()
}

/** 지금까지 내야 했는데 아직 안 낸 금액 */
export function dueNow(a: Pick<Assessment, 'amount' | 'paid_amount' | 'status' | 'fiscal_year' | 'period_label'>): number {
  return isDueNow(a) ? remaining(a) : 0
}

/** 화면 표시용 상태: 아직 때가 안 된 미납 월회비는 '예정' */
export type ShownStatus = AssessmentStatus | 'upcoming'
export const SHOWN_LABEL: Record<ShownStatus, string> = { ...STATUS_LABEL, upcoming: '예정' }
/** 큰 글씨(어르신 모드)에서 쓰는 쉬운 말 */
export const EASY_LABEL: Record<ShownStatus, string> = { paid: '냄', partial: '일부 냄', unpaid: '안 냄', waived: '면제', upcoming: '아직' }
export function shownStatus(a: Pick<Assessment, 'status' | 'fiscal_year' | 'period_label'>): ShownStatus {
  return a.status === 'unpaid' && !isDueNow(a) ? 'upcoming' : a.status
}

/** 회비 시작 달(가입한 달) 이전 달 수: 그 해 1~N월은 "가입 전". 시작 달이 없으면 0 */
export function monthsBeforeStart(year: number, start: string | null | undefined): number {
  if (!start) return 0
  const [sy, sm] = start.split('-').map(Number)
  if (sy > year) return 12
  if (sy === year) return sm - 1
  return 0
}

/** 'YYYY-MM-01' → '2027년 3월' */
export function monthText(start: string | null | undefined): string {
  if (!start) return '처음부터'
  const [y, m] = start.split('-').map(Number)
  return `${y}년 ${m}월`
}
