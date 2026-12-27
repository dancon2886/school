import { useEffect, useState } from 'react'
import { useAutoMonthlyDues } from '../lib/autoDues'
import { LegalLinks } from '../pages/LegalPage'
import { NavLink, Outlet, useLocation } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useOrg } from '../lib/org'
import { useAuth } from '../lib/auth'
import { BOTTOM_TABS, MENU } from '../lib/menu'
import { RoleBadge } from './RoleBadge'
import { onNotificationsChanged } from '../lib/notifications'
import { useMenuSettings } from '../lib/menuSettings'
import { EASY_MENU_LABEL, useDisplay } from '../lib/display'
import { TextSizeButton } from './TextSize'
import { OrgSwitcher } from './OrgPicker'
import { MenuIcon } from './MenuIcon'

export function Layout() {
  const { member, role, signOut } = useAuth()
  const { isLocked } = useMenuSettings()
  const org = useOrg()
  const location = useLocation()
  const { big } = useDisplay()
  const label = (m: { path: string; label: string }) => (big && EASY_MENU_LABEL[m.path]) || m.label
  const current = MENU.find((m) => m.path === location.pathname || (m.path !== '/' && location.pathname.startsWith(m.path + '/')))
  const title = (current && label(current)) ?? (location.pathname === '/me' ? '내 정보' : location.pathname === '/menu' ? '전체 메뉴' : location.pathname === '/notifications' ? '알림' : location.pathname === '/handover' ? '운영진 넘겨주기' : location.pathname === '/plan' ? '요금제·쿠폰' : org.org_name)
  const unread = useUnreadCount(member?.id, location.pathname)
  useAutoMonthlyDues(member?.id)

  return (
    <div className="app-shell">
      {/* PC: 사이드바 */}
      <aside className="sidebar" aria-label="주 메뉴">
        <div className="sidebar-brand">
          <img src="/favicon.svg" alt="" width={32} height={32} />
          <span>{org.org_name}</span>
        </div>
        <OrgSwitcher className="side-org-switch" />
        <nav>
          {MENU.map((m) => (
            <NavLink key={m.path} to={m.path} end={m.path === '/'} className="side-link">
              <span className="side-icon"><MenuIcon path={m.path} size={20} /></span>
              {label(m)}
              {m.comingSoon ? <span className="soon-dot">준비 중</span> : isLocked(m.key) && <span className="soon-dot lock-dot">🔒</span>}
            </NavLink>
          ))}
        </nav>
        <div className="sidebar-footer">
          <NavLink to="/me" className="side-link">
            <span className="side-icon"><MenuIcon path="/me" size={20} /></span>
            {member?.name ?? '내 정보'} <RoleBadge role={role} />
          </NavLink>
          <NavLink to="/plan" className="side-link">
            <span className="side-icon"><MenuIcon path="/plan" size={20} /></span>
            요금제·쿠폰
          </NavLink>
          <TextSizeButton className="btn btn-ghost btn-block" withText />
          <button type="button" className="btn btn-ghost btn-block" onClick={signOut}>로그아웃</button>
          <LegalLinks />
        </div>
      </aside>

      <div className="main-col">
        {/* 모바일: 상단 바 */}
        <header className="topbar">
          <h1 className="topbar-title">{title}</h1>
          <div className="topbar-actions">
            {!big && <RoleBadge role={role} />}
            <TextSizeButton />
            <NavLink to="/notifications" className="icon-btn bell-btn" aria-label={unread ? `알림 ${unread}개 안 읽음` : '알림'}>
              <MenuIcon path="/notifications" size={20} />{unread > 0 && <span className="bell-count" aria-hidden>{unread > 99 ? '99+' : unread}</span>}
            </NavLink>
            <NavLink to="/me" className="icon-btn avatar-btn" aria-label="내 정보">{member?.name?.trim().charAt(0) || <MenuIcon path="/me" size={20} />}</NavLink>
          </div>
        </header>

        <main className="content">
          <Outlet />
        </main>
      </div>

      {/* 모바일: 하단 탭 */}
      <nav className="bottom-tabs" aria-label="하단 메뉴">
        {BOTTOM_TABS.map((path) => {
          const m = MENU.find((x) => x.path === path)!
          return (
            <NavLink key={path} to={path} end={path === '/'} className="tab">
              <span className="tab-icon"><MenuIcon path={m.path} /></span>
              <span className="tab-label">{label(m)}</span>
            </NavLink>
          )
        })}
        <NavLink to="/menu" className="tab">
          <span className="tab-icon"><MenuIcon path="/menu" /></span>
          <span className="tab-label">전체</span>
        </NavLink>
      </nav>
    </div>
  )
}

/** 안 읽은 알림 수. 화면을 옮길 때마다, 그리고 앱으로 돌아올 때 다시 센다 */
function useUnreadCount(memberId: string | undefined, path: string): number {
  const [count, setCount] = useState(0)
  useEffect(() => {
    if (!memberId) return
    let alive = true
    const check = () => {
      void supabase.from('notifications').select('id', { count: 'exact', head: true }).is('read_at', null)
        .then(({ count }) => { if (alive) setCount(count ?? 0) })
    }
    check()
    const onVisible = () => { if (document.visibilityState === 'visible') check() }
    document.addEventListener('visibilitychange', onVisible)
    const off = onNotificationsChanged(check)
    return () => {
      alive = false
      off()
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [memberId, path])
  return count
}
