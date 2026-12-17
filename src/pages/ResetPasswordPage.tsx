import { useState, type FormEvent } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { errorMessage } from '../lib/format'

export function ResetPasswordPage() {
  const { session, loading, clearPasswordRecovery } = useAuth()
  const navigate = useNavigate()
  const [password, setPassword] = useState('')
  const [password2, setPassword2] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (password.length < 8) return setError('비밀번호는 8자 이상으로 정해주세요.')
    if (password !== password2) return setError('비밀번호 확인이 일치하지 않습니다.')
    setBusy(true)
    const { error } = await supabase.auth.updateUser({ password })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    clearPasswordRecovery()
    navigate('/', { replace: true })
  }

  if (loading) return null

  return (
    <div className="auth-screen">
      {session ? (
        <form className="card auth-card" onSubmit={onSubmit}>
          <h1>새 비밀번호 설정</h1>
          {error && <div className="alert alert-error">{error}</div>}
          <label className="field">
            <span>새 비밀번호 (8자 이상)</span>
            <input type="password" autoComplete="new-password" required value={password} onChange={(e) => setPassword(e.target.value)} />
          </label>
          <label className="field">
            <span>새 비밀번호 확인</span>
            <input type="password" autoComplete="new-password" required value={password2} onChange={(e) => setPassword2(e.target.value)} />
          </label>
          <button className="btn btn-primary btn-block" disabled={busy}>{busy ? '저장 중…' : '비밀번호 변경'}</button>
        </form>
      ) : (
        <div className="card auth-card">
          <h1>링크가 만료되었습니다</h1>
          <p>비밀번호 재설정 링크가 만료되었거나 잘못되었습니다. 로그인 화면에서 다시 요청하세요.</p>
          <Link to="/login" className="btn btn-primary btn-block">로그인 화면으로</Link>
        </div>
      )}
    </div>
  )
}
