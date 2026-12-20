import { useCallback, useEffect, useState, type FormEvent } from 'react'
import QRCode from 'qrcode'
import { supabase } from '../lib/supabase'
import { useOrg } from '../lib/org'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate } from '../lib/format'
import { AdminButton } from './AdminButton'

interface Invite {
  id: string
  code: string
  label: string | null
  auto_approve: boolean
  expires_at: string | null
  max_uses: number | null
  use_count: number
  created_at: string
  revoked_at: string | null
}

export const inviteUrl = (code: string) => `${window.location.origin}/join/${code}`

function usable(i: Invite): boolean {
  return !i.revoked_at && (!i.expires_at || new Date(i.expires_at) > new Date()) && (i.max_uses === null || i.use_count < i.max_uses)
}

/** 관리자 설정 → 가입 승인: 회원 초대 링크 만들기·공유·끊기 */
export function InviteLinks() {
  const { role } = useAuth()
  const org = useOrg()
  const isAdmin = hasPermission(role, 'admin')
  const [rows, setRows] = useState<Invite[]>([])
  const [missing, setMissing] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [info, setInfo] = useState<string | null>(null)
  const [creating, setCreating] = useState(false)
  const [qr, setQr] = useState<{ invite: Invite; src: string } | null>(null)

  const load = useCallback(async () => {
    if (!isAdmin) return
    const { data, error } = await supabase.from('member_invites').select('*').order('created_at', { ascending: false }).limit(30)
    if (error) {
      if (/member_invites/.test(error.message)) return setMissing(true)
      return setError(errorMessage(error))
    }
    setRows((data as Invite[]) ?? [])
  }, [isAdmin])
  useEffect(() => { void load() }, [load])

  const shareText = (i: Invite) =>
    `[${org.org_name}] 앱 가입 안내\n아래 링크를 누르고 아이디·비밀번호만 정하면 1분이면 가입됩니다.${i.auto_approve ? '' : '\n(가입 후 운영진이 확인하면 이용할 수 있어요)'}\n${inviteUrl(i.code)}`

  async function share(i: Invite) {
    setError(null)
    const text = shareText(i)
    if (navigator.share) {
      try { await navigator.share({ title: `${org.org_name} 가입`, text }); return } catch { /* 취소하면 복사로 */ }
    }
    try {
      await navigator.clipboard.writeText(text)
      setInfo('안내 글과 링크를 복사했습니다. 카톡방에 붙여 넣으세요.')
    } catch {
      setError('복사하지 못했습니다. 링크를 길게 눌러 복사해 주세요.')
    }
  }
  async function showQr(i: Invite) {
    const src = await QRCode.toDataURL(inviteUrl(i.code), { width: 600, margin: 1, errorCorrectionLevel: 'M' })
    setQr({ invite: i, src })
  }
  function printQr() {
    document.body.classList.add('print-invite')
    const done = () => { document.body.classList.remove('print-invite'); window.removeEventListener('afterprint', done) }
    window.addEventListener('afterprint', done)
    window.print()
    setTimeout(done, 1000)
  }
  async function revoke(i: Invite) {
    if (!confirm(`이 링크를 끊을까요?${i.label ? ` (${i.label})` : ''}\n끊은 뒤 이 링크로 가입하면 평소처럼 승인 대기로 들어옵니다.`)) return
    const { error } = await supabase.rpc('revoke_member_invite', { p_id: i.id })
    if (error) return setError(errorMessage(error))
    if (qr?.invite.id === i.id) setQr(null)
    void load()
  }

  const live = rows.filter(usable)
  const old = rows.filter((r) => !usable(r))

  return (
    <section className="card invite-links">
      <h3>🔗 회원 초대 링크</h3>
      <p className="small">링크를 단톡방에 올리면 회원이 눌러서 바로 가입합니다. 총회 때는 <b>QR 코드</b>를 인쇄해 붙여 두세요.</p>
      {missing && <p className="small">업데이트 SQL(20270105) 실행 후 쓸 수 있습니다. 홈 화면 맨 위 노란 상자를 확인하세요.</p>}
      {error && <div className="alert alert-error">{error}</div>}
      {info && <div className="alert alert-info">{info}</div>}

      {!missing && live.length > 0 && (
        <ul className="list">
          {live.map((i) => (
            <li key={i.id} className="list-item list-item-col">
              <div>
                <b>{i.label || '초대 링크'}</b>{' '}
                {i.auto_approve ? <span className="badge badge-warn">바로 승인</span> : <span className="badge">승인 후 이용</span>}
                <div className="muted small">
                  {i.use_count}명 가입{i.max_uses ? ` / 최대 ${i.max_uses}명` : ''} · {i.expires_at ? `${formatDate(i.expires_at)}까지` : '기한 없음'}
                </div>
                <code className="invite-url">{inviteUrl(i.code)}</code>
              </div>
              <div className="btn-row">
                <button type="button" className="btn btn-primary btn-sm" onClick={() => share(i)}>💬 카톡으로 보내기</button>
                <button type="button" className="btn btn-ghost btn-sm" onClick={() => showQr(i)}>QR 코드</button>
                <button type="button" className="btn btn-ghost btn-sm" onClick={() => revoke(i)}>링크 끊기</button>
              </div>
              {qr?.invite.id === i.id && (
                <div className="invite-qr">
                  <div className="invite-poster">
                    <h2>{org.org_name}</h2>
                    <p>휴대폰 카메라로 찍으면 가입 화면이 열립니다</p>
                    <img src={qr.src} alt="가입 QR 코드" width={260} height={260} />
                    <p className="muted small">{inviteUrl(i.code)}</p>
                  </div>
                  <div className="btn-row no-print">
                    <button type="button" className="btn btn-ghost btn-sm" onClick={printQr}>🖨️ 포스터 인쇄</button>
                    <a className="btn btn-ghost btn-sm" href={qr.src} download={`가입QR-${org.org_name}.png`}>사진으로 저장</a>
                    <button type="button" className="btn btn-ghost btn-sm" onClick={() => setQr(null)}>닫기</button>
                  </div>
                </div>
              )}
            </li>
          ))}
        </ul>
      )}

      {!missing && (creating
        ? <CreateForm onCancel={() => setCreating(false)} onDone={(code) => { setCreating(false); setInfo('링크를 만들었습니다. 「카톡으로 보내기」를 누르세요.'); void load().then(() => code) }} />
        : <AdminButton onClick={() => setCreating(true)}>＋ 초대 링크 만들기</AdminButton>)}

      {old.length > 0 && (
        <details className="small invite-old">
          <summary>끊겼거나 끝난 링크 {old.length}개</summary>
          <ul className="list">
            {old.map((i) => (
              <li key={i.id} className="list-item">
                <span>{i.label || '초대 링크'} · {i.use_count}명 가입</span>
                <span className="muted">{i.revoked_at ? `${formatDate(i.revoked_at)} 끊음` : i.max_uses !== null && i.use_count >= i.max_uses ? '인원 다 참' : '기한 지남'}</span>
              </li>
            ))}
          </ul>
        </details>
      )}
    </section>
  )
}

