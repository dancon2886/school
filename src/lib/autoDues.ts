import { useEffect } from 'react'
import { supabase } from './supabase'

export const DUES_CHANGED = 'dues-changed'

/**
 * 월회비 자동 부과의 예비 장치.
 * 서버 예약 작업(매일 0시 5분)이 기본이지만, 그게 없거나 빠졌을 때를 위해
 * 앱을 열면 하루 한 번 「이번 달 회비가 빠진 회원」을 서버가 채우게 한다(관리자가 켜 둔 회비만).
 */
export function useAutoMonthlyDues(memberId: string | undefined) {
  useEffect(() => {
    if (!memberId) return
    const today = new Date().toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' })
    const key = `autoDues:${memberId}:${today}`
    if (sessionStorage.getItem(key)) return
    sessionStorage.setItem(key, '1')
    void supabase.rpc('ensure_auto_monthly_dues').then(({ data, error }) => {
      // 업데이트 SQL 전이면 함수가 없다: 조용히 넘어간다
      if (!error && typeof data === 'number' && data > 0) window.dispatchEvent(new Event(DUES_CHANGED))
    })
  }, [memberId])
}
