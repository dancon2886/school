import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage } from '../lib/format'
import { formatEventTime, fromLocalInput } from '../lib/datetime'
import { AdminButton } from '../components/AdminButton'
import { useOrg } from '../lib/org'
import { KakaoTextButton } from '../components/KakaoText'
import { pollText } from '../lib/kakaoTemplates'
import { useScrollToId } from '../lib/useScrollToId'

interface Poll {
  id: string
  title: string
  description: string | null
  starts_at: string
  ends_at: string | null
  allow_multiple: boolean
  is_anonymous: boolean
}
interface PollOption { id: string; poll_id: string; label: string; sort_order: number }
interface Result { option_id: string; label: string; votes: number }

function pollState(p: Poll): 'upcoming' | 'open' | 'closed' {
  const now = Date.now()
  if (new Date(p.starts_at).getTime() > now) return 'upcoming'
  if (p.ends_at && new Date(p.ends_at).getTime() < now) return 'closed'
  return 'open'
}

export function PollsPage() {
  const { member } = useAuth()
  const [polls, setPolls] = useState<Poll[]>([])
  const [options, setOptions] = useState<PollOption[]>([])
  const [myVotes, setMyVotes] = useState<{ poll_id: string; option_id: string }[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [creating, setCreating] = useState(false)
  useScrollToId('poll-', !loading)

  const load = useCallback(async () => {
    if (!member) return
    setLoading(true)
    const { data, error } = await supabase
      .from('polls')
      .select('id, title, description, starts_at, ends_at, allow_multiple, is_anonymous')
      .is('deleted_at', null)
      .order('created_at', { ascending: false })
    if (error) {
      setLoading(false)
      return setError(errorMessage(error))
    }
    const list = (data as Poll[]) ?? []
    setPolls(list)
    if (list.length) {
      const ids = list.map((p) => p.id)
      const [{ data: opts }, { data: votes }] = await Promise.all([
        supabase.from('poll_options').select('id, poll_id, label, sort_order').in('poll_id', ids).order('sort_order'),
        supabase.from('poll_votes').select('poll_id, option_id').eq('member_id', member.id).in('poll_id', ids),
      ])
      setOptions((opts as PollOption[]) ?? [])
      setMyVotes((votes as { poll_id: string; option_id: string }[]) ?? [])
    }
    setLoading(false)
  }, [member])

  useEffect(() => {
    void load()
  }, [load])

  const open = polls.filter((p) => pollState(p) !== 'closed')
  const closed = polls.filter((p) => pollState(p) === 'closed')

  return (
    <div className="page">
      <div className="toolbar">
        <AdminButton onClick={() => setCreating((v) => !v)}>투표 만들기</AdminButton>
      </div>
      {creating && <PollForm onCancel={() => setCreating(false)} onSaved={() => { setCreating(false); void load() }} />}
      {error && <div className="alert alert-error">{error}</div>}

      {loading ? <p className="muted">불러오는 중…</p> : polls.length === 0 ? (
        <section className="card"><p className="muted">진행 중인 투표가 없습니다.</p></section>
      ) : (
        <>
          {open.map((p) => (
            <PollCard key={p.id} poll={p} options={options.filter((o) => o.poll_id === p.id)}
              mine={myVotes.filter((v) => v.poll_id === p.id).map((v) => v.option_id)} onChanged={load} />
          ))}
          {closed.length > 0 && <h3 className="section-title">마감된 투표</h3>}
          {closed.map((p) => (
            <PollCard key={p.id} poll={p} options={options.filter((o) => o.poll_id === p.id)}
              mine={myVotes.filter((v) => v.poll_id === p.id).map((v) => v.option_id)} onChanged={load} />
          ))}
        </>
      )}
    </div>
  )
}

function PollCard({ poll: p, options, mine, onChanged }: { poll: Poll; options: PollOption[]; mine: string[]; onChanged: () => void }) {
  const org = useOrg()
  const { member, role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const state = pollState(p)
  const voted = mine.length > 0
  const [selected, setSelected] = useState<string[]>(mine)
  const [results, setResults] = useState<Result[] | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [changing, setChanging] = useState(false)
  // 결과는 투표한 뒤 또는 마감 후 공개(운영진은 언제나)
  const showResults = voted || state === 'closed' || hasPermission(role, 'staff')
  const canVote = state === 'open' && (!voted || changing)

  useEffect(() => {
    setSelected(mine)
  }, [mine.join(',')]) // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    if (!showResults) return
    supabase.rpc('get_poll_results', { p_poll_id: p.id }).then(({ data }) => setResults((data as Result[]) ?? []))
  }, [showResults, p.id, mine.join(',')]) // eslint-disable-line react-hooks/exhaustive-deps

  function toggle(id: string) {
    if (p.allow_multiple) setSelected((s) => (s.includes(id) ? s.filter((x) => x !== id) : [...s, id]))
    else setSelected([id])
  }

  async function submit() {
    if (!member || selected.length === 0) return
    setBusy(true)
    setError(null)
    // 다시 투표: 기존 표를 지우고 새로 넣는다(투표 기간 안에서만 서버가 허용)
    if (voted) {
      const { error } = await supabase.from('poll_votes').delete().eq('poll_id', p.id).eq('member_id', member.id)
      if (error) { setBusy(false); return setError(errorMessage(error)) }
    }
    const { error } = await supabase
      .from('poll_votes')
      .insert(selected.map((option_id) => ({ poll_id: p.id, option_id, member_id: member.id })))
    setBusy(false)
    if (error) return setError(errorMessage(error))
    setChanging(false)
    onChanged()
  }

  async function closeNow() {
    if (!confirm('지금 투표를 마감할까요?')) return
    const { error } = await supabase.from('polls').update({ ends_at: new Date().toISOString() }).eq('id', p.id)
    if (error) return setError(errorMessage(error))
    onChanged()
  }

  async function remove() {
    if (!confirm(`"${p.title}" 투표를 삭제할까요?\n(기록은 보관되고 목록에서만 사라집니다)`)) return
    const { error } = await supabase.from('polls').update({ deleted_at: new Date().toISOString() }).eq('id', p.id)
    if (error) return setError(errorMessage(error))
    onChanged()
  }

  const total = results?.reduce((s, r) => s + Number(r.votes), 0) ?? 0
  const max = results?.reduce((m, r) => Math.max(m, Number(r.votes)), 0) ?? 0

  return (
    <section id={`poll-${p.id}`} className={`card ${state === 'closed' ? 'is-past' : ''}`}>
      <div className="event-head">
        <h3>{p.title}</h3>
        <span className={`badge badge-poll-${state}`}>{state === 'open' ? '진행 중' : state === 'closed' ? '마감' : '예정'}</span>
      </div>
      {p.description && <p className="pre-wrap">{p.description}</p>}
      <p className="muted small">
        {p.is_anonymous ? '🔒 익명 투표 (누가 무엇을 골랐는지 운영진도 볼 수 없음)' : '기명 투표 (운영진이 투표자를 볼 수 있음)'}
        {' · '}{p.allow_multiple ? '여러 개 선택 가능' : '하나만 선택'}
        {p.ends_at && ` · 마감 ${formatEventTime(p.ends_at)}`}
        {state === 'upcoming' && ` · 시작 ${formatEventTime(p.starts_at)}`}
      </p>
      {error && <div className="alert alert-error">{error}</div>}

      {canVote ? (
        <div className="poll-options">
          {options.map((o) => (
            <label key={o.id} className={`poll-option ${selected.includes(o.id) ? 'selected' : ''}`}>
              <input type={p.allow_multiple ? 'checkbox' : 'radio'} name={`poll-${p.id}`}
                checked={selected.includes(o.id)} onChange={() => toggle(o.id)} />
              <span>{o.label}</span>
            </label>
          ))}
          <div className="btn-row">
            <button type="button" className="btn btn-primary" disabled={busy || selected.length === 0} onClick={submit}>
              {busy ? '저장 중…' : voted ? '다시 투표' : '투표하기'}
            </button>
            {changing && <button type="button" className="btn btn-ghost" onClick={() => { setChanging(false); setSelected(mine) }}>취소</button>}
          </div>
        </div>
      ) : null}

      {showResults && results && !canVote && (
        <div className="poll-results">
          {results.map((r) => {
            const v = Number(r.votes)
            const pct = total ? Math.round((v / total) * 100) : 0
            return (
              <div key={r.option_id} className={`poll-result ${mine.includes(r.option_id) ? 'mine' : ''}`}>
                <div className="poll-result-label">
                  <span>{mine.includes(r.option_id) && '✔ '}{r.label}</span>
                  <span className={v === max && v > 0 ? 'strong' : 'muted'}>{v}표 ({pct}%)</span>
                </div>
                <div className="bar"><div className="bar-fill" style={{ width: `${pct}%` }} /></div>
              </div>
            )
          })}
          <p className="muted small">총 {total}표{p.allow_multiple && ' (복수 선택 포함)'}</p>
        </div>
      )}
      {state === 'open' && !showResults && !canVote && <p className="muted small">투표하면 결과를 볼 수 있습니다.</p>}

      <div className="btn-row">
        {state === 'open' && voted && !changing && (
          <button type="button" className="btn btn-ghost btn-sm" onClick={() => setChanging(true)}>선택 바꾸기</button>
        )}
        {state !== 'closed' && <KakaoTextButton build={() => pollText(org.org_name, p)} title={p.title} label="💬 투표 부탁 문구" />}
        {isAdmin && state !== 'closed' && <AdminButton variant="secondary" className="btn-sm" onClick={closeNow}>지금 마감</AdminButton>}
        {isAdmin && <AdminButton variant="danger" className="btn-sm" onClick={remove}>삭제</AdminButton>}
      </div>
    </section>
  )
}

