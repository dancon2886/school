import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { Link, useNavigate, useSearchParams } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { useOrg } from '../lib/org'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate } from '../lib/format'
import { AdminButton } from '../components/AdminButton'

export type MeetingKind = 'general' | 'extra' | 'board' | 'other'
export type AgendaResult = 'pending' | 'approved' | 'rejected' | 'tabled' | 'reported'

export interface Agenda {
  id?: string
  sort_order?: number
  title: string
  description: string | null
  result: AgendaResult
  votes_for: number | null
  votes_against: number | null
  votes_abstain: number | null
  result_note: string | null
}
export interface Meeting {
  id: string
  kind: MeetingKind
  title: string
  held_on: string
  location: string | null
  attendees: number | null
  status: 'planned' | 'done'
  minutes: string | null
  created_at: string
  deleted_at: string | null
  meeting_agendas: (Agenda & { id: string; deleted_at: string | null })[]
}
interface BylawsLink { id: string; version: number; agenda_id: string | null }

export const KIND_LABEL: Record<MeetingKind, string> = { general: '정기총회', extra: '임시총회', board: '운영진 회의', other: '기타 회의' }
export const RESULT_LABEL: Record<AgendaResult, string> = { pending: '상정', approved: '가결', rejected: '부결', tabled: '보류', reported: '보고' }

export function votesText(a: Pick<Agenda, 'votes_for' | 'votes_against' | 'votes_abstain'>): string {
  const parts = [
    a.votes_for != null && `찬성 ${a.votes_for}`,
    a.votes_against != null && `반대 ${a.votes_against}`,
    a.votes_abstain != null && `기권 ${a.votes_abstain}`,
  ].filter(Boolean)
  return parts.join('·')
}

const SELECT = '*, meeting_agendas(id, sort_order, title, description, result, votes_for, votes_against, votes_abstain, result_note, deleted_at)'

export function MeetingsPage() {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const [params, setParams] = useSearchParams()
  const [rows, setRows] = useState<Meeting[]>([])
  const [bylaws, setBylaws] = useState<BylawsLink[]>([])
  const [loading, setLoading] = useState(true)
  const [missing, setMissing] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [editing, setEditing] = useState<Meeting | 'new' | null>(null)
  const openId = params.get('id')

  const load = useCallback(async () => {
    const { data, error } = await supabase.from('meetings').select(SELECT).order('held_on', { ascending: false }).limit(100)
    setLoading(false)
    if (error) {
      if (/meetings/.test(error.message)) return setMissing(true)
      return setError(errorMessage(error))
    }
    const list = ((data as Meeting[]) ?? []).map((m) => ({
      ...m,
      meeting_agendas: m.meeting_agendas.filter((a) => !a.deleted_at).sort((x, y) => (x.sort_order ?? 0) - (y.sort_order ?? 0)),
    }))
    setRows(list)
    const b = await supabase.from('bylaws_versions').select('id, version, agenda_id').not('agenda_id', 'is', null)
    if (!b.error) setBylaws((b.data as BylawsLink[]) ?? [])
  }, [])
  useEffect(() => { void load() }, [load])

  if (missing) {
    return <div className="page"><section className="card"><h3>🗂️ 총회·회의록</h3><p>업데이트 SQL(20270107) 실행 후 쓸 수 있습니다. 관리자 홈 화면 맨 위 노란 상자를 확인하세요.</p></section></div>
  }
  if (editing) {
    return (
      <div className="page">
        <MeetingForm
          meeting={editing === 'new' ? null : editing}
          onCancel={() => setEditing(null)}
          onSaved={(id) => { setEditing(null); setParams({ id }, { replace: true }); void load() }}
        />
      </div>
    )
  }

  const live = rows.filter((m) => !m.deleted_at)
  const open = live.find((m) => m.id === openId)
  if (open) {
    return (
      <div className="page">
        <MeetingDetail meeting={open} bylaws={bylaws} isAdmin={isAdmin}
          onBack={() => setParams({}, { replace: true })}
          onEdit={() => setEditing(open)}
          onDeleted={() => { setParams({}, { replace: true }); void load() }} />
      </div>
    )
  }

  const planned = live.filter((m) => m.status === 'planned')
  const done = live.filter((m) => m.status === 'done')

  return (
    <div className="page">
      {error && <div className="alert alert-error">{error}</div>}
      <section className="card">
        <h3>🗂️ 총회·회의록</h3>
        <p className="small muted">총회 안건을 미리 올리고, 회의가 끝나면 안건별 결과(가결·부결)와 회의록을 남깁니다. 회칙을 고친 안건은 회칙 개정 이력과 연결됩니다.</p>
        <AdminButton onClick={() => setEditing('new')}>＋ 회의 만들기 (안건 올리기)</AdminButton>
      </section>

      {planned.length > 0 && (
        <section className="card">
          <h3>📣 다가오는 회의 · 안건</h3>
          <MeetingList rows={planned} onOpen={(id) => setParams({ id })} />
        </section>
      )}
      <section className="card">
        <h3>📚 지난 회의록</h3>
        {done.length > 0 ? <MeetingList rows={done} onOpen={(id) => setParams({ id })} /> : <p className="muted small">{loading ? '불러오는 중…' : '아직 확정된 회의록이 없습니다.'}</p>}
      </section>
    </div>
  )
}

