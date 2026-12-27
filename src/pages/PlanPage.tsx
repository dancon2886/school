import { Link } from 'react-router-dom'
import { CouponForm, PlanStatus } from '../components/PlanParts'
import { FREE_FEATURES, PAID_FEATURES, PLANS, betaLastDayText, discounted, usePlan, won, yearlySaving } from '../lib/plan'

/** 요금제 안내: 지금 요금제·사용량, 쿠폰 등록, 요금제 비교 */
export function PlanPage() {
  const { plan, loading } = usePlan()
  const percent = plan?.discount_percent ?? null
  const beta = plan?.beta && plan.beta_until ? plan.beta_until : null

  return (
    <div className="page">
      <section className="card">
        <h3>우리 모임 요금제</h3>
        {loading ? <p className="muted">불러오는 중…</p>
          : plan ? <PlanStatus plan={plan} />
          : <div className="alert alert-info">요금제 기능이 아직 설치되지 않았습니다. 운영자가 업데이트 SQL(20270114)을 실행하면 보입니다.</div>}
      </section>

      <section className="card">
        <h3>쿠폰 등록</h3>
        <p className="small muted">무료 이용 쿠폰은 바로 요금제가 바뀌고, 할인 쿠폰은 결제할 때 할인됩니다.</p>
        <CouponForm />
      </section>

      {beta && (
        <section className="plan-beta" aria-label="베타 기간 안내">
          <p className="plan-beta-title">지금은 베타 기간입니다</p>
          <p><b>{betaLastDayText(beta)}까지</b> 모든 모임이 넉넉 요금제의 모든 기능을 무료로 씁니다.</p>
          <p className="small">아래는 베타가 끝난 뒤의 요금입니다.{plan?.discount_code === 'BETA' ? ' 우리 모임은 베타 모임 혜택으로 첫 1년 50% 할인된 금액이 보입니다.' : ''}</p>
        </section>
      )}

      <section className="plan-compare" aria-label="요금제 비교">
        {PLANS.map((p) => {
          const current = plan?.plan === p.key
          const paid = p.key !== 'free'
          return (
            <article key={p.key} className={`plan-col ${current ? 'is-current' : ''}`}>
              <header>
                <h3>{p.label}</h3>
                {current && <span className="pin">{beta ? '베타 무료' : '지금 요금제'}</span>}
              </header>
              <p className="plan-price">
                {paid ? (
                  <>
                    <span className="muted">매달 </span>
                    <span className="plan-price-main display">{won(discounted(p.monthly, percent))}</span>
                    {percent ? <> <s className="muted small">{won(p.monthly)}</s></> : null}
                  </>
                ) : <span className="plan-price-main display">0원</span>}
              </p>
              {paid && (() => {
                const s = yearlySaving(p)
                return (
                  <div className="plan-yearly">
                    <p>
                      <b>1년에 한 번 내면 {won(discounted(p.yearly, percent))}</b>{' '}
                      <s className="muted small">{won(discounted(p.monthly * 12, percent))}</s>
                    </p>
                    <p className="small"><span className="plan-save">{s.freeMonths}달 무료</span> 한 달로 치면 {won(discounted(s.perMonth, percent))}</p>
                    {percent ? <p className="small muted">{percent}% 할인 적용{plan?.discount_code === 'BETA' ? '(베타 모임 혜택)' : ''}</p> : null}
                  </div>
                )
              })()}
              <ul className="plan-limits">
                <li>승인 회원 <b>{p.members}명</b>까지</li>
                <li>사진 <b>{p.photo}</b></li>
              </ul>
              <ul className="plan-features">
                {FREE_FEATURES.map((f) => <li key={f}>{f}</li>)}
                {PAID_FEATURES.map((f) => (
                  <li key={f} className={paid ? '' : 'is-off'}>
                    {paid ? f : <><span className="sr-only">안 됨: </span><s>{f}</s></>}
                  </li>
                ))}
              </ul>
            </article>
          )
        })}
      </section>

      <section className="card">
        <h3>알아 두실 것</h3>
        <ul className="small plan-notes">
          {beta
            ? <li><b>베타 기간({betaLastDayText(beta)}까지)에는 모든 기능이 무료입니다.</b> 이 기간에 만든 모임은 베타가 끝난 뒤 첫 1년 동안 50% 할인됩니다. 쿠폰 기간은 베타가 끝난 다음 날부터 셉니다.</li>
            : <li><b>새로 만든 모임은 처음 30일 동안 기본 요금제를 무료로 써 봅니다.</b></li>}
          <li>요금제가 끝나도 <b>자료는 지워지지 않습니다.</b> 보기와 엑셀 백업은 언제나 됩니다. 유료 기능, 새 회원 승인(한도 초과 시), 사진 올리기(용량 초과 시)만 멈춥니다.</li>
          <li>요금은 회원 한 명이 아니라 <b>모임 하나</b> 기준입니다. 보통 총무가 모임 운영비로 냅니다.</li>
          <li>카드 결제는 준비 중입니다. 지금은 쿠폰으로 유료 요금제를 쓸 수 있습니다.</li>
          <li>요금제와 쿠폰에 관한 자세한 기준은 <Link to="/terms">이용약관</Link> 제7조에 있습니다.</li>
        </ul>
      </section>
    </div>
  )
}
