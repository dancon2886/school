import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react'
import { useSearchParams } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDateTime, formatWon } from '../lib/format'
import { currentYear, parseWon, TXN_CATEGORIES, todayKst } from '../lib/dues'
import { AdminButton } from '../components/AdminButton'
import { YearPicker } from '../components/YearPicker'
import { FinanceReportButton } from '../components/FinanceReport'
import { BankImport } from '../components/BankImport'
import { PaidGate } from '../components/PlanParts'
import { DuesMatching } from '../components/DuesMatching'
import { eventLabel, useEventOptions } from '../lib/useEventOptions'
import { ReceiptBox, ReceiptPicker } from '../components/Receipts'
import { draftsTotal, uploadReceipt, type ReceiptDraft } from '../lib/receipts'

interface Txn {
  id: string
  occurred_at: string
  direction: 'income' | 'expense'
  amount: number
  counterparty_name: string | null
  balance_after: number | null
  category: string | null
  description: string | null
  source: 'manual' | 'csv' | 'correction'
  event_id: string | null
  is_mine: boolean
  /** 업데이트 SQL(20261227) 전에는 없음 */
  receipt_count?: number
  receipt_total?: number | null
}

type View = 'list' | 'import' | 'match'

export function FinancePage() {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const [params, setParams] = useSearchParams()
  const view: View = isAdmin && (params.get('view') === 'import' || params.get('view') === 'match') ? (params.get('view') as View) : 'list'
  const setView = (v: View) => setParams(v === 'list' ? {} : { view: v }, { replace: true })

  return (
    <div className="page">
      {isAdmin && (
        <div className="segmented" role="group" aria-label="보기">
          <button type="button" className={view === 'list' ? 'active' : ''} onClick={() => setView('list')}>거래 내역</button>
          <button type="button" className={view === 'import' ? 'active' : ''} onClick={() => setView('import')}>통장 내역 올리기</button>
          <button type="button" className={view === 'match' ? 'active' : ''} onClick={() => setView('match')}>입금 매칭</button>
        </div>
      )}
      {view === 'import' ? <PaidGate feature="통장 엑셀 자동 매칭"><BankImport onDone={() => setView('match')} /></PaidGate>
        : view === 'match' ? <DuesMatching />
        : <TxnList />}
    </div>
  )
}

