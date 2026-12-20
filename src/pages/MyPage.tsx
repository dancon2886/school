import { useOrg } from '../lib/org'
import { useState, type FormEvent } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { ROLE_DESCRIPTION } from '../lib/roles'
import { errorMessage, formatDate } from '../lib/format'
import { RoleBadge } from '../components/RoleBadge'
import { TextSizeSetting } from '../components/TextSize'
import { MyOrgsCard } from '../components/OrgPicker'
import { PlanCard } from '../components/PlanParts'
import { accountText, isIdEmail } from '../lib/loginId'
import { BirthdayInput, birthdayColumns, birthdayError, birthdayFromMember, birthdayText } from '../components/BirthdayInput'

/** 본인 정보: 연락처만 수정 가능(DB 트리거가 다른 컬럼 변경을 막음), 탈퇴 */
export function MyPage() {
  const { member, role, refresh, signOut } = useAuth()
  const org = useOrg()
  const navigate = useNavigate()
  const [form, setForm] = useState({
    phone: member?.phone ?? '',
    address: member?.address ?? '',
    company: member?.company ?? '',
    job_title: member?.job_title ?? '',
    bank_name: member?.bank_name ?? '',
    bank_account: member?.bank_account ?? '',
  })
  const [birthday, setBirthday] = useState(() => birthdayFromMember(member ?? {}))
  const [shareBirthday, setShareBirthday] = useState(member?.birthday_public ?? true)
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ type: 'info' | 'error'; text: string } | null>(null)
  const [confirmText, setConfirmText] = useState('')

  if (!member) return null
  // 업데이트 SQL(20261229) 전에는 생일 칸이 없다
  const hasBirthday = member.birth_lunar !== undefined

  const set = (k: keyof typeof form) => (e: React.ChangeEvent<HTMLInputElement>) =>
    setForm((f) => ({ ...f, [k]: e.target.value }))

  async function onSave(e: FormEvent) {
    e.preventDefault()
    setMsg(null)
    const badBirthday = hasBirthday ? birthdayError(birthday) : null
    if (badBirthday) return setMsg({ type: 'error', text: badBirthday })
    setBusy(true)
    const payload: Record<string, unknown> = Object.fromEntries(Object.entries(form).map(([k, v]) => [k, v.trim() || null]))
    if (hasBirthday) Object.assign(payload, birthdayColumns(birthday))
    if (member!.birthday_public !== undefined) payload.birthday_public = shareBirthday
    const { error } = await supabase.from('members').update(payload).eq('id', member!.id)
    setBusy(false)
    if (error) return setMsg({ type: 'error', text: errorMessage(error) })
    await refresh()
    setMsg({ type: 'info', text: '저장했습니다.' })
  }

  async function onWithdraw() {
    if (confirmText !== '탈퇴') return
    setBusy(true)
    const { error } = await supabase.rpc('withdraw_membership')
    setBusy(false)
    if (error) return setMsg({ type: 'error', text: errorMessage(error) })
    // 다른 모임에도 들어 있으면 계정은 남는다: 남은 모임으로
    if (org.orgs.length > 1) {
      window.location.assign('/')
      return
    }
    await signOut()
    navigate('/login', { replace: true, state: { notice: '탈퇴가 완료되었습니다. 개인정보는 모두 파기되었습니다.' } })
  }

  return (
    <div className="page">
      <section className="card">
        <h3>기본 정보</h3>
        <dl className="kv">
          <dt>이름</dt><dd>{member.name}</dd>
          <dt>{isIdEmail(member.email) ? '아이디' : '이메일'}</dt><dd>{isIdEmail(member.email) ? accountText(member.email).replace('아이디 ', '') : member.email}</dd>
          {org.groupLabels.length > 0 && (<><dt>{org.groupLabels.join(' / ')}</dt><dd>{org.groupText(member.cohort, member.class_name) || '-'}</dd></>)}
          <dt>역할</dt><dd><RoleBadge role={role} /> {role && <span className="muted small">{ROLE_DESCRIPTION[role]}</span>}</dd>
          {hasBirthday && (<><dt>생일</dt><dd>{birthdayText(member) || '-'}</dd></>)}
          <dt>승인일</dt><dd>{formatDate(member.approved_at)}</dd>
        </dl>
        <p className="muted small">{['이름', ...org.groupLabels].join('·')} 변경은 운영진에게 요청하세요.</p>
      </section>

      <MyOrgsCard />

      <PlanCard />

      <TextSizeSetting />

      <form className="card" onSubmit={onSave}>
        <h3>연락처·생일 수정</h3>
        {msg && <div className={`alert alert-${msg.type}`}>{msg.text}</div>}
        <div className="field-row">
          <label className="field"><span>휴대전화</span><input type="tel" value={form.phone} onChange={set('phone')} /></label>
          <label className="field"><span>주소</span><input value={form.address} onChange={set('address')} /></label>
        </div>
        <div className="field-row">
          <label className="field"><span>직장</span><input value={form.company} onChange={set('company')} /></label>
          <label className="field"><span>직함</span><input value={form.job_title} onChange={set('job_title')} /></label>
        </div>
        <div className="field-row">
          <label className="field"><span>은행(환급용)</span><input value={form.bank_name} onChange={set('bank_name')} /></label>
          <label className="field"><span>계좌번호(환급용)</span><input inputMode="numeric" value={form.bank_account} onChange={set('bank_account')} /></label>
        </div>
        {hasBirthday && <BirthdayInput value={birthday} onChange={setBirthday} />}
        {hasBirthday && member.birthday_public !== undefined && (
          <label className="checkbox small">
            <input type="checkbox" checked={shareBirthday} onChange={(e) => setShareBirthday(e.target.checked)} />
            <span>내 생일(월·일)을 홈 화면 「이번 달 생일」로 회원들에게 알리기 <span className="muted">— 태어난 해는 보이지 않습니다</span></span>
          </label>
        )}
        <p className="muted small">연락처·계좌와 태어난 해는 본인과 운영진(관리자·감사)만 볼 수 있습니다.</p>
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '저장'}</button>
      </form>

      <PasswordChange />

      {role && role !== 'member' && (
        <section className="card">
          <h3>🤝 임기가 끝나면</h3>
          <p className="small">다음 운영진에게 내 역할과 인수인계서(잔액·미납·행사 현황 + 메모)를 한 번에 넘길 수 있습니다.</p>
          <Link to="/handover" className="btn btn-ghost">운영진 넘겨주기</Link>
        </section>
      )}

      <section className="card danger-zone">
        <h3>회원 탈퇴</h3>
        <p className="small">
          탈퇴하면 이름·연락처 등 개인정보가 즉시 파기되고 로그인 계정이 삭제됩니다.
          회비 납부 등 회계 기록은 모임 회계 투명성을 위해 “탈퇴회원-XXXXXX”로 익명화되어 남습니다. 되돌릴 수 없습니다.
        </p>
        <label className="field">
          <span>계속하려면 <b>탈퇴</b> 라고 입력하세요</span>
          <input value={confirmText} onChange={(e) => setConfirmText(e.target.value)} />
        </label>
        <button type="button" className="btn btn-danger" disabled={busy || confirmText !== '탈퇴'} onClick={onWithdraw}>
          탈퇴하기
        </button>
      </section>
    </div>
  )
}

