import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { MENU } from '../lib/menu'
import { hasPermission, ROLE_DESCRIPTION } from '../lib/roles'
import { formatDateTime, formatWon } from '../lib/format'
import type { NotificationRow } from '../lib/types'
import { RoleBadge } from '../components/RoleBadge'

export function DashboardPage() {
  const { member, role } = useAuth()
  const [unpaid, setUnpaid] = useState<number | null>(null)
  const [pendingCount, setPendingCount] = useState<number | null>(null)
  const [notifications, setNotifications] = useState<NotificationRow[]>([])
  const isAdmin = hasPermission(role, 'admin')

  useEffect(() => {
    if (!member) return
    // 내 미납 회비: RLS 때문에 일반회원은 본인 부과 건만 조회된다
    supabase
      .from('dues_assessments')
      .select('amount, paid_amount, status')
      .eq('member_id', member.id)
      .in('status', ['unpaid', 'partial'])
      .then(({ data }) => {
        setUnpaid((data ?? []).reduce((s, a) => s + (a.amount - a.paid_amount), 0))
      })

    supabase
      .from('notifications')
      .select('id, title, body, link, read_at, created_at')
      .order('created_at', { ascending: false })
      .limit(5)
      .then(({ data }) => setNotifications((data as NotificationRow[]) ?? []))

    if (isAdmin) {
      supabase
        .from('members')
        .select('id', { count: 'exact', head: true })
        .eq('status', 'pending')
        .is('deleted_at', null)
        .then(({ count }) => setPendingCount(count ?? 0))
    }
  }, [member, isAdmin])

  async function markRead(id: string) {
    await supabase.rpc('mark_notification_read', { p_notification_id: id })
    setNotifications((list) => list.map((n) => (n.id === id ? { ...n, read_at: new Date().toISOString() } : n)))
  }

  return (
    <div className="page">
      <section className="card hello">
        <div>
          <h2>{member?.name}님, 안녕하세요 👋</h2>
          <p className="muted">{member?.cohort ? `${member.cohort} ` : ''}{member?.class_name ?? ''}</p>
        </div>
        <div className="hello-role">
          <RoleBadge role={role} />
          {role && <p className="muted small">{ROLE_DESCRIPTION[role]}</p>}
        </div>
      </section>

      <div className="stat-grid">
        <Link to="/dues" className="card stat">
          <span className="stat-label">내 미납 회비</span>
          <span className="stat-value">{unpaid === null ? '…' : formatWon(unpaid)}</span>
        </Link>
        {isAdmin && (
          <Link to="/admin" className="card stat stat-accent">
            <span className="stat-label">가입 승인 대기</span>
            <span className="stat-value">{pendingCount === null ? '…' : `${pendingCount}명`}</span>
          </Link>
        )}
      </div>

      <section className="card">
        <h3>알림</h3>
        {notifications.length === 0 ? (
          <p className="muted">새 알림이 없습니다.</p>
        ) : (
          <ul className="list">
            {notifications.map((n) => (
              <li key={n.id} className={`list-item ${n.read_at ? 'is-read' : ''}`}>
                <div>
                  <b>{n.title}</b>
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

      <section className="card">
        <h3>바로가기</h3>
        <div className="menu-grid">
          {MENU.filter((m) => m.path !== '/').map((m) => (
            <Link key={m.path} to={m.path} className="menu-tile">
              <span className="menu-tile-icon" aria-hidden>{m.icon}</span>
              <span>{m.label}</span>
              {m.comingSoon && <span className="soon-dot">준비 중</span>}
            </Link>
          ))}
        </div>
      </section>
    </div>
  )
}
