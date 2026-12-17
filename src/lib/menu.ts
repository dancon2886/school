import type { MenuKey } from './menuSettings'

export interface MenuItem {
  path: string
  /** 공개 범위 설정 대상 메뉴 */
  key?: MenuKey
  label: string
  icon: string
  /** 아직 구현하지 않은 메뉴: '준비 중' 화면 */
  comingSoon?: {
    description: string
    phase: string
    /** 미리 보여줄 관리자 전용 버튼 */
    actions?: { label: string; requires: 'admin' | 'super_admin' | 'auditor' }[]
  }
}

export const MENU: MenuItem[] = [
  { path: '/', label: '대시보드', icon: '🏠' },
  { path: '/members', key: 'members', label: '회원', icon: '👥' },
  { path: '/dues', key: 'dues', label: '회비', icon: '💳' },
  { path: '/finance', key: 'finance', label: '수입·지출', icon: '📒' },
  { path: '/events', key: 'events', label: '모임·행사', icon: '📅' },
  { path: '/notices', key: 'notices', label: '공지', icon: '📢' },
  { path: '/suggestions', key: 'suggestions', label: '건의', icon: '💬' },
  { path: '/polls', key: 'polls', label: '투표', icon: '🗳️' },
  { path: '/condolences', key: 'condolences', label: '경조사', icon: '🎗️' },
  { path: '/albums', key: 'albums', label: '사진첩', icon: '🖼️' },
  {
    path: '/reports', key: 'reports', label: '통계·결산', icon: '📊',
    comingSoon: {
      description: '회비 납부율, 수입·지출 요약, 결산 요청과 감사 승인(확정 후 잠금)을 제공합니다.',
      phase: '2~3단계',
      actions: [{ label: '결산 요청', requires: 'admin' }, { label: '결산 승인', requires: 'auditor' }],
    },
  },
  { path: '/admin', label: '관리자 설정', icon: '⚙️' },
]

/** 모바일 하단 탭에 바로 보이는 메뉴(나머지는 '전체 메뉴') */
export const BOTTOM_TABS = ['/', '/notices', '/events', '/dues']