function MeetingList({ rows, onOpen }: { rows: Meeting[]; onOpen: (id: string) => void }) {
  return (
    <ul className="list">
      {rows.map((m) => {
        const passed = m.meeting_agendas.filter((a) => a.result === 'approved').length
        return (
          <li key={m.id} className="list-item">
            <button type="button" className="link-button meeting-row" onClick={() => onOpen(m.id)}>
              <span><span className="badge">{KIND_LABEL[m.kind]}</span> <b>{m.title}</b></span>
              <span className="muted small">{formatDate(m.held_on)} · 안건 {m.meeting_agendas.length}건{m.status === 'done' && passed > 0 ? ` (가결 ${passed})` : ''}</span>
            </button>
          </li>
        )
      })}
    </ul>
  )
}

function MeetingDetail({ meeting: m, bylaws, isAdmin, onBack, onEdit, onDeleted }: {
  meeting: Meeting; bylaws: BylawsLink[]; isAdmin: boolean; onBack: () => void; onEdit: () => void; onDeleted: () => void
}) {
  const org = useOrg()
  const navigate = useNavigate()
  const [info, setInfo] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)

  function text(): string {
    const head = m.status === 'planned'
      ? [`[${org.org_name}] ${m.title} 안건 안내`, `📅 ${formatDate(m.held_on)}${m.location ? ` · 📍 ${m.location}` : ''}`]
      : [`[${org.org_name}] ${m.title} 결과`, `📅 ${formatDate(m.held_on)}${m.attendees != null ? ` · 참석 ${m.attendees}명` : ''}`]
    const items = m.meeting_agendas.map((a, k) => {
      const res = m.status === 'done' ? ` → ${RESULT_LABEL[a.result]}${votesText(a) ? `(${votesText(a)})` : ''}${a.result_note ? ` ${a.result_note}` : ''}` : ''
      return `제${k + 1}호 ${a.title}${res}${m.status === 'planned' && a.description ? `\n   ${a.description}` : ''}`
    })
    return [...head, '', ...items].join('\n')
  }
  async function copy() {
    try { await navigator.clipboard.writeText(text()); setInfo('카톡에 붙여 넣을 글을 복사했습니다.') } catch { setError('복사하지 못했습니다.') }
  }
  function print() {
    document.body.classList.add('print-meeting')
    const done = () => { document.body.classList.remove('print-meeting'); window.removeEventListener('afterprint', done) }
    window.addEventListener('afterprint', done)
    window.print()
    setTimeout(done, 1000)
  }
  async function remove() {
    if (!confirm(`「${m.title}」을(를) 지울까요? (기록은 보관되고 목록에서만 빠집니다)`)) return
    const { error } = await supabase.rpc('delete_meeting', { p_id: m.id })
    if (error) return setError(errorMessage(error))
    onDeleted()
  }

  return (
    <>
      {error && <div className="alert alert-error">{error}</div>}
      {info && <div className="alert alert-info">{info}</div>}
      <section className="card meeting-doc">
        <button type="button" className="link-btn small no-print" onClick={onBack}>← 목록</button>
        <h2 className="meeting-title">{m.title}</h2>
        <dl className="kv small">
          <dt>종류</dt><dd>{KIND_LABEL[m.kind]} {m.status === 'planned' ? <span className="badge">안건 공지</span> : <span className="badge badge-ok">회의록 확정</span>}</dd>
          <dt>날짜</dt><dd>{formatDate(m.held_on)}</dd>
          {m.location && (<><dt>장소</dt><dd>{m.location}</dd></>)}
          {m.attendees != null && (<><dt>참석</dt><dd>{m.attendees}명</dd></>)}
        </dl>

        <h4>안건</h4>
        {m.meeting_agendas.length === 0 && <p className="muted small">안건이 없습니다.</p>}
        <ol className="agenda-list">
          {m.meeting_agendas.map((a, k) => {
            const linked = bylaws.filter((b) => b.agenda_id === a.id)
            return (
              <li key={a.id} className="agenda-item">
                <div className="agenda-head">
                  <b>제{k + 1}호 {a.title}</b>
                  {m.status === 'done' && <span className={`badge agenda-${a.result}`}>{RESULT_LABEL[a.result]}</span>}
                </div>
                {a.description && <p className="small pre-wrap">{a.description}</p>}
                {m.status === 'done' && (votesText(a) || a.result_note) && (
                  <p className="small muted">{[votesText(a), a.result_note].filter(Boolean).join(' · ')}</p>
                )}
                {linked.map((b) => <p key={b.id} className="small">📜 <Link to={`/bylaws?v=${b.id}`}>회칙 {b.version}판</Link>으로 개정됨</p>)}
                {isAdmin && m.status === 'done' && a.result === 'approved' && /회칙|정관|규약/.test(a.title) && linked.length === 0 && (
                  <button type="button" className="btn btn-secondary btn-sm no-print" onClick={() => navigate(`/bylaws?agenda=${a.id}`)}>📜 이 안건으로 회칙 고치기</button>
                )}
              </li>
            )
          })}
        </ol>

        {m.minutes && (<><h4>회의록</h4><div className="pre-wrap meeting-minutes">{m.minutes}</div></>)}
      </section>
      <div className="btn-row no-print">
        <button type="button" className="btn btn-ghost" onClick={copy}>💬 카톡용 글 복사</button>
        <button type="button" className="btn btn-ghost" onClick={print}>🖨️ 인쇄·PDF</button>
        <AdminButton variant="secondary" onClick={onEdit}>{m.status === 'planned' ? '✏️ 고치기 / 결과 적기' : '✏️ 고치기'}</AdminButton>
        <AdminButton variant="danger" onClick={remove}>지우기</AdminButton>
      </div>
    </>
  )
}

