import { useEffect, useState } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { StampBoard } from '../components/HomeParts'
import { LegalLinks } from './LegalPage'
import { LEGAL } from '../lib/legal'
import { PLANS, betaLastDayText, useBeta, won, yearlySaving } from '../lib/plan'
import { couponKindText, savePendingCoupon } from '../lib/pendingCoupon'
import { useAuth } from '../lib/auth'

const SAMPLE = Array.from({ length: 12 }, (_, i) => ({
  m: i + 1,
  state: (i < 9 ? 'paid' : i === 9 ? 'due' : 'upcoming') as 'paid' | 'due' | 'upcoming',
}))

const FOR_TREASURER = [
  ['🏦', '통장 엑셀을 올리면 입금자와 회비가 자동으로 맞춰집니다.'],
  ['📅', '매월 1일, 월회비가 회원마다 자동으로 부과됩니다.'],
  ['💬', '미납 안내 문구와 「내 회비 확인」 링크를 카톡으로 바로 보냅니다.'],
  ['📊', '연말 결산 보고서와 운영진 인수인계서가 저절로 정리됩니다.'],
]
const FOR_MEMBERS = [
  ['🔴', '내가 낸 달에 「납」 도장이 찍혀, 회비를 휴대폰으로 직접 확인합니다.'],
  ['📢', '공지·모임 일정·참석 응답·투표·경조사 소식이 한곳에 모입니다.'],
  ['🔠', '글씨 크게 보기 모드가 있어 어르신 회원도 쉽게 봅니다.'],
  ['📱', '앱을 설치하지 않아도 링크로 열리고, 홈 화면에 추가할 수 있습니다.'],
]
const TRUST = [
  '모임끼리는 회원·회비·사진이 서로 전혀 보이지 않습니다. 데이터베이스가 막습니다.',
  '연락처·계좌는 운영진만 보고, 입금자 이름은 회원에게 홍*동처럼 가려 보입니다.',
  '탈퇴하면 개인정보는 바로 지워지고, 회계 기록은 이름만 익명으로 남습니다.',
  '언제든 엑셀로 전체 백업을 받을 수 있고, 유료 기간이 끝나도 자료는 그대로입니다.',
]

