import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDateTime } from '../lib/format'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import { AdminButton } from '../components/AdminButton'
import { useMenuSettings, visibilityLabel, type Visibility } from '../lib/menuSettings'

type Status = 'received' | 'reviewing' | 'answered' | 'closed'

interface Suggestion {
  id: string
  author_id: string
  title: string
  body: string
  status: Status
  answer: string | null
  answered_by: string | null
  answered_at: string | null
  created_at: string
  /** DB 업데이트(메뉴 공개 범위) 전에는 없을 수 있음 */
  visibility?: Visibility
}

const STATUS_LABEL: Record<Status, string> = {
  received: '접수',
  reviewing: '검토 중',
  answered: '답변 완료',
  closed: '종료',
}

export function SuggestionsPage() {
  const { role, member } = useAuth()
  const isStaff = hasPermission(role, 'staff')
  const names = useMemberNames()
  const { settings, missing } = useMenuSettings()
  const newVisibility = settings.suggestions
  const [rows, setRows] = useState<Suggestion[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [writing, setWriting] = useState(false)
  const [filter, setFilter] = useState<'all' | 'open'>('open')
  const [openId, setOpenId] = useState<string | null>(null)

  const load = useCallback(async () => {
    setLoading(true)
    // RLS: 본인 건의 + 공개 범위에 해당하는 건의만 조회된다(관리자는 전체)
    const { data, error } = await supabase
      .from('suggestions')
      .select('*')
      .is('deleted_at', null)
      .order('created_at', { ascending: false })
    setLoading(false)
    if (error) return setError(errorMessage(error))
    setRows((data as Suggestion[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  const shown = isStaff && filter === 'open' ? rows.filter((r) => r.status === 'received' || r.status === 'reviewing') : rows

  return (
    <div className="page">
      <div className="toolbar">
        <button type="button" className="btn btn-primary" onClick={() => setWriting((v) => !v)}>건의 작성</button>
        {isStaff && (
          <div className="segmented" role="group" aria-label="보기">
            <button type="button" className={filter === 'open' ? 'active' : ''} onClick={() => setFilter('open')}>처리할 건의</button>
            <button type="button" className={filter === 'all' ? 'active' : ''} onClick={() => setFilter('all')}>전체</button>
          </div>
        )}
      </div>
      <p className="muted small">
        새로 쓰는 건의는 <b>{missing ? '작성자 본인과 운영진' : visibilityLabel(newVisibility, true)}</b>에게 공개됩니다.
        {' '}(공개 범위는 관리자 설정 → 메뉴 공개 범위에서 정합니다)
      </p>

      {writing && <SuggestionForm onCancel={() => setWriting(false)} onSaved={() => { setWriting(false); void load() }} />}
      {error && <div className="alert alert-error">{error}</div>}

      <section className="card">
        <h3>건의 목록 {loading ? '' : `${shown.length}건`}</h3>
        {loading ? <p className="muted">불러오는 중…</p> : shown.length === 0 ? (
          <p className="muted">{isStaff ? '해당하는 건의가 없습니다.' : '볼 수 있는 건의가 없습니다.'}</p>
        ) : (
          <ul className="list">
            {shown.map((s) => {
              const open = openId === s.id
              return (
                <li key={s.id} className="list-item list-item-col">
                  <button type="button" className="row-button" onClick={() => setOpenId(open ? null : s.id)} aria-expanded={open}>
                    <span><span className={`badge badge-status-${s.status}`}>{STATUS_LABEL[s.status]}</span> <b>{s.title}</b></span>
                    <span className="muted small">
                      {formatDateTime(s.created_at)} · {s.author_id === member?.id ? '나' : nameOf(names, s.author_id)}
                      {s.visibility && <> · 🔐 {visibilityLabel(s.visibility, true)}</>}
                    </span>
                  </button>
                  {open && <SuggestionDetail s={s} onChanged={load} />}
                </li>
              )
            })}
          </ul>
        )}
      </section>
    </div>
  )
}

function SuggestionDetail({ s, onChanged }: { s: Suggestion; onChanged: () => void }) {
  const { role, member } = useAuth()
  const names = useMemberNames()
  const isAdmin = hasPermission(role, 'admin')
  const [answer, setAnswer] = useState(s.answer ?? '')
  const [status, setStatus] = useState<Status>(s.status === 'received' ? 'answered' : s.status)
  const [visibility, setVisibility] = useState<Visibility | undefined>(s.visibility)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function save() {
    setBusy(true)
    setError(null)
    const hasAnswer = answer.trim().length > 0
    const { error } = await supabase
      .from('suggestions')
      .update({
        status,
        answer: hasAnswer ? answer.trim() : null,
        answered_by: hasAnswer ? member?.id ?? null : null,
        answered_at: hasAnswer ? new Date().toISOString() : null,
        ...(visibility && visibility !== s.visibility ? { visibility } : {}),
      })
      .eq('id', s.id)
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onChanged()
  }

  return (
    <div className="detail">
      <p className="pre-wrap">{s.body}</p>
      {s.answer && (
        <div className="answer-box">
          <b className="small">운영진 답변</b>
          <p className="pre-wrap">{s.answer}</p>
          <span className="muted small">{nameOf(names, s.answered_by)} · {formatDateTime(s.answered_at)}</span>
        </div>
      )}
      {hasPermission(role, 'staff') && (
        <div className="answer-form">
          {error && <div className="alert alert-error">{error}</div>}
          <label className="field"><span>답변</span>
            <textarea rows={4} value={answer} onChange={(e) => setAnswer(e.target.value)} disabled={!isAdmin} />
          </label>
          <div className="btn-row">
            <select value={status} onChange={(e) => setStatus(e.target.value as Status)} disabled={!isAdmin} aria-label="처리 상태">
              {(Object.keys(STATUS_LABEL) as Status[]).map((k) => <option key={k} value={k}>{STATUS_LABEL[k]}</option>)}
            </select>
            {visibility && (
              <select value={visibility} onChange={(e) => setVisibility(e.target.value as Visibility)} disabled={!isAdmin} aria-label="이 건의의 공개 범위">
                {(['all', 'staff', 'admin'] as Visibility[]).map((v) => <option key={v} value={v}>공개: {visibilityLabel(v, true)}</option>)}
              </select>
            )}
            <AdminButton onClick={save} disabled={busy}>{busy ? '저장 중…' : '답변 저장'}</AdminButton>
          </div>
        </div>
      )}
    </div>
  )
}

function SuggestionForm({ onCancel, onSaved }: { onCancel: () => void; onSaved: () => void }) {
  const [title, setTitle] = useState('')
  const [body, setBody] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const { error } = await supabase.from('suggestions').insert({ title: title.trim(), body: body.trim() })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>건의 작성</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>제목 *</span><input required value={title} onChange={(e) => setTitle(e.target.value)} /></label>
      <label className="field"><span>내용 *</span><textarea required rows={6} value={body} onChange={(e) => setBody(e.target.value)} /></label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '보내는 중…' : '보내기'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