const EMPTY_AGENDA: Agenda = { title: '', description: null, result: 'pending', votes_for: null, votes_against: null, votes_abstain: null, result_note: null }
const GENERAL_AGENDAS = ['지난해 사업 보고 및 결산 승인', '감사 보고', '올해 사업 계획 및 예산', '임원 선출', '기타 안건']

function minutesTemplate(f: { title: string; held_on: string; location: string; attendees: string }, agendas: Agenda[]): string {
  return [
    `일시: ${f.held_on}`,
    `장소: ${f.location || ''}`,
    `참석: ${f.attendees ? `${f.attendees}명` : '○명'} (성원 여부: )`,
    '',
    '1. 개회 선언',
    '2. 국민의례 / 인사말',
    ...agendas.filter((a) => a.title.trim()).map((a, k) => `${k + 3}. 제${k + 1}호 안건 「${a.title.trim()}」\n   - 설명:\n   - 토의:\n   - 결과:`),
    `${agendas.filter((a) => a.title.trim()).length + 3}. 폐회`,
    '',
    '기록: ',
  ].join('\n')
}

function MeetingForm({ meeting, onCancel, onSaved }: { meeting: Meeting | null; onCancel: () => void; onSaved: (id: string) => void }) {
  const today = new Date(Date.now() + 9 * 3600_000).toISOString().slice(0, 10)
  const [f, setF] = useState({
    kind: meeting?.kind ?? 'general' as MeetingKind,
    title: meeting?.title ?? `${new Date().getFullYear()} 정기총회`,
    held_on: meeting?.held_on ?? today,
    location: meeting?.location ?? '',
    attendees: meeting?.attendees != null ? String(meeting.attendees) : '',
    status: meeting?.status ?? 'planned' as Meeting['status'],
    minutes: meeting?.minutes ?? '',
  })
  const [agendas, setAgendas] = useState<Agenda[]>(meeting?.meeting_agendas.length ? meeting.meeting_agendas.map((a) => ({ ...a })) : GENERAL_AGENDAS.map((t) => ({ ...EMPTY_AGENDA, title: t })))
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const set = (k: keyof typeof f) => (e: React.ChangeEvent<HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>) => setF((x) => ({ ...x, [k]: e.target.value }))
  const setA = (k: number, patch: Partial<Agenda>) => setAgendas((list) => list.map((a, i) => (i === k ? { ...a, ...patch } : a)))
  const num = (s: string) => (s.replace(/[^0-9]/g, '') === '' ? null : Number(s.replace(/[^0-9]/g, '').slice(0, 6)))
  const showResults = f.status === 'done'

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const payload = {
      ...f,
      agendas: agendas.map((a) => ({
        id: a.id, title: a.title, description: a.description ?? '', result: showResults ? a.result : (a.result ?? 'pending'),
        votes_for: a.votes_for ?? '', votes_against: a.votes_against ?? '', votes_abstain: a.votes_abstain ?? '', result_note: a.result_note ?? '',
      })),
    }
    const { data, error } = await supabase.rpc('save_meeting', { p_id: meeting?.id ?? null, p: payload })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved(data as string)
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>{meeting ? '회의 고치기' : '새 회의'}</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <div className="segmented" role="group" aria-label="단계">
        <button type="button" className={f.status === 'planned' ? 'active' : ''} onClick={() => setF((x) => ({ ...x, status: 'planned' }))}>회의 전 (안건 공지)</button>
        <button type="button" className={f.status === 'done' ? 'active' : ''} onClick={() => setF((x) => ({ ...x, status: 'done' }))}>회의 후 (결과·회의록)</button>
      </div>
      <div className="grid-2">
        <label className="field"><span>종류</span>
          <select value={f.kind} onChange={set('kind')}>
            {(Object.keys(KIND_LABEL) as MeetingKind[]).map((k) => <option key={k} value={k}>{KIND_LABEL[k]}</option>)}
          </select>
        </label>
        <label className="field"><span>날짜</span><input type="date" required value={f.held_on} onChange={set('held_on')} /></label>
      </div>
      <label className="field"><span>회의 이름</span><input required maxLength={100} value={f.title} onChange={set('title')} /></label>
      <div className="grid-2">
        <label className="field"><span>장소</span><input maxLength={200} value={f.location} onChange={set('location')} /></label>
        {showResults && <label className="field"><span>참석 인원</span><input inputMode="numeric" value={f.attendees} onChange={(e) => setF((x) => ({ ...x, attendees: e.target.value.replace(/[^0-9]/g, '').slice(0, 6) }))} /></label>}
      </div>

      <h4>안건</h4>
      <ol className="agenda-edit">
        {agendas.map((a, k) => (
          <li key={a.id ?? `n${k}`}>
            <div className="agenda-edit-row">
              <input aria-label={`제${k + 1}호 안건`} placeholder={`제${k + 1}호 안건`} value={a.title} maxLength={200} onChange={(e) => setA(k, { title: e.target.value })} />
              <button type="button" className="btn btn-ghost btn-sm" aria-label="안건 빼기" onClick={() => setAgendas((l) => l.filter((_, i) => i !== k))}>✕</button>
            </div>
            <textarea rows={2} placeholder="설명 (선택)" value={a.description ?? ''} maxLength={5000} onChange={(e) => setA(k, { description: e.target.value })} />
            {showResults && (
              <div className="agenda-result-row">
                <label className="mini-field"><span>결과</span><select value={a.result} onChange={(e) => setA(k, { result: e.target.value as AgendaResult })}>
                  {(Object.keys(RESULT_LABEL) as AgendaResult[]).map((r) => <option key={r} value={r}>{RESULT_LABEL[r]}</option>)}
                </select></label>
                <label className="mini-field"><span>찬성</span><input inputMode="numeric" value={a.votes_for ?? ''} onChange={(e) => setA(k, { votes_for: num(e.target.value) })} /></label>
                <label className="mini-field"><span>반대</span><input inputMode="numeric" value={a.votes_against ?? ''} onChange={(e) => setA(k, { votes_against: num(e.target.value) })} /></label>
                <label className="mini-field"><span>기권</span><input inputMode="numeric" value={a.votes_abstain ?? ''} onChange={(e) => setA(k, { votes_abstain: num(e.target.value) })} /></label>
                <input className="agenda-note" placeholder="결과 메모 (예: 회장 홍길동 선출)" maxLength={2000} value={a.result_note ?? ''} onChange={(e) => setA(k, { result_note: e.target.value })} />
              </div>
            )}
          </li>
        ))}
      </ol>
      <button type="button" className="btn btn-ghost btn-sm" onClick={() => setAgendas((l) => [...l, { ...EMPTY_AGENDA }])}>＋ 안건 추가</button>

      {showResults && (
        <label className="field"><span>회의록</span>
          <textarea rows={12} maxLength={50000} value={f.minutes} onChange={set('minutes')} placeholder="회의 내용을 적으세요" />
          {!f.minutes && <button type="button" className="btn btn-ghost btn-sm" onClick={() => setF((x) => ({ ...x, minutes: minutesTemplate(x, agendas) }))}>📝 회의록 양식 넣기</button>}
        </label>
      )}
      <p className="muted small">{showResults ? '저장하면 회의록이 확정되어 회원 모두 볼 수 있습니다. 나중에 고쳐도 고친 기록이 남습니다.' : '저장하면 회원 모두 안건을 미리 볼 수 있습니다. 회의가 끝나면 「회의 후」로 바꿔 결과를 적으세요.'}</p>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '저장'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
