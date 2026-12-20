import { Link } from 'react-router-dom'
import { CreateOrgForm } from '../components/OrgPicker'
import { useAuth } from '../lib/auth'

/** 이미 다른 모임에 있는 사람이 모임을 하나 더 만들 때 */
export function NewOrgPage() {
  const { member } = useAuth()
  return (
    <div className="auth-screen">
      <div className="card auth-card">
        <div className="auth-brand">
          <h1>새 모임 만들기</h1>
          <p className="muted">지금 계정 그대로 새 모임을 하나 더 만듭니다. 원래 모임은 「내 정보 → 내 모임」에서 언제든 다시 볼 수 있어요.</p>
        </div>
        <CreateOrgForm />
        <div className="auth-links">
          <Link to={member ? '/me' : '/pending'}>← 돌아가기</Link>
        </div>
      </div>
    </div>
  )
}
