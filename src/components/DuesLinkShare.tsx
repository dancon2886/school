import { useCallback, useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDate, formatDateTime } from '../lib/format'
import { useOrg } from '../lib/org'
import { AdminButton } from './AdminButton'

interface LinkRow {
  created_at: string
  expires_at: string
  last_used_at: string | null
  use_count: number
}

/** 링크 주소(로그인 없이 열리는 내 회비 화면) */
export function duesLinkUrl(token: string): string {
  return `${window.location.origin}/d/${token}`
}

/**
 * 회원에게 "내 회비 납부 현황" 링크 보내기.
 * 링크 열쇠는 만들 때 한 번만 보인다(DB 에는 지문만 저장). 다시 만들면 예전 링크는 끊긴다.
 */
export function DuesLinkShare({ memberId, memberName }: { memberId: string; memberName: string }) {
  const { role } = useAuth()
  const org = useOrg()
  const isAdmin = hasPermission(role, 'admin')
  const [active, setActive] = useState<LinkRow | null>(null)
  const [url, setUrl] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)
  const [missing, setMissing] = useState(false)

  const load = useCallback(async () => {
    const { data, error } = await supabase.from('dues_share_links')
      .select('created_at, expires_at, last_used_at, use_count')
      .eq('member_id', memberId).is('revoked_at', null).gt('expires_at', new Date().toISOString())
      .order('created_at', { ascending: false }).limit(1)
    if (error) {
      if (/dues_share_links/.test(error.message)) setMissing(true)
      return
    }
    setActive(((data as LinkRow[]) ?? [])[0] ?? null)
  }, [memberId])

  useEffect(() => {
    if (isAdmin) void load()
  }, [isAdmin, load])

  async function create() {
    if (active && !confirm('새 링크를 만들면 예전에 보낸 링크는 더 이상 열리지 않습니다. 계속할까요?')) return
    setBusy(true)
    setMsg(null)
    const { data, error } = await supabase.rpc('create_dues_link', { p_member_id: memberId })
    setBusy(false)
    if (error) return setMsg({ ok: false, text: errorMessage(error) })
    setUrl(duesLinkUrl(data as string))
    void load()
  }

  async function revoke() {
    if (!confirm(`${memberName} 님에게 보낸 납부 현황 링크를 끊을까요? 링크를 눌러도 더 이상 열리지 않습니다.`)) return
    const { error } = await supabase.rpc('revoke_dues_link', { p_member_id: memberId })
    if (error) return setMsg({ ok: false, text: errorMessage(error) })
    setUrl(null)
    setMsg({ ok: true, text: '링크를 끊었습니다.' })
    void load()
  }

  const shareText = url
    ? `[${org.org_name}] ${memberName} 님의 회비 납부 현황입니다.\n가입·로그인 없이 눌러서 보세요.\n${url}\n(본인 전용 링크입니다. 다른 사람에게 보내지 마세요)`
    : ''

  async function share() {
    if (!url) return
    if (navigator.share) {
      try {
        await navigator.share({ title: `${org.org_name} 회비 납부 현황`, text: shareText })
        return
      } catch {
        // 공유 창을 닫은 경우 등: 복사로 넘어감
      }
    }
    await copy()
  }

  async function copy() {
    try {
      await navigator.clipboard.writeText(shareText)
      setMsg({ ok: true, text: '복사했습니다. 카톡 대화창에 붙여넣어 보내세요.' })
    } catch {
      setMsg({ ok: false, text: '복사하지 못했습니다. 아래 주소를 길게 눌러 복사하세요.' })
    }
  }

  if (!isAdmin) return null
  if (missing) {
    return <p className="muted small">📎 납부 현황 링크를 쓰려면 업데이트 SQL(20261222000100_dues_share_links.sql)을 실행하세요.</p>
  }

  return (
    <div className="link-share">
      <b className="small">📎 {memberName} 님에게 납부 현황 링크 보내기</b>
      <p className="muted small">받은 사람은 가입·로그인 없이 링크만 눌러 자기 회비 납부 현황을 봅니다. 이름은 가려져(홍*동) 보이고 연락처·계좌는 나오지 않습니다.</p>
      {active && !url && (
        <p className="small">
          보낸 링크 있음 · {formatDate(active.created_at)} 만듦 · {formatDate(active.expires_at)}까지
          {active.use_count > 0 ? ` · ${active.use_count}번 열어 봄 (마지막 ${formatDateTime(active.last_used_at)})` : ' · 아직 안 열어 봄'}
        </p>
      )}
      {msg && <div className={`alert ${msg.ok ? 'alert-info' : 'alert-error'}`}>{msg.text}</div>}
      {url ? (
        <>
          <input className="link-url" readOnly value={url} onFocus={(e) => e.currentTarget.select()} aria-label="납부 현황 링크" />
          <div className="btn-row">
            <button type="button" className="btn btn-primary btn-sm" onClick={share}>카톡 등으로 보내기</button>
            <button type="button" className="btn btn-secondary btn-sm" onClick={copy}>복사</button>
          </div>
          <p className="muted small">⚠️ 이 주소는 지금만 보입니다. 잃어버리면 「새 링크 만들기」를 누르세요(예전 링크는 끊깁니다).</p>
        </>
      ) : null}
      <div className="btn-row">
        <AdminButton variant={url ? 'secondary' : 'primary'} className="btn-sm" onClick={create} disabled={busy}>
          {busy ? '만드는 중…' : active || url ? '새 링크 만들기' : '링크 만들기'}
        </AdminButton>
        {(active || url) && <AdminButton variant="danger" className="btn-sm" onClick={revoke}>링크 끊기</AdminButton>}
      </div>
    </div>
  )
}
