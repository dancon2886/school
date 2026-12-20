import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { useOrg } from '../lib/org'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate } from '../lib/format'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import { AdminButton } from '../components/AdminButton'
import { buildBylaws, defaultBylawsInput, type BylawsInput } from '../lib/bylawsTemplate'

interface Version {
  id: string
  version: number
  title: string
  body: string
  effective_date: string | null
  note: string | null
  created_by: string | null
  created_at: string
  deleted_at: string | null
  agenda_id?: string | null
  meeting_agendas?: AgendaRef | null
}
interface AgendaRef {
  id: string
  title: string
  sort_order: number
  votes_for: number | null
  votes_against: number | null
  votes_abstain: number | null
  meeting_id: string
  meetings: { id: string; title: string; held_on: string } | null
}
interface AgendaOption { id: string; label: string; note: string }

const AGENDA_EMBED = '*, meeting_agendas(id, title, sort_order, votes_for, votes_against, votes_abstain, meeting_id, meetings(id, title, held_on))'

function agendaText(a: AgendaRef): string {
  const votes = [a.votes_for != null && `찬성 ${a.votes_for}`, a.votes_against != null && `반대 ${a.votes_against}`, a.votes_abstain != null && `기권 ${a.votes_abstain}`].filter(Boolean).join('·')
  return `${a.meetings?.title ?? '회의'} 제${a.sort_order}호 안건 의결${votes ? `(${votes})` : ''}`
}

type Mode = { kind: 'view' } | { kind: 'template' } | { kind: 'edit'; title: string; body: string; note: string; effective: string; agendaId?: string }

