import { useState, type FormEvent } from 'react'
import { TextSizeButton } from '../components/TextSize'
import { Link, Navigate, useLocation } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useOrg } from '../lib/org'
import { useAuth } from '../lib/auth'
import { errorMessage } from '../lib/format'
import { KakaoButton, oauthErrorFromUrl } from '../components/KakaoLogin'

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

  if (!loading && session) return <Navigate to="/" replace />

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const { error } = await supabase.auth.signInWithPassword({ email: email.trim(), password })
    setBusy(false)
    if (error) setError(errorMessage(error))
  }

  async function onResetPassword() {
    if (!email.trim()) {
      setError('비밀번호를 찾을 이메일을 먼저 입력하세요.')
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
          <span>이메일</span>
          <input type="email" autoComplete="email" required value={email} onChange={(e) => setEmail(e.target.value)} />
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
        <TextSizeButton className="link-btn text-size-link" withText />
      </form>
    </div>
  )
}
