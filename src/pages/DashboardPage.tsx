import { BirthdayBoard } from '../components/BirthdayBoard'
import { HandoverNotice } from './HandoverPage'
import { UnpaidBoard } from '../components/UnpaidBoard'
import { takeCouponResult } from '../lib/pendingCoupon'
import { useEffect, useState } from 'react'
import { Link, useNavigate, useSearchParams } from 'react-router-dom'
import { OrgSwitcher } from '../components/OrgPicker'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { MENU } from '../lib/menu'
import { hasPermission } from '../lib/roles'
import { formatDate, formatDateTime } from '../lib/format'
import type { NotificationRow } from '../lib/types'
import { SetupCheck } from '../components/SetupCheck'
import { DuesStampCard, NextMeeting, StaffTodo } from '../components/HomeParts'
import { useOrg } from '../lib/org'
import { useMenuSettings } from '../lib/menuSettings'
import { currentMonth, currentYear, type DuesType } from '../lib/dues'
import { notifyNotificationsChanged } from '../lib/notifications'
import { useDisplay } from '../lib/display'
import { MenuIcon } from '../components/MenuIcon'

export function DashboardPage() {
  const { member, role } = useAuth()
  const navigate = useNavigate()
  const org = useOrg()
  const welcome = useSearchParams()[0].get('welcome') === '1'
  const [couponResult] = useState(() => (welcome ? takeCouponResult() : null))
  const { isLocked } = useMenuSettings()
  const [pendingCount, setPendingCount] = useState<number | null>(null)
  const [notifications, setNotifications] = useState<NotificationRow[]>([])
  const [notices, setNotices] = useState<{ id: string; title: string; is_pinned: boolean; published_at: string }[]>([])
  const [events, setEvents] = useState<{ id: string; title: string; starts_at: string; location: string | null }[]>([])
  const isAdmin = hasPermission(role, 'admin')
  const [duesTodo, setDuesTodo] = useState<string[]>([])
  const { big } = useDisplay()

  useEffect(() => {
    if (!member) return
    supabase
      .from('notifications')
      .select('id, title, body, link, read_at, created_at')
      .order('created_at', { ascending: false })
      .limit(5)
      .then(({ data }) => setNotifications((data as NotificationRow[]) ?? []))

    supabase
      .from('notices')
      .select('id, title, is_pinned, published_at')
      .is('deleted_at', null)
      .order('is_pinned', { ascending: false })
      .order('published_at', { ascending: false })
      .limit(3)
      .then(({ data }) => setNotices(data ?? []))

    supabase
      .from('events')
      .select('id, title, starts_at, location')
      .is('deleted_at', null)
      .gte('starts_at', new Date(Date.now() - 6 * 3600_000).toISOString())
      .order('starts_at', { ascending: true })
      .limit(3)
      .then(({ data }) => setEvents(data ?? []))

    if (isAdmin) {
      supabase
        .from('members')
        .select('id', { count: 'exact', head: true })
        .eq('status', 'pending')
        .is('deleted_at', null)
        .then(({ count }) => setPendingCount(count ?? 0))
      void checkMonthlyDues().then(setDuesTodo)
    }
  }, [member, isAdmin])

  async function markRead(id: string) {
    await supabase.rpc('mark_notification_read', { p_notification_id: id })
    setNotifications((list) => list.map((n) => (n.id === id ? { ...n, read_at: new Date().toISOString() } : n)))
    notifyNotificationsChanged()
  }

  return (
    <div className="page home">
      <header className="home-hello">
        <div>
          <h1 className="display">{member?.name}님</h1>
          {org.orgs.length > 1
            ? <OrgSwitcher className="home-org-switch" />
            : <p className="muted">{org.org_name}{member && org.groupText(member.cohort, member.class_name) ? ` ${org.groupText(member.cohort, member.class_name)}` : ''}</p>}
        </div>
      </header>
      {welcome && (
        <div className="alert alert-info welcome-org">
          🎉 <b>{org.org_name}</b> 모임을 만들었습니다. 아래 「처음 설정」을 차례로 해 보세요. 회원은 <Link to="/admin">관리자 설정 → 가입 승인</Link> 아래의 초대 링크를 단톡방에 올리면 모입니다.
          {couponResult && <p className="welcome-coupon">{couponResult}</p>}
        </div>
      )}

      {isAdmin && <SetupCheck />}

      {member && <DuesStampCard memberId={member.id} />}

      {member && <NextMeeting events={events} memberId={member.id} canCreate={isAdmin} />}

      {isAdmin && <StaffTodo pendingCount={pendingCount} duesTodo={duesTodo} />}

      {big && (
        <nav className="big-home" aria-label="자주 쓰는 메뉴">
          <Link to="/notices" className="big-tile">
            <span className="big-tile-icon" aria-hidden>📢</span>
            <span className="big-tile-text"><b>공지</b>{notices[0] && <span className="ellipsis">{notices[0].title}</span>}</span>
            {isLocked('notices') && <span className="soon-dot lock-dot">🔒</span>}
          </Link>
          <Link to="/events" className="big-tile">
            <span className="big-tile-icon" aria-hidden>📅</span>
            <span className="big-tile-text"><b>모임·행사</b></span>
            {isLocked('events') && <span className="soon-dot lock-dot">🔒</span>}
          </Link>
          <Link to="/condolences" className="big-tile">
            <span className="big-tile-icon" aria-hidden>🎗️</span>
            <span className="big-tile-text"><b>경조사</b></span>
            {isLocked('condolences') && <span className="soon-dot lock-dot">🔒</span>}
          </Link>
          <Link to="/suggestions" className="big-tile">
            <span className="big-tile-icon" aria-hidden>💬</span>
            <span className="big-tile-text"><b>건의·문의</b><span>총무·운영진에게 글 남기기</span></span>
          </Link>
          <Link to="/menu" className="big-tile big-tile-more">
            <span className="big-tile-icon" aria-hidden>☰</span>
            <span className="big-tile-text"><b>다른 메뉴</b></span>
          </Link>
        </nav>
      )}

      <HandoverNotice />

      {!big && (
        <section className="home-notices" aria-labelledby="home-notices-title">
          <div className="card-head"><h2 id="home-notices-title">공지</h2><Link to="/notices" className="small">전체 보기</Link></div>
          {notices.length === 0 ? <p className="muted">아직 올라온 공지가 없어요.</p> : (
            <ul>
              {notices.map((n) => (
                <li key={n.id} className={n.is_pinned ? 'is-pinned' : ''}>
                  <Link to={`/notices?id=${n.id}`}>
                    {n.is_pinned && <span className="pin">고정</span>}
                    <span className="ellipsis">{n.title}</span>
                  </Link>
                  <span className="muted small nowrap">{formatDate(n.published_at)}</span>
                </li>
              ))}
            </ul>
          )}
        </section>
      )}

      <BirthdayBoard />
      <UnpaidBoard />

      {notifications.some((n) => !n.read_at) && (
        <section className="card">
          <div className="card-head"><h3>새 알림</h3><Link to="/notifications" className="small">전체 보기</Link></div>
          <ul className="list">
            {notifications.filter((n) => !n.read_at).map((n) => (
              <li key={n.id} className="list-item">
                <div>
                  {n.link ? (
                    <Link to={n.link} onClick={async (ev) => {
                      ev.preventDefault()
                      await markRead(n.id)
                      navigate(n.link!)
                    }}><b>{n.title}</b></Link>
                  ) : <b>{n.title}</b>}
                  {n.body && <p className="small">{n.body}</p>}
                  <span className="muted small">{formatDateTime(n.created_at)}</span>
                </div>
                <button type="button" className="btn btn-ghost btn-sm" onClick={() => markRead(n.id)}>읽음</button>
              </li>
            ))}
          </ul>
        </section>
      )}

      {!big && <section className="card">
        <h3>바로가기</h3>
        <div className="menu-grid">
          {MENU.filter((m) => m.path !== '/').map((m) => (
            <Link key={m.path} to={m.path} className="menu-tile">
              <span className="menu-tile-icon"><MenuIcon path={m.path} size={22} /></span>
              <span>{m.label}</span>
              {m.comingSoon ? <span className="soon-dot">준비 중</span> : isLocked(m.key) && <span className="soon-dot lock-dot">🔒</span>}
            </Link>
          ))}
        </div>
      </section>}
    </div>
  )
}

