export interface MenuItem {
  path: string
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
  { path: '/members', label: '회원', icon: '👥' },
  {
    path: '/dues', label: '회비', icon: '💳',
    comingSoon: {
      description: '연도별 회비 기준, 회원별 부과·납부 현황, 미납 안내를 관리합니다.',
      phase: '2단계',
      actions: [{ label: '회비 부과', requires: 'admin' }, { label: '회비 기준 변경', requires: 'admin' }],
    },
  },
  {
    path: '/finance', label: '수입·지출', icon: '📒',
    comingSoon: {
      description: '은행 거래내역 CSV 업로드, 중복 자동 제거, 입금자-회원 자동 매칭을 제공합니다. 일반회원에게는 입금자명이 마스킹(홍*동)되어 보입니다.',
      phase: '2단계',
      actions: [{ label: 'CSV 업로드', requires: 'admin' }, { label: '거래 등록', requires: 'admin' }],
    },
  },
  {
    path: '/events', label: '모임·행사', icon: '📅',
    comingSoon: {
      description: '모임 일정 등록, 참석 신청, 참가비 정산을 관리합니다.',
      phase: '3단계',
      actions: [{ label: '행사 등록', requires: 'admin' }],
    },
  },
  {
    path: '/notices', label: '공지', icon: '📢',
    comingSoon: {
      description: '동창회 공지사항을 등록하고 중요 공지를 상단에 고정합니다.',
      phase: '3단계',
      actions: [{ label: '공지 작성', requires: 'admin' }],
    },
  },
  {
    path: '/suggestions', label: '건의', icon: '💬',
    comingSoon: { description: '회원 누구나 건의를 남기고 운영진이 답변합니다.', phase: '3단계' },
  },
  {
    path: '/polls', label: '투표', icon: '🗳️',
    comingSoon: {
      description: '익명·기명 투표를 만들고 결과를 집계합니다.',
      phase: '3단계',
      actions: [{ label: '투표 만들기', requires: 'admin' }],
    },
  },
  {
    path: '/condolences', label: '경조사', icon: '🎗️',
    comingSoon: {
      description: '회원 경조사 소식과 경조금 지급 내역을 관리합니다.',
      phase: '3단계',
      actions: [{ label: '경조사 등록', requires: 'admin' }],
    },
  },
  {
    path: '/albums', label: '사진첩', icon: '🖼️',
    comingSoon: {
      description: '행사별 앨범과 사진을 모아 봅니다.',
      phase: '3단계',
      actions: [{ label: '사진 올리기', requires: 'admin' }],
    },
  },
  {
    path: '/reports', label: '통계·결산', icon: '📊',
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
