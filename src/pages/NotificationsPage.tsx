import { useCallback, useEffect, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { errorMessage, formatDateTime } from '../lib/format'
import type { NotificationRow } from '../lib/types'
import { notifyNotificationsChanged } from '../lib/notifications'

/** 내 알림 전체. 누르면 읽음 처리 후 관련 화면으로 이동 */
export function NotificationsPage() {
  const navigate = useNavigate()
  const [rows, setRows] = useState<NotificationRow[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  const load = useCallback(async () => {
    const { data, error } = await supabase
      .from('notifications')
      .select('id, title, body, link, read_at, created_at')
      .order('created_at', { ascending: false })
      .limit(100)
    setLoading(false)
    if (error) return setError(errorMessage(error))
    setRows((data as NotificationRow[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  async function markRead(id: string) {
    await supabase.rpc('mark_notification_read', { p_notification_id: id })
    setRows((list) => list.map((n) => (n.id === id ? { ...n, read_at: n.read_at ?? new Date().toISOString() } : n)))
    notifyNotificationsChanged()
  }

  async function open(n: NotificationRow) {
    if (!n.read_at) await markRead(n.id)
    if (n.link) navigate(n.link)
  }

  async function readAll() {
    const unread = rows.filter((n) => !n.read_at)
    await Promise.all(unread.map((n) => supabase.rpc('mark_notification_read', { p_notification_id: n.id })))
    await load()
    notifyNotificationsChanged()
  }

  async function remove(id: string) {
    const { error } = await supabase.from('notifications').delete().eq('id', id)
    if (error) return setError(errorMessage(error))
    setRows((list) => list.filter((n) => n.id !== id))
    notifyNotificationsChanged()
  }

  const unreadCount = rows.filter((n) => !n.read_at).length

  return (
    <div className="page">
      <section className="card">
        <div className="card-head">
          <h3>알림 {unreadCount > 0 && <span className="badge badge-dues-unpaid">안 읽음 {unreadCount}</span>}</h3>
          {unreadCount > 0 && <button type="button" className="btn btn-ghost btn-sm" onClick={readAll}>모두 읽음</button>}
        </div>
        {error && <div className="alert alert-error">{error}</div>}
        {loading ? <p className="muted">불러오는 중…</p> : rows.length === 0 ? <p className="muted">알림이 없습니다.</p> : (
          <ul className="list">
            {rows.map((n) => (
              <li key={n.id} className={`list-item ${n.read_at ? 'is-read' : 'is-unread'}`}>
                <button type="button" className="notif-body" onClick={() => open(n)}>
                  <b>{!n.read_at && <span className="unread-dot" aria-label="안 읽음" />}{n.title}</b>
                  {n.body && <span className="small">{n.body}</span>}
                  <span className="muted small">{formatDateTime(n.created_at)}{n.link && ' · 눌러서 보기 →'}</span>
                </button>
                <button type="button" className="btn btn-ghost btn-sm" onClick={() => remove(n.id)} aria-label="알림 지우기">지우기</button>
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  )
}
