import { useCallback, useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage, formatDateTime } from '../lib/format'
import { useOrg } from '../lib/org'
import { AdminButton } from './AdminButton'
import { buildXlsx, downloadBytes, XLSX_TYPE, type Cell, type Sheet } from '../lib/xlsx'

/** 백업에 넣을 표(순서대로 시트가 된다). order: 여러 번 나눠 받을 때 순서를 고정할 열 */
const TABLES: { table: string; name: string; order: string[] }[] = [
  { table: 'members', name: '회원', order: ['id'] },
  { table: 'membership_roles', name: '역할', order: ['member_id'] },
  { table: 'dues_types', name: '회비 종류', order: ['id'] },
  { table: 'dues_policies', name: '회비 규칙', order: ['id'] },
  { table: 'dues_assessments', name: '회비 부과·납부', order: ['id'] },
  { table: 'payment_allocations', name: '입금 배분', order: ['id'] },
  { table: 'transactions', name: '거래 내역(장부)', order: ['id'] },
  { table: 'transaction_receipts', name: '영수증 목록', order: ['id'] },
  { table: 'member_aliases', name: '입금자명 별칭', order: ['id'] },
  { table: 'fiscal_periods', name: '결산 기간', order: ['id'] },
  { table: 'events', name: '모임·행사', order: ['id'] },
  { table: 'event_attendees', name: '모임 참석', order: ['event_id', 'member_id'] },
  { table: 'event_fee_payments', name: '참석비 납부', order: ['event_id', 'member_id'] },
  { table: 'notices', name: '공지', order: ['id'] },
  { table: 'polls', name: '투표', order: ['id'] },
  { table: 'poll_options', name: '투표 항목', order: ['id'] },
  { table: 'condolences', name: '경조사', order: ['id'] },
  { table: 'meetings', name: '총회·회의', order: ['id'] },
  { table: 'meeting_agendas', name: '회의 안건', order: ['id'] },
  { table: 'bylaws_versions', name: '회칙', order: ['id'] },
  { table: 'suggestions', name: '건의함', order: ['id'] },
  { table: 'albums', name: '앨범', order: ['id'] },
  { table: 'photos', name: '사진 목록', order: ['id'] },
  { table: 'role_handovers', name: '운영진 교대', order: ['id'] },
  { table: 'org_settings', name: '모임 정보', order: ['id'] },
  { table: 'org_private_settings', name: '회비 계좌', order: ['id'] },
  { table: 'menu_settings', name: '메뉴 공개 범위', order: ['menu_key'] },
]

/** 개인 계좌번호는 백업에도 넣지 않는다(화면에서도 숨기는 정보) */
const HIDDEN_COLUMNS = new Set(['bank_account', 'counterparty_account', 'dedupe_hash'])

const PAGE = 1000
const BACKUP_DUE_DAYS = 30

type Row = Record<string, unknown>

async function fetchAll(table: string, order: string[]): Promise<{ rows: Row[]; missing: boolean }> {
  const rows: Row[] = []
  for (let from = 0; ; from += PAGE) {
    let q = supabase.from(table).select('*')
    for (const c of order) q = q.order(c, { ascending: true })
    const { data, error } = await q.range(from, from + PAGE - 1)
    if (error) {
      // 아직 업데이트 SQL 을 안 돌려서 없는 표는 건너뛴다
      if (error.code === '42P01' || error.code === 'PGRST205' || /does not exist|Could not find the table/i.test(error.message)) return { rows, missing: true }
      throw new Error(`${table}: ${errorMessage(error)}`)
    }
    rows.push(...((data as Row[]) ?? []))
    if (!data || data.length < PAGE) return { rows, missing: false }
  }
}

const ISO_TS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/
const kst = (iso: string) => {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return iso
  return d.toLocaleString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(0, 16)
}

function toCell(v: unknown): Cell {
  if (v === null || v === undefined) return null
  if (typeof v === 'number' || typeof v === 'boolean') return v
  if (typeof v === 'string') return ISO_TS.test(v) ? kst(v) : v
  return JSON.stringify(v)
}

