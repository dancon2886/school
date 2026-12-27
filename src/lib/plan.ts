import { useCallback, useEffect, useState } from 'react'
import { supabase } from './supabase'
import { useOrg } from './org'

export type PlanKey = 'free' | 'basic' | 'plus'

/** org_plan() 결과 */
export interface OrgPlan {
  plan: PlanKey
  stored_plan: PlanKey
  plan_until: string | null
  plan_note: 'trial' | 'coupon' | 'paid' | 'operator' | null
  paid: boolean
  members: number
  max_members: number
  photo_bytes: number
  max_photo_bytes: number
  discount_percent: number | null
  discount_until: string | null
  /** 20270115(베타) 뒤에만 */
  discount_code?: 'BETA' | null
  beta?: boolean
  beta_until?: string | null
  after_beta_plan?: PlanKey
}

/** beta_info(): 로그인 전에도 볼 수 있는 베타 안내 */
export interface BetaInfo {
  active: boolean
  beta_until: string | null
  last_day: string | null
  discount_percent: number
  discount_months: number
}

let betaCache: Promise<BetaInfo | null> | null = null
/** 베타 기간 안내(베타 SQL 전이거나 끝났으면 active=false 또는 null) */
export function useBeta(): BetaInfo | null {
  const [beta, setBeta] = useState<BetaInfo | null>(null)
  useEffect(() => {
    let alive = true
    betaCache ??= Promise.resolve(supabase.rpc('beta_info')).then(({ data, error }) => (error ? null : (data as BetaInfo)))
    void betaCache.then((b) => { if (alive) setBeta(b) })
    return () => { alive = false }
  }, [])
  return beta
}

/** 베타 마지막 날(beta_until 은 「이 시각이 되면 끝」이라 하루 앞) */
export function betaLastDayText(betaUntil: string): string {
  return dateText(new Date(new Date(betaUntil).getTime() - 1000).toISOString())
}

export interface PlanInfo {
  key: PlanKey
  label: string
  monthly: number
  yearly: number
  members: number
  photo: string
}

/** 서버(plan_limits)와 같은 값 */
export const PLANS: PlanInfo[] = [
  { key: 'free', label: '무료', monthly: 0, yearly: 0, members: 30, photo: '500MB' },
  { key: 'basic', label: '기본', monthly: 2900, yearly: 29000, members: 100, photo: '5GB' },
  { key: 'plus', label: '넉넉', monthly: 5900, yearly: 59000, members: 300, photo: '20GB' },
]

export const PLAN_LABEL: Record<PlanKey, string> = { free: '무료', basic: '기본', plus: '넉넉' }

/** 무료 요금제에서도 되는 것 */
export const FREE_FEATURES = ['회원 명부·공지·일정·투표·사진첩', '회비 장부(직접 입력)·수입·지출', '엑셀 백업(언제나)']
/** 유료 요금제(기본·넉넉)에서만 되는 것 — 서버가 막는 것과 같다 */
export const PAID_FEATURES = ['통장 엑셀 자동 매칭', '월회비 자동 부과', '미납 안내 알림·회비 확인 링크', '결산 보고서']

export const PLAN_CHANGED = 'plan-changed'

const cache = new Map<string, Promise<OrgPlan | null>>()

function load(orgId: string): Promise<OrgPlan | null> {
  let p = cache.get(orgId)
  if (!p) {
    p = Promise.resolve(supabase.rpc('org_plan')).then(({ data, error }) => {
      if (error || !data) {
        cache.delete(orgId)
        return null
      }
      return data as OrgPlan
    })
    cache.set(orgId, p)
  }
  return p
}

/**
 * 지금 모임의 요금제. 업데이트 SQL(20270114) 전이면 null(제한 없음으로 본다).
 * 화면 표시는 편의일 뿐이고, 실제 제한은 서버가 한다.
 */
export function usePlan() {
  const { orgId } = useOrg()
  const [plan, setPlan] = useState<OrgPlan | null>(null)
  const [loading, setLoading] = useState(true)

  const refresh = useCallback(async (force = false) => {
    if (!orgId) {
      setPlan(null)
      setLoading(false)
      return
    }
    if (force) cache.delete(orgId)
    setPlan(await load(orgId))
    setLoading(false)
  }, [orgId])

  useEffect(() => {
    void refresh()
    const onChange = () => void refresh(true)
    window.addEventListener(PLAN_CHANGED, onChange)
    return () => window.removeEventListener(PLAN_CHANGED, onChange)
  }, [refresh])

  return { plan, loading, refresh: () => refresh(true) }
}

/** 유료 기능이 막힌 상태인가(요금제를 모르면 막지 않는다) */
export function isLockedByPlan(plan: OrgPlan | null): boolean {
  return !!plan && !plan.paid
}

export function won(n: number): string {
  return n.toLocaleString('ko-KR') + '원'
}

/** 1년 결제가 매달 12번보다 얼마나 싼지: 아끼는 금액, 공짜인 달 수, 한 달로 치면 */
export function yearlySaving(p: PlanInfo): { saved: number; freeMonths: number; perMonth: number } {
  const saved = p.monthly * 12 - p.yearly
  return { saved, freeMonths: p.monthly ? Math.floor(saved / p.monthly) : 0, perMonth: Math.floor(p.yearly / 12 / 10) * 10 }
}

/** 할인 가격: 10원 아래는 버린다 */
export function discounted(price: number, percent: number | null | undefined): number {
  if (!percent) return price
  return Math.floor((price * (100 - percent)) / 100 / 10) * 10
}

export function bytesText(n: number): string {
  if (n >= 1024 ** 3) return `${(n / 1024 ** 3).toFixed(n >= 10 * 1024 ** 3 ? 0 : 1)}GB`
  if (n >= 1024 ** 2) return `${Math.round(n / 1024 ** 2)}MB`
  if (n > 0) return '1MB 미만'
  return '0MB'
}

/** 남은 날(오늘 끝나면 0) */
export function daysLeft(iso: string | null): number | null {
  if (!iso) return null
  return Math.max(0, Math.ceil((new Date(iso).getTime() - Date.now()) / 86400000))
}

export function dateText(iso: string): string {
  return new Date(iso).toLocaleDateString('ko-KR', { timeZone: 'Asia/Seoul', year: 'numeric', month: 'long', day: 'numeric' })
}
