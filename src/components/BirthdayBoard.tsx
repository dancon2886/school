import { useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'
import { currentMonth, currentYear } from '../lib/dues'

interface Item {
  name: string
  cohort: string | null
  date: string
  lunar: boolean
  birth_month: number
  birth_day: number
  is_me: boolean
  is_today: boolean
  hidden: boolean
}

const WEEK = ['일', '월', '화', '수', '목', '금', '토']
function dayText(d: string): string {
  const [y, m, day] = d.split('-').map(Number)
  return `${m}월 ${day}일(${WEEK[new Date(y, m - 1, day).getDay()]})`
}

/** 홈 화면: 이번 달 생일. 오늘 생일이면 강조, 내 생일이면 축하 인사 */
export function BirthdayBoard() {
  const [items, setItems] = useState<Item[] | null>(null)
  const month = currentMonth()

  useEffect(() => {
    let alive = true
    // 업데이트 SQL(20270102) 전이거나 관리자가 꺼 두면 아무것도 보여주지 않는다
    void supabase.rpc('get_month_birthdays', { p_year: currentYear(), p_month: month }).then(({ data, error }) => {
      if (!alive || error || !data) return
      const d = data as { enabled: boolean; items: Item[] }
      setItems(d.items ?? [])
    })
    return () => { alive = false }
  }, [month])

  if (!items || items.length === 0) return null
  const mine = items.find((i) => i.is_me && i.is_today)

  return (
    <>
      {mine && (
        <section className="card birthday-hello" role="status">
          <span className="birthday-hello-icon" aria-hidden>🎂</span>
          <div><b>{mine.name}님, 생일 축하합니다!</b><p className="small">오늘 하루 행복하게 보내세요 🎉</p></div>
        </section>
      )}
      <section className="card birthday-board">
        <div className="card-head"><h3>🎂 {month}월 생일</h3><span className="muted small">{items.length}명</span></div>
        <ul className="list compact">
          {items.map((i, k) => (
            <li key={k} className={`list-item ${i.is_today ? 'is-today' : ''}`}>
              <span>
                <b>{i.name}</b>
                {i.is_me && <span className="badge">나</span>}
                {i.cohort && <span className="muted small"> {i.cohort}</span>}
                {i.hidden && <span className="muted small"> · 비공개(운영진만 봄)</span>}
              </span>
              <span className="small nowrap">
                {i.is_today ? <b className="today-badge">오늘 🎉</b> : dayText(i.date)}
                {i.lunar && <span className="muted"> · 음력 {i.birth_month}.{i.birth_day}</span>}
              </span>
            </li>
          ))}
        </ul>
      </section>
    </>
  )
}
