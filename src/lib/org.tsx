import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react'
import { supabase, APP_NAME } from './supabase'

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

/** 설정 표가 아직 없을 때(업데이트 SQL 전): 지금까지와 같은 동창회 말 */
export const DEFAULT_ORG: OrgSettings = {
  org_name: APP_NAME,
  org_type: 'alumni',
  member_word: '동문',
  group1_label: '기수',
  group1_required: true,
  group2_label: '반',
}

interface OrgContextValue extends OrgSettings {
  /** 설정 표가 DB 에 있음 */
  installed: boolean
  loading: boolean
  refresh: () => Promise<void>
  /** "기수 · 반" 처럼 회원 구분 값 묶어 보여주기 */
  groupText: (g1: string | null | undefined, g2: string | null | undefined) => string
  /** 회원 구분 항목 이름들(쓰는 것만), 예: ['기수', '반'] */
  groupLabels: string[]
}

const OrgContext = createContext<OrgContextValue | null>(null)

export function OrgProvider({ children }: { children: ReactNode }) {
  const [settings, setSettings] = useState<OrgSettings>(DEFAULT_ORG)
  const [installed, setInstalled] = useState(false)
  const [loading, setLoading] = useState(true)

  const refresh = useCallback(async () => {
    const { data, error } = await supabase
      .from('org_settings')
      .select('*')
      .maybeSingle()
    setLoading(false)
    if (error || !data) {
      setInstalled(false)
      return
    }
    setInstalled(true)
    const d = data as OrgSettings
    setSettings({
      org_name: d.org_name, org_type: d.org_type, member_word: d.member_word,
      group1_label: d.group1_label, group1_required: d.group1_required, group2_label: d.group2_label,
      big_text_default: d.big_text_default,
      unpaid_board: d.unpaid_board,
      receipts_public: d.receipts_public,
      birthday_board: d.birthday_board,
    })
  }, [])

  useEffect(() => {
    void refresh()
  }, [refresh])

  useEffect(() => {
    document.title = settings.org_name
  }, [settings.org_name])

  const value = useMemo<OrgContextValue>(() => {
    const groupLabels = [settings.group1_label, settings.group2_label].filter((x): x is string => !!x)
    return {
      ...settings,
      installed,
      loading,
      refresh,
      groupLabels,
      groupText: (g1, g2) =>
        [settings.group1_label ? g1 : null, settings.group2_label ? g2 : null].filter(Boolean).join(' · '),
    }
  }, [settings, installed, loading, refresh])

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