/** 로그인한 상태에서 비밀번호 바꾸기 (관리자에게 받은 임시 비밀번호를 바꿀 때 등) */
function PasswordChange() {
  const [pw, setPw] = useState('')
  const [pw2, setPw2] = useState('')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ type: 'info' | 'error'; text: string } | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setMsg(null)
    if (pw.length < 8) return setMsg({ type: 'error', text: '비밀번호는 8자 이상으로 정해주세요.' })
    if (pw !== pw2) return setMsg({ type: 'error', text: '비밀번호 확인이 일치하지 않습니다.' })
    setBusy(true)
    const { error } = await supabase.auth.updateUser({ password: pw })
    setBusy(false)
    if (error) {
      return setMsg({
        type: 'error',
        text: /different from the old|same password/i.test(error.message) ? '지금 비밀번호와 다른 비밀번호를 정하세요.' : errorMessage(error),
      })
    }
    setPw('')
    setPw2('')
    setMsg({ type: 'info', text: '비밀번호를 바꿨습니다. 다음 로그인부터 새 비밀번호를 쓰세요.' })
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>비밀번호 바꾸기</h3>
      {msg && <div className={`alert alert-${msg.type}`}>{msg.text}</div>}
      <div className="field-row">
        <label className="field"><span>새 비밀번호 (8자 이상)</span>
          <input type="password" autoComplete="new-password" value={pw} onChange={(e) => setPw(e.target.value)} />
        </label>
        <label className="field"><span>새 비밀번호 확인</span>
          <input type="password" autoComplete="new-password" value={pw2} onChange={(e) => setPw2(e.target.value)} />
        </label>
      </div>
      <button className="btn btn-primary" disabled={busy || !pw}>{busy ? '바꾸는 중…' : '비밀번호 바꾸기'}</button>
    </form>
  )
}
