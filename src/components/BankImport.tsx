import { useMemo, useState, type ChangeEvent } from 'react'
import { supabase } from '../lib/supabase'
import { errorMessage, formatDateTime, formatWon } from '../lib/format'
import {
  detectHeader, FIELD_LABEL, parseRows, PasswordRequiredError, readBankFile, sha256Hex,
  type Field, type Mapping, type Table,
} from '../lib/bankFile'

const FIELDS: Field[] = ['date', 'time', 'type', 'amount', 'income', 'expense', 'balance', 'name', 'memo']

interface ImportResult {
  inserted: number
  duplicates: number
  errors: number
}

/**
 * 통장 거래내역 파일 올리기.
 * 파일은 휴대폰 안에서만 열어서 거래 줄만 서버로 보낸다(비밀번호·계좌 머리글 등은 보내지 않음).
 */
export function BankImport({ onDone }: { onDone: () => void }) {
  const [file, setFile] = useState<File | null>(null)
  const [needPassword, setNeedPassword] = useState(false)
  const [password, setPassword] = useState('')
  const [table, setTable] = useState<Table | null>(null)
  const [headerRow, setHeaderRow] = useState(0)
  const [mapping, setMapping] = useState<Mapping>({})
  const [bank, setBank] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [result, setResult] = useState<ImportResult | null>(null)

  async function open(f: File, pw?: string) {
    setBusy(true)
    setError(null)
    setResult(null)
    try {
      const t = await readBankFile(f, pw)
      const d = detectHeader(t)
      setTable(t)
      setHeaderRow(d.headerRow)
      setMapping(d.mapping)
      setNeedPassword(false)
      setPassword('')
      const head = t.slice(0, d.headerRow).flat().join(' ') + ' ' + f.name
      setBank(/카카오|kakao/i.test(head) ? '카카오뱅크' : /국민|KB/i.test(head) ? 'KB국민은행' : /신한/.test(head) ? '신한은행'
        : /농협|NH/i.test(head) ? 'NH농협' : /우리/.test(head) ? '우리은행' : /하나/.test(head) ? '하나은행' : /토스/.test(head) ? '토스뱅크' : '')
    } catch (e) {
      if (e instanceof PasswordRequiredError) setNeedPassword(true)
      else setError(e instanceof Error ? e.message : String(e))
    } finally {
      setBusy(false)
    }
  }

  function onPick(e: ChangeEvent<HTMLInputElement>) {
    const f = e.target.files?.[0]
    e.target.value = ''
    if (!f) return
    setFile(f)
    setTable(null)
    void open(f)
  }

  const parsed = useMemo(() => (table ? parseRows(table, headerRow, mapping) : []), [table, headerRow, mapping])
  const ok = parsed.filter((r) => !r.error)
  const bad = parsed.filter((r) => r.error)
  const inc = ok.filter((r) => r.direction === 'income')
  const exp = ok.filter((r) => r.direction === 'expense')

  async function upload() {
    if (!file || ok.length === 0) return
    setBusy(true)
    setError(null)
    const { data, error } = await supabase.rpc('import_bank_transactions', {
      p_file_name: file.name,
      p_bank_name: bank || null,
      p_file_sha256: await sha256Hex(file),
      p_rows: ok.map(({ error: _e, ...r }) => r),
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    setResult(data as ImportResult)
    setTable(null)
  }

  const header = table?.[headerRow] ?? []

  return (
    <>
      <section className="card">
        <h3>통장 거래내역 올리기</h3>
        <ol className="steps small">
          <li>은행 앱에서 거래내역을 <b>엑셀(.xlsx) 또는 CSV</b>로 내려받습니다. (카카오뱅크: 계좌 → 거래내역 → 내보내기)</li>
          <li>아래 버튼으로 파일을 고릅니다. 비밀번호가 걸린 파일은 비밀번호를 입력합니다.</li>
          <li>미리보기를 확인하고 <b>올리기</b>를 누릅니다. 이미 올린 거래는 자동으로 건너뜁니다.</li>
        </ol>
        <p className="muted small">🔐 파일과 비밀번호는 이 휴대폰 안에서만 열고, 서버에는 거래 줄(날짜·금액·입금자명·잔액·메모)만 저장됩니다.</p>
        <label className={`btn btn-primary ${busy ? 'btn-locked' : ''}`}>
          📂 거래내역 파일 고르기
          <input type="file" hidden accept=".xlsx,.xls,.csv,.txt,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet,text/csv" onChange={onPick} disabled={busy} />
        </label>
        {file && <p className="small">선택한 파일: {file.name}</p>}
      </section>

      {needPassword && file && (
        <form className="card" onSubmit={(e) => { e.preventDefault(); void open(file, password) }}>
          <h3>🔒 파일 비밀번호</h3>
          <p className="muted small">은행에서 내려받을 때 정한 비밀번호입니다. (카카오뱅크는 보통 생년월일 6자리) 비밀번호는 저장되지 않습니다.</p>
          <label className="field"><span>비밀번호</span>
            <input type="password" autoComplete="off" inputMode="text" value={password} onChange={(e) => setPassword(e.target.value)} autoFocus />
          </label>
          <button className="btn btn-primary" disabled={busy || !password}>{busy ? '여는 중…' : '열기'}</button>
        </form>
      )}

      {busy && !needPassword && <p className="muted">처리 중…</p>}
      {error && <div className="alert alert-error pre-wrap">{error}</div>}

      {result && (
        <section className="card">
          <h3>✅ 올리기 완료</h3>
          <ul className="small">
            <li>새로 저장: <b>{result.inserted}건</b></li>
            <li>이미 있던 거래(건너뜀): {result.duplicates}건</li>
            {result.errors > 0 && <li className="expense">저장 못 함: {result.errors}건 (결산이 끝난 기간 등)</li>}
          </ul>
          <button type="button" className="btn btn-primary" onClick={onDone}>입금 → 회비 매칭하러 가기</button>
        </section>
      )}

      {table && (
        <>
          <section className="card">
            <h3>미리보기</h3>
            <p className="small">
              읽은 거래 <b>{ok.length}건</b> (입금 {inc.length}건 {formatWon(inc.reduce((s, r) => s + (r.amount ?? 0), 0))},
              {' '}출금 {exp.length}건 {formatWon(exp.reduce((s, r) => s + (r.amount ?? 0), 0))})
              {bad.length > 0 && <span className="expense"> · 읽지 못한 줄 {bad.length}건</span>}
            </p>
            <details>
              <summary className="small">열이 잘못 잡혔으면 여기서 고치세요</summary>
              <label className="field"><span>머리글 줄</span>
                <select value={headerRow} onChange={(e) => { const r = Number(e.target.value); setHeaderRow(r); setMapping(detectHeader(table.slice(r)).mapping) }}>
                  {table.slice(0, 40).map((row, i) => <option key={i} value={i}>{i + 1}번째 줄: {row.filter(Boolean).slice(0, 4).join(' | ')}</option>)}
                </select>
              </label>
              <div className="mapping-grid">
                {FIELDS.map((f) => (
                  <label key={f} className="field"><span>{FIELD_LABEL[f]}</span>
                    <select value={mapping[f] ?? ''} onChange={(e) => {
                      const v = e.target.value
                      setMapping((m) => { const n = { ...m }; if (v === '') delete n[f]; else n[f] = Number(v); return n })
                    }}>
                      <option value="">(없음)</option>
                      {header.map((h, i) => <option key={i} value={i}>{h || `${i + 1}번째 열`}</option>)}
                    </select>
                  </label>
                ))}
              </div>
            </details>
            <label className="field"><span>은행 이름</span><input value={bank} onChange={(e) => setBank(e.target.value)} placeholder="예: 카카오뱅크" /></label>
            <div className="table-wrap">
              <table className="table small">
                <thead><tr><th>일시</th><th>입금자·내용</th><th>금액</th><th>잔액</th></tr></thead>
                <tbody>
                  {parsed.slice(0, 100).map((r) => (
                    <tr key={r.row_no} className={r.error ? 'row-error' : ''}>
                      <td>{r.occurred_at ? formatDateTime(r.occurred_at) : '?'}</td>
                      <td>{r.counterparty_name ?? '-'}{r.description && <div className="muted">{r.description}</div>}{r.error && <div className="expense">⚠ {r.error}</div>}</td>
                      <td className={r.direction ?? ''}>{r.amount != null ? `${r.direction === 'expense' ? '-' : '+'}${formatWon(r.amount)}` : '?'}</td>
                      <td>{r.balance_after != null ? formatWon(r.balance_after) : '-'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              {parsed.length > 100 && <p className="muted small">처음 100줄만 보여줍니다.</p>}
            </div>
          </section>
          <div className="btn-row">
            <button type="button" className="btn btn-primary" disabled={busy || ok.length === 0} onClick={upload}>
              {busy ? '올리는 중…' : `${ok.length}건 올리기`}
            </button>
            <button type="button" className="btn btn-ghost" onClick={() => { setTable(null); setFile(null) }}>취소</button>
          </div>
        </>
      )}
    </>
  )
}
