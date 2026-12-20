import { useState, type FormEvent } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { ORG_PRESETS, ORG_TYPE_LABEL, switchOrg, useOrg, type OrgType } from '../lib/org'
import { errorMessage } from '../lib/format'
import { privacyConsentItems } from '../lib/privacy'

const STATUS_TEXT = { pending: '승인 대기', approved: '', rejected: '반려' } as const
const ROLE_TEXT: Record<string, string> = { super_admin: '최고관리자', admin: '관리자', auditor: '감사', member: '' }

/** 여러 모임에 들어 있으면 고르는 칸. 하나뿐이면 아무것도 안 보인다 */
export function OrgSwitcher({ className = '' }: { className?: string }) {
  const { orgs, orgId } = useOrg()
  const [busy, setBusy] = useState(false)
  if (orgs.length < 2 || !orgId) return null
  return (
    <label className={`org-switch ${className}`}>
      <span className="sr-only">모임 바꾸기</span>
      <select
        value={orgId}
        disabled={busy}
        onChange={async (e) => {
          setBusy(true)
          const err = await switchOrg(e.target.value)
          if (err) { setBusy(false); alert(err) }
        }}
      >
        {orgs.map((o) => (
          <option key={o.org_id} value={o.org_id}>
            {o.org_name}{STATUS_TEXT[o.status] ? ` (${STATUS_TEXT[o.status]})` : ''}
          </option>
        ))}
      </select>
    </label>
  )
}

/** 내 정보 화면: 들어 있는 모임 목록 · 새 모임 만들기 · 초대 링크로 들어가기 */
export function MyOrgsCard() {
  const { orgs, orgId } = useOrg()
  const [busy, setBusy] = useState<string | null>(null)
  const [err, setErr] = useState<string | null>(null)
  if (orgs.length === 0) return null  // 업데이트 SQL 전
  return (
    <section className="card" id="orgs">
      <h3>내 모임</h3>
      {err && <div className="alert alert-error">{err}</div>}
      <ul className="org-list">
        {orgs.map((o) => (
          <li key={o.org_id} className={o.org_id === orgId ? 'is-current' : ''}>
            <div>
              <b>{o.org_name}</b>
              <span className="muted small"> {ORG_TYPE_LABEL[o.org_type] ?? ''}{ROLE_TEXT[o.role] ? ` · ${ROLE_TEXT[o.role]}` : ''}{STATUS_TEXT[o.status] ? ` · ${STATUS_TEXT[o.status]}` : ''}</span>
            </div>
            {o.org_id === orgId
              ? <span className="pin">보는 중</span>
              : (
                <button type="button" className="btn btn-sm" disabled={!!busy} onClick={async () => {
                  setBusy(o.org_id)
                  const e = await switchOrg(o.org_id)
                  if (e) { setBusy(null); setErr(e) }
                }}>{busy === o.org_id ? '바꾸는 중…' : '이 모임 보기'}</button>
              )}
          </li>
        ))}
      </ul>
      <JoinByCode />
      <p className="small">
        <Link to="/new-org">＋ 새 모임 만들기</Link>
        <span className="muted"> — 다른 모임의 총무를 맡았다면 여기서 따로 만들 수 있어요.</span>
      </p>
    </section>
  )
}

/** 초대 링크나 코드를 붙여 넣어 다른 모임에 들어가기 */
export function JoinByCode() {
  const navigate = useNavigate()
  const [text, setText] = useState('')
  const [err, setErr] = useState<string | null>(null)
  function onSubmit(e: FormEvent) {
    e.preventDefault()
    const m = text.trim().match(/(?:join\/|invite=)?([A-Za-z0-9]{8,32})\s*$/)
    if (!m) return setErr('초대 링크를 그대로 붙여 넣어 주세요. (예: …/join/abcd1234ef)')
    navigate(`/join/${m[1].toLowerCase()}`)
  }
  return (
    <form className="join-code" onSubmit={onSubmit}>
      <label className="field">
        <span>초대 링크로 다른 모임 들어가기</span>
        <div className="inline-row">
          <input value={text} onChange={(e) => { setText(e.target.value); setErr(null) }} placeholder="카톡으로 받은 초대 링크 붙여 넣기" />
          <button className="btn" disabled={!text.trim()}>열기</button>
        </div>
      </label>
      {err && <p className="small error-text">{err}</p>}
    </form>
  )
}