/** 처음 온 총무용 소개 화면. ?coupon=FREE-… 가 붙으면 쿠폰을 기억해 두었다가 모임을 만들 때 등록한다 */
export function IntroPage() {
  const [params] = useSearchParams()
  const { session } = useAuth()
  const [coupon] = useState(() => savePendingCoupon(params))
  const startTo = session ? '/new-org' : '/start'
  const beta = useBeta()
  const betaDay = beta?.active && beta.beta_until ? betaLastDayText(beta.beta_until) : null

  useEffect(() => {
    document.title = `${LEGAL.serviceName} · 총무 일을 덜어 주는 모임 앱`
  }, [])

  return (
    <div className="intro">
      <header className="intro-top">
        <span className="intro-brand"><img src="/favicon.svg" alt="" width={28} height={28} /> {LEGAL.serviceName}</span>
        <Link to={session ? '/' : '/login'} className="small">{session ? '내 모임으로' : '로그인'}</Link>
      </header>

      {coupon && (
        <div className="intro-coupon" role="note">
          <span className="intro-coupon-tag">🎟️ {couponKindText(coupon)}</span>
          <p>이 초대장에는 쿠폰이 들어 있어요. <b>모임을 만들면 자동으로 등록</b>됩니다.</p>
          <code>{coupon}</code>
        </div>
      )}

      <section className="intro-hero">
        <h1 className="display">회비 장부,<br />이제 혼자 들고 있지 마세요</h1>
        <p className="intro-lead">
          동창회·동호회·계모임 총무가 엑셀과 통장으로 하던 일을 앱이 나눠 맡습니다.
          회원은 자기 회비와 모임 소식을 휴대폰에서 직접 확인합니다.
        </p>
        <Link to={startTo} className="btn btn-primary intro-cta">우리 모임 만들기</Link>
        {betaDay
          ? <p className="intro-beta"><b>베타 기간 · {betaDay}까지 모든 기능 무료</b><br />지금 만든 모임은 베타가 끝난 뒤 첫 1년 50% 할인</p>
          : <p className="muted small">회원 30명까지 무료 · 새 모임은 30일 동안 유료 기능까지 무료 체험</p>}
      </section>

      <figure className="intro-sample">
        <div className="stamp-card" aria-hidden>
          <div className="stamp-head">
            <div>
              <span className="muted small">2026년 월회비</span>
              <h2 className="display">홍길동님의 회비</h2>
            </div>
            <p className="stamp-owed"><span>남은 회비</span><b className="display">30,000원</b></p>
          </div>
          <StampBoard cells={SAMPLE} label="예시: 1~9월 납부" />
        </div>
        <figcaption className="muted small">회원 휴대폰에는 이렇게 보여요. 낸 달마다 도장이 찍힙니다.</figcaption>
      </figure>

      <section className="intro-block">
        <h2>총무가 편해지는 것</h2>
        <ul className="intro-list">
          {FOR_TREASURER.map(([icon, text]) => <li key={text}><span aria-hidden>{icon}</span>{text}</li>)}
        </ul>
      </section>

      <section className="intro-block">
        <h2>회원이 편해지는 것</h2>
        <ul className="intro-list">
          {FOR_MEMBERS.map(([icon, text]) => <li key={text}><span aria-hidden>{icon}</span>{text}</li>)}
        </ul>
      </section>

      <section className="intro-block">
        <h2>개인정보는 이렇게 지킵니다</h2>
        <ul className="intro-trust">
          {TRUST.map((t) => <li key={t}>{t}</li>)}
        </ul>
      </section>

      <section className="intro-block">
        <h2>시작은 세 단계</h2>
        <ol className="intro-steps">
          <li><b>총무 계정 만들기</b><span>이메일로 가입합니다. 1분이면 됩니다.</span></li>
          <li><b>모임 이름 정하기</b><span>동창회·동호회 등 종류를 고르면 화면의 말이 알맞게 바뀝니다.{coupon ? ' 쿠폰도 이때 등록됩니다.' : ''}</span></li>
          <li><b>초대 링크를 단톡방에 올리기</b><span>회원이 링크로 가입하면 총무가 승인합니다.</span></li>
        </ol>
      </section>

      <section className="intro-block">
        <h2>요금</h2>
        {betaDay && <p className="intro-beta"><b>{betaDay}까지는 모든 기능이 무료입니다.</b> 아래는 베타가 끝난 뒤의 요금이고, 베타 기간에 만든 모임은 첫 1년 동안 이 금액의 50%만 냅니다.</p>}
        <table className="intro-price">
          <thead><tr><th scope="col">요금제</th><th scope="col">회원</th><th scope="col">매달</th><th scope="col">1년에 한 번</th></tr></thead>
          <tbody>
            {PLANS.map((p) => (
              <tr key={p.key}>
                <th scope="row">{p.label}</th>
                <td>{p.members}명까지</td>
                <td>{p.monthly ? won(p.monthly) : '0원'}</td>
                <td>{p.yearly ? <>{won(p.yearly)} <span className="plan-save">{yearlySaving(p).freeMonths}달 무료</span></> : '0원'}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted small">요금은 회원 한 명이 아니라 모임 하나 기준입니다. 1년치를 한 번에 내면 2달이 무료입니다. 무료 요금제에서도 회원 명부·회비 장부·공지·투표·사진첩을 모두 씁니다. 통장 자동 매칭·월회비 자동 부과·미납 안내·결산 보고서는 유료 요금제 기능입니다.</p>
      </section>

      <section className="intro-end">
        <Link to={startTo} className="btn btn-primary intro-cta">우리 모임 만들기</Link>
        <p className="muted small">이미 초대 링크를 받은 회원이라면, 그 링크를 눌러 가입하세요.</p>
      </section>

      <LegalLinks className="center-text" />
    </div>
  )
}
