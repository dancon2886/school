import { useState, type FormEvent } from 'react'
import { TextSizeButton } from '../components/TextSize'
import { LegalLinks } from './LegalPage'
import { Link, Navigate, useLocation } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useOrg } from '../lib/org'
import { useAuth } from '../lib/auth'
import { errorMessage } from '../lib/format'
import { KakaoButton, oauthErrorFromUrl } from '../components/KakaoLogin'
import { loginToEmail } from '../lib/loginId'

export function LoginPage() {
  const org = useOrg()
  const { session, loading } = useAuth()
  const location = useLocation()
  const notice = (location.state as { notice?: string } | null)?.notice
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(oauthErrorFromUrl)
  const [info, setInfo] = useState<string | null>(notice ?? null)

  if (!loading && session) {
    // 카톡 링크로 들어왔다가 로그인한 경우: 원래 보려던 화면으로 (앱 안 주소만)
    const next = sessionStorage.getItem('afterLogin')
    sessionStorage.removeItem('afterLogin')
    return <Navigate to={next && next.startsWith('/') && !next.startsWith('//') ? next : '/'} replace />
  }

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const { error } = await supabase.auth.signInWithPassword({ email: loginToEmail(email), password })
    setBusy(false)
    if (error) {
      setError(/Invalid login credentials/i.test(error.message)
        ? '아이디(이메일) 또는 비밀번호가 맞지 않습니다.'
        : errorMessage(error))
    }
  }

  async function onResetPassword() {
    if (!email.trim()) {
      setError('비밀번호를 찾을 이메일을 먼저 입력하세요. 아이디로 가입했다면 운영진에게 임시 비밀번호를 부탁하세요.')
      return
    }
    if (!email.includes('@')) {
      setInfo(null)
      setError('아이디로 가입한 분은 메일로 찾을 수 없습니다. 운영진(회장·총무)에게 「비밀번호 초기화」를 부탁하면 임시 비밀번호를 알려드립니다.')
      return
    }
    setBusy(true)
    setError(null)
    const { error } = await supabase.auth.resetPasswordForEmail(email.trim(), {
      redirectTo: `${window.location.origin}/reset-password`,
    })
    setBusy(false)
    if (error) setError(errorMessage(error))
    else setInfo('비밀번호 재설정 메일을 보냈습니다. 메일함을 확인하세요.')
  }

  return (
    <div className="auth-screen">
      <form className="card auth-card" onSubmit={onSubmit}>
        <div className="auth-brand">
          <img src="/favicon.svg" alt="" width={56} height={56} />
          <h1>{org.org_name}</h1>
          <p className="muted">회원·회비·행사·공지를 한 곳에서</p>
        </div>

        {info && <div className="alert alert-info">{info}</div>}
        {error && <div className="alert alert-error">{error}</div>}

        <KakaoButton label="카카오로 로그인" onError={setError} />

        <label className="field">
          <span>아이디 또는 이메일</span>
          <input
            autoComplete="username" autoCapitalize="none" autoCorrect="off" spellCheck={false} required
            value={email} onChange={(e) => setEmail(e.target.value)}
          />
        </label>
        <label className="field">
          <span>비밀번호</span>
          <input type="password" autoComplete="current-password" required value={password} onChange={(e) => setPassword(e.target.value)} />
        </label>

        <button className="btn btn-primary btn-block" disabled={busy}>{busy ? '처리 중…' : '로그인'}</button>
        <div className="auth-links">
          <Link to="/signup">회원가입</Link>
          <button type="button" className="link-btn" onClick={onResetPassword} disabled={busy}>비밀번호 찾기</button>
        </div>
        <p className="small muted center-text">총무·회장이신가요? <Link to="/start">우리 모임 새로 만들기</Link></p>
        <p className="small muted center-text">처음이신가요? <Link to="/intro">이 앱 소개 보기</Link></p>
        <TextSizeButton className="link-btn text-size-link" withText />
      </form>
      <LegalLinks className="center-text" />
    </div>
  )
}
