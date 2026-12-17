import type { ButtonHTMLAttributes } from 'react'
import { useAuth } from '../lib/auth'
import { hasPermission, PERMISSION_LABEL, type Permission } from '../lib/roles'

interface Props extends ButtonHTMLAttributes<HTMLButtonElement> {
  /** 필요한 권한. 기본값: 관리자(최고관리자·일반관리자) */
  requires?: Permission
  variant?: 'primary' | 'secondary' | 'danger'
}

/**
 * 관리자 전용 버튼. 권한이 없으면 비활성화하고 '관리자 전용' 표시를 붙인다.
 * 화면에서 막는 것은 편의일 뿐이고, 실제 차단은 DB 의 RLS·함수 권한 검사가 한다.
 */
export function AdminButton({ requires = 'admin', variant = 'primary', children, disabled, className, ...rest }: Props) {
  const { role } = useAuth()
  const allowed = hasPermission(role, requires)
  return (
    <button
      type="button"
      {...rest}
      className={`btn btn-${variant} ${allowed ? '' : 'btn-locked'} ${className ?? ''}`}
      disabled={!allowed || disabled}
      title={allowed ? undefined : `${PERMISSION_LABEL[requires]} 기능입니다`}
      aria-disabled={!allowed || disabled}
    >
      {children}
      {!allowed && <span className="lock-badge">🔒 {PERMISSION_LABEL[requires]}</span>}
    </button>
  )
}
