import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate, formatDateTime, formatWon } from '../lib/format'
import { currentYear, parseWon, type DuesPolicy, type DuesType } from '../lib/dues'
import { AdminButton } from './AdminButton'
import { YearPicker } from './YearPicker'

interface TypeStat {
  assessed: number
  /** 아직 한 푼도 안 냈고 면제도 아닌 부과 건(금액 일괄 변경 대상) */
  untouched: { id: string; amount: number }[]
}

/**
 * 회비 규칙: 회비 종류별로 연도마다 금액·납부기한을 정하고, 회원 전원에게 부과한다.
 * 금액을 바꾸면 이전 금액은 변경 이력으로 남는다(revise_dues_policy).
 */
export function DuesRules() {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const isStaff = hasPermission(role, 'staff')
  const [year, setYear] = useState(currentYear())
  const [types, setTypes] = useState<DuesType[]>([])
  const [policies, setPolicies] = useState<DuesPolicy[]>([])
  const [stats, setStats] = useState<Record<string, TypeStat>>({})
  const [memberCount, setMemberCount] = useState<number | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [info, setInfo] = useState<string | null>(null)
  const [editing, setEditing] = useState<string | null>(null)
  const [adding, setAdding] = useState(false)
  const [showHidden, setShowHidden] = useState(false)

  const load = useCallback(async () => {
    setLoading(true)
    const [t, p, a, m] = await Promise.all([
      supabase.from('dues_types').select('id, code, name, description, is_recurring, sort_order, is_active')
        .is('deleted_at', null).order('sort_order').order('created_at'),
      supabase.from('dues_policies').select('id, dues_type_id, fiscal_year, amount, due_date, note, change_reason, version, superseded_at, created_at')
        .eq('fiscal_year', year).is('deleted_at', null).order('version', { ascending: false }),
      supabase.from('dues_assessments').select('id, dues_type_id, amount, paid_amount, waived_at')
        .eq('fiscal_year', year).is('deleted_at', null),
      supabase.from('members').select('id', { count: 'exact', head: true }).eq('status', 'approved').is('deleted_at', null),
    ])
    setLoading(false)
    const err = t.error ?? p.error ?? a.error
    if (err) return setError(errorMessage(err))
    setTypes((t.data as DuesType[]) ?? [])
    setPolicies((p.data as DuesPolicy[]) ?? [])
    const s: Record<string, TypeStat> = {}
    for (const r of (a.data as { id: string; dues_type_id: string; amount: number; paid_amount: number; waived_at: string | null }[]) ?? []) {
      s[r.dues_type_id] ??= { assessed: 0, untouched: [] }
      s[r.dues_type_id].assessed++
      if (r.paid_amount === 0 && !r.waived_at) s[r.dues_type_id].untouched.push({ id: r.id, amount: r.amount })
    }
    setStats(s)
    setMemberCount(m.count ?? null)
  }, [year])

  useEffect(() => {
    void load()
  }, [load])

  async function assess(t: DuesType, pol: DuesPolicy) {
    const already = stats[t.id]?.assessed ?? 0
    const msg = already
      ? `${year}년 ${t.name}을(를) 아직 부과되지 않은 회원에게만 추가로 부과합니다. (이미 ${already}명 부과됨)`
      : `${year}년 ${t.name} ${formatWon(pol.amount)}을(를) 승인된 회원 전원에게 부과합니다.`
    if (!confirm(`${msg}\n계속할까요?`)) return
    setError(null)
    setInfo(null)
    const { data, error } = await supabase.rpc('generate_dues_assessments', { p_dues_type_id: t.id, p_fiscal_year: year })
    if (error) return setError(errorMessage(error))
    setInfo(data ? `${t.name}: ${data}명에게 부과했습니다.` : `${t.name}: 새로 부과할 회원이 없습니다(모두 부과됨).`)
    void load()
  }

  async function syncUnpaid(t: DuesType, pol: DuesPolicy) {
    const list = (stats[t.id]?.untouched ?? []).filter((r) => r.amount !== pol.amount)
    if (!list.length) return
    if (!confirm(`아직 한 푼도 내지 않은 ${list.length}명의 ${year}년 ${t.name}을(를) ${formatWon(pol.amount)}(으)로 바꿀까요?\n(일부라도 낸 회원과 면제된 회원은 그대로 둡니다)`)) return
    const { error } = await supabase.from('dues_assessments')
      .update({ amount: pol.amount, policy_id: pol.id, due_date: pol.due_date })
      .in('id', list.map((r) => r.id)).eq('paid_amount', 0).is('waived_at', null)
    if (error) return setError(errorMessage(error))
    setInfo(`${list.length}명의 부과 금액을 바꿨습니다.`)
    void load()
  }

  async function toggleActive(t: DuesType) {
    const { error } = await supabase.from('dues_types').update({ is_active: !t.is_active }).eq('id', t.id)
    if (error) return setError(errorMessage(error))
    void load()
  }

  const shown = types.filter((t) => t.is_active || showHidden)
  const hiddenCount = types.filter((t) => !t.is_active).length

  return (
    <>
      <section className="card">
        <div className="card-head">
          <h3>회비 규칙</h3>
          <YearPicker year={year} onChange={setYear} />
        </div>
        <p className="muted small">
          ① 회비 종류마다 그 해 <b>금액</b>을 정하고 → ② <b>회원에게 부과하기</b>를 누르면 승인된 회원 모두에게 납부할 회비가 생깁니다.
          금액을 바꾸면 이전 금액은 변경 이력으로 남습니다.
        </p>
        {!isAdmin && <p className="muted small">🔒 회비 규칙 변경은 관리자만 할 수 있습니다.</p>}
      </section>

      {error && <div className="alert alert-error">{error}</div>}
      {info && <div className="alert alert-info">{info}</div>}

      {loading ? <p className="muted">불러오는 중…</p> : shown.map((t) => {
        const history = policies.filter((p) => p.dues_type_id === t.id)
        const pol = history.find((p) => !p.superseded_at) ?? null
        const st = stats[t.id]
        const mismatched = pol ? (st?.untouched ?? []).filter((r) => r.amount !== pol.amount).length : 0
        return (
          <section key={t.id} className={`card dues-rule ${t.is_active ? '' : 'is-read'}`}>
            <div className="card-head">
              <div>
                <h3>{t.name} {!t.is_active && <span className="badge">숨김</span>}</h3>
                <span className="muted small">{t.is_recurring ? '매년 걷는 회비' : '필요할 때 걷는 회비'}{t.description ? ` · ${t.description}` : ''}</span>
              </div>
            </div>

            <div className="dues-rule-amount">
              {pol ? (
                <>
                  <span className="stat-value">{formatWon(pol.amount)}</span>
                  <span className="muted small">{year}년{pol.due_date ? ` · 납부기한 ${formatDate(pol.due_date)}` : ''}</span>
                </>
              ) : <span className="muted">{year}년 금액이 아직 정해지지 않았습니다.</span>}
            </div>
            {st && <p className="small">부과된 회원 <b>{st.assessed}명</b>{isStaff && memberCount !== null && ` / 승인 회원 ${memberCount}명`}</p>}

            {editing === t.id ? (
              <PolicyForm
                type={t}
                year={year}
                current={pol}
                onCancel={() => setEditing(null)}
                onSaved={(m) => { setEditing(null); setInfo(m); void load() }}
              />
            ) : (
              <div className="btn-row">
                <AdminButton variant={pol ? 'secondary' : 'primary'} onClick={() => setEditing(t.id)}>
                  {pol ? '금액 바꾸기' : '금액 정하기'}
                </AdminButton>
                {pol && <AdminButton onClick={() => assess(t, pol)}>회원에게 부과하기</AdminButton>}
                {mismatched > 0 && pol && (
                  <AdminButton variant="secondary" onClick={() => syncUnpaid(t, pol)}>미납 {mismatched}명 금액 맞추기</AdminButton>
                )}
              </div>
            )}

            {history.length > 1 && (
              <details className="history">
                <summary className="small">변경 이력 {history.length}건</summary>
                <ul className="list">
                  {history.map((h) => (
                    <li key={h.id} className="list-item small">
                      <span>v{h.version} · {formatWon(h.amount)} {h.superseded_at ? '' : <span className="badge">현재</span>}</span>
                      <span className="muted">{h.change_reason || '-'} · {formatDateTime(h.created_at)}</span>
                    </li>
                  ))}
                </ul>
              </details>
            )}

            {isAdmin && (
              <button type="button" className="link-btn small" onClick={() => toggleActive(t)}>
                {t.is_active ? '이 회비 종류 숨기기' : '다시 보이기'}
              </button>
            )}
          </section>
        )
      })}

      <div className="btn-row">
        <AdminButton variant="secondary" onClick={() => setAdding((v) => !v)}>+ 회비 종류 추가</AdminButton>
        {hiddenCount > 0 && (
          <button type="button" className="btn btn-ghost btn-sm" onClick={() => setShowHidden((v) => !v)}>
            {showHidden ? '숨긴 종류 감추기' : `숨긴 종류 ${hiddenCount}개 보기`}
          </button>
        )}
      </div>
      {adding && <TypeForm nextOrder={types.length + 1} onCancel={() => setAdding(false)} onSaved={() => { setAdding(false); void load() }} />}
    </>
  )
}

