import { Link } from 'react-router-dom'
import { useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { useOrg } from '../lib/org'
import { errorMessage } from '../lib/format'
import { privacyConsentItems, PRIVACY_CONSENT_VERSION } from '../lib/privacy'

/**
 * 카카오로 처음 로그인한 사람: 동의 + 이름(실명)·기수 등을 받아 '승인 대기' 회원을 만든다.
 * (서버 complete_social_signup 이 동의 없으면 거부)
 */
export function SocialSignupForm() {
  const { session, refresh, signOut } = useAuth()
  const org = useOrg()
  const meta = (session?.user.user_metadata ?? {}) as Record<string, string | undefined>
  const [form, setForm] = useState({ name: meta.name ?? meta.full_name ?? '', cohort: '', class_name: '', phone: '' })
  const [consent, setConsent] = useState(false)
  const [showConsent, setShowConsent] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const set = (k: keyof typeof form) => (e: React.ChangeEvent<HTMLInputElement>) => setForm((f) => ({ ...f, [k]: e.target.value }))

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (!consent) return setError('개인정보 수집·이용에 동의해야 가입할 수 있습니다.')
    setBusy(true)
    setError(null)
    const { error } = await supabase.rpc('complete_social_signup', {
      p_name: form.name.trim(),
      p_privacy_consent: true,
      p_consent_version: `${PRIVACY_CONSENT_VERSION}-kakao`,
      p_phone: form.phone.trim() || null,
      p_cohort: org.group1_label ? form.cohort.trim() || null : null,
      p_class_name: org.group2_label ? form.class_name.trim() || null : null,
    })
    setBusy(false)
    if (error) {
      return setError(error.code === 'PGRST202' ? '아직 카카오 가입을 받을 준비가 안 됐습니다. 운영진에게 알려 주세요.' : errorMessage(error))
    }
    await refresh()
  }

  return (
    <div className="auth-screen">
      <form className="card auth-card" onSubmit={onSubmit}>
        <div className="auth-brand">
          <h1>가입 마무리</h1>
          <p className="muted">카카오 로그인이 됐습니다. {org.org_name} 가입 신청을 위해 아래를 채워 주세요. 운영진이 확인한 뒤 승인합니다.</p>
        </div>
        {error && <div className="alert alert-error">{error}</div>}

        <label className="field">
          <span>이름(실명) *</span>
          <input autoComplete="name" required maxLength={30} value={form.name} onChange={set('name')} />
        </label>
        {(org.group1_label || org.group2_label) && (
          <div className="field-row">
            {org.group1_label && (
              <label className="field">
                <span>{org.group1_label}{org.group1_required && ' *'}</span>
                <input required={org.group1_required} maxLength={30} placeholder={org.org_type === 'alumni' ? '예: 30회 또는 1995' : ''} value={form.cohort} onChange={set('cohort')} />
              </label>
            )}
            {org.group2_label && (
              <label className="field">
                <span>{org.group2_label}</span>
                <input maxLength={30} value={form.class_name} onChange={set('class_name')} />
              </label>
            )}
          </div>
        )}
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
              {privacyConsentItems(org, { kakao: true }).map((it) => (
                <div key={it.title}>
                  <dt>{it.title}</dt>
                  <dd>{it.body}</dd>
                </div>
              ))}
            </dl>
          )}
          <p className="muted small consent-legal">가입하면 <Link to="/terms">이용약관</Link>에 동의하는 것으로 봅니다. 자세한 내용은 <Link to="/privacy">개인정보처리방침</Link>을 확인하세요.</p>
        </div>

        <button className="btn btn-primary btn-block" disabled={busy || !consent}>{busy ? '처리 중…' : '가입 신청'}</button>
        <div className="auth-links">
          <span className="muted">다른 계정으로 하려면</span>
          <button type="button" className="link-btn" onClick={signOut}>로그아웃</button>
        </div>
      </form>
    </div>
  )
}
