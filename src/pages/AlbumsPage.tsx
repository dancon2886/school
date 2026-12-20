import { useCallback, useEffect, useState, type ChangeEvent, type FormEvent } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate } from '../lib/format'
import { PLAN_CHANGED, usePlan, type OrgPlan } from '../lib/plan'

const PHOTO_FULL = '사진 저장 공간이 다 찼습니다. 메뉴의 「요금제·쿠폰」에서 요금제를 올리거나 쿠폰을 등록해 주세요.'
import { AdminButton } from '../components/AdminButton'

interface Album {
  id: string
  title: string
  description: string | null
  event_id: string | null
  taken_on: string | null
  cover_photo_id: string | null
  created_at: string
}

interface Photo {
  id: string
  album_id: string
  storage_path: string
  caption: string | null
  width: number | null
  height: number | null
  created_at: string
}

const BUCKET = 'photos'

/** 시각 → 한국 날짜(YYYY-MM-DD) */
function kstDate(iso: string): string {
  return new Date(iso).toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' })
}
const URL_TTL = 60 * 60 // 서명 주소 유효시간(초)

/** 원본 경로 → 작은 미리보기 경로(올릴 때 함께 만든다) */
function thumbPath(path: string): string {
  return path.endsWith('.jpg') ? path.replace(/\.jpg$/, '_thumb.jpg') : path
}

/** 여러 경로의 서명 주소를 한 번에 받는다(비공개 버킷이라 주소에 기한이 있다) */
async function signedUrls(paths: string[]): Promise<Map<string, string>> {
  const out = new Map<string, string>()
  if (paths.length === 0) return out
  const { data } = await supabase.storage.from(BUCKET).createSignedUrls(paths, URL_TTL)
  for (const d of data ?? []) if (d.path && d.signedUrl) out.set(d.path, d.signedUrl)
  return out
}

export function AlbumsPage() {
  const { albumId } = useParams()
  return albumId ? <AlbumDetail albumId={albumId} /> : <AlbumList />
}

