import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { DUES_CHANGED } from '../lib/autoDues'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate, formatDateTime, formatWon } from '../lib/format'
import { currentMonth, currentYear, cycleOf, monthRanges, CYCLE_LABEL, parseWon, type DuesPolicy, type DuesType } from '../lib/dues'
import { AdminButton } from './AdminButton'
import { YearPicker } from './YearPicker'
import { isLockedByPlan, usePlan } from '../lib/plan'
import { Link } from 'react-router-dom'

interface TypeStat {
  /** 부과받은 회원 수 */
  assessed: number
  /** 월회비: 부과된 달 */
  months: Set<string>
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
  const planLocked = isLockedByPlan(usePlan().plan)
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
  const [assessing, setAssessing] = useState<string | null>(null)
  const [showHidden, setShowHidden] = useState(false)

  const load = useCallback(async () => {
    setLoading(true)
    const [t, p, a, m] = await Promise.all([
      supabase.from('dues_types').select('*')
        .is('deleted_at', null).order('sort_order').order('created_at'),
      supabase.from('dues_policies').select('*')
        .eq('fiscal_year', year).is('deleted_at', null).order('version', { ascending: false }),
      supabase.from('dues_assessments').select('id, member_id, dues_type_id, period_label, amount, paid_amount, waived_at')
        .eq('fiscal_year', year).is('deleted_at', null),
      supabase.from('members').select('id', { count: 'exact', head: true }).eq('status', 'approved').is('deleted_at', null),
    ])
    setLoading(false)
    const err = t.error ?? p.error ?? a.error
    if (err) return setError(errorMessage(err))
    setTypes((t.data as DuesType[]) ?? [])
    setPolicies((p.data as DuesPolicy[]) ?? [])
    const s: Record<string, TypeStat> = {}
    const people: Record<string, Set<string>> = {}
    type Row = { id: string; member_id: string; dues_type_id: string; period_label: string; amount: number; paid_amount: number; waived_at: string | null }
    for (const r of (a.data as Row[]) ?? []) {
      s[r.dues_type_id] ??= { assessed: 0, months: new Set(), untouched: [] }
      people[r.dues_type_id] ??= new Set()
      people[r.dues_type_id].add(r.member_id)
      if (r.period_label) s[r.dues_type_id].months.add(r.period_label)
      // 월회비는 지난 달 금액은 그대로 두고 이번 달부터만 새 금액에 맞춘다
      const pm = /^[0-9]{2}$/.test(r.period_label ?? '') ? Number(r.period_label) : null
      const notPast = pm === null || year * 100 + pm >= currentYear() * 100 + currentMonth()
      if (r.paid_amount === 0 && !r.waived_at && notPast) s[r.dues_type_id].untouched.push({ id: r.id, amount: r.amount })
    }
    for (const k of Object.keys(s)) s[k].assessed = people[k].size
    setStats(s)
    setMemberCount(m.count ?? null)
  }, [year])

  useEffect(() => {
    void load()
  }, [load])

  async function assess(t: DuesType, pol: DuesPolicy) {
    if (cycleOf(t) === 'monthly') {
      setAssessing(t.id)
      return
    }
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
    const monthly = cycleOf(t) === 'monthly'
    if (!confirm(`아직 한 푼도 내지 않은 ${list.length}건의 ${year}년 ${t.name}을(를) ${formatWon(pol.amount)}(으)로 바꿀까요?\n(일부라도 낸 회원과 면제된 회원${monthly ? ', 지난 달 회비' : ''}는 그대로 둡니다)`)) return
    // 월회비는 달마다 납부일이 따로 계산돼 있으므로 기한은 건드리지 않는다
    const { error } = await supabase.from('dues_assessments')
      .update(monthly ? { amount: pol.amount, policy_id: pol.id } : { amount: pol.amount, policy_id: pol.id, due_date: pol.due_date })
      .in('id', list.map((r) => r.id)).eq('paid_amount', 0).is('waived_at', null)
    if (error) return setError(errorMessage(error))
    setInfo(`${list.length}건의 부과 금액을 바꿨습니다.`)
    void load()
  }

