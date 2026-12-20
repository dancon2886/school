import { Link } from 'react-router-dom'
import { LegalLinks } from './LegalPage'
import { MENU } from '../lib/menu'
import { useAuth } from '../lib/auth'
import { useMenuSettings } from '../lib/menuSettings'
import { EASY_MENU_LABEL, useDisplay } from '../lib/display'

/** 모바일 '전체' 탭: 모든 메뉴(모든 회원에게 동일하게 보임) */
export function MenuPage() {
  const { signOut } = useAuth()
  const { isLocked } = useMenuSettings()
  const { big } = useDisplay()
  return (
    <div className="page">
      <div className="menu-grid menu-grid-lg">
        {MENU.map((m) => (
          <Link key={m.path} to={m.path} className="menu-tile card">
            <span className="menu-tile-icon" aria-hidden>{m.icon}</span>
            <span>{(big && EASY_MENU_LABEL[m.path]) || m.label}</span>
            {m.comingSoon ? <span className="soon-dot">준비 중</span> : isLocked(m.key) && <span className="soon-dot lock-dot">🔒</span>}
          </Link>
        ))}
        <Link to="/me" className="menu-tile card">
          <span className="menu-tile-icon" aria-hidden>🙂</span>
          <span>내 정보</span>
        </Link>
        <Link to="/plan" className="menu-tile card">
          <span className="menu-tile-icon" aria-hidden>💎</span>
          <span>요금제·쿠폰</span>
        </Link>
      </div>
      <button type="button" className="btn btn-ghost btn-block" onClick={signOut}>로그아웃</button>
      <LegalLinks className="center-text" />
    </div>
  )
}
