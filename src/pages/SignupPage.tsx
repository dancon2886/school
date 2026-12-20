import { useEffect, useState, type FormEvent } from 'react'
import { Link, Navigate, useLocation, useParams, useSearchParams } from 'react-router-dom'
import { supabase, APP_NAME } from '../lib/supabase'
import { switchOrg } from '../lib/org'
import { useOrg } from '../lib/org'
import { useAuth } from '../lib/auth'
import { errorMessage } from '../lib/format'
import { privacyConsentItems, PRIVACY_CONSENT_VERSION } from '../lib/privacy'
import { savePendingCoupon } from '../lib/pendingCoupon'
import { KakaoButton } from '../components/KakaoLogin'
import { idToEmail, loginIdError, normalizeLoginId } from '../lib/loginId'
import { BirthdayInput, birthdayColumns, birthdayError, EMPTY_BIRTHDAY } from '../components/BirthdayInput'

type Mode = 'id' | 'email'

/** 아이디 가입이 막혔을 때(= Supabase 'Confirm email' 이 켜져 있을 때) 나는 오류 */
const ID_BLOCKED = /confirmation|sending|invalid|not authorized|Email address/i

interface InviteInfo { valid: boolean; org_id?: string; org_name?: string; auto_approve?: boolean }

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
  const location = useLocation()
  const [params] = useSearchParams()
  // 「새 모임 만들기」로 왔거나, 여러 모임 사이트에서 초대 없이 가입: 계정만 만든다
  const newOrg = location.pathname === '/start' || params.get('new') === '1'
  // /start?coupon=… 로 왔으면 쿠폰을 기억해 두었다가 모임을 만들 때 등록
  useState(() => savePendingCoupon(params))
  const accountOnly = !invite.code && (newOrg || (!org.loading && !org.installed))
  const autoApprove = !!(invite.info?.valid && invite.info.auto_approve)
  const [form, setForm] = useState({
    login_id: '', email: '', password: '', password2: '', name: '', cohort: '', class_name: '', phone: '',
  })
  // 총무(운영진)는 이메일 가입을 권한다(비밀번호를 잊어도 메일로 직접 바꿈)
  const [mode, setMode] = useState<Mode>(newOrg ? 'email' : 'id')
  const [birthday, setBirthday] = useState(EMPTY_BIRTHDAY)
  const [consent, setConsent] = useState(false)
  const [showConsent, setShowConsent] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [sentTo, setSentTo] = useState<string | null>(null)

  if (!loading && session) {
    // 로그인한 사람이 초대 링크를 열었으면: 그 모임에 들어가기
    if (invite.code) return <JoinInviteCard code={invite.code} info={invite.info} />
    return <Navigate to={newOrg ? '/new-org' : '/'} replace />
  }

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
          cohort: !accountOnly && org.group1_label ? form.cohort.trim() : '',
          class_name: !accountOnly && org.group2_label ? form.class_name.trim() : '',
          phone: form.phone.trim(),
          privacy_consent: true,
          privacy_consent_version: PRIVACY_CONSENT_VERSION,
          birth_year: bd.birth_year ? String(bd.birth_year) : '',
          birth_month: bd.birth_month ? String(bd.birth_month) : '',
          birth_day: bd.birth_day ? String(bd.birth_day) : '',
          birth_lunar: bd.birth_lunar,
          // 초대 링크(서버가 코드를 다시 확인한다. 끊겼거나 만료면 그냥 승인 대기)
          ...(invite.code ? { invite_code: invite.code } : {}),
          // 새 모임을 만들 사람: 기존 모임에 가입 신청하지 않는다(로그인 뒤 모임 만들기 화면)
          ...(newOrg ? { new_org: true } : {}),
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
          {newOrg ? (
            <>
              <h1>새 모임 만들기</h1>
              <p className="muted">먼저 총무님 계정을 만듭니다. 다음 화면에서 모임 이름을 정하면 바로 시작해요.</p>
            </>
          ) : accountOnly ? (
            <>
              <h1>{APP_NAME} 계정 만들기</h1>
              <p className="muted">계정을 만든 뒤 초대 링크로 모임에 들어가거나 새 모임을 만듭니다.</p>
            </>
          ) : (
            <>
              <h1>{invite.info?.org_name || org.org_name} 회원가입</h1>
              <p className="muted">{autoApprove ? '가입하면 바로 이용할 수 있습니다.' : '가입 후 관리자 승인을 거쳐 이용할 수 있습니다.'}</p>
            </>
          )}
        </div>
        {invite.code && invite.info && (
          invite.info.valid
            ? <div className="alert alert-info invite-banner">📨 <b>초대 링크</b>로 가입합니다. {autoApprove ? '운영진 승인 없이 바로 쓸 수 있어요.' : '가입하면 운영진이 확인한 뒤 쓸 수 있어요.'} 아이디·비밀번호·이름만 넣으면 됩니다.</div>
            : <div className="alert alert-warn">이 초대 링크는 끊겼거나 기한이 지났습니다. 가입은 그대로 할 수 있고, 운영진이 확인한 뒤 쓸 수 있습니다.</div>
        )}
        {error && <div className="alert alert-error">{error}</div>}

        <span onClickCapture={() => { if (newOrg) sessionStorage.setItem('wantNewOrg', '1') }}>
          <KakaoButton label="카카오로 간편 가입" onError={setError} />
        </span>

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
        {!accountOnly && (org.group1_label || org.group2_label) && (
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
          <p className="muted small consent-legal">가입하면 <Link to="/terms">이용약관</Link>에 동의하는 것으로 봅니다. 자세한 내용은 <Link to="/privacy">개인정보처리방침</Link>을 확인하세요.</p>
        </div>

        <button className="btn btn-primary btn-block" disabled={busy || !consent}>
          {busy ? '처리 중…' : accountOnly ? '계정 만들기' : '가입 신청'}
        </button>
        <div className="auth-links">
          <span className="muted">이미 계정이 있나요?</span>
          {/* 초대 링크로 왔으면 로그인 뒤 다시 이 초대 화면으로 */}
          <Link to="/login" onClick={() => { if (invite.code) sessionStorage.setItem('afterLogin', `/join/${invite.code}`) }}>로그인</Link>
        </div>
        {!newOrg && !invite.code && (
          <p className="small muted center-text">총무·회장이신가요? <Link to="/start">우리 모임 새로 만들기</Link></p>
        )}
      </form>
    </div>
  )
}

