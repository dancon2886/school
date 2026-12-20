import { useEffect, useState, type FormEvent } from 'react'
import { Link, Navigate, useParams, useSearchParams } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useOrg } from '../lib/org'
import { useAuth } from '../lib/auth'
import { errorMessage } from '../lib/format'
import { privacyConsentItems, PRIVACY_CONSENT_VERSION } from '../lib/privacy'
import { KakaoButton } from '../components/KakaoLogin'
import { idToEmail, loginIdError, normalizeLoginId } from '../lib/loginId'
import { BirthdayInput, birthdayColumns, birthdayError, EMPTY_BIRTHDAY } from '../components/BirthdayInput'

type Mode = 'id' | 'email'

/** 아이디 가입이 막혔을 때(= Supabase 'Confirm email' 이 켜져 있을 때) 나는 오류 */
const ID_BLOCKED = /confirmation|sending|invalid|not authorized|Email address/i

interface InviteInfo { valid: boolean; org_name?: string; auto_approve?: boolean }

/** /join/초대코드 또는 /signup?invite=초대코드 */
function useInvite(): { code: string | null; info: InviteInfo | null } {
  const { code: pathCode } = useParams()
  const [params] = useSearchParams()
  const raw = pathCode ?? params.get('invite')
  const code = raw && /^[A-Za-z0-9]{8,32}$/.test(raw) ? raw.toLowerCase() : null
  const [info, setInfo] = useState<InviteInfo | null>(null)
  useEffect(() => {
    if (!code) return
    void supabase.rpc('get_member_invite', { p_code: code }).then(({ data, error }) => {
      // 업데이트 SQL 전이면 함수가 없다: 초대 없이 평소처럼 가입
      setInfo(error ? { valid: false } : (data as InviteInfo))
    })
  }, [code])
  return { code, info }
}