function CreateForm({ onCancel, onDone }: { onCancel: () => void; onDone: (code: string) => void }) {
  const [label, setLabel] = useState('단톡방용')
  const [auto, setAuto] = useState(false)
  const [days, setDays] = useState('30')
  const [max, setMax] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    if (auto && !confirm('「바로 승인」 링크는 링크를 받은 누구나 승인 없이 회원이 됩니다.\n모르는 사람에게 퍼지지 않도록 기한·인원을 정하는 것을 권합니다. 만들까요?')) return
    setBusy(true)
    setError(null)
    const { data, error } = await supabase.rpc('create_member_invite', {
      p_label: label, p_auto_approve: auto, p_days: days ? Number(days) : null, p_max_uses: max ? Number(max) : null,
    })
    setBusy(false)
    if (error) return setError(errorMessage(error))
    onDone(data as string)
  }

  return (
    <form className="invite-create" onSubmit={onSubmit}>
      {error && <div className="alert alert-error">{error}</div>}
      <label className="field"><span>이름 (나만 보는 메모)</span>
        <input value={label} maxLength={50} placeholder="예: 단톡방용, 2027 총회 QR" onChange={(e) => setLabel(e.target.value)} />
      </label>
      <div className="grid-2">
        <label className="field"><span>기한</span>
          <select value={days} onChange={(e) => setDays(e.target.value)}>
            <option value="1">1일</option>
            <option value="7">7일</option>
            <option value="30">30일</option>
            <option value="90">90일</option>
            <option value="">기한 없음</option>
          </select>
        </label>
        <label className="field"><span>최대 인원 (비우면 제한 없음)</span>
          <input inputMode="numeric" value={max} placeholder="예: 50" onChange={(e) => setMax(e.target.value.replace(/[^0-9]/g, '').slice(0, 5))} />
        </label>
      </div>
      <label className="checkbox small">
        <input type="checkbox" checked={auto} onChange={(e) => setAuto(e.target.checked)} />
        <span><b>바로 승인</b> — 이 링크로 가입하면 운영진 승인 없이 바로 이용 <span className="muted">(끄면 지금처럼 「가입 승인」에서 확인)</span></span>
      </label>
      <div className="btn-row">
        <button className="btn btn-primary" disabled={busy}>{busy ? '만드는 중…' : '링크 만들기'}</button>
        <button type="button" className="btn btn-ghost" onClick={onCancel}>취소</button>
      </div>
    </form>
  )
}
