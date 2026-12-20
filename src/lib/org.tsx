import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react'
import { supabase, APP_NAME } from './supabase'
import { useLocation } from 'react-router-dom'
import { useAuth } from './auth'
import { setLinkOrg } from './share'

export type OrgType = 'alumni' | 'club' | 'gye' | 'religion' | 'parents' | 'work' | 'other'

export interface OrgSettings {
  org_name: string
  org_type: OrgType
  /** 회원 호칭: 동문, 회원, 계원… */
  member_word: string
  /** 회원 구분 1(members.cohort). null 이면 사용 안 함 */
  group1_label: string | null
  group1_required: boolean
  /** 회원 구분 2(members.class_name). null 이면 사용 안 함 */
  group2_label: string | null
  /** 아직 고르지 않은 회원에게 큰 글씨를 기본으로(업데이트 SQL 전에는 없음) */
  big_text_default?: boolean
  /** 메인 화면 전체 미납 현황: off(끔) / masked(이름 가림) / full(이름 그대로). 업데이트 SQL 20261231 전에는 없음 */
  unpaid_board?: UnpaidBoardMode
  /** 영수증 사진 회원 공개(업데이트 SQL 20270101 전에는 없음) */
  receipts_public?: boolean
  /** 홈 화면 이번 달 생일(업데이트 SQL 20270102 전에는 없음) */
  birthday_board?: boolean
}

export type UnpaidBoardMode = 'off' | 'masked' | 'full'

export const ORG_TYPE_LABEL: Record<OrgType, string> = {
  alumni: '동창회·동문회',
  club: '동호회·취미 모임',
  gye: '계모임·친목회',
  religion: '교회·성당·절 모임',
  parents: '학부모회',
  work: '직장·동료 모임',
  other: '기타 모임',
}

/** 모임 종류를 고르면 채워 주는 기본 말(관리자가 바로 고칠 수 있음) */
export const ORG_PRESETS: Record<OrgType, Omit<OrgSettings, 'org_name' | 'org_type'> & { example: string }> = {
  alumni: { member_word: '동문', group1_label: '기수', group1_required: true, group2_label: '반', example: '○○고 30회 동창회' },
  club: { member_word: '회원', group1_label: '기수', group1_required: false, group2_label: null, example: '주말 산악회' },
  gye: { member_word: '계원', group1_label: null, group1_required: false, group2_label: null, example: '친구 계모임' },
  religion: { member_word: '회원', group1_label: '소속(구역·목장)', group1_required: false, group2_label: null, example: '○○교회 청년부' },
  parents: { member_word: '회원', group1_label: '자녀 학년', group1_required: false, group2_label: '반', example: '○○초 학부모회' },
  work: { member_word: '회원', group1_label: '부서', group1_required: false, group2_label: null, example: '○○회사 퇴직자 모임' },
  other: { member_word: '회원', group1_label: null, group1_required: false, group2_label: null, example: '우리 모임' },
}

/** 보고 있는 모임이 없을 때(로그인 전 · 아직 모임에 안 들어감): 어느 모임에도 맞는 말 */
export const DEFAULT_ORG: OrgSettings = {
  org_name: APP_NAME,
  org_type: 'other',
  member_word: '회원',
  group1_label: null,
  group1_required: false,
  group2_label: null,
}

/** 내가 들어 있는 모임(my_orgs) */
export interface MyOrg {
  org_id: string
  org_name: string
  org_type: OrgType
  status: 'pending' | 'approved' | 'rejected'
  role: string
  is_current: boolean
}

/** 모임을 바꾸면 화면 전체를 새로 불러온다(이전 모임 자료가 남지 않게) */
export async function switchOrg(orgId: string, path = '/'): Promise<string | null> {
  const { error } = await supabase.rpc('set_active_org', { p_org_id: orgId })
  if (error) return error.message
  window.location.assign(path)
  return null
}

interface OrgContextValue extends OrgSettings {
  /** 보고 있는 모임이 있음(모임 정보 한 줄이 보임) */
  installed: boolean
  /** 보고 있는 모임 id (여러 모임 업데이트 SQL 전이면 null) */
  orgId: string | null
  /** 내가 들어 있는 모임들(로그인 전이면 빈 목록) */
  orgs: MyOrg[]
  loading: boolean
  refresh: () => Promise<void>
  /** "기수 · 반" 처럼 회원 구분 값 묶어 보여주기 */
  groupText: (g1: string | null | undefined, g2: string | null | undefined) => string
  /** 회원 구분 항목 이름들(쓰는 것만), 예: ['기수', '반'] */
  groupLabels: string[]
}