export function SignupPage() {
  const { session, loading } = useAuth()
  const org = useOrg()
  const invite = useInvite()
  const autoApprove = !!(invite.info?.valid && invite.info.auto_approve)
  const [form, setForm] = useState({
    login_id: '', email: '', password: '', password2: '', name: '', cohort: '', class_name: '', phone: '',
  })
  const [mode, setMode] = useState<Mode>('id')
  const [birthday, setBirthday] = useState(EMPTY_BIRTHDAY)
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
    const loginId = normalizeLoginId(form.login_id)
    if (mode === 'id') {
      const bad = loginIdError(loginId)
      if (bad) return setError(bad)
    }
    if (form.password.length < 8) return setError('비밀번호는 8자 이상으로 정해주세요.')
    if (form.password !== form.password2) return setError('비밀번호 확인이 일치하지 않습니다.')
    if (!consent) return setError('개인정보 수집·이용에 동의해야 가입할 수 있습니다.')
    const badBirthday = birthdayError(birthday)
    if (badBirthday) return setError(badBirthday)
    const bd = birthdayColumns(birthday)

    setBusy(true)
    const email = mode === 'id' ? idToEmail(loginId) : form.email.trim()
    const { data, error } = await supabase.auth.signUp({
      email,
      password: form.password,
      options: {
        emailRedirectTo: window.location.origin,
        // DB 트리거(handle_new_user)가 이 값으로 '승인 대기' 회원을 만든다.
        // privacy_consent 가 true 가 아니면 서버에서 가입을 거부한다.
        data: {
          name: form.name.trim(),
          cohort: org.group1_label ? form.cohort.trim() : '',
          class_name: org.group2_label ? form.class_name.trim() : '',
          phone: form.phone.trim(),
          privacy_consent: true,
          privacy_consent_version: PRIVACY_CONSENT_VERSION,
          birth_year: bd.birth_year ? String(bd.birth_year) : '',
          birth_month: bd.birth_month ? String(bd.birth_month) : '',
          birth_day: bd.birth_day ? String(bd.birth_day) : '',
          birth_lunar: bd.birth_lunar,
          // 초대 링크(서버가 코드를 다시 확인한다. 끊겼거나 만료면 그냥 승인 대기)
          ...(invite.code ? { invite_code: invite.code } : {}),
        },
      },
    })
    setBusy(false)
    if (error) {
      if (mode === 'id' && /already registered|already exists/i.test(error.message)) {
        return setError(`「${loginId}」는 이미 누가 쓰는 아이디입니다. 다른 아이디를 정하세요.`)
      }
      if (mode === 'id' && ID_BLOCKED.test(error.message)) {
        return setError(`아직 아이디 가입이 켜져 있지 않습니다. 「이메일로 가입」을 쓰거나 운영진에게 알려주세요. (운영진: Supabase에서 Confirm email 끄기) [${error.message}]`)
      }
      return setError(errorMessage(error))
    }
    // 이메일 인증을 켜 둔 경우: 세션이 없고 인증 메일이 발송됨
    if (!data.session) {
      if (mode === 'id') {
        return setError('아직 아이디 가입이 켜져 있지 않습니다. 운영진에게 알려주세요. (운영진: Supabase에서 Confirm email 끄기)')
      }
      setSentTo(email)
    }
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
          <h1>{invite.info?.org_name || org.org_name} 회원가입</h1>
          <p className="muted">{autoApprove ? '가입하면 바로 이용할 수 있습니다.' : '가입 후 관리자 승인을 거쳐 이용할 수 있습니다.'}</p>
        </div>
        {invite.code && invite.info && (
          invite.info.valid
            ? <div className="alert alert-info invite-banner">📨 <b>초대 링크</b>로 가입합니다. {autoApprove ? '운영진 승인 없이 바로 쓸 수 있어요.' : '가입하면 운영진이 확인한 뒤 쓸 수 있어요.'} 아이디·비밀번호·이름만 넣으면 됩니다.</div>
            : <div className="alert alert-warn">이 초대 링크는 끊겼거나 기한이 지났습니다. 가입은 그대로 할 수 있고, 운영진이 확인한 뒤 쓸 수 있습니다.</div>
        )}
        {error && <div className="alert alert-error">{error}</div>}

        <KakaoButton label="카카오로 간편 가입" onError={setError} />

        <div className="segmented signup-mode" role="group" aria-label="가입 방법">
          <button type="button" className={mode === 'id' ? 'active' : ''} onClick={() => { setMode('id'); setError(null) }}>
            아이디로 가입
          </button>
          <button type="button" className={mode === 'email' ? 'active' : ''} onClick={() => { setMode('email'); setError(null) }}>
            이메일로 가입
          </button>
        </div>
        {mode === 'id' ? (
          <label className="field">
            <span>아이디 * (영문·숫자 4~20자)</span>
            <input
              autoComplete="username" autoCapitalize="none" autoCorrect="off" spellCheck={false} required
              placeholder="예: 01012345678 또는 hong1975"
              value={form.login_id} onChange={set('login_id')}
            />
            <small className="muted">외우기 쉽게 <b>휴대전화 번호</b>를 아이디로 써도 됩니다.</small>
          </label>
        ) : (
          <label className="field">
            <span>이메일 *</span>
            <input type="email" autoComplete="email" required value={form.email} onChange={set('email')} />
            <small className="muted">운영진(회장·총무·감사)은 이메일 가입을 권합니다. 비밀번호를 잊으면 메일로 직접 바꿀 수 있어요.</small>
          </label>
        )}
        {mode === 'id' && (
          <p className="muted small signup-id-note">
            아이디로 가입하면 비밀번호를 잊었을 때 <b>운영진에게 임시 비밀번호</b>를 받아야 합니다.
          </p>
        )}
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
        {(org.group1_label || org.group2_label) && (
          <div className="field-row">
            {org.group1_label && (
              <label className="field">
                <span>{org.group1_label}{org.group1_required && ' *'}</span>
                <input required={org.group1_required} placeholder={org.org_type === 'alumni' ? '예: 30회 또는 1995' : ''} value={form.cohort} onChange={set('cohort')} />
              </label>
            )}
            {org.group2_label && (
              <label className="field">
                <span>{org.group2_label}</span>
                <input placeholder={org.group2_label === '반' ? '예: 3반' : ''} value={form.class_name} onChange={set('class_name')} />
              </label>
            )}
          </div>
        )}
        <label className="field">
          <span>휴대전화</span>
          <input type="tel" autoComplete="tel" placeholder="010-0000-0000" value={form.phone} onChange={set('phone')} />
        </label>
        <BirthdayInput label="생일 (선택)" value={birthday} onChange={setBirthday} />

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
              {privacyConsentItems(org).map((it) => (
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