export function BylawsPage() {
  const { role } = useAuth()
  const org = useOrg()
  const names = useMemberNames()
  const isAdmin = hasPermission(role, 'admin')
  const [rows, setRows] = useState<Version[]>([])
  const [loading, setLoading] = useState(true)
  const [missing, setMissing] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [info, setInfo] = useState<string | null>(null)
  const [mode, setMode] = useState<Mode>({ kind: 'view' })
  const [params, setParams] = useSearchParams()
  const [selected, setSelected] = useState<string | null>(params.get('v'))

  const load = useCallback(async () => {
    // 총회·회의록(20270107) 전이면 안건 연결 없이 읽는다
    let res = await supabase.from('bylaws_versions').select(AGENDA_EMBED).order('version', { ascending: false })
    if (res.error && !/bylaws_versions/.test(res.error.message)) res = await supabase.from('bylaws_versions').select('*').order('version', { ascending: false })
    const { data, error } = res
    setLoading(false)
    if (error) {
      if (/bylaws_versions/.test(error.message)) return setMissing(true)
      return setError(errorMessage(error))
    }
    setRows((data as Version[]) ?? [])
  }, [])
  useEffect(() => { void load() }, [load])

  // 회의록의 「이 안건으로 회칙 고치기」에서 왔을 때
  const fromAgenda = params.get('agenda')
  useEffect(() => {
    if (!fromAgenda || loading || !isAdmin) return
    const cur = rows.find((r) => !r.deleted_at)
    setMode({ kind: 'edit', title: cur?.title ?? `${org.org_name} 회칙`, body: cur?.body ?? '', note: '', effective: '', agendaId: fromAgenda })
    setParams({}, { replace: true })
  }, [fromAgenda, loading, isAdmin, rows, org.org_name, setParams])

  if (missing) {
    return <div className="page"><section className="card"><h3>📜 회칙</h3><p>업데이트 SQL(20270104) 실행 후 쓸 수 있습니다. 관리자 홈 화면 맨 위 노란 상자를 확인하세요.</p></section></div>
  }

  const live = rows.filter((r) => !r.deleted_at)
  const current = live[0]
  const shown = rows.find((r) => r.id === selected) ?? current

  function print() {
    document.body.classList.add('print-bylaws')
    const done = () => { document.body.classList.remove('print-bylaws'); window.removeEventListener('afterprint', done) }
    window.addEventListener('afterprint', done)
    window.print()
    setTimeout(done, 1000)
  }
  async function copy() {
    if (!shown) return
    try {
      await navigator.clipboard.writeText(shown.body)
      setInfo('회칙 글을 복사했습니다. 카톡방에 붙여 넣으세요.')
    } catch {
      setError('복사하지 못했습니다. 글을 길게 눌러 직접 복사해 주세요.')
    }
  }
  async function toggleHide(v: Version) {
    const hide = !v.deleted_at
    if (hide && !confirm(`${v.version}판을 내릴까요? 회원에게 안 보이게 됩니다(운영진은 계속 봄).`)) return
    const { error } = await supabase.rpc('hide_bylaws_version', { p_id: v.id, p_hide: hide })
    if (error) return setError(errorMessage(error))
    setSelected(null)
    void load()
  }

  if (mode.kind === 'template') {
    return (
      <div className="page">
        <TemplateForm
          onCancel={() => setMode({ kind: 'view' })}
          onMake={(input) => setMode({ kind: 'edit', title: `${input.orgName.trim() || org.org_name} 회칙`, body: buildBylaws(input), note: current ? '템플릿으로 새로 작성' : '처음 제정', effective: input.effectiveDate })}
        />
      </div>
    )
  }
  if (mode.kind === 'edit') {
    return (
      <div className="page">
        <Editor
          initial={mode}
          nextVersion={(rows[0]?.version ?? 0) + 1}
          onCancel={() => setMode({ kind: 'view' })}
          onSaved={(v) => { setMode({ kind: 'view' }); setSelected(null); setInfo(`${v}판으로 저장했습니다. 회원 모두 「회칙」 메뉴에서 볼 수 있습니다.`); void load() }}
        />
      </div>
    )
  }

  return (
    <div className="page">
      {error && <div className="alert alert-error">{error}</div>}
      {info && <div className="alert alert-info">{info}</div>}

      {!loading && !current && (
        <section className="card">
          <h3>📜 아직 회칙이 없습니다</h3>
          <p className="small">모임 종류에 맞는 회칙 초안을 자동으로 만들어 드립니다. 회비·임기·경조금 같은 숫자만 넣으면 총칙·회원·임원·회의·재정·경조사·부칙이 갖춰진 회칙이 나오고, 글은 자유롭게 고칠 수 있습니다.</p>
          <AdminButton onClick={() => setMode({ kind: 'template' })}>📝 템플릿으로 회칙 만들기</AdminButton>
        </section>
      )}

      {shown && (
        <section className="card bylaws-doc">
          <div className="bylaws-head">
            <div>
              <span className="badge">{shown.version}판{shown.id === current?.id ? ' · 지금 회칙' : ''}{shown.deleted_at ? ' · 내린 판' : ''}</span>
              <span className="muted small"> {shown.effective_date ? `${formatDate(shown.effective_date)}부터 시행` : `${formatDate(shown.created_at)} 저장`}</span>
            </div>
          </div>
          <BylawsBody text={shown.body} />
          <p className="muted small no-print">{shown.note && `고친 이유: ${shown.note} · `}{formatDate(shown.created_at)} {nameOf(names, shown.created_by)} 저장</p>
          {shown.meeting_agendas && <p className="small no-print">📋 <Link to={`/meetings?id=${shown.meeting_agendas.meeting_id}`}>{agendaText(shown.meeting_agendas)}</Link></p>}
          <div className="btn-row no-print">
            <button type="button" className="btn btn-ghost" onClick={print}>🖨️ 인쇄·PDF</button>
            <button type="button" className="btn btn-ghost" onClick={copy}>💬 글 복사</button>
            {shown.id !== current?.id && <button type="button" className="btn btn-ghost" onClick={() => setSelected(null)}>지금 회칙 보기</button>}
          </div>
        </section>
      )}

      {current && (
        <section className="card no-print">
          <h3>회칙 고치기</h3>
          <p className="small muted">고치면 새 판으로 쌓이고, 지난 판도 아래에 그대로 남습니다. 보통 총회에서 의결한 뒤 고칩니다.</p>
          <div className="btn-row">
            <AdminButton onClick={() => setMode({ kind: 'edit', title: current.title, body: current.body, note: '', effective: '' })}>✏️ 지금 회칙 고치기</AdminButton>
            <AdminButton variant="secondary" onClick={() => setMode({ kind: 'template' })}>📝 템플릿으로 새로 만들기</AdminButton>
          </div>
        </section>
      )}

      {rows.length > 0 && (
        <section className="card no-print">
          <h3>📜 개정 이력</h3>
          <ul className="list">
            {rows.map((r) => (
              <li key={r.id} className="list-item list-item-wrap">
                <button type="button" className="link-button" onClick={() => setSelected(r.id)}>
                  <b>{r.version}판</b> {r.effective_date ? `${formatDate(r.effective_date)} 시행` : formatDate(r.created_at)}
                  {r.id === current?.id && <span className="badge">지금</span>}
                  {r.deleted_at && <span className="badge">내림</span>}
                </button>
                <span className="muted small">{[r.note, r.meeting_agendas && agendaText(r.meeting_agendas)].filter(Boolean).join(' · ')}</span>
                {isAdmin && <button type="button" className="btn btn-ghost btn-sm" onClick={() => toggleHide(r)}>{r.deleted_at ? '되살리기' : '내리기'}</button>}
              </li>
            ))}
          </ul>
        </section>
      )}
      {loading && <p className="muted">불러오는 중…</p>}
    </div>
  )
}

