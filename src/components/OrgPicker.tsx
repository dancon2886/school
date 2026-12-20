import { useState, type FormEvent } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { ORG_PRESETS, ORG_TYPE_LABEL, switchOrg, useOrg, type OrgType } from '../lib/org'
import { errorMessage } from '../lib/format'
import { privacyConsentItems } from '../lib/privacy'
import { clearPendingCoupon, getPendingCoupon, setCouponResult } from '../lib/pendingCoupon'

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
  const [coupon, setCoupon] = useState(() => getPendingCoupon() ?? '')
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
    // 쿠폰이 있으면 새 모임에 바로 등록(만든 사람이 최고관리자라 등록할 수 있다)
    if (data && coupon.trim()) {
      const r = await supabase.rpc('redeem_coupon', { p_code: coupon.trim() })
      const res = r.data as { ok: boolean; message: string } | null
      setCouponResult(res ? `${res.ok ? '🎟️ 쿠폰 등록: ' : '🎟️ 쿠폰을 등록하지 못했습니다: '}${res.message}${res.ok ? '' : ' (메뉴의 「요금제·쿠폰」에서 다시 넣을 수 있어요)'}` : '🎟️ 쿠폰을 등록하지 못했습니다. 메뉴의 「요금제·쿠폰」에서 다시 넣어 주세요.')
    }
    clearPendingCoupon()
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
      <label className="field">
        <span>쿠폰 번호 (있으면)</span>
        <input value={coupon} onChange={(e) => setCoupon(e.target.value.toUpperCase())} placeholder="예: FREE-ABCD-EFGH"
               autoCapitalize="characters" autoComplete="off" spellCheck={false} />
        <small className="muted">모임을 만들면서 바로 등록됩니다. 나중에 메뉴의 「요금제·쿠폰」에서 넣어도 됩니다.</small>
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
      <p className="muted small">모임을 만들면 <Link to="/terms">이용약관</Link>과 <Link to="/privacy">개인정보처리방침</Link>에 동의하는 것으로 봅니다.</p>
    </form>
  )
}

/** 모임 삭제(최고관리자만): 모임 이름을 똑같이 입력해야 지워진다 */
export function DeleteOrgCard() {
  const { role } = useAuth()
  const org = useOrg()
  const isSuper = role === 'super_admin'
  const [open, setOpen] = useState(false)
  const [typed, setTyped] = useState('')
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  if (!org.orgId) return null  // 업데이트 SQL(20270111) 전
  const match = typed.trim() === org.org_name.trim()

  async function onDelete() {
    if (!match) return
    setBusy(true)
    setErr(null)
    const { error } = await supabase.rpc('delete_org', { p_confirm_name: typed.trim() })
    if (error) {
      setBusy(false)
      return setErr(error.code === 'PGRST202' ? '아직 모임 삭제 기능이 설치되지 않았습니다(DB 업데이트 20270112 필요).' : errorMessage(error))
    }
    window.location.assign('/')
  }

  return (
    <section className="card danger-zone">
      <h3>모임 삭제</h3>
      <p className="small">시험으로 만든 모임이나 더 쓰지 않는 모임을 지웁니다. <b>되살릴 수 없습니다.</b></p>
      <ul className="small muted">
        <li>회원 모두 탈퇴 처리: 개인정보는 파기되고, 통장 기록은 이름만 「탈퇴회원」으로 바뀝니다.</li>
        <li>초대 링크·회비 확인 링크는 바로 끊깁니다. 회원들의 로그인 계정은 남습니다.</li>
        <li>지우기 전에 <b>백업</b> 탭에서 전체 백업을 받아 두세요.</li>
      </ul>
      {!isSuper ? (
        <button type="button" className="btn" disabled>🔒 최고관리자 전용</button>
      ) : !open ? (
        <button type="button" className="btn btn-danger" onClick={() => setOpen(true)}>이 모임 삭제…</button>
      ) : (
        <>
          {err && <div className="alert alert-error">{err}</div>}
          <label className="field">
            <span>확인을 위해 모임 이름 <b>{org.org_name}</b> 을(를) 똑같이 입력하세요</span>
            <input value={typed} onChange={(e) => setTyped(e.target.value)} autoComplete="off" placeholder={org.org_name} />
          </label>
          <div className="btn-row">
            <button type="button" className="btn btn-danger" disabled={!match || busy} onClick={onDelete}>
              {busy ? '지우는 중…' : '영구 삭제'}
            </button>
            <button type="button" className="btn btn-ghost" disabled={busy} onClick={() => { setOpen(false); setTyped(''); setErr(null) }}>취소</button>
          </div>
        </>
      )}
    </section>
  )
}
