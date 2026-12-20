import { useCallback, useEffect, useRef, useState } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { useOrg } from '../lib/org'
import { errorMessage, formatWon } from '../lib/format'
import { draftsTotal, isPdf, signedUrls, uploadReceipt, type Receipt, type ReceiptDraft } from '../lib/receipts'
import { AdminButton } from './AdminButton'

/** 영수증 사진·스크린샷·PDF 고르기 + 장마다 금액·가게 입력 */
export function ReceiptPicker({ drafts, onChange }: { drafts: ReceiptDraft[]; onChange: (d: ReceiptDraft[]) => void }) {
  const input = useRef<HTMLInputElement>(null)

  function add(files: FileList | null) {
    if (!files) return
    const next = [...files].map((f) => ({
      key: crypto.randomUUID(),
      file: f,
      preview: f.type.startsWith('image/') && !/heic|heif/i.test(f.type) ? URL.createObjectURL(f) : null,
      amount: '',
      vendor: '',
    }))
    onChange([...drafts, ...next])
    if (input.current) input.current.value = ''
  }

  function update(key: string, patch: Partial<ReceiptDraft>) {
    onChange(drafts.map((d) => (d.key === key ? { ...d, ...patch } : d)))
  }

  function remove(key: string) {
    const d = drafts.find((x) => x.key === key)
    if (d?.preview) URL.revokeObjectURL(d.preview)
    onChange(drafts.filter((x) => x.key !== key))
  }

  const total = draftsTotal(drafts)
  return (
    <div className="receipt-picker">
      {drafts.map((d) => (
        <div key={d.key} className="receipt-draft">
          {d.preview ? <img src={d.preview} alt="" className="receipt-thumb" /> : <span className="receipt-thumb receipt-file" aria-hidden>📄</span>}
          <div className="receipt-draft-fields">
            <input inputMode="numeric" placeholder="이 영수증 금액(원)" aria-label="영수증 금액" value={d.amount}
              onChange={(e) => { const n = e.target.value.replace(/[^0-9]/g, ''); update(d.key, { amount: n ? Number(n).toLocaleString('ko-KR') : '' }) }} />
            <input placeholder="가게·받는 곳 (선택)" aria-label="가게" maxLength={100} value={d.vendor} onChange={(e) => update(d.key, { vendor: e.target.value })} />
          </div>
          <button type="button" className="btn btn-ghost btn-sm" onClick={() => remove(d.key)} aria-label={`${d.file.name} 빼기`}>빼기</button>
        </div>
      ))}
      <input ref={input} type="file" accept="image/*,application/pdf" multiple hidden onChange={(e) => add(e.target.files)} />
      <div className="btn-row">
        <button type="button" className="btn btn-secondary btn-sm" onClick={() => input.current?.click()}>📷 영수증·스크린샷 추가</button>
        {drafts.length > 0 && <span className="small">{drafts.length}장{total !== null && ` · 합계 ${formatWon(total)}`}</span>}
      </div>
    </div>
  )
}