function TxnList() {
  const { role } = useAuth()
  const isStaff = hasPermission(role, 'staff')
  const [year, setYear] = useState(currentYear())
  const [rows, setRows] = useState<Txn[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [dir, setDir] = useState<'all' | 'income' | 'expense'>('all')
  const [category, setCategory] = useState<string>('')
  const [noReceipt, setNoReceipt] = useState(false)
  const [adding, setAdding] = useState(false)
  const [openId, setOpenId] = useState<string | null>(null)

  const load = useCallback(async () => {
    setLoading(true)
    // 서버 함수가 권한에 따라 입금자명을 가려서(홍*동) 돌려준다
    const { data, error } = await supabase.rpc('get_transactions_public', { p_from: `${year}-01-01`, p_to: `${year}-12-31` })
    setLoading(false)
    if (error) return setError(errorMessage(error))
    setRows((data as Txn[]) ?? [])
  }, [year])

  useEffect(() => {
    void load()
  }, [load])

  const income = rows.filter((r) => r.direction === 'income').reduce((s, r) => s + r.amount, 0)
  const expense = rows.filter((r) => r.direction === 'expense').reduce((s, r) => s + r.amount, 0)
  const lastBalance = rows.find((r) => r.balance_after !== null)?.balance_after ?? null
  const categories = useMemo(() => [...new Set(rows.map((r) => r.category ?? '미분류'))], [rows])
  const receiptsOn = rows.some((r) => r.receipt_count !== undefined)
  const missingReceipt = (r: Txn) => r.direction === 'expense' && r.source !== 'correction' && r.receipt_count === 0
  const missingCount = rows.filter(missingReceipt).length
  const shown = rows.filter((r) =>
    (dir === 'all' || r.direction === dir) && (!category || (r.category ?? '미분류') === category) && (!noReceipt || missingReceipt(r)))

  // 월별 합계
  const months = useMemo(() => {
    const m = new Map<string, { inc: number; exp: number }>()
    for (const r of rows) {
      const k = new Date(r.occurred_at).toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(5, 7)
      const v = m.get(k) ?? { inc: 0, exp: 0 }
      if (r.direction === 'income') v.inc += r.amount
      else v.exp += r.amount
      m.set(k, v)
    }
    return [...m.entries()].sort((a, b) => b[0].localeCompare(a[0]))
  }, [rows])

  return (
    <>
      <div className="toolbar">
        <YearPicker year={year} onChange={setYear} />
        <AdminButton variant="secondary" onClick={() => setAdding((v) => !v)}>직접 입력</AdminButton>
      </div>
      {adding && <TxnForm onCancel={() => setAdding(false)} onSaved={() => { setAdding(false); void load() }} />}
      {error && <div className="alert alert-error">{error}</div>}

      <div className="stat-grid stat-grid-3">
        <div className="card stat"><span className="stat-label">{year}년 수입</span><span className="stat-value income">{formatWon(income)}</span></div>
        <div className="card stat"><span className="stat-label">{year}년 지출</span><span className="stat-value expense">{formatWon(expense)}</span></div>
        <div className="card stat"><span className="stat-label">통장 잔액(최근)</span><span className="stat-value">{lastBalance === null ? '-' : formatWon(lastBalance)}</span></div>
      </div>

      {!loading && <FinanceReportButton year={year} rows={rows} />}

      {months.length > 0 && (
        <details className="card">
          <summary><b>월별 합계</b></summary>
          <table className="table small">
            <thead><tr><th>월</th><th>수입</th><th>지출</th><th>차액</th></tr></thead>
            <tbody>
              {months.map(([m, v]) => (
                <tr key={m}><td>{Number(m)}월</td><td className="income">{formatWon(v.inc)}</td><td className="expense">{formatWon(v.exp)}</td><td>{formatWon(v.inc - v.exp)}</td></tr>
              ))}
            </tbody>
          </table>
        </details>
      )}

      <section className="card">
        <div className="toolbar">
          <div className="segmented" role="group" aria-label="구분">
            <button type="button" className={dir === 'all' ? 'active' : ''} onClick={() => setDir('all')}>전체</button>
            <button type="button" className={dir === 'income' ? 'active' : ''} onClick={() => setDir('income')}>수입</button>
            <button type="button" className={dir === 'expense' ? 'active' : ''} onClick={() => setDir('expense')}>지출</button>
          </div>
          <select value={category} onChange={(e) => setCategory(e.target.value)} aria-label="분류">
            <option value="">모든 분류</option>
            {categories.map((c) => <option key={c} value={c}>{c}</option>)}
          </select>
          {isStaff && receiptsOn && (
            <label className="checkbox small">
              <input type="checkbox" checked={noReceipt} onChange={(e) => setNoReceipt(e.target.checked)} />
              <span>영수증 없는 지출만 ({missingCount}건)</span>
            </label>
          )}
        </div>
        {!isStaff && <p className="muted small">개인정보 보호를 위해 다른 회원의 이름은 가려서(홍*동) 보입니다.</p>}
        {loading ? <p className="muted">불러오는 중…</p> : shown.length === 0 ? (
          <p className="muted">{year}년 거래가 없습니다.</p>
        ) : (
          <ul className="list">
            {shown.map((t) => (
              <li key={t.id} className="list-item list-item-col">
                <button type="button" className="row-button txn-row" onClick={() => setOpenId(openId === t.id ? null : t.id)}>
                  <span className="txn-main">
                    <b>{t.counterparty_name ?? '-'}</b>{t.is_mine && <span className="badge">나</span>}
                    {!!t.receipt_count && (
                      <span className={`badge ${t.receipt_total != null && t.receipt_total !== t.amount ? 'badge-dues-partial' : 'badge-dues-paid'}`} title="영수증·증빙">🧾{t.receipt_count}</span>
                    )}
                    {isStaff && missingReceipt(t) && <span className="badge badge-dues-upcoming">영수증 없음</span>}
                    <span className={`txn-amount ${t.direction}`}>{t.direction === 'income' ? '+' : '-'}{formatWon(t.amount)}</span>
                  </span>
                  <span className="muted small">
                    {formatDateTime(t.occurred_at)} · {t.category ?? '미분류'}{t.description ? ` · ${t.description}` : ''}
                    {t.source === 'correction' && ' · 정정'}
                  </span>
                </button>
                {openId === t.id && <TxnDetail t={t} onChanged={load} />}
              </li>
            ))}
          </ul>
        )}
      </section>
    </>
  )
}

function TxnDetail({ t, onChanged }: { t: Txn; onChanged: () => void }) {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const [error, setError] = useState<string | null>(null)
  const events = useEventOptions(true)
  const linked = events.find((e) => e.id === t.event_id)

  async function setEvent(id: string) {
    const { error } = await supabase.from('transactions').update({ event_id: id || null }).eq('id', t.id)
    if (error) return setError(errorMessage(error))
    onChanged()
  }

  async function setCategory(c: string) {
    const { error } = await supabase.from('transactions').update({ category: c || null }).eq('id', t.id)
    if (error) return setError(errorMessage(error))
    onChanged()
  }

  async function correct() {
    const reason = prompt('정정 사유를 입력하세요. (원래 거래는 그대로 두고, 반대 방향의 정정 거래를 추가합니다)')
    if (!reason) return
    const { error } = await supabase.rpc('create_correction_transaction', {
      p_original_id: t.id,
      p_direction: t.direction === 'income' ? 'expense' : 'income',
      p_amount: t.amount,
      p_description: reason,
    })
    if (error) return setError(errorMessage(error))
    onChanged()
  }

  return (
    <div className="detail">
      {error && <div className="alert alert-error">{error}</div>}
      <dl className="kv small">
        {t.balance_after !== null && <div className="kv-row"><dt>거래 후 잔액</dt><dd>{formatWon(t.balance_after)}</dd></div>}
        {t.event_id && <div className="kv-row"><dt>연결 행사</dt><dd>{linked ? eventLabel(linked) : '행사'}</dd></div>}
        <div className="kv-row"><dt>등록 방식</dt><dd>{t.source === 'csv' ? '통장 내역 올리기' : t.source === 'correction' ? '정정 거래' : '직접 입력'}</dd></div>
      </dl>
      {t.receipt_count !== undefined && <ReceiptBox transactionId={t.id} amount={t.amount} count={t.receipt_count} total={t.receipt_total} onChanged={onChanged} />}
      {isAdmin && (
        <div className="btn-row">
          <select value={t.category ?? ''} onChange={(e) => setCategory(e.target.value)} aria-label="분류 바꾸기">
            <option value="">미분류</option>
            {TXN_CATEGORIES.map((c) => <option key={c} value={c}>{c}</option>)}
          </select>
          <select value={t.event_id ?? ''} onChange={(e) => setEvent(e.target.value)} aria-label="행사 연결">
            <option value="">행사 연결 안 함</option>
            {t.event_id && !linked && <option value={t.event_id}>연결된 행사(2년 넘은 행사)</option>}
            {events.map((e) => <option key={e.id} value={e.id}>{eventLabel(e)}</option>)}
          </select>
          <AdminButton variant="secondary" className="btn-sm" onClick={correct}>정정 거래 추가</AdminButton>
        </div>
      )}
    </div>
  )
}

function TxnForm({ onCancel, onSaved }: { onCancel: () => void; onSaved: () => void }) {
  const [direction, setDirection] = useState<'income' | 'expense'>('expense')
  const [date, setDate] = useState(todayKst())
  const [amount, setAmount] = useState('')
  const [name, setName] = useState('')
  const [category, setCategory] = useState<string>('운영비')
  const [description, setDescription] = useState('')
  const [eventId, setEventId] = useState('')
  const events = useEventOptions(true)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [drafts, setDrafts] = useState<ReceiptDraft[]>([])
  const receiptSum = draftsTotal(drafts)

  // 영수증 금액을 적으면 거래 금액이 비어 있을 때 합계로 채운다
  function onDrafts(d: ReceiptDraft[]) {
    setDrafts(d)
    const sum = draftsTotal(d)
    if (sum !== null && (!amount || parseWon(amount) === receiptSum)) setAmount(sum.toLocaleString('ko-KR'))
  }

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    const n = parseWon(amount)
    if (!n) return setError('금액을 입력하세요.')
    setBusy(true)
    setError(null)
    const { data, error } = await supabase.from('transactions').insert({
      occurred_at: `${date}T12:00:00+09:00`,
      direction,
      amount: n,
      counterparty_name: name.trim() || null,
      category: category || null,
      description: description.trim() || null,
      event_id: eventId || null,
      source: 'manual',
    }).select('id').single()
    if (error) {
      setBusy(false)
      return setError(errorMessage(error))
    }
    const errs: string[] = []
    for (const d of drafts) {
      const e = await uploadReceipt((data as { id: string }).id, d)
      if (e) errs.push(e)
    }
    setBusy(false)
    if (errs.length) {
      alert(`거래는 저장했지만 영수증 일부를 올리지 못했습니다.\n${errs.join('\n')}\n\n거래를 눌러 다시 붙여 주세요.`)
    }
    onSaved()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>거래 직접 입력</h3>
      <p className="muted small">통장을 거치지 않은 현금 거래 등에 사용합니다. 회원 회비를 현금으로 받았다면 「회비」 메뉴에서 회원을 골라 기록하세요.</p>
      {error && <div className="alert alert-error">{error}</div>}
      <div className="segmented" role="group" aria-label="수입/지출">
        <button type="button" className={direction === 'income' ? 'active' : ''} onClick={() => setDirection('income')}>수입</button>
        <button type="button" className={direction === 'expense' ? 'active' : ''} onClick={() => setDirection('expense')}>지출</button>
      </div>
      <div className="field-row">
        <label className="field"><span>날짜 *</span><input type="date" required value={date} onChange={(e) => setDate(e.target.value)} /></label>
        <label className="field"><span>금액(원) *</span>
          <input inputMode="numeric" required value={amount}
            onChange={(e) => { const v = parseWon(e.target.value); setAmount(v === null ? '' : v.toLocaleString('ko-KR')) }} />
        </label>
      </div>
      <div className="field-row">
        <label className="field"><span>{direction === 'income' ? '보낸 사람' : '받는 곳'}</span><input value={name} onChange={(e) => setName(e.target.value)} /></label>
        <label className="field"><span>분류</span>
          <select value={category} onChange={(e) => setCategory(e.target.value)}>
            {TXN_CATEGORIES.map((c) => <option key={c} value={c}>{c}</option>)}
          </select>
        </label>
      </div>
      <label className="field"><span>내용</span><input value={description} onChange={(e) => setDescription(e.target.value)} placeholder="예: 송년회 식대" /></label>
      {events.length > 0 && (
        <label className="field"><span>관련 행사 (선택 — 참석비 정산에 모입니다)</span>
          <select value={eventId} onChange={(e) => setEventId(e.target.value)}>
            <option value="">없음</option>
            {events.map((e) => <option key={e.id} value={e.id}>{eventLabel(e)}</option>)}
          </select>
        </label>
      )}
      <fieldset className="field receipt-field">
        <legend>영수증·증빙 (선택)</legend>
        <p className="muted small">영수증 사진이나 결제 화면 스크린샷을 붙이고 장마다 금액을 적으면, 합계가 위 금액에 자동으로 들어갑니다.</p>
        <ReceiptPicker drafts={drafts} onChange={onDrafts} />
        {receiptSum !== null && parseWon(amount) !== receiptSum && (
          <p className="small">영수증 합계 {formatWon(receiptSum)} ≠ 거래 금액 {amount}원 <button type="button" className="link-btn" onClick={() => setAmount(receiptSum.toLocaleString('ko-KR'))}>합계로 맞추기</button></p>
        )}
      </fieldset>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? (drafts.length ? '저장·영수증 올리는 중…' : '저장 중…') : '저장'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