const OrgContext = createContext<OrgContextValue | null>(null)

export function OrgProvider({ children }: { children: ReactNode }) {
  const { session, member } = useAuth()
  const userId = session?.user.id ?? null
  const [settings, setSettings] = useState<OrgSettings>(DEFAULT_ORG)
  const [installed, setInstalled] = useState(false)
  const [orgId, setOrgId] = useState<string | null>(null)
  const [orgs, setOrgs] = useState<MyOrg[]>([])
  const [loading, setLoading] = useState(true)
  const location = useLocation()

  const refresh = useCallback(async () => {
    const [{ data, error }, mine] = await Promise.all([
      supabase.from('org_settings').select('*').maybeSingle(),
      userId ? supabase.rpc('my_orgs') : Promise.resolve({ data: [] as MyOrg[], error: null }),
    ])
    // 업데이트 SQL(20270111) 전이면 my_orgs 가 없다: 모임 하나로 동작
    setOrgs(mine.error ? [] : ((mine.data as MyOrg[] | null) ?? []))
    setLoading(false)
    if (error || !data) {
      setInstalled(false)
      setOrgId(null)
      setLinkOrg(null)
      setSettings(DEFAULT_ORG)
      return
    }
    setInstalled(true)
    const d = data as OrgSettings & { org_id?: string }
    setOrgId(d.org_id ?? null)
    setLinkOrg(d.org_id ?? null)
    setSettings({
      org_name: d.org_name, org_type: d.org_type, member_word: d.member_word,
      group1_label: d.group1_label, group1_required: d.group1_required, group2_label: d.group2_label,
      big_text_default: d.big_text_default,
      unpaid_board: d.unpaid_board,
      receipts_public: d.receipts_public,
      birthday_board: d.birthday_board,
    })
  }, [userId])

  // 로그인·로그아웃하거나 보는 모임이 바뀌면 다시 불러온다
  useEffect(() => {
    void refresh()
  }, [refresh, member?.id])

  // 카톡 링크의 ?org= : 그 모임 회원이면 그 모임으로 바꿔서 연다
  useEffect(() => {
    const params = new URLSearchParams(window.location.search)
    const want = params.get('org')
    if (!want || !orgId || orgs.length === 0) return
    params.delete('org')
    const rest = params.toString()
    const path = window.location.pathname + (rest ? `?${rest}` : '')
    if (want !== orgId && orgs.some((o) => o.org_id === want)) {
      void switchOrg(want, path)
    } else {
      window.history.replaceState(null, '', path)
    }
  }, [orgId, orgs, location.pathname, location.search])

  useEffect(() => {
    document.title = settings.org_name
  }, [settings.org_name])

  const value = useMemo<OrgContextValue>(() => {
    const groupLabels = [settings.group1_label, settings.group2_label].filter((x): x is string => !!x)
    return {
      ...settings,
      installed,
      orgId,
      orgs,
      loading,
      refresh,
      groupLabels,
      groupText: (g1, g2) =>
        [settings.group1_label ? g1 : null, settings.group2_label ? g2 : null].filter(Boolean).join(' · '),
    }
  }, [settings, installed, orgId, orgs, loading, refresh])

  return <OrgContext.Provider value={value}>{children}</OrgContext.Provider>
}

export function useOrg(): OrgContextValue {
  const v = useContext(OrgContext)
  if (!v) throw new Error('useOrg 는 OrgProvider 안에서만 쓸 수 있습니다')
  return v
}

/** 받침에 따라 조사 고르기: josa('동문', '을', '를') → '동문을', josa('계원', '이', '가') → '계원이' */
export function josa(word: string, withFinal: string, withoutFinal: string): string {
  const last = word.charCodeAt(word.length - 1)
  const hasFinal = last >= 0xac00 && last <= 0xd7a3 ? (last - 0xac00) % 28 !== 0 : false
  return word + (hasFinal ? withFinal : withoutFinal)
}
