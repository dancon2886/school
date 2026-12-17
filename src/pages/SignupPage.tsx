import { useState, type FormEvent } from 'react'
import { Link, Navigate } from 'react-router-dom'
import { supabase, APP_NAME } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { errorMessage } from '../lib/format'
import { PRIVACY_CONSENT_ITEMS, PRIVACY_CONSENT_VERSION } from '../lib/privacy'

export function SignupPage() {
  const { session, loading } = useAuth()
  const [form, setForm] = useState({
    email: '', password: '', password2: '', name: '', cohort: '', class_name: '', phone: '',
  })
  const [consent, setConsent] = useState(false)
  const [showConsent, setShowConsent] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [sentTo, setSentTo] = useState<string | null>(null)

  if (!loading && session) return <Navigate to="/" replace />

  const set = (k: keyof typeof form) => (e: React.ChangeEvent<HTMLInputElement>) =>
    setForm((f) => ({ ...f, [k]: e.target.value }))

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setError(null)
    if (form.password.length < 8) return setError('비밀번호는 8자 이상으로 정해주세요.')
    if (form.password !== form.password2) return setError('비밀번호 확인이 일치하지 않습니다.')
    if (!consent) return setError('개인정보 수집·이용에 동의해야 가입할 수 있습니다.')

    setBusy(true)
    const email = form.email.trim()
    const { data, error } = await supabase.auth.signUp({
      email,
      password: form.password,
      options: {
        emailRedirectTo: window.location.origin,
        // DB 트리거(handle_new_user)가 이 값으로 '승인 대기' 회원을 만든다.
        // privacy_consent 가 true 가 아니면 서버에서 가입을 거부한다.
        data: {
          name: form.name.trim(),
          cohort: form.cohort.trim(),
          class_name: form.class_name.trim(),
          phone: form.phone.trim(),
          privacy_consent: true,
          privacy_consent_version: PRIVACY_CONSENT_VERSION,
        },
      },
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    // 이메일 인증을 켜 둔 경우: 세션이 없고 인증 메일이 발송됨
    if (!data.session) setSentTo(email)
  }

  if (sentTo) {
    return (
      <div className="auth-screen">
        <div className="card auth-card">
          <h1>메일함을 확인하세요 📮</h1>
          <p><b>{sentTo}</b> 로 인증 메일을 보냈습니다. 메일의 링크를 누르면 가입 신청이 완료됩니다.</p>
          <p className="muted">인증 후 관리자가 승인하면 모든 메뉴를 이용할 수 있습니다. 메일이 안 보이면 스팸함도 확인하세요.</p>
          <Link className="btn btn-primary btn-block" to="/login">로그인 화면으로</Link>
        </div>
      </div>
    )
  }

  return (
    <div className="auth-screen">
      <form className="card auth-card" onSubmit={onSubmit}>
        <div className="auth-brand">
          <h1>{APP_NAME} 회원가입</h1>
          <p className="muted">가입 후 관리자 승인을 거쳐 이용할 수 있습니다.</p>
        </div>
        {error && <div className="alert alert-error">{error}</div>}

        <label className="field">
          <span>이메일 *</span>
          <input type="email" autoComplete="email" required value={form.email} onChange={set('email')} />
        </label>
        <div className="field-row">
          <label className="field">
            <span>비밀번호 * (8자 이상)</span>
            <input type="password" autoComplete="new-password" required minLength={8} value={form.password} onChange={set('password')} />
          </label>
          <label className="field">
            <span>비밀번호 확인 *</span>
            <input type="password" autoComplete="new-password" required value={form.password2} onChange={set('password2')} />
          </label>
        </div>
        <label className="field">
          <span>이름 *</span>
          <input autoComplete="name" required value={form.name} onChange={set('name')} />
        </label>
        <div className="field-row">
          <label className="field">
            <span>기수(졸업연도) *</span>
            <input required placeholder="예: 30회 또는 1995" value={form.cohort} onChange={set('cohort')} />
          </label>
          <label className="field">
            <span>반</span>
            <input placeholder="예: 3반" value={form.class_name} onChange={set('class_name')} />
          </label>
        </div>
        <label className="field">
          <span>휴대전화</span>
          <input type="tel" autoComplete="tel" placeholder="010-0000-0000" value={form.phone} onChange={set('phone')} />
        </label>

        <div className="consent-box">
          <label className="checkbox">
            <input type="checkbox" checked={consent} onChange={(e) => setConsent(e.target.checked)} />
            <span><b>[필수]</b> 개인정보 수집·이용에 동의합니다.</span>
          </label>
          <button type="button" className="link-btn" onClick={() => setShowConsent((v) => !v)}>
            {showConsent ? '내용 접기' : '내용 보기'}
          </button>
          {showConsent && (
            <dl className="consent-detail">
              {PRIVACY_CONSENT_ITEMS.map((it) => (
                <div key={it.title}>
                  <dt>{it.title}</dt>
                  <dd>{it.body}</dd>
                </div>
              ))}
            </dl>
          )}
        </div>

        <button className="btn btn-primary btn-block" disabled={busy || !consent}>
          {busy ? '처리 중…' : '가입 신청'}
        </button>
        <div className="auth-links">
          <span className="muted">이미 계정이 있나요?</span>
          <Link to="/login">로그인</Link>
        </div>
      </form>
    </div>
  )
}