/** 거래 상세의 영수증 칸: 보기(운영진), 추가·금액 고치기·지우기(관리자), 합계와 거래 금액 비교 */
export function ReceiptBox({ transactionId, amount, count, total, onChanged }: {
  transactionId: string
  amount: number
  /** 회원용 목록에서 온 장수·합계(운영진이 아니면 이것만 보인다) */
  count?: number
  total?: number | null
  onChanged: () => void
}) {
  const { role } = useAuth()
  const isStaff = hasPermission(role, 'staff')
  const isAdmin = hasPermission(role, 'admin')
  const org = useOrg()
  // 관리자가 영수증 공개를 켜 두면 회원도 사진을 본다(서버 RLS 가 다시 확인)
  const canView = isStaff || org.receipts_public === true
  const [list, setList] = useState<Receipt[]>([])
  const [urls, setUrls] = useState<Map<string, string>>(new Map())
  const [drafts, setDrafts] = useState<ReceiptDraft[]>([])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [missing, setMissing] = useState(false)

  const load = useCallback(async () => {
    const { data, error } = await supabase.from('transaction_receipts').select('*')
      .eq('transaction_id', transactionId).is('deleted_at', null).order('created_at')
    if (error) {
      if (/transaction_receipts/.test(error.message)) setMissing(true)
      return
    }
    const rows = (data as Receipt[]) ?? []
    setList(rows)
    setUrls(await signedUrls(rows.map((r) => r.storage_path)))
  }, [transactionId])

  useEffect(() => {
    if (canView) void load()
  }, [canView, load])

  if (!canView || (!isStaff && list.length === 0)) {
    if (!count) return null
    return <p className="small">🧾 증빙 {count}장{total != null && ` · 영수증 합계 ${formatWon(total)}`} {!canView && <span className="muted">(영수증 사진은 운영진만 볼 수 있습니다)</span>}</p>
  }
  if (missing) {
    return isAdmin ? <p className="muted small">🧾 영수증을 붙이려면 업데이트 SQL(20261227000100_transaction_receipts.sql)을 실행하세요.</p> : null
  }

  async function upload() {
    setBusy(true)
    setError(null)
    const errs: string[] = []
    for (const d of drafts) {
      const e = await uploadReceipt(transactionId, d)
      if (e) errs.push(e)
    }
    setBusy(false)
    drafts.forEach((d) => d.preview && URL.revokeObjectURL(d.preview))
    setDrafts([])
    if (errs.length) setError(`올리지 못한 파일: ${errs.join(' / ')}`)
    await load()
    onChanged()
  }

  async function editAmount(r: Receipt) {
    const v = prompt('이 영수증 금액(원)', r.amount != null ? String(r.amount) : '')
    if (v === null) return
    const n = parseInt(v.replace(/[^0-9]/g, ''), 10)
    const { error } = await supabase.from('transaction_receipts').update({ amount: Number.isFinite(n) ? n : null }).eq('id', r.id)
    if (error) return setError(errorMessage(error))
    await load()
    onChanged()
  }

  async function remove(r: Receipt) {
    if (!confirm('이 영수증을 지울까요?\n(목록에서만 빠지고 기록·파일은 감사용으로 남습니다)')) return
    const { error } = await supabase.from('transaction_receipts').update({ deleted_at: new Date().toISOString() }).eq('id', r.id)
    if (error) return setError(errorMessage(error))
    await load()
    onChanged()
  }

  const sum = list.reduce((s, r) => s + (r.amount ?? 0), 0)
  const unknown = list.filter((r) => r.amount == null).length
  const diff = amount - sum

  return (
    <div className="receipt-box">
      <div className="card-head">
        <b className="small">🧾 영수증·증빙 {list.length}장</b>
        {list.length > 0 && (
          <span className={`badge ${diff === 0 && !unknown ? 'badge-dues-paid' : 'badge-dues-partial'}`}>
            {diff === 0 && !unknown ? '✓ 금액 일치' : unknown ? `금액 모르는 영수증 ${unknown}장` : diff > 0 ? `영수증 ${formatWon(diff)} 부족` : `영수증이 ${formatWon(-diff)} 많음`}
          </span>
        )}
      </div>
      {error && <div className="alert alert-error">{error}</div>}
      {list.length > 0 && (
        <>
          <div className="receipt-grid">
            {list.map((r) => {
              const url = urls.get(r.storage_path)
              return (
                <figure key={r.id} className="receipt-item">
                  <a href={url} target="_blank" rel="noreferrer" aria-label="영수증 크게 보기">
                    {url && !isPdf(r.mime_type, r.file_name) ? <img src={url} alt={r.vendor ?? '영수증'} className="receipt-thumb" loading="lazy" /> : <span className="receipt-thumb receipt-file" aria-hidden>📄</span>}
                  </a>
                  <figcaption className="small">
                    <b>{r.amount != null ? formatWon(r.amount) : '금액 ?'}</b>{r.vendor && <span className="muted"> {r.vendor}</span>}
                    {isAdmin && (
                      <span className="receipt-actions">
                        <button type="button" className="link-btn" onClick={() => editAmount(r)}>금액</button>
                        <button type="button" className="link-btn" onClick={() => remove(r)}>지우기</button>
                      </span>
                    )}
                  </figcaption>
                </figure>
              )
            })}
          </div>
          <p className="muted small">영수증 합계 {formatWon(sum)} / 거래 금액 {formatWon(amount)}</p>
        </>
      )}
      {list.length === 0 && <p className="muted small">아직 붙인 영수증이 없습니다.</p>}
      {isAdmin && (
        <>
          <ReceiptPicker drafts={drafts} onChange={setDrafts} />
          {drafts.length > 0 && <AdminButton className="btn-sm" onClick={upload} disabled={busy}>{busy ? '올리는 중…' : `영수증 ${drafts.length}장 올리기`}</AdminButton>}
        </>
      )}
    </div>
  )
}
