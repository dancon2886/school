export interface DuesType {
  id: string
  code: string
  name: string
  description: string | null
  is_recurring: boolean
  sort_order: number
  is_active: boolean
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