/** 새 모임 만들기(만든 사람이 최고관리자) */
export function CreateOrgForm() {
  const { session, member } = useAuth()
  const org = useOrg()
  const meta = (session?.user.user_metadata ?? {}) as Record<string, unknown>
  const needConsent = meta.privacy_consent !== true && meta.privacy_consent !== 'true'
  const [name, setName] = useState('')
  const [type, setType] = useState<OrgType>('alumni')
  const [myName, setMyName] = useState(member?.name ?? String(meta.name ?? meta.full_name ?? ''))
  const [consent, setConsent] = useState(!needConsent)
  const [showConsent, setShowConsent] = useState(false)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (!consent) return setErr('개인정보 수집·이용에 동의해야 만들 수 있습니다.')
    setBusy(true)
    setErr(null)
    const { data, error } = await supabase.rpc('create_org', {
      p_org_name: name.trim(), p_org_type: type, p_my_name: myName.trim() || null, p_privacy_consent: consent,
    })
    if (error) {
      setBusy(false)
      return setErr(error.code === 'PGRST202' ? '아직 여러 모임 기능이 설치되지 않았습니다(DB 업데이트 20270111 필요).' : errorMessage(error))
    }
    sessionStorage.removeItem('wantNewOrg')
    // 새 모임으로 바뀐 상태에서 처음부터 다시 불러온다
    window.location.assign(data ? '/?welcome=1' : '/')
  }

  return (
    <form className="create-org" onSubmit={onSubmit}>
      {err && <div className="alert alert-error">{err}</div>}
      <label className="field">
        <span>모임 이름 *</span>
        <input required maxLength={40} value={name} onChange={(e) => setName(e.target.value)} placeholder={`예: ${ORG_PRESETS[type].example}`} />
      </label>
      <label className="field">
        <span>모임 종류</span>
        <select value={type} onChange={(e) => setType(e.target.value as OrgType)}>
          {(Object.keys(ORG_TYPE_LABEL) as OrgType[]).map((t) => <option key={t} value={t}>{ORG_TYPE_LABEL[t]}</option>)}
        </select>
        <small className="muted">
          회원은 「{ORG_PRESETS[type].member_word}」{ORG_PRESETS[type].group1_label ? `, 구분은 「${ORG_PRESETS[type].group1_label}」` : ''}로 부릅니다. 나중에 관리자 설정에서 바꿀 수 있어요.
        </small>
      </label>
      <label className="field">
        <span>내 이름(실명) *</span>
        <input required maxLength={30} value={myName} onChange={(e) => setMyName(e.target.value)} />
      </label>
      {needConsent && (
        <div className="consent-box">
          <label className="checkbox">
            <input type="checkbox" checked={consent} onChange={(e) => setConsent(e.target.checked)} />
            <span><b>[필수]</b> 개인정보 수집·이용에 동의합니다.</span>
          </label>
          <button type="button" className="link-btn" onClick={() => setShowConsent((v) => !v)}>{showConsent ? '내용 접기' : '내용 보기'}</button>
          {showConsent && (
            <dl className="consent-detail">
              {privacyConsentItems({ ...org, org_name: name.trim() || '새 모임', member_word: ORG_PRESETS[type].member_word, group1_label: ORG_PRESETS[type].group1_label, group1_required: ORG_PRESETS[type].group1_required, group2_label: ORG_PRESETS[type].group2_label }).map((it) => (
                <div key={it.title}><dt>{it.title}</dt><dd>{it.body}</dd></div>
              ))}
            </dl>
          )}
        </div>
      )}
      <button className="btn btn-primary btn-block" disabled={busy || !name.trim() || !myName.trim() || !consent}>
        {busy ? '만드는 중…' : '모임 만들기'}
      </button>
      <p className="muted small">만든 사람이 최고관리자(총무)가 됩니다. 다 만들면 초대 링크를 단톡방에 올려 회원을 모으세요.</p>
    </form>
  )
}
