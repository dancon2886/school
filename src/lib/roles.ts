import type { AppRole } from './types'

export const ROLE_LABEL: Record<AppRole, string> = {
  super_admin: '최고관리자',
  admin: '일반관리자',
  auditor: '감사',
  member: '일반회원',
}

export const ROLE_DESCRIPTION: Record<AppRole, string> = {
  super_admin: '모든 기능 + 관리자 지정',
  admin: '회원·회비·회계·행사·공지 등록/수정',
  auditor: '전체 조회 + 감사 로그 열람 + 결산 승인 (수정 불가)',
  member: '조회·참여(참석 신청, 건의, 투표), 본인 연락처 수정',
}

/** 화면에서 버튼을 켜고 끄는 기준. 실제 권한 검증은 DB(RLS)가 한다. */
export type Permission = 'admin' | 'super_admin' | 'auditor' | 'staff'

export function hasPermission(role: AppRole | null, perm: Permission): boolean {
  if (!role) return false
  switch (perm) {
    case 'super_admin':
      return role === 'super_admin'
    case 'admin':
      return role === 'super_admin' || role === 'admin'
    case 'auditor':
      return role === 'auditor'
    case 'staff':
      return role !== 'member'
  }
}

export const PERMISSION_LABEL: Record<Permission, string> = {
  admin: '관리자 전용',
  super_admin: '최고관리자 전용',
  auditor: '감사 전용',
  staff: '관리자·감사 전용',
}