  async function toggleAuto(t: DuesType, pol: DuesPolicy | null) {
    const on = !t.auto_monthly
    if (on && !confirm(`매월 1일에 ${t.name}을(를) 승인된 회원 모두에게 자동으로 부과할까요?\n이번 달 회비가 아직 없는 회원에게는 지금 바로 부과합니다.${pol || year !== currentYear() ? '' : `\n(${year}년 금액을 먼저 정해야 부과됩니다)`}`)) return
    setError(null)
    setInfo(null)
    const { error } = await supabase.from('dues_types').update({ auto_monthly: on }).eq('id', t.id)
    if (error) return setError(/auto_monthly/.test(error.message) ? '이 기능을 쓰려면 업데이트 SQL(20270110000100_auto_monthly_dues.sql)을 실행해야 합니다.' : errorMessage(error))
    if (on) {
      const { data, error: runErr } = await supabase.rpc('ensure_auto_monthly_dues')
      if (runErr) setError(errorMessage(runErr))
      else {
        setInfo(`자동 부과를 켰습니다. 이제 매달 1일에 ${t.name}이(가) 자동으로 부과됩니다.${data ? ` (이번 달 ${data}건을 지금 부과했습니다)` : ''}`)
        if (data) window.dispatchEvent(new Event(DUES_CHANGED))
      }
    } else {
      setInfo(`${t.name} 자동 부과를 껐습니다. 이미 부과된 회비는 그대로 남습니다.`)
    }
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
                <span className="muted small">{CYCLE_LABEL[cycleOf(t)]}{t.description && t.description !== CYCLE_LABEL[cycleOf(t)] ? ` · ${t.description}` : ''}</span>
              </div>
            </div>

            <div className="dues-rule-amount">
              {pol ? (
                <>
                  <span className="stat-value">{cycleOf(t) === 'monthly' && '매월 '}{formatWon(pol.amount)}</span>
                  <span className="muted small">
                    {year}년
                    {cycleOf(t) === 'monthly'
                      ? pol.due_day ? ` · 매월 ${pol.due_day >= 31 ? '말일' : `${pol.due_day}일`}까지` : ''
                      : pol.due_date ? ` · 납부기한 ${formatDate(pol.due_date)}` : ''}
                  </span>
                </>
              ) : <span className="muted">{year}년 금액이 아직 정해지지 않았습니다.</span>}
            </div>
            {st && (
              <p className="small">
                부과된 회원 <b>{st.assessed}명</b>{isStaff && memberCount !== null && ` / 승인 회원 ${memberCount}명`}
                {cycleOf(t) === 'monthly' && st.months.size > 0 && (
                  <> · 부과된 달: {monthRanges(st.months)}</>
                )}
              </p>
            )}

            {cycleOf(t) === 'monthly' && (
              <div className={`auto-dues ${t.auto_monthly ? 'is-on' : ''}`}>
                <label className="checkbox">
                  <input type="checkbox" checked={!!t.auto_monthly} disabled={!isAdmin || t.auto_monthly === undefined || !t.is_active || (planLocked && !t.auto_monthly)}
                    onChange={() => toggleAuto(t, pol)} />
                  <span>
                    <b>매월 1일 자동 부과</b>
                    <span className="muted small">
                      {planLocked
                        ? <>💎 유료 요금제(기본·넉넉) 기능입니다. 무료 요금제에서는 「부과하기」로 직접 부과해요. <Link to="/plan">요금제 보기</Link></>
                        : t.auto_monthly === undefined
                        ? '업데이트 SQL(20270110)을 실행하면 쓸 수 있어요.'
                        : t.auto_monthly
                          ? '매달 1일에 그달 회비가 승인 회원에게 자동으로 생겨요. 새해에는 작년 금액을 이어서 써요.'
                          : '켜 두면 매달 「부과하기」를 누르지 않아도 1일에 그달 회비가 생겨요.'}
                    </span>
                  </span>
                </label>
              </div>
            )}

            {assessing === t.id && pol ? (
              <AssessMonthsForm
                type={t}
                year={year}
                done={st?.months ?? new Set()}
                onCancel={() => setAssessing(null)}
                onSaved={(m) => { setAssessing(null); setInfo(m); void load() }}
              />
            ) : editing === t.id ? (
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
                  <AdminButton variant="secondary" onClick={() => syncUnpaid(t, pol)}>미납 {mismatched}건 금액 맞추기</AdminButton>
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
  const monthly = cycleOf(type) === 'monthly'
  const [dueDay, setDueDay] = useState(current?.due_day ? String(current.due_day) : '')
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
      p_due_date: monthly ? null : dueDate || null,
      p_change_reason: reason.trim() || (current ? null : '최초 설정'),
      ...(monthly ? { p_due_day: dueDay ? Number(dueDay) : null } : {}),
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved(`${year}년 ${type.name}: ${formatWon(n)}(으)로 정했습니다.${current ? '' : ' 이제 「회원에게 부과하기」를 누르세요.'}`)
  }

  return (
    <form className="inline-form" onSubmit={onSubmit}>
      {error && <div className="alert alert-error">{error}</div>}
      <div className="field-row">
        <label className="field"><span>{monthly ? `${year}년 한 달 금액(원) *` : `${year}년 금액(원) *`}</span>
          <input required inputMode="numeric" value={amount} placeholder="예: 50000"
            onChange={(e) => { const n = parseWon(e.target.value); setAmount(n === null ? '' : n.toLocaleString('ko-KR')) }} />
        </label>
        {monthly ? (
          <label className="field"><span>매월 납부일</span>
            <select value={dueDay} onChange={(e) => setDueDay(e.target.value)}>
              <option value="">(정하지 않음)</option>
              {Array.from({ length: 30 }, (_, i) => i + 1).map((d) => <option key={d} value={d}>매월 {d}일까지</option>)}
              <option value="31">매월 말일까지</option>
            </select>
          </label>
        ) : (
          <label className="field"><span>납부기한</span>
            <input type="date" value={dueDate} onChange={(e) => setDueDate(e.target.value)} />
          </label>
        )}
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
  const [cycle, setCycle] = useState<'monthly' | 'yearly' | 'once'>('once')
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
      is_recurring: cycle !== 'once',
      billing_cycle: cycle,
      sort_order: nextOrder,
    })
    setBusy(false)
    if (error) {
      return setError(/billing_cycle/.test(error.message)
        ? '회비 종류를 추가하려면 Supabase 에 업데이트 SQL(20261220000100_monthly_dues_and_reports.sql)을 먼저 실행해야 합니다. 홈 화면 맨 위 안내를 따라 주세요.'
        : errorMessage(error))
    }
    onSaved()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>회비 종류 추가</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>이름 *</span>
        <input required value={name} onChange={(e) => setName(e.target.value)} placeholder="예: 회관 건립기금" />
      </label>
      <label className="field"><span>설명</span>
        <input value={description} onChange={(e) => setDescription(e.target.value)} />
      </label>
      <label className="field"><span>걷는 주기</span>
        <select value={cycle} onChange={(e) => setCycle(e.target.value as typeof cycle)}>
          <option value="monthly">매달</option>
          <option value="yearly">매년</option>
          <option value="once">필요할 때(한 번)</option>
        </select>
      </label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '추가'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}

/** 월회비: 몇 월부터 몇 월까지 부과할지 고른다 */
function AssessMonthsForm({ type, year, done, onCancel, onSaved }: {
  type: DuesType
  year: number
  done: Set<string>
  onCancel: () => void
  onSaved: (message: string) => void
}) {
  const thisYear = currentYear()
  const [from, setFrom] = useState(year === thisYear ? currentMonth() : 1)
  const [to, setTo] = useState(12)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const months = Array.from({ length: 12 }, (_, i) => i + 1)
  const picked = months.filter((m) => m >= from && m <= to)

  async function submit() {
    if (picked.length === 0) return setError('시작 월이 끝 월보다 늦습니다.')
    setBusy(true)
    setError(null)
    const { data, error } = await supabase.rpc('generate_dues_assessments', {
      p_dues_type_id: type.id, p_fiscal_year: year, p_months: picked,
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved(data ? `${year}년 ${from}~${to}월 ${type.name}: ${data}건 부과했습니다.` : '새로 부과할 건이 없습니다(이미 모두 부과됨).')
  }

  return (
    <div className="inline-form">
      <b>{year}년 {type.name} 부과할 달</b>
      {error && <div className="alert alert-error">{error}</div>}
      <div className="field-row">
        <label className="field"><span>시작</span>
          <select value={from} onChange={(e) => setFrom(Number(e.target.value))}>
            {months.map((m) => <option key={m} value={m}>{m}월</option>)}
          </select>
        </label>
        <label className="field"><span>끝</span>
          <select value={to} onChange={(e) => setTo(Number(e.target.value))}>
            {months.map((m) => <option key={m} value={m}>{m}월</option>)}
          </select>
        </label>
      </div>
      <p className="muted small">
        승인된 회원 모두에게 {picked.length}개월치를 부과합니다. 이미 부과된 달({done.size ? monthRanges(done) : '없음'})은 건너뜁니다.
        나중에 가입한 회원도 다시 누르면 추가됩니다.
      </p>
      <div className="btn-row">
        <button type="button" className="btn btn-primary" onClick={submit} disabled={busy}>{busy ? '부과 중…' : `${picked.length}개월 부과하기`}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </div>
  )
}
