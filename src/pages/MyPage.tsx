import { useOrg } from '../lib/org'
import { useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { ROLE_DESCRIPTION } from '../lib/roles'
import { errorMessage, formatDate } from '../lib/format'
import { RoleBadge } from '../components/RoleBadge'
import { TextSizeSetting } from '../components/TextSize'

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
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ type: 'info' | 'error'; text: string } | null>(null)
  const [confirmText, setConfirmText] = useState('')

  if (!member) return null

  const set = (k: keyof typeof form) => (e: React.ChangeEvent<HTMLInputElement>) =>
    setForm((f) => ({ ...f, [k]: e.target.value }))

  async function onSave(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setMsg(null)
    const payload = Object.fromEntries(Object.entries(form).map(([k, v]) => [k, v.trim() || null]))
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
    await signOut()
    navigate('/login', { replace: true, state: { notice: '탈퇴가 완료되었습니다. 개인정보는 모두 파기되었습니다.' } })
  }

  return (
    <div className="page">
      <section className="card">
        <h3>기본 정보</h3>
        <dl className="kv">
          <dt>이름</dt><dd>{member.name}</dd>
          <dt>이메일</dt><dd>{member.email}</dd>
          {org.groupLabels.length > 0 && (<><dt>{org.groupLabels.join(' / ')}</dt><dd>{org.groupText(member.cohort, member.class_name) || '-'}</dd></>)}
          <dt>역할</dt><dd><RoleBadge role={role} /> {role && <span className="muted small">{ROLE_DESCRIPTION[role]}</span>}</dd>
          <dt>승인일</dt><dd>{formatDate(member.approved_at)}</dd>
        </dl>
        <p className="muted small">{['이름', ...org.groupLabels].join('·')} 변경은 운영진에게 요청하세요.</p>
      </section>

      <TextSizeSetting />

      <form className="card" onSubmit={onSave}>
        <h3>연락처 수정</h3>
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
        <p className="muted small">연락처·계좌는 본인과 운영진(관리자·감사)만 볼 수 있습니다.</p>
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '저장'}</button>
      </form>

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
