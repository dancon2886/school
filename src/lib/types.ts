export type AppRole = 'super_admin' | 'admin' | 'auditor' | 'member'
export type MemberStatus = 'pending' | 'approved' | 'rejected' | 'withdrawn'

/** members 테이블 행(본인 또는 관리자·감사가 조회할 때) */
export interface Member {
  id: string
  user_id: string | null
  name: string
  email: string | null
  phone: string | null
  cohort: string | null
  class_name: string | null
  address: string | null
  company: string | null
  job_title: string | null
  bank_name: string | null
  bank_account: string | null
  status: MemberStatus
  privacy_consent_at: string | null
  approved_at: string | null
  rejected_at: string | null
  rejected_reason: string | null
  withdrawn_at: string | null
  created_at: string
  /** 회비 시작 달(YYYY-MM-01). 없으면 처음부터 회원 (업데이트 SQL 20261224 전에는 없음) */
  dues_start_month?: string | null
  /** 생일(년은 선택). 업데이트 SQL 20261229 전에는 없음 */
  birth_year?: number | null
  birth_month?: number | null
  birth_day?: number | null
  birth_lunar?: boolean
  /** 이번 달 생일로 회원들에게 알리기(업데이트 SQL 20270102 전에는 없음) */
  birthday_public?: boolean
  /** 가입할 때 쓴 초대 링크(업데이트 SQL 20270105 이후) */
  joined_invite_id?: string | null
}

/** get_member_directory() 결과: 연락처는 본인·관리자·감사에게만 값이 있음 */
export interface DirectoryEntry {
  id: string
  name: string
  cohort: string | null
  class_name: string | null
  company: string | null
  job_title: string | null
  phone: string | null
  email: string | null
  role: AppRole
  is_me: boolean
}

export interface NotificationRow {
  id: string
  title: string
  body: string | null
  link: string | null
  read_at: string | null
  created_at: string
}
