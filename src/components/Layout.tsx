import { NavLink, Outlet, useLocation } from 'react-router-dom'
import { useAuth } from '../lib/auth'
import { BOTTOM_TABS, MENU } from '../lib/menu'
import { APP_NAME } from '../lib/supabase'
import { RoleBadge } from './RoleBadge'
import { useMenuSettings } from '../lib/menuSettings'

export function Layout() {
  const { member, role, signOut } = useAuth()
  const { isLocked } = useMenuSettings()
  const location = useLocation()
  const current = MENU.find((m) => m.path === location.pathname || (m.path !== '/' && location.pathname.startsWith(m.path + '/')))
  const title = current?.label ?? (location.pathname === '/me' ? '내 정보' : location.pathname === '/menu' ? '전체 메뉴' : APP_NAME)

  return (
    <div className="app-shell">
      {/* PC: 사이드바 */}
      <aside className="sidebar" aria-label="주 메뉴">
        <div className="sidebar-brand">
          <img src="/favicon.svg" alt="" width={32} height={32} />
          <span>{APP_NAME}</span>
        </div>
        <nav>
          {MENU.map((m) => (
            <NavLink key={m.path} to={m.path} end={m.path === '/'} className="side-link">
              <span className="side-icon" aria-hidden>{m.icon}</span>
              {m.label}
              {m.comingSoon ? <span className="soon-dot">준비 중</span> : isLocked(m.key) && <span className="soon-dot lock-dot">🔒</span>}
            </NavLink>
          ))}
        </nav>
        <div className="sidebar-footer">
          <NavLink to="/me" className="side-link">
            <span className="side-icon" aria-hidden>🙂</span>
            {member?.name ?? '내 정보'} <RoleBadge role={role} />
          </NavLink>
          <button type="button" className="btn btn-ghost btn-block" onClick={signOut}>로그아웃</button>
        </div>
      </aside>

      <div className="main-col">
        {/* 모바일: 상단 바 */}
        <header className="topbar">
          <h1 className="topbar-title">{title}</h1>
          <div className="topbar-actions">
            <RoleBadge role={role} />
            <NavLink to="/me" className="icon-btn" aria-label="내 정보">🙂</NavLink>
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
              <span className="tab-icon" aria-hidden>{m.icon}</span>
              <span className="tab-label">{m.label}</span>
            </NavLink>
          )
        })}
        <NavLink to="/menu" className="tab">
          <span className="tab-icon" aria-hidden>☰</span>
          <span className="tab-label">전체</span>
        </NavLink>
      </nav>
    </div>
  )
}