/** 로그인한 사람이 초대 링크를 열었을 때: 그 모임에 들어가기 */
function JoinInviteCard({ code, info }: { code: string; info: InviteInfo | null }) {
  const org = useOrg()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const already = !!info?.org_id && org.orgs.some((o) => o.org_id === info.org_id)

  async function onJoin() {
    setBusy(true)
    setError(null)
    if (already && info?.org_id) {
      const e = await switchOrg(info.org_id)
      if (e) { setBusy(false); setError(e) }
      return
    }
    const { error } = await supabase.rpc('join_org_by_invite', { p_code: code, p_privacy_consent: true })
    if (error) {
      setBusy(false)
      return setError(error.code === 'PGRST202' ? '아직 여러 모임 기능이 설치되지 않았습니다. 총무에게 알려 주세요.' : errorMessage(error))
    }
    window.location.assign('/')
  }

  return (
    <div className="auth-screen">
      <div className="card auth-card">
        <div className="auth-brand">
          <h1>{info?.org_name ? `「${info.org_name}」 초대` : '모임 초대'}</h1>
          {!info && <p className="muted">초대 링크를 확인하는 중…</p>}
          {info && !info.valid && <p className="muted">이 초대 링크는 끊겼거나 기한이 지났습니다. 총무에게 새 링크를 요청하세요.</p>}
          {info?.valid && (already
            ? <p className="muted">이미 들어 있는 모임입니다. 이 모임 화면으로 바꿀까요?</p>
            : <p className="muted">지금 계정 그대로 이 모임에 들어갑니다. {info.auto_approve ? '바로 쓸 수 있어요.' : '운영진이 확인한 뒤 쓸 수 있어요.'} 이름·연락처는 이 모임 운영진에게 보입니다.</p>)}
        </div>
        {error && <div className="alert alert-error">{error}</div>}
        {info?.valid && (
          <button type="button" className="btn btn-primary btn-block" disabled={busy} onClick={onJoin}>
            {busy ? '처리 중…' : already ? '이 모임 보기' : '이 모임에 들어가기'}
          </button>
        )}
        <div className="auth-links">
          <Link to="/">← 지금 모임으로 돌아가기</Link>
        </div>
      </div>
    </div>
  )
}
