/**
 * 소개 링크에 붙은 쿠폰(?coupon=FREE-…)을 기억해 두었다가, 모임을 만들 때 자동으로 등록한다.
 * 이메일 인증 등으로 창이 바뀌어도 남도록 localStorage 에 둔다.
 */
const KEY = 'pendingCoupon'
const RESULT = 'couponResult'

export function savePendingCoupon(params: URLSearchParams): string | null {
  const raw = params.get('coupon')
  if (raw) {
    const code = raw.trim().toUpperCase().replace(/[^A-Z0-9-]/g, '').slice(0, 40)
    if (code.length >= 4) localStorage.setItem(KEY, code)
  }
  return getPendingCoupon()
}

export function getPendingCoupon(): string | null {
  return localStorage.getItem(KEY)
}

export function clearPendingCoupon() {
  localStorage.removeItem(KEY)
}

export function couponKindText(code: string): string {
  if (code.startsWith('FREE')) return '무료 이용 쿠폰'
  if (code.startsWith('SALE') || code.startsWith('EARLY')) return '할인 쿠폰'
  return '쿠폰'
}

/** 모임을 만든 뒤 쿠폰 등록 결과를 첫 화면에 한 번 보여 준다 */
export function setCouponResult(text: string) {
  sessionStorage.setItem(RESULT, text)
}

export function takeCouponResult(): string | null {
  const t = sessionStorage.getItem(RESULT)
  sessionStorage.removeItem(RESULT)
  return t
}