// ---------------------------------------------------------------------
// 앨범 목록
// ---------------------------------------------------------------------
function AlbumList() {
  const [albums, setAlbums] = useState<Album[]>([])
  const [covers, setCovers] = useState<Map<string, string>>(new Map())
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [creating, setCreating] = useState(false)
  const navigate = useNavigate()

  const load = useCallback(async () => {
    setLoading(true)
    const { data, error } = await supabase
      .from('albums')
      .select('id, title, description, event_id, taken_on, cover_photo_id, created_at')
      .is('deleted_at', null)
      .order('taken_on', { ascending: false, nullsFirst: false })
      .order('created_at', { ascending: false })
    if (error) {
      setLoading(false)
      return setError(errorMessage(error))
    }
    const list = (data as Album[]) ?? []
    setAlbums(list)
    setLoading(false)

    const coverIds = list.map((a) => a.cover_photo_id).filter((v): v is string => !!v)
    if (coverIds.length === 0) return setCovers(new Map())
    const { data: photos } = await supabase.from('photos').select('id, storage_path').in('id', coverIds).is('deleted_at', null)
    const byId = new Map(((photos as Pick<Photo, 'id' | 'storage_path'>[]) ?? []).map((p) => [p.id, thumbPath(p.storage_path)]))
    const urls = await signedUrls([...byId.values()])
    const next = new Map<string, string>()
    for (const a of list) {
      const path = a.cover_photo_id ? byId.get(a.cover_photo_id) : undefined
      const url = path ? urls.get(path) : undefined
      if (url) next.set(a.id, url)
    }
    setCovers(next)
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  return (
    <div className="page">
      <div className="toolbar">
        <AdminButton onClick={() => setCreating((v) => !v)}>앨범 만들기</AdminButton>
      </div>
      {creating && (
        <AlbumForm
          album={null}
          onCancel={() => setCreating(false)}
          onSaved={(id) => { setCreating(false); navigate(`/albums/${id}`) }}
        />
      )}
      {error && <div className="alert alert-error">{error}</div>}

      {loading ? <p className="muted">불러오는 중…</p> : albums.length === 0 ? (
        <section className="card"><p className="muted">아직 앨범이 없습니다.</p></section>
      ) : (
        <div className="album-grid">
          {albums.map((a) => (
            <Link key={a.id} to={`/albums/${a.id}`} className="album-card card">
              <div className="album-cover">
                {covers.get(a.id) ? <img src={covers.get(a.id)} alt="" loading="lazy" /> : <span aria-hidden>🖼️</span>}
              </div>
              <div className="album-meta">
                <b>{a.title}</b>
                <span className="muted small">{a.taken_on ? formatDate(a.taken_on) : formatDate(a.created_at)}</span>
              </div>
            </Link>
          ))}
        </div>
      )}
    </div>
  )
}

// ---------------------------------------------------------------------
// 앨범 상세(사진 목록·올리기·크게 보기)
// ---------------------------------------------------------------------
function AlbumDetail({ albumId }: { albumId: string }) {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const navigate = useNavigate()
  const [album, setAlbum] = useState<Album | null>(null)
  const [photos, setPhotos] = useState<Photo[]>([])
  const [thumbs, setThumbs] = useState<Map<string, string>>(new Map())
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [editing, setEditing] = useState(false)
  const [viewIndex, setViewIndex] = useState<number | null>(null)
  const [progress, setProgress] = useState<string | null>(null)
  const { plan } = usePlan()

  const load = useCallback(async () => {
    setLoading(true)
    setError(null)
    const [{ data: a, error: e1 }, { data: p, error: e2 }] = await Promise.all([
      supabase.from('albums').select('id, title, description, event_id, taken_on, cover_photo_id, created_at')
        .eq('id', albumId).is('deleted_at', null).maybeSingle(),
      supabase.from('photos').select('id, album_id, storage_path, caption, width, height, created_at')
        .eq('album_id', albumId).is('deleted_at', null).order('created_at', { ascending: true }),
    ])
    setLoading(false)
    if (e1 || e2) return setError(errorMessage(e1 ?? e2))
    setAlbum((a as Album) ?? null)
    const list = (p as Photo[]) ?? []
    setPhotos(list)
    setThumbs(await signedUrls(list.map((x) => thumbPath(x.storage_path))))
  }, [albumId])

  useEffect(() => {
    void load()
  }, [load])

  async function upload(e: ChangeEvent<HTMLInputElement>) {
    const files = Array.from(e.target.files ?? [])
    e.target.value = ''
    if (!album || files.length === 0) return
    setError(null)
    if (plan && plan.photo_bytes >= plan.max_photo_bytes) return setError(PHOTO_FULL)
    const failed: string[] = []
    let firstId: string | null = null
    for (let i = 0; i < files.length; i++) {
      setProgress(`${i + 1} / ${files.length}장 올리는 중…`)
      try {
        const id = await uploadOne(album.id, files[i])
        firstId ??= id
      } catch (err) {
        const text = errorMessage(err)
        // 사진 용량이 차면 서버가 「권한 없음」으로 막는다: 그 뒤 사진도 같으니 멈춘다
        const now = text === '권한이 없습니다.' ? (await supabase.rpc('org_plan')).data as OrgPlan | null : null
        if (now && now.photo_bytes >= now.max_photo_bytes) {
          window.dispatchEvent(new Event(PLAN_CHANGED))
          failed.push(...files.slice(i).map((f) => f.name))
          setProgress(null)
          setError(`${PHOTO_FULL}\n올리지 못한 사진 ${files.length - i}장`)
          void load()
          return
        }
        failed.push(`${files[i].name}: ${text}`)
      }
    }
    // 표지가 없으면 처음 올린 사진을 표지로
    if (!album.cover_photo_id && firstId) {
      await supabase.from('albums').update({ cover_photo_id: firstId }).eq('id', album.id)
    }
    setProgress(null)
    if (failed.length) setError(`올리지 못한 사진 ${failed.length}장\n${failed.join('\n')}`)
    void load()
  }

  async function setCover(p: Photo) {
    const { error } = await supabase.from('albums').update({ cover_photo_id: p.id }).eq('id', albumId)
    if (error) return setError(errorMessage(error))
    void load()
  }

  async function removePhoto(p: Photo) {
    if (!confirm('이 사진을 삭제할까요?')) return
    if (album?.cover_photo_id === p.id) {
      const next = photos.find((x) => x.id !== p.id)
      await supabase.from('albums').update({ cover_photo_id: next?.id ?? null }).eq('id', albumId)
    }
    const { error } = await supabase.from('photos').update({ deleted_at: new Date().toISOString() }).eq('id', p.id)
    if (error) return setError(errorMessage(error))
    setViewIndex(null)
    void load()
  }

  async function removeAlbum() {
    if (!album) return
    if (!confirm(`"${album.title}" 앨범을 삭제할까요?\n(기록은 보관되고 목록에서만 사라집니다)`)) return
    const { error } = await supabase.from('albums').update({ deleted_at: new Date().toISOString() }).eq('id', album.id)
    if (error) return setError(errorMessage(error))
    navigate('/albums')
  }

  if (loading && !album) return <div className="page"><p className="muted">불러오는 중…</p></div>
  if (!album) {
    return (
      <div className="page">
        {error && <div className="alert alert-error">{error}</div>}
        <section className="card"><p className="muted">앨범을 찾을 수 없습니다.</p><Link to="/albums">← 앨범 목록</Link></section>
      </div>
    )
  }

  const viewing = viewIndex != null ? photos[viewIndex] : null

  return (
    <div className="page">
      <div className="toolbar">
        <Link to="/albums" className="btn btn-ghost">← 목록</Link>
        <label className={`btn btn-primary ${isAdmin ? '' : 'btn-locked'}`} aria-disabled={!isAdmin || !!progress}>
          📷 사진 올리기
          {!isAdmin && <span className="lock-badge">🔒 관리자 전용</span>}
          <input type="file" accept="image/*" multiple hidden disabled={!isAdmin || !!progress} onChange={upload} />
        </label>
        <AdminButton variant="secondary" onClick={() => setEditing((v) => !v)}>앨범 수정</AdminButton>
        <AdminButton variant="danger" onClick={removeAlbum}>앨범 삭제</AdminButton>
      </div>

      {editing && <AlbumForm album={album} onCancel={() => setEditing(false)} onSaved={() => { setEditing(false); void load() }} />}
      {progress && <div className="alert alert-info">{progress}</div>}
      {error && <div className="alert alert-error pre-wrap">{error}</div>}

      <section className="card">
        <h3>{album.title}</h3>
        <p className="muted small">
          {album.taken_on ? formatDate(album.taken_on) : formatDate(album.created_at)} · 사진 {photos.length}장
        </p>
        {album.description && <p className="pre-wrap">{album.description}</p>}
      </section>

      {photos.length === 0 ? (
        <section className="card"><p className="muted">아직 사진이 없습니다.</p></section>
      ) : (
        <div className="photo-grid">
          {photos.map((p, i) => (
            <button key={p.id} type="button" className="photo-tile" onClick={() => setViewIndex(i)} aria-label={`사진 ${i + 1} 크게 보기`}>
              {thumbs.get(thumbPath(p.storage_path)) ? (
                <img src={thumbs.get(thumbPath(p.storage_path))} alt="" loading="lazy" />
              ) : <span aria-hidden>🖼️</span>}
              {album.cover_photo_id === p.id && <span className="photo-cover-badge">표지</span>}
            </button>
          ))}
        </div>
      )}

      {viewing && viewIndex != null && (
        <Lightbox
          photo={viewing}
          index={viewIndex}
          total={photos.length}
          isCover={album.cover_photo_id === viewing.id}
          onClose={() => setViewIndex(null)}
          onMove={(d) => setViewIndex((viewIndex + d + photos.length) % photos.length)}
          onSetCover={() => setCover(viewing)}
          onDelete={() => removePhoto(viewing)}
        />
      )}
    </div>
  )
}

function Lightbox({
  photo, index, total, isCover, onClose, onMove, onSetCover, onDelete,
}: {
  photo: Photo
  index: number
  total: number
  isCover: boolean
  onClose: () => void
  onMove: (delta: number) => void
  onSetCover: () => void
  onDelete: () => void
}) {
  const [url, setUrl] = useState<string | null>(null)

  useEffect(() => {
    let alive = true
    setUrl(null)
    void supabase.storage.from(BUCKET).createSignedUrl(photo.storage_path, URL_TTL).then(({ data }) => {
      if (alive) setUrl(data?.signedUrl ?? null)
    })
    return () => { alive = false }
  }, [photo.storage_path])

  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (e.key === 'Escape') onClose()
      if (e.key === 'ArrowRight') onMove(1)
      if (e.key === 'ArrowLeft') onMove(-1)
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [onClose, onMove])

  async function download() {
    const name = `photo-${index + 1}.jpg`
    const { data } = await supabase.storage.from(BUCKET).createSignedUrl(photo.storage_path, 60, { download: name })
    if (data?.signedUrl) window.location.href = data.signedUrl
  }

  return (
    <div className="lightbox" role="dialog" aria-modal="true" aria-label="사진 크게 보기" onClick={onClose}>
      <div className="lightbox-bar" onClick={(e) => e.stopPropagation()}>
        <span>{index + 1} / {total}</span>
        <button type="button" className="btn btn-ghost btn-sm lightbox-btn" onClick={onClose}>닫기 ✕</button>
      </div>
      <div className="lightbox-body" onClick={(e) => e.stopPropagation()}>
        {total > 1 && <button type="button" className="lightbox-nav prev" onClick={() => onMove(-1)} aria-label="이전 사진">‹</button>}
        {url ? <img src={url} alt={photo.caption ?? ''} /> : <div className="spinner" aria-label="불러오는 중" />}
        {total > 1 && <button type="button" className="lightbox-nav next" onClick={() => onMove(1)} aria-label="다음 사진">›</button>}
      </div>
      <div className="lightbox-bar" onClick={(e) => e.stopPropagation()}>
        <button type="button" className="btn btn-secondary btn-sm" onClick={download}>⬇ 내려받기</button>
        <AdminButton variant="secondary" className="btn-sm" onClick={onSetCover} disabled={isCover}>
          {isCover ? '현재 표지' : '표지로 지정'}
        </AdminButton>
        <AdminButton variant="danger" className="btn-sm" onClick={onDelete}>삭제</AdminButton>
      </div>
    </div>
  )
}

// ---------------------------------------------------------------------
// 사진 올리기: 휴대폰 원본(수 MB)을 그대로 올리지 않고 줄여서 올린다
// ---------------------------------------------------------------------
const MAX_SIDE = 2000
const THUMB_SIDE = 400

async function resize(bitmap: ImageBitmap, maxSide: number, quality: number): Promise<{ blob: Blob; width: number; height: number }> {
  const scale = Math.min(1, maxSide / Math.max(bitmap.width, bitmap.height))
  const width = Math.round(bitmap.width * scale)
  const height = Math.round(bitmap.height * scale)
  const canvas = document.createElement('canvas')
  canvas.width = width
  canvas.height = height
  const ctx = canvas.getContext('2d')
  if (!ctx) throw new Error('이 브라우저에서는 사진을 변환할 수 없습니다.')
  ctx.fillStyle = '#fff'
  ctx.fillRect(0, 0, width, height)
  ctx.drawImage(bitmap, 0, 0, width, height)
  const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/jpeg', quality))
  if (!blob) throw new Error('사진 변환에 실패했습니다.')
  return { blob, width, height }
}

async function uploadOne(albumId: string, file: File): Promise<string> {
  let bitmap: ImageBitmap
  try {
    bitmap = await createImageBitmap(file, { imageOrientation: 'from-image' })
  } catch {
    throw new Error('열 수 없는 사진 형식입니다(HEIC 는 휴대폰 설정에서 JPG 로 저장해 주세요).')
  }
  const full = await resize(bitmap, MAX_SIDE, 0.85)
  const thumb = await resize(bitmap, THUMB_SIDE, 0.8)
  bitmap.close()

  const id = crypto.randomUUID()
  const path = `${albumId}/${id}.jpg`
  const bucket = supabase.storage.from(BUCKET)
  const up1 = await bucket.upload(path, full.blob, { contentType: 'image/jpeg' })
  if (up1.error) throw up1.error
  const up2 = await bucket.upload(thumbPath(path), thumb.blob, { contentType: 'image/jpeg' })
  if (up2.error) {
    await bucket.remove([path])
    throw up2.error
  }
  const { error } = await supabase.from('photos').insert({
    id, album_id: albumId, storage_path: path, width: full.width, height: full.height,
  })
  if (error) {
    await bucket.remove([path, thumbPath(path)])
    throw error
  }
  return id
}

// ---------------------------------------------------------------------
// 앨범 만들기·수정
// ---------------------------------------------------------------------
function AlbumForm({ album, onCancel, onSaved }: { album: Album | null; onCancel: () => void; onSaved: (id: string) => void }) {
  const [title, setTitle] = useState(album?.title ?? '')
  const [takenOn, setTakenOn] = useState(album?.taken_on ?? '')
  const [eventId, setEventId] = useState(album?.event_id ?? '')
  const [description, setDescription] = useState(album?.description ?? '')
  const [events, setEvents] = useState<{ id: string; title: string; starts_at: string }[]>([])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    void supabase.from('events').select('id, title, starts_at').is('deleted_at', null)
      .order('starts_at', { ascending: false }).limit(100)
      .then(({ data }) => setEvents((data as typeof events) ?? []))
  }, [])

  function pickEvent(id: string) {
    setEventId(id)
    const ev = events.find((e) => e.id === id)
    if (ev && !title.trim()) setTitle(ev.title)
    if (ev && !takenOn) setTakenOn(kstDate(ev.starts_at))
  }

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const payload = {
      title: title.trim(),
      taken_on: takenOn || null,
      event_id: eventId || null,
      description: description.trim() || null,
    }
    const res = album
      ? await supabase.from('albums').update(payload).eq('id', album.id).select('id').single()
      : await supabase.from('albums').insert(payload).select('id').single()
    setBusy(false)
    if (res.error) return setError(errorMessage(res.error))
    onSaved((res.data as { id: string }).id)
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>{album ? '앨범 수정' : '새 앨범'}</h3>
      {error && <div className="alert alert-error">{error}</div>}
      {events.length > 0 && (
        <label className="field"><span>관련 행사</span>
          <select value={eventId} onChange={(e) => pickEvent(e.target.value)}>
            <option value="">(없음)</option>
            {events.map((ev) => <option key={ev.id} value={ev.id}>{ev.title} ({kstDate(ev.starts_at)})</option>)}
          </select>
        </label>
      )}
      <label className="field"><span>앨범 이름 *</span>
        <input required value={title} onChange={(e) => setTitle(e.target.value)} placeholder="예: 2026 송년회" />
      </label>
      <label className="field"><span>촬영일</span>
        <input type="date" value={takenOn} onChange={(e) => setTakenOn(e.target.value)} />
      </label>
      <label className="field"><span>설명</span>
        <textarea rows={3} value={description} onChange={(e) => setDescription(e.target.value)} />
      </label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '저장 중…' : '저장'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
