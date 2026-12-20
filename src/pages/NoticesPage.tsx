import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDateTime } from '../lib/format'
import { nameOf, useMemberNames } from '../lib/useMemberNames'
import { AdminButton } from '../components/AdminButton'
import { KakaoTextButton, KakaoTextPanel } from '../components/KakaoText'
import { noticeText } from '../lib/kakaoTemplates'
import { useOrg } from '../lib/org'
import { useSearchParams } from 'react-router-dom'

interface Notice {
  id: string
  title: string
  body: string
  is_pinned: boolean
  author_id: string | null
  published_at: string
  updated_at: string
}

export function NoticesPage() {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const names = useMemberNames()
  const [rows, setRows] = useState<Notice[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const org = useOrg()
  const [params] = useSearchParams()
  const [openId, setOpenId] = useState<string | null>(params.get('id'))
  const [editing, setEditing] = useState<Notice | 'new' | null>(null)
  /** 방금 저장한 공지: 카톡방에도 알릴지 물어본다 */
  const [justSaved, setJustSaved] = useState<{ notice: Notice; text: string } | null>(null)

  const load = useCallback(async () => {
    setLoading(true)
    const { data, error } = await supabase
      .from('notices')
      .select('id, title, body, is_pinned, author_id, published_at, updated_at')
      .is('deleted_at', null)
      .order('is_pinned', { ascending: false })
      .order('published_at', { ascending: false })
    setLoading(false)
    if (error) return setError(errorMessage(error))
    setRows((data as Notice[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  async function remove(n: Notice) {
    if (!confirm(`"${n.title}" 공지를 삭제할까요?\n(기록은 보관되고 목록에서만 사라집니다)`)) return
    const { error } = await supabase.from('notices').update({ deleted_at: new Date().toISOString() }).eq('id', n.id)
    if (error) return setError(errorMessage(error))
    void load()
  }

  return (
    <div className="page">
      <div className="toolbar">
        <AdminButton onClick={() => setEditing('new')}>공지 작성</AdminButton>
      </div>

      {editing && (
        <NoticeForm
          notice={editing === 'new' ? null : editing}
          onCancel={() => setEditing(null)}
          onSaved={(n, isNew) => {
            setEditing(null)
            setOpenId(n.id)
            if (isNew) setJustSaved({ notice: n, text: noticeText(org.org_name, n) })
            void load()
          }}
        />
      )}
      {justSaved && (
        <section className="card">
          <h3>✅ 공지를 올렸습니다. 카톡방에도 알릴까요?</h3>
          <KakaoTextPanel text={justSaved.text} onChange={(t) => setJustSaved({ ...justSaved, text: t })}
            title={justSaved.notice.title} onClose={() => setJustSaved(null)} />
        </section>
      )}
      {error && <div className="alert alert-error">{error}</div>}

      <section className="card">
        {loading ? <p className="muted">불러오는 중…</p> : rows.length === 0 ? (
          <p className="muted">등록된 공지가 없습니다.</p>
        ) : (
          <ul className="list">
            {rows.map((n) => {
              const open = openId === n.id
              return (
                <li key={n.id} className="list-item list-item-col">
                  <button type="button" className="row-button" onClick={() => setOpenId(open ? null : n.id)} aria-expanded={open}>
                    <span>
                      {n.is_pinned && <span className="badge badge-pin">📌 고정</span>} <b>{n.title}</b>
                    </span>
                    <span className="muted small">{formatDateTime(n.published_at)} · {nameOf(names, n.author_id)}</span>
                  </button>
                  {open && (
                    <div className="detail">
                      <p className="pre-wrap">{n.body}</p>
                      <div className="btn-row">
                        <KakaoTextButton build={() => noticeText(org.org_name, n)} title={n.title} label="💬 카톡 알림 문구" />
                        {isAdmin && (
                          <>
                            <AdminButton variant="secondary" className="btn-sm" onClick={() => setEditing(n)}>수정</AdminButton>
                            <AdminButton variant="danger" className="btn-sm" onClick={() => remove(n)}>삭제</AdminButton>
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

function NoticeForm({ notice, onCancel, onSaved }: { notice: Notice | null; onCancel: () => void; onSaved: (n: Notice, isNew: boolean) => void }) {
  const [title, setTitle] = useState(notice?.title ?? '')
  const [body, setBody] = useState(notice?.body ?? '')
  const [pinned, setPinned] = useState(notice?.is_pinned ?? false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const payload = { title: title.trim(), body: body.trim(), is_pinned: pinned }
    const cols = 'id, title, body, is_pinned, author_id, published_at, updated_at'
    const { data, error } = notice
      ? await supabase.from('notices').update(payload).eq('id', notice.id).select(cols).single()
      : await supabase.from('notices').insert(payload).select(cols).single()
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onSaved(data as Notice, !notice)
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>{notice ? '공지 수정' : '새 공지'}</h3>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>제목 *</span>
        <input required value={title} onChange={(e) => setTitle(e.target.value)} />
      </label>
      <label className="field"><span>내용 *</span>
        <textarea required rows={8} value={body} onChange={(e) => setBody(e.target.value)} />
      </label>
      <label className="checkbox field-inline">
        <input type="checkbox" checked={pinned} onChange={(e) => setPinned(e.target.checked)} />
        <span>목록 맨 위에 고정</span>
      </label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '저장'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
