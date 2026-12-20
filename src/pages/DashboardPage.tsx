import { BirthdayBoard } from '../components/BirthdayBoard'
import { HandoverNotice } from './HandoverPage'
import { UnpaidBoard } from '../components/UnpaidBoard'
import { useEffect, useState } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { MENU } from '../lib/menu'
import { hasPermission, ROLE_DESCRIPTION } from '../lib/roles'
import { formatDate, formatDateTime, formatWon } from '../lib/format'
import { formatEventTime } from '../lib/datetime'
import type { NotificationRow } from '../lib/types'
import { RoleBadge } from '../components/RoleBadge'
import { SetupCheck } from '../components/SetupCheck'
import { BackupReminder } from '../components/Backup'
import { useOrg } from '../lib/org'
import { useMenuSettings } from '../lib/menuSettings'
import { currentMonth, currentYear, dueNow, type Assessment, type DuesType } from '../lib/dues'
import { notifyNotificationsChanged } from '../lib/notifications'
import { useDisplay } from '../lib/display'

export function DashboardPage() {
  const { member, role } = useAuth()
  const navigate = useNavigate()
  const org = useOrg()
  const { isLocked } = useMenuSettings()
  const [unpaid, setUnpaid] = useState<number | null>(null)
  const [pendingCount, setPendingCount] = useState<number | null>(null)
  const [notifications, setNotifications] = useState<NotificationRow[]>([])
  const [notices, setNotices] = useState<{ id: string; title: string; is_pinned: boolean; published_at: string }[]>([])
  const [events, setEvents] = useState<{ id: string; title: string; starts_at: string; location: string | null }[]>([])
  const isAdmin = hasPermission(role, 'admin')
  const [duesTodo, setDuesTodo] = useState<string[]>([])
  const { big } = useDisplay()

  useEffect(() => {
    if (!member) return
    // 내 미납 회비: RLS 때문에 일반회원은 본인 부과 건만 조회된다
    supabase
      .from('dues_assessments')
      .select('amount, paid_amount, status, fiscal_year, period_label')
      .eq('member_id', member.id)
      .is('deleted_at', null)
      .in('status', ['unpaid', 'partial'])
      .then(({ data }) => {
        // 미리 부과해 둔 다음 달 이후 월회비는 빼고, 지금까지 낼 금액만
        setUnpaid(((data ?? []) as Assessment[]).reduce((s, a) => s + dueNow(a), 0))
      })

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
    <div className="page">
      <section className="card hello">
        <div>
          <h2>{member?.name}님, 안녕하세요 👋</h2>
          <p className="muted">{org.org_name}{member && org.groupText(member.cohort, member.class_name) ? ` · ${org.groupText(member.cohort, member.class_name)}` : ''}</p>
        </div>
        <div className="hello-role">
          <RoleBadge role={role} />
          {role && !big && <p className="muted small">{ROLE_DESCRIPTION[role]}</p>}
        </div>
      </section>

      {isAdmin && <SetupCheck />}
      {isAdmin && <BackupReminder />}

      {isAdmin && duesTodo.length > 0 && (
        <Link to="/admin?tab=dues" className="alert alert-warn todo-banner">
          {duesTodo.map((t) => <span key={t}>📌 {t}</span>)}
          <b>회비 규칙으로 가기 →</b>
        </Link>
      )}

      {big && (
        <nav className="big-home" aria-label="자주 쓰는 메뉴">
          <Link to="/dues" className={`big-tile ${unpaid ? 'is-due' : ''}`}>
            <span className="big-tile-icon" aria-hidden>💳</span>
            <span className="big-tile-text">
              <b>내 회비</b>
              <span>{unpaid === null ? '' : unpaid > 0 ? `안 낸 돈 ${formatWon(unpaid)}` : '✅ 다 냈어요'}</span>
            </span>
            {isLocked('dues') && <span className="soon-dot lock-dot">🔒</span>}
          </Link>
          <Link to="/notices" className="big-tile">
            <span className="big-tile-icon" aria-hidden>📢</span>
            <span className="big-tile-text"><b>공지</b>{notices[0] && <span className="ellipsis">{notices[0].title}</span>}</span>
            {isLocked('notices') && <span className="soon-dot lock-dot">🔒</span>}
          </Link>
          <Link to="/events" className="big-tile">
            <span className="big-tile-icon" aria-hidden>📅</span>
            <span className="big-tile-text"><b>모임·행사</b>{events[0] && <span className="ellipsis">{formatEventTime(events[0].starts_at)} {events[0].title}</span>}</span>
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

      {(!big || isAdmin) && <div className="stat-grid">
        {!big && <Link to="/dues" className="card stat">
          <span className="stat-label">내 미납 회비</span>
          <span className="stat-value">{unpaid === null ? '…' : formatWon(unpaid)}</span>
        </Link>}
        {isAdmin && (
          <Link to="/admin?tab=dues" className="card stat">
            <span className="stat-label">회비 규칙</span>
            <span className="stat-value small-value">금액 정하기·부과 →</span>
          </Link>
        )}
        {isAdmin && (
          <Link to="/finance?view=import" className="card stat">
            <span className="stat-label">통장 내역</span>
            <span className="stat-value small-value">올리기·입금 매칭 →</span>
          </Link>
        )}
        {isAdmin && (
          <Link to="/admin" className="card stat stat-accent">
            <span className="stat-label">가입 승인 대기</span>
            <span className="stat-value">{pendingCount === null ? '…' : `${pendingCount}명`}</span>
          </Link>
        )}
      </div>}

      <HandoverNotice />
      <BirthdayBoard />
      <UnpaidBoard />

      {!big && <div className="two-col">
        <section className="card">
          <div className="card-head"><h3>공지</h3><Link to="/notices" className="small">전체 보기</Link></div>
          {notices.length === 0 ? <p className="muted">등록된 공지가 없습니다.</p> : (
            <ul className="list">
              {notices.map((n) => (
                <li key={n.id} className="list-item">
                  <Link to="/notices" className="ellipsis">{n.is_pinned && '📌 '}{n.title}</Link>
                  <span className="muted small nowrap">{formatDate(n.published_at)}</span>
                </li>
              ))}
            </ul>
          )}
        </section>
        <section className="card">
          <div className="card-head"><h3>다가오는 행사</h3><Link to="/events" className="small">전체 보기</Link></div>
          {events.length === 0 ? <p className="muted">예정된 행사가 없습니다.</p> : (
            <ul className="list">
              {events.map((e) => (
                <li key={e.id} className="list-item">
                  <Link to="/events" className="ellipsis"><b>{e.title}</b></Link>
                  <span className="muted small nowrap">{formatEventTime(e.starts_at)}</span>
                </li>
              ))}
            </ul>
          )}
        </section>
      </div>}

      <section className="card">
        <div className="card-head"><h3>알림</h3><Link to="/notifications" className="small">전체 보기</Link></div>
        {notifications.length === 0 ? (
          <p className="muted">새 알림이 없습니다.</p>
        ) : (
          <ul className="list">
            {notifications.map((n) => (
              <li key={n.id} className={`list-item ${n.read_at ? 'is-read' : ''}`}>
                <div>
                  {n.link ? (
                    <Link to={n.link} onClick={async (ev) => {
                      if (n.read_at) return
                      ev.preventDefault()
                      await markRead(n.id)
                      navigate(n.link!)
                    }}><b>{n.title}</b></Link>
                  ) : <b>{n.title}</b>}
                  {n.body && <p className="small">{n.body}</p>}
                  <span className="muted small">{formatDateTime(n.created_at)}</span>
                </div>
                {!n.read_at && (
                  <button type="button" className="btn btn-ghost btn-sm" onClick={() => markRead(n.id)}>읽음</button>
                )}
              </li>
            ))}
          </ul>
        )}
      </section>

      {!big && <section className="card">
        <h3>바로가기</h3>
        <div className="menu-grid">
          {MENU.filter((m) => m.path !== '/').map((m) => (
            <Link key={m.path} to={m.path} className="menu-tile">
              <span className="menu-tile-icon" aria-hidden>{m.icon}</span>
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
    if (!policies && !anyPolicy) todo.push(`${y}년 ${t.name}: 금액이 아직 정해지지 않았습니다.`)
    else if (!assessed) todo.push(`${m}월 ${t.name}: 아직 회원에게 부과하지 않았습니다.`)
  }
  return todo
}
