import { useState } from 'react'
import type { MenuItem } from '../lib/menu'
import { AdminButton } from '../components/AdminButton'
import { MenuIcon } from '../components/MenuIcon'

export function ComingSoonPage({ item }: { item: MenuItem }) {
  const [clicked, setClicked] = useState<string | null>(null)
  const info = item.comingSoon!
  return (
    <div className="page">
      {info.actions && info.actions.length > 0 && (
        <div className="toolbar">
          {info.actions.map((a) => (
            <AdminButton key={a.label} requires={a.requires} onClick={() => setClicked(a.label)}>
              {a.label}
            </AdminButton>
          ))}
        </div>
      )}
      {clicked && <div className="alert alert-info">“{clicked}” 기능은 {info.phase}에서 제공될 예정입니다.</div>}
      <section className="card coming-soon">
        <div className="coming-soon-icon"><MenuIcon path={item.path} size={40} /></div>
        <h2>{item.label} · 준비 중</h2>
        <p>{info.description}</p>
        <span className="badge">{info.phase} 예정</span>
      </section>
    </div>
  )
}
