import { useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage } from '../lib/format'
import { PLAN_CHANGED, PLAN_LABEL, bytesText, dateText, daysLeft, isLockedByPlan, usePlan, type OrgPlan, betaLastDayText } from '../lib/plan'

/** 요금제 상태 한 줄: 「무료 체험 23일 남음」 등 */
export function planStateText(p: OrgPlan): string {
  if (p.beta && p.beta_until) return `베타 기간이라 모든 기능 무료 · ${betaLastDayText(p.beta_until)}까지`
  if (p.plan === 'free') {
    if (p.stored_plan !== 'free' && p.plan_until) {
      return `${PLAN_LABEL[p.stored_plan]} 요금제가 ${dateText(p.plan_until)}에 끝나 무료 요금제로 바뀌었습니다. 자료는 그대로 있습니다.`
    }
    return '회원 30명까지 무료로 씁니다.'
  }
  if (!p.plan_until) return p.plan_note === 'operator' ? '기간 제한 없음 (운영자 모임)' : '기간 제한 없음'
  const left = daysLeft(p.plan_until) ?? 0
  if (p.plan_note === 'trial') return `무료 체험 중 · ${left}일 남음 (${dateText(p.plan_until)}까지)`
  return `${dateText(p.plan_until)}까지 · ${left}일 남음${p.plan_note === 'coupon' ? ' (쿠폰)' : ''}`
}

/** 베타가 끝나면 어떻게 되는지 */
function afterBetaText(p: OrgPlan): string {
  const after = p.after_beta_plan ?? 'free'
  // 체험·쿠폰이 베타보다 먼저 끝나면 베타 뒤에는 무료
  const endsFirst = !!p.plan_until && !!p.beta_until && new Date(p.plan_until) <= new Date(p.beta_until)
  if (after === 'free' || endsFirst) return '베타가 끝나면 무료 요금제(회원 30명)로 바뀝니다. 자료는 그대로입니다.'
  if (!p.plan_until) return `베타가 끝나도 ${PLAN_LABEL[after]} 요금제가 이어집니다.`
  return `베타가 끝나도 ${PLAN_LABEL[after]} 요금제가 ${dateText(p.plan_until)}까지 이어집니다${p.plan_note === 'coupon' ? '(쿠폰)' : ''}.`
}

function Meter({ label, used, max, text }: { label: string; used: number; max: number; text: string }) {
  const pct = max > 0 ? Math.min(100, Math.round((used / max) * 100)) : 0
  const level = pct >= 100 ? 'full' : pct >= 90 ? 'near' : ''
  return (
    <div className={`plan-meter ${level}`}>
      <div className="plan-meter-head">
        <span>{label}</span>
        <b>{text}</b>
      </div>
      <div className="plan-meter-bar" role="progressbar" aria-label={label} aria-valuenow={pct} aria-valuemin={0} aria-valuemax={100}>
        <i style={{ width: `${pct}%` }} />
      </div>
      {level === 'full' && <p className="small plan-meter-note">다 찼습니다. 요금제를 올리거나 쿠폰을 등록하면 늘어납니다.</p>}
    </div>
  )
}

/** 지금 요금제 + 사용량 */
export function PlanStatus({ plan, compact }: { plan: OrgPlan; compact?: boolean }) {
  return (
    <div className="plan-status">
      <div className="plan-status-head">
        <span className={`plan-seal plan-seal-${plan.plan}`}>{PLAN_LABEL[plan.plan]}</span>
        <div>
          <b className="display plan-status-name">{PLAN_LABEL[plan.plan]} 요금제</b>
          <p className="muted small">{planStateText(plan)}</p>
        </div>
      </div>
      <Meter label="승인 회원" used={plan.members} max={plan.max_members} text={`${plan.members} / ${plan.max_members}명`} />
      {!compact && (
        <Meter label="사진 저장 공간" used={plan.photo_bytes} max={plan.max_photo_bytes}
               text={`${bytesText(plan.photo_bytes)} / ${bytesText(plan.max_photo_bytes)}`} />
      )}
      {plan.beta && plan.beta_until && <p className="small muted">{afterBetaText(plan)}</p>}
      {plan.discount_percent && plan.discount_code === 'BETA' ? (
        <p className="small plan-discount">
          베타 모임 혜택: 베타가 끝난 뒤 결제하면 <b>{plan.discount_percent}%</b> 할인
          {plan.discount_until ? ` (${betaLastDayText(plan.discount_until)}까지)` : ''}
        </p>
      ) : plan.discount_percent ? (
        <p className="small plan-discount">
          할인 쿠폰 적용됨: 결제할 때 <b>{plan.discount_percent}%</b> 할인
          {plan.discount_until ? ` (${dateText(plan.discount_until)}까지)` : ' (기간 제한 없음)'}
        </p>
      ) : null}
    </div>
  )
}

