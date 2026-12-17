import { useEffect, useState } from 'react'
import { useParams } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { formatDate, formatDateTime, formatWon } from '../lib/format'
import { assessmentTitle, dueNow, periodMonth, remaining, SHOWN_LABEL, shownStatus, type AssessmentStatus } from '../lib/dues'

interface Item {
  type_name: string
  billing_cycle: 'monthly' | 'yearly' | 'once'
  sort_order: number
  fiscal_year: number
  period_label: string
  amount: number
  paid_amount: number
  status: AssessmentStatus
  due_date: string | null
}

interface LinkView {
  org_name: string
  member_name: string
  year: number
  items: Item[]
  expires_at: string
  generated_at: string
}

/**
 * 로그인 없이 링크로 보는 "내 회비 납부 현황". 어르신도 보기 쉽게 큰 글씨, 메뉴 없음.
 * 서버(get_dues_by_link)가 링크 열쇠를 확인하고 그 회원 것만 돌려준다.
 */
export function DuesLinkPage() {
  const { token = '' } = useParams()
  const [view, setView] = useState<LinkView | null>(null)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    void supabase.rpc('get_dues_by_link', { p_token: token }).then(({ data, error }) => {
      if (error) {
        return setError(error.code === 'PGRST202'
          ? '아직 준비 중인 기능입니다. 총무에게 문의하세요.'
          : '링크가 올바르지 않거나 만료되었습니다. 총무에게 새 링크를 요청하세요.')
      }
      setView(data as LinkView)
      document.title = `${(data as LinkView).org_name} 회비 납부 현황`
    })
  }, [token])

  if (error) {
    return (
      <div className="link-page">
        <section className="card link-card">
          <h1>🔗 링크를 열 수 없어요</h1>
          <p>{error}</p>
        </section>
      </div>
    )
  }
  if (!view) return <div className="link-page"><p className="muted">불러오는 중…</p></div>

  const due = view.items.reduce((s, a) => s + dueNow(a), 0)
  const upcoming = view.items.reduce((s, a) => s + remaining(a) - dueNow(a), 0)
  const monthlyTypes = [...new Set(view.items.filter((a) => a.fiscal_year === view.year && periodMonth(a) !== null).map((a) => a.type_name))]
  const others = view.items.filter((a) => !(a.fiscal_year === view.year && periodMonth(a) !== null))

  return (
    <div className="link-page">
      <header className="link-head">
        <span>{view.org_name}</span>
        <h1>{view.member_name} 님의 회비</h1>
      </header>

      <section className={`card link-card link-status ${due > 0 ? 'is-due' : 'is-clear'}`}>
        {due > 0 ? (
          <>
            <span className="link-status-label">지금까지 안 낸 회비</span>
            <b className="link-status-amount">{formatWon(due)}</b>
          </>
        ) : (
          <>
            <span className="link-status-label">✅ 지금까지 낼 회비를</span>
            <b className="link-status-amount">모두 냈어요</b>
          </>
        )}
        {upcoming > 0 && <span className="link-status-sub">앞으로 낼 회비(예정) {formatWon(upcoming)}</span>}
      </section>

      {monthlyTypes.map((name) => {
        const list = view.items.filter((a) => a.type_name === name && a.fiscal_year === view.year && periodMonth(a) !== null)
        const byMonth = new Map(list.map((a) => [periodMonth(a)!, a]))
        return (
          <section key={name} className="card link-card">
            <h2>{view.year}년 {name}</h2>
            <div className="link-months">
              {Array.from({ length: 12 }, (_, i) => i + 1).map((m) => {
                const a = byMonth.get(m)
                const st = a ? shownStatus(a) : 'none'
                const label = a ? SHOWN_LABEL[st as keyof typeof SHOWN_LABEL] : '-'
                return (
                  <div key={m} className={`link-month ms-${st}`} aria-label={`${m}월 ${a ? label : '부과 안 됨'}`}>
                    <span className="link-month-num">{m}월</span>
                    <span className="link-month-st">{a ? (a.status === 'paid' ? '✓ 냄' : label) : '-'}</span>
                  </div>
                )
              })}
            </div>
          </section>
        )
      })}

      {others.length > 0 && (
        <section className="card link-card">
          <h2>그 밖의 회비</h2>
          <ul className="link-list">
            {others.map((a, i) => (
              <li key={i}>
                <span>
                  <b>{assessmentTitle(a, a.type_name)}</b>
                  <span className="muted"> {formatWon(a.amount)}{a.paid_amount > 0 && a.status !== 'paid' ? ` 중 ${formatWon(a.paid_amount)} 냄` : ''}{a.due_date ? ` · ${formatDate(a.due_date)}까지` : ''}</span>
                </span>
                <span className={`badge badge-dues-${shownStatus(a)}`}>{SHOWN_LABEL[shownStatus(a)]}</span>
              </li>
            ))}
          </ul>
        </section>
      )}

      {view.items.length === 0 && <section className="card link-card"><p>{view.year}년에 부과된 회비가 없습니다.</p></section>}

      <footer className="link-foot">
        <p>이미 냈는데 안 낸 것으로 보이면 총무에게 알려 주세요.</p>
        <p>{formatDateTime(view.generated_at)} 기준 · 이 링크는 {view.member_name} 님 전용입니다. 다른 사람에게 보내지 마세요. ({formatDate(view.expires_at)}까지 열림)</p>
      </footer>
    </div>
  )
}
