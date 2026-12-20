import { DeleteOrgCard } from '../components/OrgPicker'
import { InviteLinks } from '../components/InviteLinks'
import { BackupPanel } from '../components/Backup'
import { saveDuesStart, thisMonthInput } from '../components/DuesStart'
import { monthText } from '../lib/dues'
import { accountText, isIdEmail } from '../lib/loginId'
import { birthdayText } from '../components/BirthdayInput'
import { useCallback, useEffect, useState } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission, ROLE_DESCRIPTION, ROLE_LABEL } from '../lib/roles'
import { errorMessage, formatDateTime } from '../lib/format'
import type { AppRole, Member } from '../lib/types'
import { AdminButton } from '../components/AdminButton'
import { DuesRules } from '../components/DuesRules'
import { OrgSettingsForm } from '../components/OrgSettingsForm'
import { useOrg } from '../lib/org'
import { useMenuSettings, VISIBILITY_CONFIG, visibilityLabel, type MenuKey, type Visibility } from '../lib/menuSettings'

type Tab = 'approval' | 'roles' | 'dues' | 'visibility' | 'org' | 'backup'
const TABS: { key: Tab; label: string }[] = [
  { key: 'approval', label: '가입 승인' },
  { key: 'roles', label: '역할 관리' },
  { key: 'dues', label: '회비 규칙' },
  { key: 'visibility', label: '메뉴 공개 범위' },
  { key: 'org', label: '모임 정보' },
  { key: 'backup', label: '백업' },
]

type StartChoice = 'this' | 'next' | 'all'

export function AdminSettingsPage() {
  const { role } = useAuth()
  const [params, setParams] = useSearchParams()
  const tab: Tab = TABS.some((t) => t.key === params.get('tab')) ? (params.get('tab') as Tab) : 'approval'
  const setTab = (t: Tab) => setParams({ tab: t }, { replace: true })
  const isStaff = hasPermission(role, 'staff')

  return (
    <div className="page">
      {!isStaff && (
        <div className="alert alert-warn">
          🔒 관리자 전용 메뉴입니다. 일반회원은 조회·변경 권한이 없어 목록이 비어 보입니다.
        </div>
      )}
      <div className="tabs" role="tablist">
        {TABS.map((t) => (
          <button key={t.key} type="button" role="tab" aria-selected={tab === t.key} className={tab === t.key ? 'active' : ''} onClick={() => setTab(t.key)}>
            {t.label}
          </button>
        ))}
      </div>
      {tab === 'approval' ? <ApprovalTab /> : tab === 'roles' ? <RolesTab /> : tab === 'dues' ? <DuesRules /> : tab === 'org' ? <><OrgSettingsForm /><DeleteOrgCard /></> : tab === 'backup' ? <BackupPanel /> : <VisibilityTab />}
    </div>
  )
}

