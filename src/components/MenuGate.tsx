import type { ReactNode } from 'react'
import { useMenuSettings, visibilityLabel, type MenuKey } from '../lib/menuSettings'

/**
 * 메뉴 공개 범위 밖이면 안내만 보여준다.
 * (실제 차단은 DB 규칙이 하므로, 이 화면을 우회해도 데이터는 오지 않는다)
 */
export function MenuGate({ menuKey, children }: { menuKey: MenuKey; children: ReactNode }) {
  const { canView, settings, loaded } = useMenuSettings()
  if (!loaded) return <p className="muted">불러오는 중…</p>
  if (canView(menuKey)) return <>{children}</>
  return (
    <div className="page">
      <section className="card coming-soon">
        <div className="coming-soon-icon" aria-hidden>🔒</div>
        <h2>공개 범위가 제한된 메뉴입니다</h2>
        <p>이 메뉴는 운영진 설정에 따라 <b>{visibilityLabel(settings[menuKey])}</b>에게만 공개되어 있습니다.</p>
      </section>
    </div>
  )
}