function Editor({ initial, nextVersion, onCancel, onSaved }: {
  initial: { title: string; body: string; note: string; effective: string; agendaId?: string }
  nextVersion: number
  onCancel: () => void
  onSaved: (version: number) => void
}) {
  const [title, setTitle] = useState(initial.title)
  const [body, setBody] = useState(initial.body)
  const [note, setNote] = useState(initial.note)
  const [effective, setEffective] = useState(initial.effective)
  const [agendaId, setAgendaId] = useState(initial.agendaId ?? '')
  const [agendas, setAgendas] = useState<AgendaOption[]>([])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    // 가결된 안건 중에서 고를 수 있게 (총회·회의록 설치 전이면 조용히 건너뜀)
    void supabase.from('meeting_agendas')
      .select('id, title, sort_order, votes_for, votes_against, votes_abstain, meeting_id, meetings!inner(id, title, held_on, status)')
      .eq('result', 'approved').is('deleted_at', null).order('created_at', { ascending: false }).limit(30)
      .then(({ data, error }) => {
        if (error || !data) return
        const opts = (data as unknown as AgendaRef[]).map((a) => ({ id: a.id, label: `${a.meetings?.title ?? ''} 제${a.sort_order}호 ${a.title}`, note: agendaText(a) }))
        setAgendas(opts)
        const pre = opts.find((o) => o.id === initial.agendaId)
        if (pre) setNote((n) => n || pre.note)
      })
  }, [initial.agendaId])

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (!confirm(`${nextVersion}판으로 저장할까요? 회원 모두에게 바로 보입니다.`)) return
    setBusy(true)
    setError(null)
    const { data, error } = await supabase.rpc('save_bylaws', {
      p_title: title, p_body: body, p_effective_date: effective || null, p_note: note || null,
      ...(agendaId ? { p_agenda_id: agendaId } : {}),
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved(data as number)
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>✏️ 회칙 {nextVersion}판 작성</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>제목</span><input value={title} maxLength={100} onChange={(e) => setTitle(e.target.value)} required /></label>
      <label className="field"><span>회칙 내용</span>
        <textarea className="bylaws-editor" rows={22} value={body} maxLength={100000} onChange={(e) => setBody(e.target.value)} required />
        <small className="muted">「○○」, 금액, 날짜 등을 모임에 맞게 고치세요. 조 번호는 직접 맞춰 주세요.</small>
      </label>
      <div className="grid-2">
        <label className="field"><span>시행일 (선택)</span><input type="date" value={effective} onChange={(e) => setEffective(e.target.value)} /></label>
        <label className="field"><span>고친 이유 (선택)</span><input value={note} maxLength={500} placeholder="예: 2027년 정기총회 의결" onChange={(e) => setNote(e.target.value)} /></label>
      </div>
      {agendas.length > 0 && (
        <label className="field"><span>의결한 회의 안건 (선택)</span>
          <select value={agendaId} onChange={(e) => { setAgendaId(e.target.value); const o = agendas.find((x) => x.id === e.target.value); if (o && !note) setNote(o.note) }}>
            <option value="">연결 안 함</option>
            {agendas.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
          </select>
          <small className="muted">고르면 개정 이력에 「어느 총회에서 몇 표로 의결」했는지 남습니다.</small>
        </label>
      )}
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : `${nextVersion}판으로 저장`}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}

function TemplateForm({ onCancel, onMake }: { onCancel: () => void; onMake: (i: BylawsInput) => void }) {
  const org = useOrg()
  const [v, setV] = useState<BylawsInput>(() => defaultBylawsInput(org))
  const set = <K extends keyof BylawsInput>(k: K, val: BylawsInput[K]) => setV((p) => ({ ...p, [k]: val }))
  const num = (s: string) => Math.max(0, Number(s.replace(/[^0-9]/g, '')) || 0)
  const months = Array.from({ length: 12 }, (_, k) => k + 1)

  return (
    <form className="card" onSubmit={(e) => { e.preventDefault(); onMake(v) }}>
      <h3>📝 회칙 템플릿</h3>
      <p className="small">아래 내용만 채우면 회칙 초안이 나옵니다. 다음 화면에서 글을 자유롭게 고친 뒤 저장하세요.</p>
      <label className="field"><span>모임 이름</span><input value={v.orgName} onChange={(e) => set('orgName', e.target.value)} required /></label>
      <label className="field"><span>모임의 목적 (…하는 것)</span><textarea rows={2} value={v.purpose} onChange={(e) => set('purpose', e.target.value)} required /></label>
      <label className="field"><span>가입 자격 (…한 사람)</span><input value={v.qualification} onChange={(e) => set('qualification', e.target.value)} required /></label>

      <h4>임원</h4>
      <div className="grid-2">
        <label className="field"><span>임기</span>
          <select value={v.termYears} onChange={(e) => set('termYears', Number(e.target.value))}>
            {[1, 2, 3].map((n) => <option key={n} value={n}>{n}년</option>)}
          </select>
        </label>
        <label className="checkbox small" style={{ alignSelf: 'center' }}>
          <input type="checkbox" checked={v.viceChair} onChange={(e) => set('viceChair', e.target.checked)} />
          <span>부회장 두기</span>
        </label>
      </div>

      <h4>회비·회계</h4>
      <div className="grid-2">
        <label className="field"><span>회비</span>
          <select value={v.duesKind} onChange={(e) => set('duesKind', e.target.value as BylawsInput['duesKind'])}>
            <option value="monthly">매달 내기</option>
            <option value="yearly">1년에 한 번</option>
            <option value="none">회비 없음(그때그때 나눔)</option>
          </select>
        </label>
        {v.duesKind !== 'none' && (
          <label className="field"><span>회비 금액(원)</span><input inputMode="numeric" value={v.duesAmount.toLocaleString('ko-KR')} onChange={(e) => set('duesAmount', num(e.target.value))} /></label>
        )}
        <label className="field"><span>입회비(원, 없으면 0)</span><input inputMode="numeric" value={v.joinFee.toLocaleString('ko-KR')} onChange={(e) => set('joinFee', num(e.target.value))} /></label>
        <label className="field"><span>회계연도 시작</span>
          <select value={v.fiscalStartMonth} onChange={(e) => set('fiscalStartMonth', Number(e.target.value))}>
            {months.map((m) => <option key={m} value={m}>{m}월 1일</option>)}
          </select>
        </label>
        <label className="field"><span>몇 달 미납이면 경조금 보류</span>
          <select value={v.arrearsMonths} onChange={(e) => set('arrearsMonths', Number(e.target.value))}>
            {[3, 6, 12, 24].map((m) => <option key={m} value={m}>{m}개월</option>)}
          </select>
        </label>
      </div>

      <h4>총회</h4>
      <div className="grid-2">
        <label className="field"><span>정기총회</span>
          <select value={v.meetingMonth} onChange={(e) => set('meetingMonth', Number(e.target.value))}>
            {months.map((m) => <option key={m} value={m}>매년 {m}월</option>)}
          </select>
        </label>
        <label className="checkbox small" style={{ alignSelf: 'center' }}>
          <input type="checkbox" checked={v.quorumHalf} onChange={(e) => set('quorumHalf', e.target.checked)} />
          <span>회원 절반 이상 와야 총회 성립</span>
        </label>
      </div>

      <h4>경조금</h4>
      <div className="grid-2">
        <label className="field"><span>경사(결혼 등)</span><input inputMode="numeric" value={v.happyAmount.toLocaleString('ko-KR')} onChange={(e) => set('happyAmount', num(e.target.value))} /></label>
        <label className="field"><span>조사(본인·배우자·부모상)</span><input inputMode="numeric" value={v.sadAmount.toLocaleString('ko-KR')} onChange={(e) => set('sadAmount', num(e.target.value))} /></label>
      </div>
      <label className="field"><span>시행일</span><input type="date" value={v.effectiveDate} onChange={(e) => set('effectiveDate', e.target.value)} required /></label>

      <p className="muted small">※ 일반적인 친목 모임 회칙을 참고한 초안입니다. 법률 자문이 아니므로, 필요하면 총회에서 함께 읽고 고쳐 쓰세요.</p>
      <div className="btn-row">
        <button className="btn btn-primary">회칙 초안 만들기 →</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}

/** 회칙 글을 읽기 쉽게: 제목·장은 굵게 크게, 조 제목은 굵게 (글 자체는 그대로) */
function BylawsBody({ text }: { text: string }) {
  const lines = text.replace(/\r/g, '').split('\n')
  const firstIdx = lines.findIndex((l) => l.trim() !== '')
  return (
    <div className="bylaws-body">
      {lines.map((line, k) => {
        const t = line.trim()
        if (!t) return null
        if (k === firstIdx && /회칙|정관|규약|규칙/.test(t) && t.length <= 60) return <h3 key={k} className="bylaws-title">{t}</h3>
        if (/^제\s*\d+\s*장/.test(t)) return <h4 key={k} className="bylaws-chapter">{t}</h4>
        const m = /^(제\s*\d+\s*조(?:의\s*\d+)?\s*(?:\([^)]*\))?)(.*)$/.exec(t)
        if (m) return <p key={k} className="bylaws-article"><b>{m[1]}</b>{m[2]}</p>
        return <p key={k} className={/^\s/.test(line) ? 'bylaws-item' : 'bylaws-line'}>{t}</p>
      })}
    </div>
  )
}
