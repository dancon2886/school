import { useOrg } from '../lib/org'
import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate, formatWon } from '../lib/format'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import { AdminButton } from '../components/AdminButton'
import { KakaoTextButton } from '../components/KakaoText'
import { condolenceText } from '../lib/kakaoTemplates'
import { useSearchParams } from 'react-router-dom'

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
  created_by?: string | null
  /** 업데이트 SQL(20261225) 전에는 없음 = 공개 */
  status?: 'pending' | 'published' | 'rejected'
  reject_reason?: string | null
}

/** 업데이트 SQL 전이면 true */
const missingFn = (e: { code?: string; message?: string } | null) => !!e && (e.code === 'PGRST202' || /Could not find the function/i.test(e.message ?? ''))

const KIND_LABEL: Record<Kind, string> = {
  wedding: '결혼',
  funeral: '부고',
  birth: '출산',
  hospital: '입원·병문안',
  other: '기타',
}
const KIND_ICON: Record<Kind, string> = { wedding: '💍', funeral: '🕯️', birth: '👶', hospital: '🏥', other: '📌' }

export function CondolencesPage() {
  const { role, member } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const [msg, setMsg] = useState<string | null>(null)
  const names = useMemberNames()
  const [rows, setRows] = useState<Condolence[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [kind, setKind] = useState<Kind | 'all'>('all')
  const [params] = useSearchParams()
  const [openId, setOpenId] = useState<string | null>(params.get('id'))
  const org = useOrg()
  const [editing, setEditing] = useState<Condolence | 'new' | 'submit' | null>(null)

  const load = useCallback(async () => {
    setLoading(true)
    const { data, error } = await supabase
      .from('condolences')
      .select('*')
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

  async function publish(c: Condolence, notify: boolean) {
    setError(null)
    setMsg(null)
    const { data, error } = await supabase.rpc('publish_condolence', { p_id: c.id, p_notify: notify })
    if (error) return setError(errorMessage(error))
    setMsg(notify ? `공개하고 회원 ${data as number}명에게 알렸습니다.` : '공개했습니다.')
    void load()
  }

  async function reject(c: Condolence) {
    const reason = prompt(`"${c.title}" 소식을 반려합니다. 올린 회원에게 보낼 사유를 입력하세요.`)
    if (reason === null) return
    const { error } = await supabase.rpc('reject_condolence', { p_id: c.id, p_reason: reason })
    if (error) return setError(errorMessage(error))
    void load()
  }

  const published = rows.filter((r) => !r.status || r.status === 'published')
  // 확인 대기·반려: 운영진은 전부, 회원은 내가 올린 것(서버가 그것만 준다)
  const waiting = rows.filter((r) => r.status === 'pending' || (r.status === 'rejected' && (r.created_by === member?.id)))
  const shown = kind === 'all' ? published : published.filter((r) => r.kind === kind)
  const thisYear = String(new Date().getFullYear())
  const yearTotal = published
    .filter((r) => r.occurred_on?.startsWith(thisYear))
    .reduce((sum, r) => sum + (r.support_amount ?? 0), 0)

  return (
    <div className="page">
      <div className="toolbar">
        {isAdmin
          ? <AdminButton onClick={() => setEditing('new')}>경조사 등록</AdminButton>
          : <button type="button" className="btn btn-primary" onClick={() => setEditing('submit')}>✍️ 경조사 알리기</button>}
        <select value={kind} onChange={(e) => setKind(e.target.value as Kind | 'all')} aria-label="종류">
          <option value="all">전체 종류</option>
          {(Object.keys(KIND_LABEL) as Kind[]).map((k) => <option key={k} value={k}>{KIND_ICON[k]} {KIND_LABEL[k]}</option>)}
        </select>
      </div>

      {editing && (
        <CondolenceForm
          item={editing === 'new' || editing === 'submit' ? null : editing}
          mode={editing === 'submit' ? 'member' : 'admin'}
          onCancel={() => setEditing(null)}
          onSaved={(text) => { setEditing(null); setMsg(text); void load() }}
        />
      )}
      {error && <div className="alert alert-error">{error}</div>}
      {msg && <div className="alert alert-info">{msg}</div>}

      {waiting.length > 0 && (
        <section className="card condolence-waiting">
          <h3>{hasPermission(role, 'staff') ? `확인 대기 ${waiting.filter((w) => w.status === 'pending').length}건` : '내가 올린 소식'}</h3>
          <ul className="list">
            {waiting.map((c) => (
              <li key={c.id} className="list-item list-item-col">
                <div className="card-head">
                  <span><span className={`badge badge-kind-${c.kind}`}>{KIND_ICON[c.kind]} {KIND_LABEL[c.kind]}</span> <b>{c.title}</b></span>
                  <span className={`badge ${c.status === 'pending' ? 'badge-dues-partial' : 'badge-dues-unpaid'}`}>{c.status === 'pending' ? '확인 대기' : '반려됨'}</span>
                </div>
                <span className="muted small">
                  {c.created_by && `올린 사람 ${nameOf(names, c.created_by)} · `}{formatDate(c.created_at)}
                  {c.occurred_on && ` · 날짜 ${formatDate(c.occurred_on)}`}{c.location && ` · ${c.location}`}
                </span>
                {c.description && <p className="pre-wrap small">{c.description}</p>}
                {c.status === 'rejected' && c.reject_reason && <p className="small">반려 사유: {c.reject_reason}</p>}
                {c.status === 'pending' && !isAdmin && c.created_by === member?.id && <p className="muted small">운영진이 확인하면 회원들에게 알려집니다.</p>}
                {c.status === 'pending' && hasPermission(role, 'staff') && (
                  <div className="btn-row">
                    <AdminButton className="btn-sm" onClick={() => publish(c, true)}>공개하고 모두에게 알리기</AdminButton>
                    <AdminButton variant="secondary" className="btn-sm" onClick={() => publish(c, false)}>알림 없이 공개</AdminButton>
                    <AdminButton variant="secondary" className="btn-sm" onClick={() => setEditing(c)}>고치기</AdminButton>
                    <AdminButton variant="danger" className="btn-sm" onClick={() => reject(c)}>반려</AdminButton>
                  </div>
                )}
              </li>
            ))}
          </ul>
        </section>
      )}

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
                      <div className="btn-row">
                        <KakaoTextButton build={() => condolenceText(org.org_name, c)} title={c.title} label="💬 카톡 알림 문구" />
                        {isAdmin && (
                          <>
                            <AdminButton variant="secondary" className="btn-sm" onClick={() => setEditing(c)}>수정</AdminButton>
                            <AdminButton variant="danger" className="btn-sm" onClick={() => remove(c)}>삭제</AdminButton>
                          </>
                        )}
                      </div>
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

function CondolenceForm({ item, mode, onCancel, onSaved }: {
  item: Condolence | null
  /** member: 회원이 올림(확인 대기, 경조금 없음) */
  mode: 'admin' | 'member'
  onCancel: () => void
  onSaved: (message: string | null) => void
}) {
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
  const [notify, setNotify] = useState(true)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const isMember = mode === 'member'

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (isMember) {
      setBusy(true)
      setError(null)
      const { error } = await supabase.rpc('submit_condolence', {
        p_kind: kind, p_title: title.trim(), p_member_id: memberId || null, p_occurred_on: occurredOn || null,
        p_location: location.trim() || null, p_description: description.trim() || null,
      })
      setBusy(false)
      if (error) return setError(missingFn(error) ? '아직 준비 중인 기능입니다. 운영진에게 알려 주세요.' : errorMessage(error))
      return onSaved('올렸습니다. 운영진이 확인하면 회원들에게 알려집니다.')
    }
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
    const res = item
      ? await supabase.from('condolences').update(payload).eq('id', item.id).select('id').single()
      : await supabase.from('condolences').insert(payload).select('id').single()
    if (res.error) {
      setBusy(false)
      return setError(errorMessage(res.error))
    }
    let text: string | null = null
    if (!item && notify) {
      const { data, error } = await supabase.rpc('publish_condolence', { p_id: (res.data as { id: string }).id, p_notify: true })
      if (!error) text = `등록하고 회원 ${data as number}명에게 알렸습니다.`
      else if (!missingFn(error)) text = `등록은 됐지만 알림을 보내지 못했습니다: ${errorMessage(error)}`
    }
    setBusy(false)
    onSaved(text)
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>{item ? '경조사 수정' : isMember ? '경조사 알리기' : '경조사 등록'}</h3>
      {isMember && <p className="muted small">결혼·부고·출산 등 회원 소식을 올려 주세요. 운영진이 확인한 뒤 회원 모두에게 알립니다.</p>}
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
        {!isMember && (
          <label className="field"><span>경조금(원)</span>
            <input inputMode="numeric" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="예: 100000" />
          </label>
        )}
      </div>
      <label className="field"><span>장소</span>
        <input value={location} onChange={(e) => setLocation(e.target.value)} placeholder="예: ○○웨딩홀 3층 / ○○병원 장례식장 2호실" />
      </label>
      <label className="field"><span>내용</span>
        <textarea rows={5} value={description} onChange={(e) => setDescription(e.target.value)} placeholder="일시, 연락처, 계좌 안내 등" />
      </label>
      {!item && !isMember && (
        <label className="checkbox">
          <input type="checkbox" checked={notify} onChange={(e) => setNotify(e.target.checked)} />
          <span>회원 모두에게 앱 알림 보내기</span>
        </label>
      )}
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : isMember ? '올리기' : '저장'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
