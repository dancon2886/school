import { useOrg } from '../lib/org'
import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate, formatWon } from '../lib/format'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import { AdminButton } from '../components/AdminButton'

type Kind = 'wedding' | 'funeral' | 'birth' | 'hospital' | 'other'

interface Condolence {
  id: string
  member_id: string | null
  kind: Kind
  title: string
  description: string | null
  occurred_on: string | null
  location: string | null
  support_amount: number | null
  created_at: string
}

const KIND_LABEL: Record<Kind, string> = {
  wedding: '결혼',
  funeral: '부고',
  birth: '출산',
  hospital: '입원·병문안',
  other: '기타',
}
const KIND_ICON: Record<Kind, string> = { wedding: '💍', funeral: '🕯️', birth: '👶', hospital: '🏥', other: '📌' }

export function CondolencesPage() {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const names = useMemberNames()
  const [rows, setRows] = useState<Condolence[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [kind, setKind] = useState<Kind | 'all'>('all')
  const [openId, setOpenId] = useState<string | null>(null)
  const [editing, setEditing] = useState<Condolence | 'new' | null>(null)

  const load = useCallback(async () => {
    setLoading(true)
    const { data, error } = await supabase
      .from('condolences')
      .select('id, member_id, kind, title, description, occurred_on, location, support_amount, created_at')
      .is('deleted_at', null)
      .order('occurred_on', { ascending: false, nullsFirst: false })
      .order('created_at', { ascending: false })
    setLoading(false)
    if (error) return setError(errorMessage(error))
    setRows((data as Condolence[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  async function remove(c: Condolence) {
    if (!confirm(`"${c.title}" 소식을 삭제할까요?\n(기록은 보관되고 목록에서만 사라집니다)`)) return
    const { error } = await supabase.from('condolences').update({ deleted_at: new Date().toISOString() }).eq('id', c.id)
    if (error) return setError(errorMessage(error))
    void load()
  }

  const shown = kind === 'all' ? rows : rows.filter((r) => r.kind === kind)
  const thisYear = String(new Date().getFullYear())
  const yearTotal = rows
    .filter((r) => r.occurred_on?.startsWith(thisYear))
    .reduce((sum, r) => sum + (r.support_amount ?? 0), 0)

  return (
    <div className="page">
      <div className="toolbar">
        <AdminButton onClick={() => setEditing('new')}>경조사 등록</AdminButton>
        <select value={kind} onChange={(e) => setKind(e.target.value as Kind | 'all')} aria-label="종류">
          <option value="all">전체 종류</option>
          {(Object.keys(KIND_LABEL) as Kind[]).map((k) => <option key={k} value={k}>{KIND_ICON[k]} {KIND_LABEL[k]}</option>)}
        </select>
      </div>

      {editing && (
        <CondolenceForm
          item={editing === 'new' ? null : editing}
          onCancel={() => setEditing(null)}
          onSaved={() => { setEditing(null); void load() }}
        />
      )}
      {error && <div className="alert alert-error">{error}</div>}

      <section className="card">
        <div className="card-head">
          <h3>경조사 소식 {loading ? '' : `${shown.length}건`}</h3>
          {!loading && yearTotal > 0 && <span className="muted small">{thisYear}년 경조금 {formatWon(yearTotal)}</span>}
        </div>
        {loading ? <p className="muted">불러오는 중…</p> : shown.length === 0 ? (
          <p className="muted">등록된 경조사 소식이 없습니다.</p>
        ) : (
          <ul className="list">
            {shown.map((c) => {
              const open = openId === c.id
              return (
                <li key={c.id} className="list-item list-item-col">
                  <button type="button" className="row-button" onClick={() => setOpenId(open ? null : c.id)} aria-expanded={open}>
                    <span>
                      <span className={`badge badge-kind-${c.kind}`}>{KIND_ICON[c.kind]} {KIND_LABEL[c.kind]}</span> <b>{c.title}</b>
                    </span>
                    <span className="muted small">
                      {formatDate(c.occurred_on)}
                      {c.member_id && ` · ${nameOf(names, c.member_id)}`}
                      {c.support_amount != null && ` · 경조금 ${formatWon(c.support_amount)}`}
                    </span>
                  </button>
                  {open && (
                    <div className="detail">
                      <dl className="kv">
                        {c.member_id && <div className="kv-row"><dt>당사자</dt><dd>{nameOf(names, c.member_id)}</dd></div>}
                        <div className="kv-row"><dt>날짜</dt><dd>{formatDate(c.occurred_on)}</dd></div>
                        {c.location && <div className="kv-row"><dt>장소</dt><dd>{c.location}</dd></div>}
                        {c.support_amount != null && <div className="kv-row"><dt>경조금</dt><dd>{formatWon(c.support_amount)}</dd></div>}
                      </dl>
                      {c.description && <p className="pre-wrap">{c.description}</p>}
                      {isAdmin && (
                        <div className="btn-row">
                          <AdminButton variant="secondary" className="btn-sm" onClick={() => setEditing(c)}>수정</AdminButton>
                          <AdminButton variant="danger" className="btn-sm" onClick={() => remove(c)}>삭제</AdminButton>
                        </div>
                      )}
                    </div>
                  )}
                </li>
              )
            })}
          </ul>
        )}
      </section>
    </div>
  )
}

function CondolenceForm({ item, onCancel, onSaved }: { item: Condolence | null; onCancel: () => void; onSaved: () => void }) {
  const org = useOrg()
  const names = useMemberNames()
  const people = useMemo(() => [...names.entries()].sort((a, b) => a[1].localeCompare(b[1], 'ko')), [names])
  const [kind, setKind] = useState<Kind>(item?.kind ?? 'wedding')
  const [title, setTitle] = useState(item?.title ?? '')
  const [memberId, setMemberId] = useState(item?.member_id ?? '')
  const [occurredOn, setOccurredOn] = useState(item?.occurred_on ?? '')
  const [location, setLocation] = useState(item?.location ?? '')
  const [description, setDescription] = useState(item?.description ?? '')
  const [amount, setAmount] = useState(item?.support_amount != null ? String(item.support_amount) : '')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    const amountNum = amount.trim() === '' ? null : Number(amount.replace(/[^0-9]/g, ''))
    if (amountNum != null && !Number.isFinite(amountNum)) return setError('경조금은 숫자로 입력하세요.')
    setBusy(true)
    setError(null)
    const payload = {
      kind,
      title: title.trim(),
      member_id: memberId || null,
      occurred_on: occurredOn || null,
      location: location.trim() || null,
      description: description.trim() || null,
      support_amount: amountNum,
    }
    const { error } = item
      ? await supabase.from('condolences').update(payload).eq('id', item.id)
      : await supabase.from('condolences').insert(payload)
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>{item ? '경조사 수정' : '경조사 등록'}</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <div className="field-row">
        <label className="field"><span>종류 *</span>
          <select value={kind} onChange={(e) => setKind(e.target.value as Kind)}>
            {(Object.keys(KIND_LABEL) as Kind[]).map((k) => <option key={k} value={k}>{KIND_ICON[k]} {KIND_LABEL[k]}</option>)}
          </select>
        </label>
        <label className="field"><span>당사자 회원</span>
          <select value={memberId} onChange={(e) => setMemberId(e.target.value)}>
            <option value="">(선택 안 함)</option>
            {people.map(([id, name]) => <option key={id} value={id}>{name}</option>)}
          </select>
        </label>
      </div>
      <label className="field"><span>제목 *</span>
        <input required value={title} onChange={(e) => setTitle(e.target.value)} placeholder={`예: 홍길동 ${org.member_word} 장녀 결혼`} />
      </label>
      <div className="field-row">
        <label className="field"><span>날짜</span>
          <input type="date" value={occurredOn} onChange={(e) => setOccurredOn(e.target.value)} />
        </label>
        <label className="field"><span>경조금(원)</span>
          <input inputMode="numeric" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="예: 100000" />
        </label>
      </div>
      <label className="field"><span>장소</span>
        <input value={location} onChange={(e) => setLocation(e.target.value)} placeholder="예: ○○웨딩홀 3층 / ○○병원 장례식장 2호실" />
      </label>
      <label className="field"><span>내용</span>
        <textarea rows={5} value={description} onChange={(e) => setDescription(e.target.value)} placeholder="일시, 연락처, 계좌 안내 등" />
      </label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '저장'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
