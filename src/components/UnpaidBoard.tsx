import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { formatWon } from '../lib/format'

interface Board {
  mode: 'off' | 'masked' | 'full'
  names_shown?: boolean
  total?: number
  count?: number
  items?: { name: string; cohort: string | null; amount: number; count: number; is_me: boolean }[]
}

const FIRST = 10

/** 홈 화면: 전체 회비 미납 현황. 관리자가 [관리자 설정 → 모임 정보]에서 켰을 때만 보인다 */
export function UnpaidBoard() {
  const [board, setBoard] = useState<Board | null>(null)
  const [all, setAll] = useState(false)

  useEffect(() => {
    let alive = true
    // 업데이트 SQL(20261231) 전이거나 꺼져 있으면 아무것도 보여주지 않는다
    void supabase.rpc('get_unpaid_board').then(({ data, error }) => {
      if (alive && !error && data) setBoard(data as Board)
    })
    return () => { alive = false }
  }, [])

  if (!board || board.mode === 'off') return null
  const items = board.items ?? []
  const shown = all ? items : items.slice(0, FIRST)

  return (
    <section className="card unpaid-board">
      <div className="card-head">
        <h3>회비 미납 현황</h3>
        <Link to="/dues" className="small">회비 보기</Link>
      </div>
      {items.length === 0 ? (
        <p className="ok-text">지금 미납한 회원이 없습니다 🎉</p>
      ) : (
        <>
          <p className="small">
            미납 <b>{board.count}명</b> · 합계 <b>{formatWon(board.total ?? 0)}</b>
            {!board.names_shown && <span className="muted"> · 이름은 가려서 보여 줍니다</span>}
          </p>
          <ul className="list compact">
            {shown.map((r, i) => (
              <li key={i} className={`list-item ${r.is_me ? 'is-me' : ''}`}>
                <span>
                  <b>{r.name}</b> {r.is_me && <span className="badge">나</span>}
                  {r.cohort && <span className="muted small"> {r.cohort}</span>}
                  <span className="muted small"> · {r.count}건</span>
                </span>
                <span className="money expense nowrap">{formatWon(r.amount)}</span>
              </li>
            ))}
          </ul>
          {items.length > FIRST && (
            <button type="button" className="link-btn small" onClick={() => setAll((v) => !v)}>
              {all ? '접기' : `${items.length - FIRST}명 더 보기`}
            </button>
          )}
          <p className="muted small">지금까지 낼 때가 된 회비 기준입니다(다음 달 이후 회비·면제는 빼고). 입금했는데 남아 있다면 총무에게 알려 주세요.</p>
        </>
      )}
    </section>
  )
}