function PolicyForm({ type, year, current, onCancel, onSaved }: {
  type: DuesType
  year: number
  current: DuesPolicy | null
  onCancel: () => void
  onSaved: (message: string) => void
}) {
  const [amount, setAmount] = useState(current ? current.amount.toLocaleString('ko-KR') : '')
  const [dueDate, setDueDate] = useState(current?.due_date ?? '')
  const [reason, setReason] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    const n = parseWon(amount)
    if (n === null) return setError('금액을 숫자로 입력하세요.')
    if (current && !reason.trim()) return setError('바꾸는 이유를 적어 주세요(변경 이력에 남습니다).')
    setBusy(true)
    setError(null)
    const { error } = await supabase.rpc('revise_dues_policy', {
      p_dues_type_id: type.id,
      p_fiscal_year: year,
      p_amount: n,
      p_due_date: dueDate || null,
      p_change_reason: reason.trim() || (current ? null : '최초 설정'),
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved(`${year}년 ${type.name}: ${formatWon(n)}(으)로 정했습니다.${current ? '' : ' 이제 「회원에게 부과하기」를 누르세요.'}`)
  }

  return (
    <form className="inline-form" onSubmit={onSubmit}>
      {error && <div className="alert alert-error">{error}</div>}
      <div className="field-row">
        <label className="field"><span>{year}년 금액(원) *</span>
          <input required inputMode="numeric" value={amount} placeholder="예: 50000"
            onChange={(e) => { const n = parseWon(e.target.value); setAmount(n === null ? '' : n.toLocaleString('ko-KR')) }} />
        </label>
        <label className="field"><span>납부기한</span>
          <input type="date" value={dueDate} onChange={(e) => setDueDate(e.target.value)} />
        </label>
      </div>
      {current && (
        <label className="field"><span>바꾸는 이유 *</span>
          <input value={reason} onChange={(e) => setReason(e.target.value)} placeholder="예: 2027 정기총회 의결로 인상" />
        </label>
      )}
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '저장'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}

function TypeForm({ nextOrder, onCancel, onSaved }: { nextOrder: number; onCancel: () => void; onSaved: () => void }) {
  const [name, setName] = useState('')
  const [description, setDescription] = useState('')
  const [recurring, setRecurring] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const { error } = await supabase.from('dues_types').insert({
      code: `custom_${crypto.randomUUID().slice(0, 8)}`,
      name: name.trim(),
      description: description.trim() || null,
      is_recurring: recurring,
      sort_order: nextOrder,
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>회비 종류 추가</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>이름 *</span>
        <input required value={name} onChange={(e) => setName(e.target.value)} placeholder="예: 동문회관 건립기금" />
      </label>
      <label className="field"><span>설명</span>
        <input value={description} onChange={(e) => setDescription(e.target.value)} />
      </label>
      <label className="checkbox field-inline">
        <input type="checkbox" checked={recurring} onChange={(e) => setRecurring(e.target.checked)} />
        <span>매년 걷는 회비</span>
      </label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '추가'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
