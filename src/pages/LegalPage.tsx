import { useEffect } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { LEGAL, privacySections, termsSections } from '../lib/legal'

/** 이용약관 / 개인정보처리방침 (로그인 없이 볼 수 있음) */
export function LegalPage({ kind }: { kind: 'terms' | 'privacy' }) {
  const navigate = useNavigate()
  const title = kind === 'terms' ? '이용약관' : '개인정보처리방침'
  const sections = kind === 'terms' ? termsSections() : privacySections()

  useEffect(() => {
    document.title = `${title} · ${LEGAL.serviceName}`
    window.scrollTo(0, 0)
  }, [title])

  return (
    <div className="legal-page">
      <header className="legal-head">
        <button type="button" className="link-btn" onClick={() => (window.history.length > 1 ? navigate(-1) : navigate('/'))}>
          ← 돌아가기
        </button>
        <h1>{title}</h1>
        <p className="muted small">{LEGAL.serviceName} · 시행일 {LEGAL.effectiveDate}</p>
      </header>
      {sections.map((s) => (
        <section key={s.title} className="legal-section">
          <h2>{s.title}</h2>
          {s.body.map((b, i) =>
            Array.isArray(b)
              ? <ul key={i}>{b.map((li) => <li key={li}>{li}</li>)}</ul>
              : <p key={i}>{b}</p>,
          )}
        </section>
      ))}
      <LegalLinks />
    </div>
  )
}

/** 화면 아래에 붙이는 약관 링크 */
export function LegalLinks({ className = '' }: { className?: string }) {
  return (
    <p className={`legal-links small ${className}`}>
      <Link to="/terms">이용약관</Link>
      <span aria-hidden> | </span>
      <Link to="/privacy"><b>개인정보처리방침</b></Link>
      <span aria-hidden> | </span>
      <span className="muted">v{__APP_VERSION__}</span>
    </p>
  )
}
