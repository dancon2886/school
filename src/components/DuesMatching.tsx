import { useCallback, useEffect, useMemo, useState } from 'react'
import { supabase } from '../lib/supabase'
import { errorMessage, formatDateTime, formatWon } from '../lib/format'
import { parseWon, remaining, TXN_CATEGORIES, type Assessment, type DuesType } from '../lib/dues'
import { AdminButton } from './AdminButton'

interface IncomeTxn {
  id: string
  occurred_at: string
  amount: number
  counterparty_name: string | null
  description: string | null
}
interface MemberLite { id: string; name: string; cohort: string | null }
interface Alias { member_id: string; alias: string }

type Reason = 'name' | 'alias' | 'contains' | null
interface Proposal {
  memberId: string | null
  reason: Reason
  /** assessment_id → 금액 */
  alloc: Record<string, number>
}

const norm = (s: string | null | undefined) => (s ?? '').replace(/\s+/g, '').trim()

/**
 * 입금 매칭: 아직 분류되지 않은 입금을 회원·회비에 연결한다.
 * 입금자명이 회원 이름이나 저장된 별칭과 같으면 자동으로 추천하고, 오래된 미납 회비부터 채운다.
 */
export function DuesMatching() {
  const [txns, setTxns] = useState<IncomeTxn[]>([])
  const [members, setMembers] = useState<MemberLite[]>([])
  const [aliases, setAliases] = useState<Alias[]>([])
  const [open, setOpen] = useState<Assessment[]>([])
  const [types, setTypes] = useState<DuesType[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [info, setInfo] = useState<string | null>(null)
  const [bulkBusy, setBulkBusy] = useState(false)

  const load = useCallback(async () => {
    setLoading(true)
    const [t, m, a, d, ty] = await Promise.all([
      supabase.from('transactions').select('id, occurred_at, amount, counterparty_name, description')
        .eq('direction', 'income').is('category', null).is('deleted_at', null)
        .order('occurred_at', { ascending: true }).limit(300),
      supabase.from('members').select('id, name, cohort').eq('status', 'approved').is('deleted_at', null).order('name'),
      supabase.from('member_aliases').select('member_id, alias'),
      supabase.from('dues_assessments')
        .select('id, member_id, dues_type_id, fiscal_year, period_label, amount, paid_amount, status, due_date, waived_reason, note')
        .in('status', ['unpaid', 'partial']).is('deleted_at', null).order('fiscal_year'),
      supabase.from('dues_types').select('id, code, name, description, is_recurring, sort_order, is_active').is('deleted_at', null),
    ])
    setLoading(false)
    const err = t.error ?? m.error ?? a.error ?? d.error ?? ty.error
    if (err) return setError(errorMessage(err))
    setTxns((t.data as IncomeTxn[]) ?? [])
    setMembers((m.data as MemberLite[]) ?? [])
    setAliases((a.data as Alias[]) ?? [])
    setOpen((d.data as Assessment[]) ?? [])
    setTypes((ty.data as DuesType[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  const typeOrder = useCallback((id: string) => types.find((t) => t.id === id)?.sort_order ?? 99, [types])
  const typeName = useCallback((id: string) => types.find((t) => t.id === id)?.name ?? '회비', [types])

  /** 회원 추천 */
  const suggest = useCallback((t: IncomeTxn): { memberId: string | null; reason: Reason } => {
    const n = norm(t.counterparty_name)
    if (!n) return { memberId: null, reason: null }
    const byName = members.filter((m) => norm(m.name) === n)
    if (byName.length === 1) return { memberId: byName[0].id, reason: 'name' }
    if (byName.length > 1) return { memberId: null, reason: null } // 동명이인: 사람이 고른다
    const byAlias = [...new Set(aliases.filter((a) => norm(a.alias) === n).map((a) => a.member_id))]
    if (byAlias.length === 1 && members.some((m) => m.id === byAlias[0])) return { memberId: byAlias[0], reason: 'alias' }
    const contains = members.filter((m) => norm(m.name).length >= 2 && n.includes(norm(m.name)))
    if (contains.length === 1) return { memberId: contains[0].id, reason: 'contains' }
    return { memberId: null, reason: null }
  }, [members, aliases])

  /** 회원의 미납 회비를 오래된 것부터 채우는 배분안 */
  const fill = useCallback((memberId: string, amount: number, left: Map<string, number>) => {
    const alloc: Record<string, number> = {}
    let rest = amount
    const list = open.filter((a) => a.member_id === memberId)
      .sort((a, b) => a.fiscal_year - b.fiscal_year || typeOrder(a.dues_type_id) - typeOrder(b.dues_type_id))
    for (const a of list) {
      if (rest <= 0) break
      const can = Math.min(rest, left.get(a.id) ?? remaining(a))
      if (can > 0) {
        alloc[a.id] = can
        left.set(a.id, (left.get(a.id) ?? remaining(a)) - can)
        rest -= can
      }
    }
    return alloc
  }, [open, typeOrder])

  // 날짜순으로 배분안을 만들어, 같은 회원의 입금이 여러 건이어도 같은 회비를 두 번 채우지 않게 한다
  const proposals = useMemo(() => {
    const left = new Map<string, number>()
    const out: Record<string, Proposal> = {}
    for (const t of txns) {
      const s = suggest(t)
      out[t.id] = { ...s, alloc: s.memberId ? fill(s.memberId, t.amount, left) : {} }
    }
    return out
  }, [txns, suggest, fill])

  const confident = txns.filter((t) => {
    const p = proposals[t.id]
    return p?.memberId && (p.reason === 'name' || p.reason === 'alias') && Object.keys(p.alloc).length > 0
  })

  async function confirmAll() {
    if (!confirm(`이름(또는 저장된 별칭)이 정확히 같은 ${confident.length}건을 추천대로 확정할까요?`)) return
    setBulkBusy(true)
    setError(null)
    let done = 0
    for (const t of confident) {
      const p = proposals[t.id]
      const { error } = await supabase.rpc('allocate_payment', {
        p_transaction_id: t.id,
        p_member_id: p.memberId,
        p_allocations: Object.entries(p.alloc).map(([assessment_id, amount]) => ({ assessment_id, amount })),
      })
      if (error) {
        setError(`${t.counterparty_name ?? ''} ${formatWon(t.amount)}: ${errorMessage(error)}`)
        break
      }
      done++
    }
    setBulkBusy(false)
    setInfo(`${done}건을 확정했습니다.`)
    void load()
  }

  return (
    <>
      <section className="card">
        <h3>입금 → 회비 매칭</h3>
        <p className="muted small">
          아직 분류하지 않은 입금 목록입니다. 입금자명이 회원 이름이나 저장된 별칭과 같으면 자동으로 추천하고,
          그 회원의 <b>오래된 미납 회비부터</b> 채웁니다. 확정하면 입금자명이 별칭으로 저장되어 다음부터 자동 추천됩니다.
          회비가 아닌 입금(이자, 행사비 등)은 분류만 지정하세요.
        </p>
        {confident.length > 0 && (
          <AdminButton onClick={confirmAll} disabled={bulkBusy}>
            {bulkBusy ? '확정 중…' : `이름이 정확히 같은 ${confident.length}건 한 번에 확정`}
          </AdminButton>
        )}
      </section>
      {error && <div className="alert alert-error">{error}</div>}
      {info && <div className="alert alert-info">{info}</div>}

      {loading ? <p className="muted">불러오는 중…</p> : txns.length === 0 ? (
        <section className="card"><p className="muted">매칭할 입금이 없습니다. 👍</p></section>
      ) : txns.map((t) => (
        <MatchRow
          key={t.id}
          t={t}
          proposal={proposals[t.id]}
          members={members}
          open={open}
          typeName={typeName}
          fill={(memberId) => fill(memberId, t.amount, new Map())}
          onDone={(m) => { setInfo(m); void load() }}
        />
      ))}
    </>
  )
}

function MatchRow({ t, proposal, members, open, typeName, fill, onDone }: {
  t: IncomeTxn
  proposal: Proposal
  members: MemberLite[]
  open: Assessment[]
  typeName: (id: string) => string
  fill: (memberId: string) => Record<string, number>
  onDone: (message: string) => void
}) {
  const [memberId, setMemberId] = useState(proposal.memberId ?? '')
  const [alloc, setAlloc] = useState<Record<string, string>>(toText(proposal.alloc))
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const memberOpen = open.filter((a) => a.member_id === memberId)
  const total = Object.values(alloc).reduce((s, v) => s + (parseWon(v) ?? 0), 0)
  const leftover = t.amount - total
  const reasonText = memberId === proposal.memberId
    ? proposal.reason === 'name' ? '이름 일치' : proposal.reason === 'alias' ? '저장된 별칭' : proposal.reason === 'contains' ? '이름 포함(확인 필요)' : null
    : null

  function pickMember(id: string) {
    setMemberId(id)
    setAlloc(toText(id ? fill(id) : {}))
  }

  async function confirmMatch() {
    if (!memberId) return setError('회원을 고르세요.')
    if (total <= 0) return setError('배분할 회비를 고르세요. (미납 회비가 없다면 먼저 「회비 규칙」에서 부과하세요)')
    if (leftover < 0) return setError('배분 합계가 입금액보다 큽니다.')
    setBusy(true)
    setError(null)
    const { error } = await supabase.rpc('allocate_payment', {
      p_transaction_id: t.id,
      p_member_id: memberId,
      p_allocations: Object.entries(alloc).map(([assessment_id, v]) => ({ assessment_id, amount: parseWon(v) ?? 0 })).filter((x) => x.amount > 0),
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onDone(`${t.counterparty_name ?? ''} ${formatWon(t.amount)} → ${members.find((m) => m.id === memberId)?.name} 회비로 확정했습니다.`)
  }

  async function categorize(c: string) {
    if (!c) return
    setBusy(true)
    const { error } = await supabase.from('transactions').update({ category: c }).eq('id', t.id)
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onDone(`${t.counterparty_name ?? ''} ${formatWon(t.amount)} → ${c}(으)로 분류했습니다.`)
  }

  return (
    <section className="card match-row">
      <div className="card-head">
        <span><b>{t.counterparty_name ?? '(이름 없음)'}</b> <span className="income">+{formatWon(t.amount)}</span></span>
        <span className="muted small">{formatDateTime(t.occurred_at)}</span>
      </div>
      {t.description && <p className="muted small">메모: {t.description}</p>}
      {error && <div className="alert alert-error">{error}</div>}

      <label className="field"><span>회원 {reasonText && <span className="badge">{reasonText}</span>}</span>
        <select value={memberId} onChange={(e) => pickMember(e.target.value)}>
          <option value="">(회원 선택)</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.name}{m.cohort ? ` (${m.cohort})` : ''}</option>)}
        </select>
      </label>

      {memberId && (memberOpen.length === 0 ? (
        <p className="muted small">이 회원은 미납 회비가 없습니다.</p>
      ) : (
        <div className="alloc-list">
          {memberOpen.map((a) => (
            <label key={a.id} className="alloc-item">
              <span className="small">{a.fiscal_year}년 {typeName(a.dues_type_id)} <span className="muted">(남은 {formatWon(remaining(a))})</span></span>
              <input inputMode="numeric" value={alloc[a.id] ?? ''} placeholder="0"
                onChange={(e) => { const n = parseWon(e.target.value); setAlloc({ ...alloc, [a.id]: n === null ? '' : n.toLocaleString('ko-KR') }) }} />
            </label>
          ))}
          <p className={`small ${leftover < 0 ? 'expense' : 'muted'}`}>
            배분 {formatWon(total)}{leftover > 0 && ` · 남는 금액 ${formatWon(leftover)}(회비에 배분되지 않음)`}{leftover < 0 && ' · 입금액 초과'}
          </p>
        </div>
      ))}

      <div className="btn-row">
        <AdminButton onClick={confirmMatch} disabled={busy || !memberId}>회비로 확정</AdminButton>
        <select defaultValue="" onChange={(e) => categorize(e.target.value)} disabled={busy} aria-label="회비가 아닌 입금 분류">
          <option value="">회비 아님 → 분류…</option>
          {TXN_CATEGORIES.filter((c) => c !== '회비').map((c) => <option key={c} value={c}>{c}</option>)}
        </select>
      </div>
    </section>
  )
}

function toText(alloc: Record<string, number>): Record<string, string> {
  return Object.fromEntries(Object.entries(alloc).map(([k, v]) => [k, v.toLocaleString('ko-KR')]))
}
