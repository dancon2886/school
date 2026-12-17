import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react'
import { supabase } from './supabase'
import { useAuth } from './auth'
import type { AppRole } from './types'

export type MenuKey =
  | 'members' | 'dues' | 'finance' | 'events' | 'notices'
  | 'suggestions' | 'polls' | 'condolences' | 'albums' | 'reports'
export type Visibility = 'all' | 'staff' | 'admin'

/** DB 기본값과 같다(설정 테이블이 아직 없을 때 사용) */
export const DEFAULT_VISIBILITY: Record<MenuKey, Visibility> = {
  members: 'all', dues: 'staff', finance: 'all', events: 'all', notices: 'all',
  suggestions: 'staff', polls: 'all', condolences: 'all', albums: 'all', reports: 'all',
}

export interface MenuVisibilityConfig {
  key: MenuKey
  label: string
  /** 이 설정이 무엇을 정하는지 */
  description: string
  options: Visibility[]
  /** 건의처럼 작성자 본인이 항상 보는 메뉴 */
  authorAlwaysSees?: boolean
}

export const VISIBILITY_CONFIG: MenuVisibilityConfig[] = [
  { key: 'notices', label: '공지', description: '공지 목록과 내용', options: ['all', 'staff', 'admin'] },
  { key: 'events', label: '모임·행사', description: '행사 목록, 참석 신청, 응답자 명단', options: ['all', 'staff', 'admin'] },
  {
    key: 'suggestions', label: '건의', options: ['all', 'staff', 'admin'], authorAlwaysSees: true,
    description: '새로 쓰는 건의를 누가 볼 수 있는지. 작성자 본인은 항상 볼 수 있고, 이미 쓴 건의는 작성 당시 범위를 유지합니다.',
  },
  { key: 'polls', label: '투표', description: '투표 목록, 투표 참여, 결과', options: ['all', 'staff', 'admin'] },
  { key: 'condolences', label: '경조사', description: '경조사 소식과 경조금 내역', options: ['all', 'staff', 'admin'] },
  { key: 'albums', label: '사진첩', description: '앨범과 사진 파일', options: ['all', 'staff', 'admin'] },
  {
    key: 'members', label: '회원 명부', options: ['all', 'staff'],
    description: '회원 명부(이름·소속·직장). 연락처·이메일은 이 설정과 관계없이 본인과 운영진만 봅니다.',
  },
  {
    key: 'dues', label: '회비 납부 현황', options: ['all', 'staff'],
    description: '다른 회원의 회비 납부·미납 현황(미납자 명단). 본인 회비는 항상 본인에게 보입니다.',
  },
  {
    key: 'finance', label: '수입·지출', options: ['all', 'staff'],
    description: '수입·지출 내역. 일반회원에게는 입금자명이 홍*동처럼 가려지고 계좌번호는 숨겨집니다.',
  },
  { key: 'reports', label: '통계·결산', description: '통계와 결산 내역', options: ['all', 'staff'] },
]

export function visibilityLabel(v: Visibility, authorAlwaysSees = false): string {
  const suffix = authorAlwaysSees ? ' + 작성자 본인' : ''
  switch (v) {
    case 'all': return '전체 회원'
    case 'staff': return `운영진(관리자·감사)${suffix}`
    case 'admin': return `관리자만${suffix}`
  }
}

export function roleCanSee(role: AppRole | null, v: Visibility): boolean {
  if (!role) return false
  if (v === 'all') return true
  if (v === 'staff') return role !== 'member'
  return role === 'super_admin' || role === 'admin'
}

interface Ctx {
  settings: Record<MenuKey, Visibility>
  /** 설정 테이블이 아직 DB 에 없음(업데이트 SQL 미적용) */
  missing: boolean
  loaded: boolean
  canView: (key: MenuKey) => boolean
  /** 메뉴 전체가 잠겨 있어 들어가도 볼 것이 없는지(본인 데이터가 있는 건의·회비·명부는 제외) */
  isLocked: (key: MenuKey | undefined) => boolean
  reload: () => Promise<void>
}

const MenuSettingsContext = createContext<Ctx | null>(null)

export function MenuSettingsProvider({ children }: { children: ReactNode }) {
  const { role } = useAuth()
  const [settings, setSettings] = useState<Record<MenuKey, Visibility>>(DEFAULT_VISIBILITY)
  const [missing, setMissing] = useState(false)
  const [loaded, setLoaded] = useState(false)

  const reload = useCallback(async () => {
    const { data, error } = await supabase.from('menu_settings').select('menu_key, visibility')
    if (error) {
      setMissing(true)
    } else {
      setMissing(false)
      const next = { ...DEFAULT_VISIBILITY }
      for (const r of (data as { menu_key: MenuKey; visibility: Visibility }[]) ?? []) next[r.menu_key] = r.visibility
      setSettings(next)
    }
    setLoaded(true)
  }, [])

  useEffect(() => {
    void reload()
  }, [reload])

  const value = useMemo<Ctx>(() => ({
    settings, missing, loaded, reload,
    canView: (key) => roleCanSee(role, settings[key]),
    isLocked: (key) =>
      !!key && !['suggestions', 'dues', 'members'].includes(key) && !roleCanSee(role, settings[key]),
  }), [settings, missing, loaded, reload, role])

  return <MenuSettingsContext.Provider value={value}>{children}</MenuSettingsContext.Provider>
}

export function useMenuSettings(): Ctx {
  const ctx = useContext(MenuSettingsContext)
  if (!ctx) throw new Error('MenuSettingsProvider 안에서만 사용할 수 있습니다.')
  return ctx
}