/** 쿠폰 등록 칸(관리자만 등록. 다른 회원에게는 잠금 표시) */
export function CouponForm() {
  const { role } = useAuth()
  const allowed = hasPermission(role, 'admin')
  const [code, setCode] = useState('')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ type: 'info' | 'error'; text: string } | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (!code.trim()) return
    setBusy(true)
    setMsg(null)
    const { data, error } = await supabase.rpc('redeem_coupon', { p_code: code.trim() })
    setBusy(false)
    if (error) {
      return setMsg({
        type: 'error',
        text: /redeem_coupon|schema cache|Could not find/i.test(error.message)
          ? '서버 업데이트가 필요합니다. 운영자가 업데이트 SQL(20270114)을 실행해야 합니다.'
          : errorMessage(error),
      })
    }
    const r = data as { ok: boolean; message: string }
    setMsg({ type: r.ok ? 'info' : 'error', text: r.message })
    if (r.ok) {
      setCode('')
      window.dispatchEvent(new Event(PLAN_CHANGED))
    }
  }

  return (
    <form className="coupon-form" onSubmit={onSubmit}>
      <label className="field">
        <span>쿠폰 번호</span>
        <input
          value={code}
          onChange={(e) => setCode(e.target.value.toUpperCase())}
          placeholder="예: FREE-ABCD-EFGH"
          autoCapitalize="characters"
          autoComplete="off"
          spellCheck={false}
          disabled={!allowed || busy}
        />
      </label>
      <button className={`btn btn-primary ${allowed ? '' : 'btn-locked'}`} disabled={!allowed || busy || !code.trim()}>
        {busy ? '확인 중…' : '쿠폰 등록'}
        {!allowed && <span className="lock-badge">🔒 관리자 전용</span>}
      </button>
      {msg && <div className={`alert alert-${msg.type}`} role="status">{msg.text}</div>}
      {!allowed && <p className="muted small">쿠폰은 모임 관리자(총무)가 등록합니다. 받은 쿠폰 번호는 총무에게 전해 주세요.</p>}
    </form>
  )
}

/** 내 정보 화면용: 요금제 요약 + 쿠폰 등록 */
export function PlanCard() {
  const { plan, loading } = usePlan()
  if (loading) return null
  if (!plan) return null   // 업데이트 SQL 전
  return (
    <section className="card" id="plan">
      <div className="card-head-row">
        <h3>요금제·쿠폰</h3>
        <Link to="/plan" className="small">요금제 자세히 보기</Link>
      </div>
      <PlanStatus plan={plan} compact />
      <CouponForm />
    </section>
  )
}

/** 받침에 따라 은/는 */
function eunNeun(word: string): string {
  const c = word.charCodeAt(word.length - 1)
  if (c < 0xac00 || c > 0xd7a3) return '은(는)'
  return (c - 0xac00) % 28 ? '은' : '는'
}

/** 유료 기능 자리에 보이는 안내 */
export function PaidNotice({ feature }: { feature: string }) {
  return (
    <div className="paid-notice">
      <p><b>💎 {feature}</b>{eunNeun(feature)} 유료 요금제(기본·넉넉) 기능입니다.</p>
      <p className="small">지금 모임은 무료 요금제라 쓸 수 없습니다. 자료 보기와 직접 입력은 그대로 됩니다.</p>
      <Link to="/plan" className="btn btn-sm btn-primary">요금제·쿠폰 보기</Link>
    </div>
  )
}

/** 무료 요금제면 children 대신 안내를 보여 준다(adminOnly: 일반 회원에게는 아무것도 안 보임) */
export function PaidGate({ feature, adminOnly, children }: { feature: string; adminOnly?: boolean; children: React.ReactNode }) {
  const { plan } = usePlan()
  const { role } = useAuth()
  if (isLockedByPlan(plan)) return adminOnly && !hasPermission(role, 'admin') ? null : <PaidNotice feature={feature} />
  return <>{children}</>
}
