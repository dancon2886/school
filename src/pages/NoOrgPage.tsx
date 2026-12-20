import { useState } from 'react'
import { useAuth } from '../lib/auth'
import { useOrg } from '../lib/org'
import { CreateOrgForm, JoinByCode } from '../components/OrgPicker'
import { SocialSignupForm } from '../components/SocialSignupForm'

type Mode = 'choose' | 'create' | 'join' | 'apply'

/**
 * 로그인은 했는데 아직 어느 모임에도 없는 사람.
 * 새 모임 만들기(총무) / 초대 링크로 들어가기 / (모임이 하나뿐인 사이트면) 그 모임에 가입 신청
 */
export function NoOrgPage() {
  const { session, signOut } = useAuth()
  const org = useOrg()
  const meta = (session?.user.user_metadata ?? {}) as Record<string, unknown>
  const wantNew = meta.new_org === true || meta.new_org === 'true' || sessionStorage.getItem('wantNewOrg') === '1'
  const [mode, setMode] = useState<Mode>(wantNew ? 'create' : 'choose')

  if (mode === 'apply') return <SocialSignupForm />

  return (
    <div className="auth-screen">
      <div className="card auth-card">
        {mode === 'choose' && (
          <>
            <div className="auth-brand">
              <h1>어떤 모임을 쓰시나요?</h1>
              <p className="muted">로그인은 됐습니다. 들어갈 모임을 정해 주세요.</p>
            </div>
            <div className="choose-list">
              <button type="button" className="choose-item" onClick={() => setMode('join')}>
                <b>📨 초대 링크로 들어가기</b>
                <span className="muted">총무에게 카톡으로 받은 링크가 있어요</span>
              </button>
              {org.installed && (
                <button type="button" className="choose-item" onClick={() => setMode('apply')}>
                  <b>🙋 「{org.org_name}」 가입 신청</b>
                  <span className="muted">운영진이 확인한 뒤 승인합니다</span>
                </button>
              )}
              <button type="button" className="choose-item" onClick={() => setMode('create')}>
                <b>＋ 새 모임 만들기</b>
                <span className="muted">총무·회장이라면 우리 모임을 새로 만드세요</span>
              </button>
            </div>
          </>
        )}
        {mode === 'create' && (
          <>
            <div className="auth-brand">
              <h1>새 모임 만들기</h1>
              <p className="muted">모임 이름과 종류만 정하면 바로 시작합니다. 회비·공지·모임 일정을 한곳에서 관리해요.</p>
            </div>
            <CreateOrgForm />
          </>
        )}
        {mode === 'join' && (
          <>
            <div className="auth-brand">
              <h1>초대 링크로 들어가기</h1>
              <p className="muted">카톡으로 받은 초대 링크를 누르거나, 아래에 붙여 넣으세요.</p>
            </div>
            <JoinByCode />
          </>
        )}
        <div className="auth-links">
          {mode !== 'choose' && <button type="button" className="link-btn" onClick={() => setMode('choose')}>← 다른 방법</button>}
          <button type="button" className="link-btn" onClick={signOut}>로그아웃</button>
        </div>
      </div>
    </div>
  )
}
