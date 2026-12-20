import { useOrg } from '../lib/org'
import { accountText } from '../lib/loginId'
import { useState } from 'react'
import { Navigate } from 'react-router-dom'
import { useAuth } from '../lib/auth'
import { formatDateTime } from '../lib/format'
import { NoOrgPage } from './NoOrgPage'
import { OrgSwitcher } from '../components/OrgPicker'
import { Link } from 'react-router-dom'

/** 승인 대기 / 반려 / 탈퇴 상태 안내. 이 상태에서는 RLS 때문에 다른 데이터가 전혀 조회되지 않는다. */
export function PendingPage() {
  const { member, role, refresh, signOut } = useAuth()
  const org = useOrg()
  const [checking, setChecking] = useState(false)

  if (role) return <Navigate to="/" replace />
  // 아직 어느 모임에도 없음: 새 모임 만들기 / 초대 링크 / (카카오) 가입 마무리
  if (!member) return <NoOrgPage />

  async function onRefresh() {
    setChecking(true)
    await refresh()
    setChecking(false)
  }

  let title = '승인 대기 중입니다 ⏳'
  let body = (
    <>
      <p>가입 신청이 접수되었습니다. 운영진이 {org.member_word} 여부를 확인한 뒤 승인하면 모든 메뉴를 이용할 수 있습니다.</p>
      <p className="muted">승인 전에는 개인정보 보호를 위해 어떤 정보도 볼 수 없습니다.</p>
    </>
  )
  if (!member) {
    title = '회원 정보를 찾을 수 없습니다'
    body = <p>가입 정보가 아직 만들어지지 않았거나 삭제되었습니다. 운영진에게 문의하세요.</p>
  } else if (member.status === 'rejected') {
    title = '가입 신청이 반려되었습니다'
    body = (
      <>
        <p>사유: {member.rejected_reason || '(사유 없음)'}</p>
        <p className="muted">정보를 확인한 뒤 운영진에게 문의하세요. 운영진이 다시 승인할 수 있습니다.</p>
      </>
    )
  } else if (member.status === 'withdrawn') {
    title = '탈퇴한 계정입니다'
    body = <p>이 계정은 탈퇴 처리되었습니다.</p>
  }

  return (
    <div className="auth-screen">
      <div className="card auth-card">
        <h1>{title}</h1>
        {body}
        {member && (
          <dl className="kv">
            <dt>이름</dt><dd>{member.name}</dd>
            <dt>계정</dt><dd>{accountText(member.email)}</dd>
            {org.groupLabels.length > 0 && (<><dt>{org.groupLabels.join(' / ')}</dt><dd>{org.groupText(member.cohort, member.class_name) || '-'}</dd></>)}
            <dt>신청일</dt><dd>{formatDateTime(member.created_at)}</dd>
          </dl>
        )}
        <div className="btn-row">
          <button type="button" className="btn btn-primary" onClick={onRefresh} disabled={checking}>
            {checking ? '확인 중…' : '승인 여부 다시 확인'}
          </button>
          <button type="button" className="btn btn-ghost" onClick={signOut}>로그아웃</button>
        </div>
        {org.orgs.length > 1 && <p className="small">다른 모임 보기: <OrgSwitcher /></p>}
        <p className="small muted"><Link to="/new-org">＋ 새 모임 만들기</Link> (다른 모임의 총무라면)</p>
      </div>
    </div>
  )
}