function ApprovalTab() {
  const org = useOrg()
  const [rows, setRows] = useState<Member[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [busyId, setBusyId] = useState<string | null>(null)
  const [startChoice, setStartChoice] = useState<Record<string, StartChoice>>({})

  const load = useCallback(async () => {
    setLoading(true)
    // RLS: 관리자·감사만 다른 회원의 행을 볼 수 있다(일반회원은 빈 목록)
    const { data, error } = await supabase
      .from('members')
      .select('*')
      .in('status', ['pending', 'rejected'])
      .is('deleted_at', null)
      .order('created_at', { ascending: true })
    setLoading(false)
    if (error) return setError(errorMessage(error))
    setRows((data as Member[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  async function approve(m: Member) {
    const choice = startChoice[m.id] ?? 'this'
    const month = choice === 'this' ? thisMonthInput() : choice === 'next' ? thisMonthInput(1) : null
    const startText = month ? `회비는 ${monthText(`${month}-01`)}부터 받습니다.` : '예전부터 회원: 회비를 처음부터 받습니다.'
    if (!confirm(`${m.name} 님의 가입을 승인할까요?\n${startText}`)) return
    setBusyId(m.id)
    setError(null)
    const { error } = await supabase.rpc('approve_member', { p_member_id: m.id })
    if (error) {
      setBusyId(null)
      return setError(errorMessage(error))
    }
    // 회비 시작 달(업데이트 SQL 전이면 조용히 넘어감)
    if (month) {
      const r = await saveDuesStart(m.id, month)
      if (r.error && !r.missing) setError(`승인은 됐지만 회비 시작 달 저장에 실패했습니다: ${r.error}`)
    }
    setBusyId(null)
    void load()
  }

  async function reject(m: Member) {
    const reason = prompt(`${m.name} 님의 가입을 반려합니다. 사유를 입력하세요(신청자에게 보입니다).`)
    if (reason === null) return
    setBusyId(m.id)
    setError(null)
    const { error } = await supabase.rpc('reject_member', { p_member_id: m.id, p_reason: reason })
    setBusyId(null)
    if (error) return setError(errorMessage(error))
    void load()
  }

  const pending = rows.filter((r) => r.status === 'pending')
  const rejected = rows.filter((r) => r.status === 'rejected')

  return (
    <>
      {error && <div className="alert alert-error">{error}</div>}
      <section className="card">
        <h3>승인 대기 {loading ? '' : `${pending.length}명`}</h3>
        {loading ? <p className="muted">불러오는 중…</p> : pending.length === 0 ? (
          <p className="muted">승인 대기 중인 신청이 없습니다.</p>
        ) : (
          <ul className="list">
            {pending.map((m) => (
              <li key={m.id} className="list-item list-item-wrap">
                <div>
                  <b>{m.name}</b> <span className="muted">{org.groupText(m.cohort, m.class_name)}</span>
                  <div className="muted small">{[accountText(m.email), m.phone, birthdayText(m) && `🎂 ${birthdayText(m)}`, m.joined_invite_id && '🔗 초대 링크로 가입'].filter(Boolean).join(' · ')}</div>
                  <div className="muted small">
                    신청 {formatDateTime(m.created_at)} · 개인정보 동의 {m.privacy_consent_at ? formatDateTime(m.privacy_consent_at) : '없음'}
                  </div>
                  <label className="approve-start small">
                    <span>회비는</span>
                    <select value={startChoice[m.id] ?? 'this'} onChange={(e) => setStartChoice((c) => ({ ...c, [m.id]: e.target.value as StartChoice }))}>
                      <option value="this">이번 달부터 (새로 들어온 회원)</option>
                      <option value="next">다음 달부터</option>
                      <option value="all">처음부터 (예전부터 회원)</option>
                    </select>
                  </label>
                </div>
                <div className="btn-row">
                  <AdminButton onClick={() => approve(m)} disabled={busyId === m.id}>승인</AdminButton>
                  <AdminButton variant="danger" onClick={() => reject(m)} disabled={busyId === m.id}>반려</AdminButton>
                </div>
              </li>
            ))}
          </ul>
        )}
      </section>

      {rejected.length > 0 && (
        <section className="card">
          <h3>반려된 신청 {rejected.length}명</h3>
          <ul className="list">
            {rejected.map((m) => (
              <li key={m.id} className="list-item list-item-wrap">
                <div>
                  <b>{m.name}</b> <span className="muted">{org.groupText(m.cohort, m.class_name)}</span>
                  <div className="muted small">{accountText(m.email)} · 반려 {formatDateTime(m.rejected_at)}</div>
                  <div className="small">사유: {m.rejected_reason || '-'}</div>
                </div>
                <AdminButton variant="secondary" onClick={() => approve(m)} disabled={busyId === m.id}>다시 승인</AdminButton>
              </li>
            ))}
          </ul>
        </section>
      )}
      <InviteLinks />
    </>
  )
}

interface RoleRow {
  id: string
  name: string
  email: string | null
  cohort: string | null
  user_id: string | null
  membership_roles: { role: AppRole } | null
}

const ROLE_OPTIONS: AppRole[] = ['member', 'admin', 'auditor', 'super_admin']

function RolesTab() {
  const { member: me, role: myRole, refresh } = useAuth()
  const [rows, setRows] = useState<RoleRow[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [info, setInfo] = useState<string | null>(null)
  const [tempPw, setTempPw] = useState<{ memberId: string; id: string; pw: string } | null>(null)
  const canAssign = hasPermission(myRole, 'super_admin')

  const load = useCallback(async () => {
    setLoading(true)
    const { data, error } = await supabase
      .from('members')
      .select('id, name, email, cohort, user_id, membership_roles!membership_roles_member_id_fkey(role)')
      .eq('status', 'approved')
      .is('deleted_at', null)
      .order('name')
    setLoading(false)
    if (error) return setError(errorMessage(error))
    setRows((data as unknown as RoleRow[]) ?? [])
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  async function changeRole(r: RoleRow, role: AppRole) {
    if (!confirm(`${r.name} 님의 역할을 "${ROLE_LABEL[role]}"(으)로 바꿀까요?`)) return
    setError(null)
    setInfo(null)
    const { error } = await supabase.rpc('set_member_role', { p_member_id: r.id, p_role: role })
    if (error) return setError(errorMessage(error))
    setInfo(`${r.name} 님의 역할을 ${ROLE_LABEL[role]}(으)로 변경했습니다.`)
    if (r.id === me?.id) await refresh()
    void load()
  }

  async function resetPassword(r: RoleRow) {
    if (!confirm(`${r.name} 님의 비밀번호를 새 임시 비밀번호로 바꿀까요?\n지금 쓰던 비밀번호로는 더 이상 로그인할 수 없습니다.`)) return
    setError(null)
    setInfo(null)
    setTempPw(null)
    const { data, error } = await supabase.rpc('admin_reset_password', { p_member_id: r.id })
    if (error) {
      return setError(/admin_reset_password|schema cache|does not exist/i.test(error.message)
        ? '비밀번호 초기화는 업데이트 SQL(20261228) 실행 후 쓸 수 있습니다.'
        : errorMessage(error))
    }
    setTempPw({ memberId: r.id, id: accountText(r.email), pw: String(data) })
  }

  async function withdraw(r: RoleRow) {
    const ok = prompt(
      `${r.name} 님을 탈퇴 처리합니다.\n개인정보는 즉시 파기되고 회계 기록은 익명화되어 남습니다. 되돌릴 수 없습니다.\n계속하려면 "탈퇴" 라고 입력하세요.`,
    )
    if (ok !== '탈퇴') return
    setError(null)
    const { error } = await supabase.rpc('admin_withdraw_member', { p_member_id: r.id })
    if (error) return setError(errorMessage(error))
    setInfo(`${r.name} 님을 탈퇴 처리했습니다.`)
    void load()
  }

  return (
    <>
      <section className="card">
        <h3>역할 안내</h3>
        <dl className="kv">
          {ROLE_OPTIONS.map((r) => (
            <div key={r} className="kv-row">
              <dt>{ROLE_LABEL[r]}</dt>
              <dd>{ROLE_DESCRIPTION[r]}</dd>
            </div>
          ))}
        </dl>
        {!canAssign && <p className="muted small">역할 지정은 최고관리자만 할 수 있습니다.</p>}
        <p className="small">🤝 임기 교대라면 <Link to="/handover">운영진 넘겨주기</Link>를 쓰세요. 인수인계서가 같이 가고, 받는 분이 확인하면 역할이 바뀝니다.</p>
      </section>

      {error && <div className="alert alert-error">{error}</div>}
      {info && <div className="alert alert-info">{info}</div>}

      <section className="card">
        <h3>회원 역할 {loading ? '' : `${rows.length}명`}</h3>
        {loading ? <p className="muted">불러오는 중…</p> : rows.length === 0 ? (
          <p className="muted">표시할 회원이 없습니다.</p>
        ) : (
          <ul className="list">
            {rows.map((r) => {
              const current = r.membership_roles?.role ?? 'member'
              return (
                <li key={r.id} className="list-item list-item-wrap">
                  <div>
                    <b>{r.name}</b> {r.id === me?.id && <span className="badge">나</span>}
                    <div className="muted small">{[r.cohort, r.email ? accountText(r.email) : (r.user_id ? '' : '오프라인 회원')].filter(Boolean).join(' · ')}</div>
                  </div>
                  <div className="btn-row">
                    <select
                      aria-label={`${r.name} 역할`}
                      value={current}
                      disabled={!canAssign || !r.user_id}
                      onChange={(e) => changeRole(r, e.target.value as AppRole)}
                    >
                      {ROLE_OPTIONS.map((o) => <option key={o} value={o}>{ROLE_LABEL[o]}</option>)}
                    </select>
                    {!canAssign && <span className="lock-badge">🔒 최고관리자 전용</span>}
                    {isIdEmail(r.email) && r.id !== me?.id && (
                      <AdminButton variant="secondary" className="btn-sm" onClick={() => resetPassword(r)}>
                        비밀번호 초기화
                      </AdminButton>
                    )}
                    <AdminButton variant="danger" className="btn-sm" onClick={() => withdraw(r)} disabled={r.id === me?.id}>
                      탈퇴 처리
                    </AdminButton>
                  </div>
                  {tempPw?.memberId === r.id && (
                    <div className="alert alert-info temp-pw-box">
                      <b>{r.name}</b> 님({tempPw.id})의 임시 비밀번호
                      <div><span className="temp-pw">{tempPw.pw}</span></div>
                      전화나 문자로 본인에게만 알려주세요. 로그인한 뒤 <b>내 정보 → 비밀번호 바꾸기</b>에서 새 비밀번호로 바꾸라고 안내해 주세요.
                      이 상자를 닫으면 다시 볼 수 없습니다.
                      <div><button type="button" className="btn btn-secondary btn-sm" onClick={() => setTempPw(null)}>알려줬어요 (닫기)</button></div>
                    </div>
                  )}
                </li>
              )
            })}
          </ul>
        )}
      </section>
    </>
  )
}

function VisibilityTab() {
  const { role } = useAuth()
  const { settings, missing, reload } = useMenuSettings()
  const canEdit = hasPermission(role, 'admin')
  const [busyKey, setBusyKey] = useState<MenuKey | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [info, setInfo] = useState<string | null>(null)

  async function change(key: MenuKey, label: string, v: Visibility) {
    setBusyKey(key)
    setError(null)
    setInfo(null)
    const { error } = await supabase.from('menu_settings').update({ visibility: v }).eq('menu_key', key)
    setBusyKey(null)
    if (error) return setError(errorMessage(error))
    await reload()
    setInfo(`${label}: 이제 ${visibilityLabel(v)}에게 공개됩니다.`)
  }

  if (missing) {
    return (
      <div className="alert alert-warn">
        메뉴 공개 범위 기능을 쓰려면 Supabase 에 업데이트 SQL(20261218000100_menu_visibility.sql)을 한 번 실행해야 합니다.
        README 의 「업데이트 SQL 적용」을 참고하세요.
      </div>
    )
  }

  return (
    <>
      <section className="card">
        <h3>메뉴별 공개 범위</h3>
        <p className="muted small">
          메뉴 자체는 모든 회원에게 보이지만, 내용은 여기서 고른 사람에게만 열립니다. 차단은 서버(DB 규칙)에서 이루어집니다.
          관리자(최고관리자·일반관리자)는 항상 모든 내용을 봅니다.
        </p>
        {!canEdit && <p className="muted small">🔒 변경은 관리자만 할 수 있습니다.</p>}
      </section>
      {error && <div className="alert alert-error">{error}</div>}
      {info && <div className="alert alert-info">{info}</div>}
      <section className="card">
        <ul className="list">
          {VISIBILITY_CONFIG.map((c) => (
            <li key={c.key} className="list-item list-item-col">
              <div>
                <b>{c.label}</b>
                <div className="muted small">{c.description}</div>
              </div>
              <select
                aria-label={`${c.label} 공개 범위`}
                value={settings[c.key]}
                disabled={!canEdit || busyKey === c.key}
                onChange={(e) => change(c.key, c.label, e.target.value as Visibility)}
              >
                {c.options.map((o) => <option key={o} value={o}>{visibilityLabel(o, c.authorAlwaysSees)}</option>)}
              </select>
            </li>
          ))}
        </ul>
      </section>
    </>
  )
}
