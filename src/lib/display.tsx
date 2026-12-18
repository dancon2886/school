import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react'
import { useOrg } from './org'

/**
 * 큰 글씨(어르신 모드). 사람마다 자기 휴대폰에서 고르고, 그 휴대폰에만 저장한다.
 * 아직 고르지 않았으면 모임 설정(big_text_default)을 따른다.
 */
const KEY = 'ui.bigText'
export type TextPref = 'big' | 'normal'

export function readTextPref(): TextPref | null {
  try {
    const v = localStorage.getItem(KEY)
    return v === 'big' || v === 'normal' ? v : null
  } catch {
    return null
  }
}

/** React 가 뜨기 전에 먼저 적용(화면이 작게 떴다 커지는 깜빡임 방지) */
export function applyStoredTextPref() {
  if (readTextPref() === 'big') document.documentElement.classList.add('big-text')
}

interface DisplayValue {
  /** 지금 큰 글씨인지 */
  big: boolean
  /** 본인이 직접 고른 적 있는지 */
  chosen: boolean
  setBig: (big: boolean) => void
}

const DisplayContext = createContext<DisplayValue | null>(null)

export function DisplayProvider({ children }: { children: ReactNode }) {
  const org = useOrg()
  const [pref, setPref] = useState<TextPref | null>(readTextPref)
  const big = pref ? pref === 'big' : !!org.big_text_default

  useEffect(() => {
    document.documentElement.classList.toggle('big-text', big)
  }, [big])

  const setBig = useCallback((b: boolean) => {
    const p: TextPref = b ? 'big' : 'normal'
    try {
      localStorage.setItem(KEY, p)
    } catch {
      // 저장 못 해도 이번에는 적용
    }
    setPref(p)
  }, [])

  const value = useMemo(() => ({ big, chosen: pref !== null, setBig }), [big, pref, setBig])
  return <DisplayContext.Provider value={value}>{children}</DisplayContext.Provider>
}

export function useDisplay(): DisplayValue {
  const v = useContext(DisplayContext)
  if (!v) throw new Error('useDisplay 는 DisplayProvider 안에서만 쓸 수 있습니다')
  return v
}

/** 큰 글씨일 때 쓰는 쉬운 말 */
export const EASY_MENU_LABEL: Record<string, string> = {
  '/': '처음 화면',
  '/suggestions': '건의·문의',
}
