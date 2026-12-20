import { accountText } from '../lib/loginId'
import { saveDuesStart } from '../components/DuesStart'
import { useEffect, useMemo, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission, ROLE_LABEL } from '../lib/roles'
import { downloadCsv } from '../lib/csv'
import { errorMessage } from '../lib/format'
import type { DirectoryEntry } from '../lib/types'
import { AdminButton } from '../components/AdminButton'
import { RoleBadge } from '../components/RoleBadge'
import { useMenuSettings } from '../lib/menuSettings'
import { josa, useOrg } from '../lib/org'

export function MembersPage() {
  const { role } = useAuth()
  const [rows, setRows] = useState<DirectoryEntry[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [q, setQ] = useState('')
  const [showForm, setShowForm] = useState(false)
  const isStaff = hasPermission(role, 'staff')
  const { canView } = useMenuSettings()
  const org = useOrg()

  async function load() {
    setLoading(true)
    // 서버 함수가 권한에 따라 연락처를 비워서 돌려준다(일반회원: 본인 외 비노출)
    const { data, error } = await supabase.rpc('get_member_directory')
    setLoading(false)
    if (error) return setError(errorMessage(error))
    setRows((data as DirectoryEntry[]) ?? [])
  }

  useEffect(() => {
    void load()
  }, [])

  const filtered = useMemo(() => {
    const k = q.trim()
    if (!k) return rows
    return rows.filter((r) =>
      [r.name, r.cohort, r.class_name, r.company].some((v) => v?.includes(k)),
    )
  }, [rows, q])

  return (
    <div className="page">
      <div className="toolbar">
        <input
          className="search"
          type="search"
          placeholder={`${['이름', ...org.groupLabels, '직장'].join('·')} 검색`}
          value={q}
          onChange={(e) => setQ(e.target.value)}
        />
        <AdminButton onClick={() => setShowForm((v) => !v)}>회원 직접 등록</AdminButton>
        <AdminButton requires="staff" variant="secondary" className="btn-sm" disabled={rows.length === 0} onClick={() =>
          downloadCsv(`회원명부_${new Date().toISOString().slice(0, 10)}.csv`,
            ['이름', ...(org.group1_label ? [org.group1_label] : []), ...(org.group2_label ? [org.group2_label] : []), '직장', '직책', '전화', '아이디·이메일', '역할'],
            filtered.map((r) => [r.name, ...(org.group1_label ? [r.cohort] : []), ...(org.group2_label ? [r.class_name] : []), r.company, r.job_title, r.phone, accountText(r.email), ROLE_LABEL[r.role]]))
        }>📥 명부 엑셀</AdminButton>
      </div>

      {showForm && <OfflineMemberForm onDone={() => { setShowForm(false); void load() }} />}

      {!isStaff && (
        <p className="muted small">
          {canView('members')
            ? '개인정보 보호를 위해 다른 회원의 연락처는 운영진에게만 보입니다.'
            : '🔒 회원 명부는 운영진 설정에 따라 운영진에게만 공개되어 있어 본인 정보만 보입니다.'}
        </p>
      )}
      {error && <div className="alert alert-error">{error}</div>}

      <section className="card">
        <h3>승인 회원 {loading ? '' : `${filtered.length}명`}</h3>
        {loading ? (
          <p className="muted">불러오는 중…</p>
        ) : filtered.length === 0 ? (
          <p className="muted">표시할 회원이 없습니다.</p>
        ) : (
          <ul className="list">
            {filtered.map((m) => (
              <li key={m.id} className="list-item">
                <div>
                  <b>{m.name}</b> {m.is_me && <span className="badge">나</span>}{' '}
                  {m.role !== 'member' && <RoleBadge role={m.role} />}
                  <div className="muted small">
                    {[org.groupText(m.cohort, m.class_name), m.company, m.job_title].filter(Boolean).join(' · ') || '-'}
                  </div>
                </div>
                <div className="contact small">
                  {m.phone || m.email ? (
                    <>
                      {m.phone && <a href={`tel:${m.phone}`}>{m.phone}</a>}
                      {m.email && <span className="muted">{accountText(m.email)}</span>}
                    </>
                  ) : (
                    <span className="muted">연락처 비공개</span>
                  )}
                </div>
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  )
}

/** 앱을 쓰지 않는 회원도 회비 관리를 위해 관리자가 등록할 수 있다(계정 없이 승인 상태로 생성) */
function OfflineMemberForm({ onDone }: { onDone: () => void }) {
  const org = useOrg()
  const [form, setForm] = useState({ name: '', cohort: '', class_name: '', phone: '', start: '' })
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const { data, error } = await supabase.from('members').insert({
      name: form.name.trim(),
      cohort: org.group1_label ? form.cohort.trim() || null : null,
      class_name: org.group2_label ? form.class_name.trim() || null : null,
      phone: form.phone.trim() || null,
    }).select('id').single()
    if (error) {
      setBusy(false)
      return setError(errorMessage(error))
    }
    if (form.start) {
      const r = await saveDuesStart((data as { id: string }).id, form.start)
      if (r.error) {
        setBusy(false)
        return setError(r.missing ? '등록은 됐지만, 회비 시작 달은 업데이트 SQL(20261224) 실행 후 쓸 수 있습니다.' : `등록은 됐지만 회비 시작 달 저장에 실패했습니다: ${r.error}`)
      }
    }
    setBusy(false)
    onDone()
  }

  return (
    <form className="card" onSubmit={onSubmit}>
      <h3>회원 직접 등록</h3>
      <p className="muted small">앱에 가입하지 않은 {josa(org.member_word, '을', '를')} 회비 관리 대상으로 등록합니다. (로그인 계정 없이 승인 상태로 생성)</p>
      {error && <div className="alert alert-error">{error}</div>}
      <div className="field-row">
        <label className="field"><span>이름 *</span>
          <input required value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} />
        </label>
        <label className="field"><span>휴대전화</span>
          <input type="tel" value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} />
        </label>
      </div>
      {(org.group1_label || org.group2_label) && (
        <div className="field-row">
          {org.group1_label && (
            <label className="field"><span>{org.group1_label}</span>
              <input value={form.cohort} onChange={(e) => setForm({ ...form, cohort: e.target.value })} />
            </label>
          )}
          {org.group2_label && (
            <label className="field"><span>{org.group2_label}</span>
              <input value={form.class_name} onChange={(e) => setForm({ ...form, class_name: e.target.value })} />
            </label>
          )}
        </div>
      )}
      <label className="field"><span>회비 시작 달 (비우면 처음부터 회원)</span>
        <input type="month" value={form.start} onChange={(e) => setForm({ ...form, start: e.target.value })} style={{ width: 'auto' }} />
      </label>
      <button className="btn btn-primary" disabled={busy}>{busy ? '등록 중…' : '등록'}</button>
    </form>
  )
}