function PollForm({ onCancel, onSaved }: { onCancel: () => void; onSaved: () => void }) {
  const [title, setTitle] = useState('')
  const [description, setDescription] = useState('')
  const [endsAt, setEndsAt] = useState('')
  const [allowMultiple, setAllowMultiple] = useState(false)
  const [anonymous, setAnonymous] = useState(true)
  const [opts, setOpts] = useState(['', ''])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    const labels = opts.map((o) => o.trim()).filter(Boolean)
    if (labels.length < 2) return setError('선택지를 2개 이상 입력하세요.')
    if (endsAt && new Date(endsAt).getTime() <= Date.now()) return setError('마감 시각은 지금 이후여야 합니다.')
    setBusy(true)
    setError(null)
    const { data, error } = await supabase
      .from('polls')
      .insert({
        title: title.trim(),
        description: description.trim() || null,
        ends_at: fromLocalInput(endsAt),
        allow_multiple: allowMultiple,
        is_anonymous: anonymous,
      })
      .select('id')
      .single()
    if (error || !data) { setBusy(false); return setError(errorMessage(error)) }
    const { error: optErr } = await supabase
      .from('poll_options')
      .insert(labels.map((label, i) => ({ poll_id: data.id, label, sort_order: i + 1 })))
    setBusy(false)
    if (optErr) return setError(errorMessage(optErr))
    onSaved()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>새 투표</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>질문 *</span><input required value={title} onChange={(e) => setTitle(e.target.value)} placeholder="예: 송년회 장소는 어디가 좋을까요?" /></label>
      <label className="field"><span>설명</span><textarea rows={3} value={description} onChange={(e) => setDescription(e.target.value)} /></label>
      <div className="field">
        <span>선택지 * (2개 이상)</span>
        {opts.map((o, i) => (
          <div key={i} className="option-row">
            <input value={o} placeholder={`선택지 ${i + 1}`} onChange={(e) => setOpts((arr) => arr.map((x, j) => (j === i ? e.target.value : x)))} />
            {opts.length > 2 && (
              <button type="button" className="btn btn-ghost btn-sm" aria-label="선택지 삭제"
                onClick={() => setOpts((arr) => arr.filter((_, j) => j !== i))}>✕</button>
            )}
          </div>
        ))}
        <button type="button" className="link-btn small" onClick={() => setOpts((arr) => [...arr, ''])}>+ 선택지 추가</button>
      </div>
      <label className="field"><span>마감 (비우면 직접 마감할 때까지)</span>
        <input type="datetime-local" value={endsAt} onChange={(e) => setEndsAt(e.target.value)} />
      </label>
      <label className="checkbox field-inline">
        <input type="checkbox" checked={allowMultiple} onChange={(e) => setAllowMultiple(e.target.checked)} />
        <span>여러 개 선택 허용</span>
      </label>
      <label className="checkbox field-inline">
        <input type="checkbox" checked={anonymous} onChange={(e) => setAnonymous(e.target.checked)} />
        <span>익명 투표 (운영진도 누가 무엇을 골랐는지 볼 수 없음)</span>
      </label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '만드는 중…' : '투표 만들기'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
