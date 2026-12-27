import { Link } from 'react-router-dom'
import { LegalLinks } from './LegalPage'
import { MENU, type MenuItem } from '../lib/menu'
import { useAuth } from '../lib/auth'
import { useMenuSettings } from '../lib/menuSettings'
import { EASY_MENU_LABEL, useDisplay } from '../lib/display'
import { MenuIcon } from '../components/MenuIcon'

/** 전체 메뉴 묶음(홈은 하단 탭에 있으므로 뺀다). 여기 없는 메뉴는 「운영」 끝에 붙는다 */
const GROUPS: [string, string[]][] = [
  ['소식·모임', ['/notices', '/events', '/polls', '/suggestions', '/condolences', '/albums']],
  ['회원·회비', ['/members', '/dues', '/finance', '/reports']],
  ['운영', ['/bylaws', '/meetings', '/admin']],
]

/** 모바일 '전체' 탭: 모든 메뉴(모든 회원에게 동일하게 보임) */
export function MenuPage() {
  const { signOut } = useAuth()
  const { isLocked } = useMenuSettings()
  const { big } = useDisplay()
  const grouped = new Set(GROUPS.flatMap(([, paths]) => paths))
  const rest = MENU.filter((m) => m.path !== '/' && !grouped.has(m.path))

  const tile = (m: Pick<MenuItem, 'path' | 'label' | 'key' | 'comingSoon'>) => (
    <Link key={m.path} to={m.path} className="menu-tile">
      <span className="menu-tile-icon"><MenuIcon path={m.path} size={24} /></span>
      <span className="menu-tile-label">{(big && EASY_MENU_LABEL[m.path]) || m.label}</span>
      {m.comingSoon ? <span className="soon-dot">준비 중</span> : m.key && isLocked(m.key) && <span className="soon-dot lock-dot">🔒</span>}
    </Link>
  )

  return (
    <div className="page">
      {GROUPS.map(([title, paths], i) => {
        const items = [...paths.map((p) => MENU.find((m) => m.path === p)).filter((m): m is MenuItem => !!m), ...(i === GROUPS.length - 1 ? rest : [])]
        return (
          <section key={title} className="menu-group" aria-label={title}>
            <h2 className="menu-group-title">{title}</h2>
            <div className="menu-grid">{items.map(tile)}</div>
          </section>
        )
      })}
      <section className="menu-group" aria-label="내 정보">
        <h2 className="menu-group-title">나</h2>
        <div className="menu-grid">
          {tile({ path: '/me', label: '내 정보' })}
          {tile({ path: '/plan', label: '요금제·쿠폰' })}
        </div>
      </section>
      <button type="button" className="btn btn-ghost btn-block" onClick={signOut}>로그아웃</button>
      <LegalLinks className="center-text" />
    </div>
  )
}