/** 관리자 할 일: 이번 달 월회비 금액이 없거나 아직 부과하지 않았으면 알려준다 */
async function checkMonthlyDues(): Promise<string[]> {
  const y = currentYear()
  const m = currentMonth()
  const label = String(m).padStart(2, '0')
  const { data: types } = await supabase.from('dues_types').select('*').is('deleted_at', null).eq('is_active', true)
  const monthly = ((types ?? []) as DuesType[]).filter((t) => t.billing_cycle === 'monthly')
  const todo: string[] = []
  // 다른 회비(연회비 등)를 이미 쓰고 있으면 '월회비 금액 미정'은 알리지 않는다
  const { count: anyPolicy } = await supabase.from('dues_policies').select('id', { count: 'exact', head: true })
    .eq('fiscal_year', y).is('superseded_at', null).is('deleted_at', null)
  for (const t of monthly) {
    const [{ count: policies }, { count: assessed }] = await Promise.all([
      supabase.from('dues_policies').select('id', { count: 'exact', head: true })
        .eq('dues_type_id', t.id).eq('fiscal_year', y).is('superseded_at', null).is('deleted_at', null),
      supabase.from('dues_assessments').select('id', { count: 'exact', head: true })
        .eq('dues_type_id', t.id).eq('fiscal_year', y).eq('period_label', label).is('deleted_at', null),
    ])
    if (!policies && !anyPolicy) todo.push(`${y}년 ${t.name} 금액을 아직 정하지 않았어요.`)
    // 자동 부과가 켜져 있으면 앱을 열 때 채워지므로 알리지 않는다
    else if (!assessed && !t.auto_monthly) todo.push(`${m}월 ${t.name}을(를) 아직 부과하지 않았어요. 「매월 1일 자동 부과」를 켜 두면 편해요.`)
  }
  return todo
}
