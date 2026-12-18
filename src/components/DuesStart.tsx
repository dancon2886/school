import { useState } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage } from '../lib/format'
import { currentMonth, currentYear, monthText } from '../lib/dues'
import { AdminButton } from './AdminButton'

/** 'YYYY-MM' (input type=month 값) ↔ 'YYYY-MM-01' */
export const toMonthInput = (d: string | null | undefined) => (d ? d.slice(0, 7) : '')
export const thisMonthInput = (offset = 0) => {
  const t = currentYear() * 12 + (currentMonth() - 1) + offset
  return `${Math.floor(t / 12)}-${String((t % 12) + 1).padStart(2, '0')}`
}

/** 업데이트 SQL(20261224) 전이면 true */
export function isMissingStartFn(err: { code?: string; message?: string } | null): boolean {
  return !!err && (err.code === 'PGRST202' || /set_member_dues_start/.test(err.message ?? ''))
}

/** 회비 시작 달 저장. 반환: 지운 부과 건 수 */
export async function saveDuesStart(memberId: string, month: string | null): Promise<{ removed: number; error: string | null; missing: boolean }> {
  const { data, error } = await supabase.rpc('set_member_dues_start', { p_member_id: memberId, p_month: month ? `${month}-01` : null })
  if (error) return { removed: 0, error: errorMessage(error), missing: isMissingStartFn(error) }
  return { removed: (data as number) ?? 0, error: null, missing: false }
}

/**
 * 회원 한 명의 "회비 시작 달". 이 달 이전에는 회비를 부과하지 않는다(가입 전).
 * 비워 두면 처음부터 회원.
 */
export function DuesStartBox({ memberId, memberName, start, onChanged }: {
  memberId: string
  memberName: string
  start: string | null
  onChanged: () => void
}) {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const [editing, setEditing] = useState(false)
  const [value, setValue] = useState(toMonthInput(start) || thisMonthInput())
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)

  async function save(month: string | null) {
    const label = month ? monthText(`${month}-01`) : '처음부터'
    if (!confirm(month
      ? `${memberName} 님의 회비를 ${label}부터 받습니다.\n그 전 달의 '한 푼도 안 낸' 회비는 지워집니다. (낸 돈이 있는 건은 그대로)`
      : `${memberName} 님을 처음부터 회원으로 바꿉니다.\n빈 달의 회비는 「회비 규칙 → 회원에게 부과하기」를 다시 누르면 생깁니다.`)) return
    setBusy(true)
    setMsg(null)
    const r = await saveDuesStart(memberId, month)
    setBusy(false)
    if (r.error) {
      return setMsg({ ok: false, text: r.missing ? '이 기능을 쓰려면 업데이트 SQL(20261224000100_dues_start_month.sql)을 실행하세요.' : r.error })
    }
    setEditing(false)
    setMsg({ ok: true, text: `저장했습니다.${r.removed ? ` 가입 전 회비 ${r.removed}건을 지웠습니다.` : ''}` })
    onChanged()
  }

  return (
    <div className="dues-start">
      <div className="card-head">
        <span className="small"><b>회비 시작 달</b> {start ? `${monthText(start)}부터 (그 전은 가입 전)` : '처음부터 회원'}</span>
        {!editing && <AdminButton variant="secondary" className="btn-sm" onClick={() => setEditing(true)}>바꾸기</AdminButton>}
      </div>
      {msg && <div className={`alert ${msg.ok ? 'alert-info' : 'alert-error'}`}>{msg.text}</div>}
      {editing && isAdmin && (
        <div className="btn-row">
          <input type="month" value={value} onChange={(e) => setValue(e.target.value)} aria-label="회비 시작 달" style={{ width: 'auto' }} />
          <button type="button" className="btn btn-primary btn-sm" disabled={busy || !value} onClick={() => save(value)}>이 달부터</button>
          <button type="button" className="btn btn-ghost btn-sm" disabled={busy} onClick={() => save(null)}>처음부터 회원</button>
          <button type="button" className="btn btn-ghost btn-sm" onClick={() => setEditing(false)}>취소</button>
        </div>
      )}
    </div>
  )
}