/** 표 하나를 시트로. 회원 id 가 들어 있는 열 옆에는 「이름」 열을 붙인다 */
function toSheet(name: string, rows: Row[], memberName: Map<string, string>): Sheet {
  const cols: string[] = []
  for (const r of rows) for (const k of Object.keys(r)) if (!cols.includes(k) && !HIDDEN_COLUMNS.has(k)) cols.push(k)
  const withName = new Set(cols.filter((c) => c !== 'id' && rows.some((r) => typeof r[c] === 'string' && memberName.has(r[c] as string))))
  const header: string[] = []
  for (const c of cols) {
    header.push(c)
    if (withName.has(c)) header.push(`${c} (이름)`)
  }
  const out: Cell[][] = rows.map((r) => {
    const line: Cell[] = []
    for (const c of cols) {
      line.push(toCell(r[c]))
      if (withName.has(c)) line.push(typeof r[c] === 'string' ? memberName.get(r[c] as string) ?? null : null)
    }
    return line
  })
  return { name, header, rows: out }
}

/** 관리자 설정 → 백업 탭 */
export function BackupPanel() {
  const { role } = useAuth()
  const org = useOrg()
  const isAdmin = hasPermission(role, 'admin')
  const [last, setLast] = useState<{ at: string | null; by: string | null } | null>(null)
  const [busy, setBusy] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [done, setDone] = useState<string | null>(null)

  const loadLast = useCallback(async () => {
    const { data } = await supabase.from('org_private_settings').select('last_backup_at, last_backup_by').maybeSingle()
    const d = data as { last_backup_at: string | null; last_backup_by: string | null } | null
    if (!d) return setLast({ at: null, by: null })
    let by: string | null = null
    if (d.last_backup_by) {
      const { data: m } = await supabase.from('members').select('name').eq('id', d.last_backup_by).maybeSingle()
      by = (m as { name: string } | null)?.name ?? null
    }
    setLast({ at: d.last_backup_at, by })
  }, [])

  useEffect(() => {
    void loadLast()
  }, [loadLast])

  const run = async () => {
    setError(null)
    setDone(null)
    try {
      const results: { name: string; rows: Row[]; missing: boolean }[] = []
      for (const [i, t] of TABLES.entries()) {
        setBusy(`${t.name} 불러오는 중… (${i + 1}/${TABLES.length})`)
        const r = await fetchAll(t.table, t.order)
        results.push({ name: t.name, ...r })
      }
      setBusy('엑셀 파일 만드는 중…')
      const memberName = new Map<string, string>()
      for (const m of results[0].rows) if (typeof m.id === 'string' && typeof m.name === 'string') memberName.set(m.id, m.name)

      const now = new Date()
      const stamp = now.toLocaleString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(0, 16)
      const guide: Sheet = {
        name: '안내',
        header: ['항목', '내용'],
        widths: [22, 90],
        rows: [
          ['모임', org.org_name],
          ['백업 시각', `${stamp} (한국 시간)`],
          ['주의', '회원 연락처·주소 같은 개인정보가 들어 있습니다. 비밀번호 걸린 폴더나 개인 클라우드에 보관하고, 단톡방 등에 올리지 마세요.'],
          ['빠진 것', '회원 개인 계좌번호와 통장 상대 계좌번호는 넣지 않았습니다. 사진·영수증 이미지 파일은 들어가지 않고 목록만 들어 있습니다.'],
          ['읽는 법', '시트 하나가 앱의 기록 한 종류입니다. 회원 id 가 있는 열 옆에 (이름) 열을 붙였습니다. 시각은 한국 시간입니다. deleted_at 에 값이 있으면 지운(숨긴) 기록입니다.'],
          ...results.map((r): Cell[] => [r.name, r.missing ? '아직 업데이트 SQL 을 실행하지 않아 없음' : `${r.rows.length}건`]),
        ],
      }
      const sheets = [guide, ...results.filter((r) => !r.missing).map((r) => toSheet(r.name, r.rows, memberName))]
      const bytes = buildXlsx(sheets)
      const safeOrg = org.org_name.replace(/[\\/:*?"<>|]/g, '').trim() || '모임'
      downloadBytes(`${safeOrg}_전체백업_${stamp.slice(0, 10)}.xlsx`, bytes, XLSX_TYPE)

      setBusy('백업 기록 남기는 중…')
      const { error: recErr } = await supabase.rpc('record_backup')
      const total = results.reduce((s, r) => s + r.rows.length, 0)
      setDone(`✅ 백업 파일을 내려받았습니다 (기록 ${total.toLocaleString()}건, ${(bytes.length / 1024).toFixed(0)}KB).${recErr ? ' (백업 시각 기록은 업데이트 SQL 20270109 실행 후 남습니다)' : ''}`)
      void loadLast()
    } catch (e) {
      setError(errorMessage(e))
    } finally {
      setBusy(null)
    }
  }

  return (
    <section className="card">
      <h3>📦 전체 백업</h3>
      <p className="small">
        회원·회비·장부·모임·공지·회의록 등 <b>앱의 모든 기록을 엑셀 파일 하나</b>로 내려받습니다. 무료 서버는 자동 백업이 없으니{' '}
        <b>한 달에 한 번</b> 받아 두세요.
      </p>
      <p className="small">
        마지막 백업:{' '}
        {last === null ? '확인 중…' : last.at ? <b>{formatDateTime(last.at)}{last.by ? ` · ${last.by}` : ''}</b> : <b className="expense">아직 없음</b>}
      </p>
      <AdminButton onClick={() => void run()} disabled={!!busy}>
        {busy ? '백업 중…' : '📦 전체 백업 받기 (엑셀)'}
      </AdminButton>
      {busy && <p className="muted small">{busy}</p>}
      {done && <div className="alert alert-info">{done}</div>}
      {error && <div className="alert alert-error">{error}</div>}
      <ul className="small muted backup-notes">
        <li>회원 연락처·주소 같은 <b>개인정보가 들어 있습니다.</b> 개인 PC나 개인 클라우드에 보관하고, 단톡방에 올리지 마세요.</li>
        <li>회원 개인 계좌번호는 넣지 않습니다. 사진·영수증 이미지는 목록만 들어갑니다.</li>
        <li>휴대폰에서는 「다운로드」 폴더에 저장됩니다. PC에서 받으면 엑셀로 바로 열 수 있습니다.</li>
        <li>누가 언제 백업을 받았는지는 감사 로그에 남습니다.</li>
      </ul>
      {!isAdmin && <p className="muted small">🔒 백업은 관리자(최고·일반)만 받을 수 있습니다.</p>}
    </section>
  )
}

/** 홈 화면(관리자만): 백업 받은 지 30일이 지났으면 알려 준다 */
export function BackupReminder() {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const [days, setDays] = useState<number | null | undefined>(undefined)

  useEffect(() => {
    if (!isAdmin) return
    let alive = true
    void supabase
      .from('org_private_settings')
      .select('last_backup_at')
      .maybeSingle()
      .then(({ data, error }) => {
        if (!alive || error || !data) return // 업데이트 SQL 전이면 조용히
        const at = (data as { last_backup_at: string | null }).last_backup_at
        setDays(at ? Math.floor((Date.now() - new Date(at).getTime()) / 86400000) : null)
      })
    return () => {
      alive = false
    }
  }, [isAdmin])

  if (!isAdmin || days === undefined || (days !== null && days < BACKUP_DUE_DAYS)) return null
  return (
    <div className="card backup-reminder">
      <span>
        📦 {days === null ? <>아직 <b>전체 백업</b>을 받은 적이 없습니다.</> : <>전체 백업을 받은 지 <b>{days}일</b> 지났습니다.</>}
        <span className="muted small"> 무료 서버는 자동 백업이 없어요.</span>
      </span>
      <Link className="btn btn-secondary btn-sm" to="/admin?tab=backup">백업 받기</Link>
    </div>
  )
}
