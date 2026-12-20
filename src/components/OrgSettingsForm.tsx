import { useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { hasPermission } from '../lib/roles'
import { errorMessage } from '../lib/format'
import { ORG_PRESETS, ORG_TYPE_LABEL, useOrg, type OrgSettings, type OrgType, type UnpaidBoardMode } from '../lib/org'

/**
 * 모임 정보: 모임 이름·종류, 회원 호칭, 회원 구분 항목(기수·반 등) 이름.
 * 가입 화면·회원 명부·개인정보 동의서의 말이 이 설정을 따른다.
 */
export function OrgSettingsForm() {
  const { role } = useAuth()
  const isAdmin = hasPermission(role, 'admin')
  const org = useOrg()
  const [f, setF] = useState<OrgSettings>(org)
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)

  useEffect(() => {
    setF({
      org_name: org.org_name, org_type: org.org_type, member_word: org.member_word,
      group1_label: org.group1_label, group1_required: org.group1_required, group2_label: org.group2_label,
      big_text_default: org.big_text_default,
      unpaid_board: org.unpaid_board,
      receipts_public: org.receipts_public,
      birthday_board: org.birthday_board,
    })
  }, [org.org_name, org.org_type, org.member_word, org.group1_label, org.group1_required, org.group2_label, org.big_text_default, org.unpaid_board, org.receipts_public, org.birthday_board])

  function pickType(t: OrgType) {
    const p = ORG_PRESETS[t]
    setF((x) => ({ ...x, org_type: t, member_word: p.member_word, group1_label: p.group1_label, group1_required: p.group1_required, group2_label: p.group2_label }))
  }

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setMsg(null)
    const g1 = f.group1_label?.trim() || null
    const { error } = await supabase.from('org_settings').update({
      org_name: f.org_name.trim(),
      org_type: f.org_type,
      member_word: f.member_word.trim(),
      group1_label: g1,
      group1_required: !!g1 && f.group1_required,
      group2_label: f.group2_label?.trim() || null,
      // 업데이트 SQL(20261223) 전에는 이 칸이 없으므로 보내지 않는다
      ...(org.big_text_default === undefined ? {} : { big_text_default: !!f.big_text_default }),
      // 업데이트 SQL(20261231) 전에는 이 칸이 없으므로 보내지 않는다
      ...(org.unpaid_board === undefined ? {} : { unpaid_board: f.unpaid_board ?? 'off' }),
      ...(org.receipts_public === undefined ? {} : { receipts_public: !!f.receipts_public }),
      ...(org.birthday_board === undefined ? {} : { birthday_board: !!f.birthday_board }),
    }).eq('id', true)
    setBusy(false)
    if (error) return setMsg({ ok: false, text: errorMessage(error) })
    await org.refresh()
    setMsg({ ok: true, text: '저장했습니다. 가입 화면과 회원 명부에 바로 반영됩니다.' })
  }

  if (!org.installed) {
    return (
      <section className="card">
        <h3>모임 정보</h3>
        <p>이 기능을 쓰려면 Supabase 에 업데이트 SQL(<code>20261221000100_org_settings.sql</code>)을 실행해야 합니다. 홈 화면 맨 위 안내를 따라 주세요.</p>
      </section>
    )
  }

  const preset = ORG_PRESETS[f.org_type]
  return (
    <form className="card org-form" onSubmit={onSubmit}>
      <h3>모임 정보</h3>
      <p className="muted small">모임 이름과 종류를 정하면 가입 화면·회원 명부·개인정보 동의서에 쓰이는 말이 함께 바뀝니다. 이미 입력된 회원 정보는 그대로 남습니다.</p>
      {msg && <div className={`alert ${msg.ok ? 'alert-info' : 'alert-error'}`}>{msg.text}</div>}

      <label className="field"><span>모임 이름 *</span>
        <input required maxLength={40} value={f.org_name} disabled={!isAdmin} placeholder={`예: ${preset.example}`}
          onChange={(e) => setF({ ...f, org_name: e.target.value })} />
      </label>

      <fieldset className="field" disabled={!isAdmin}>
        <legend>모임 종류</legend>
        <div className="choice-grid">
          {(Object.keys(ORG_TYPE_LABEL) as OrgType[]).map((t) => (
            <button key={t} type="button" className={`choice ${f.org_type === t ? 'active' : ''}`} aria-pressed={f.org_type === t} onClick={() => pickType(t)}>
              {ORG_TYPE_LABEL[t]}
            </button>
          ))}
        </div>
        <span className="muted small">고르면 아래 항목이 그 모임에 맞게 채워집니다. 원하는 대로 고쳐도 됩니다.</span>
      </fieldset>

      <label className="field"><span>회원을 부르는 말 *</span>
        <input required maxLength={10} value={f.member_word} disabled={!isAdmin} placeholder="예: 동문, 회원, 계원"
          onChange={(e) => setF({ ...f, member_word: e.target.value })} />
      </label>

      <div className="field-row">
        <label className="field"><span>회원 구분 1 (비우면 안 씀)</span>
          <input maxLength={12} value={f.group1_label ?? ''} disabled={!isAdmin} placeholder="예: 기수, 부서, 자녀 학년"
            onChange={(e) => setF({ ...f, group1_label: e.target.value })} />
        </label>
        <label className="field"><span>회원 구분 2 (비우면 안 씀)</span>
          <input maxLength={12} value={f.group2_label ?? ''} disabled={!isAdmin} placeholder="예: 반, 조"
            onChange={(e) => setF({ ...f, group2_label: e.target.value })} />
        </label>
      </div>
      {f.group1_label?.trim() && (
        <label className="checkbox">
          <input type="checkbox" checked={f.group1_required} disabled={!isAdmin} onChange={(e) => setF({ ...f, group1_required: e.target.checked })} />
          <span>가입할 때 「{f.group1_label.trim()}」 꼭 입력받기</span>
        </label>
      )}

      <label className="checkbox">
        <input type="checkbox" checked={!!f.big_text_default} disabled={!isAdmin || org.big_text_default === undefined}
          onChange={(e) => setF({ ...f, big_text_default: e.target.checked })} />
        <span>
          처음 들어오는 회원에게 <b>큰 글씨(어르신 모드)</b>를 기본으로 보여 주기
          <span className="muted small"> — 어르신이 많은 모임에 좋습니다. 회원마다 「가+」 버튼으로 다시 바꿀 수 있습니다.
            {org.big_text_default === undefined && ' (업데이트 SQL 20261223 실행 후 사용 가능)'}</span>
        </span>
      </label>

      <label className="field">
        <span>홈 화면에 <b>전체 회비 미납 현황</b>(이름·금액) 보여 주기</span>
        <select value={f.unpaid_board ?? 'off'} disabled={!isAdmin || org.unpaid_board === undefined}
          onChange={(e) => setF({ ...f, unpaid_board: e.target.value as UnpaidBoardMode })}>
          <option value="off">보여 주지 않음</option>
          <option value="masked">이름을 가려서 보여 주기 (예: 홍*동)</option>
          <option value="full">이름 그대로 보여 주기</option>
        </select>
        <small className="muted">
          켜면 모든 회원의 홈 화면에 미납한 사람과 금액이 나옵니다. 운영진은 언제나 이름 그대로 봅니다.
          「회비」 메뉴를 운영진 전용으로 해 두면 일반회원에게는 보이지 않습니다.
          {org.unpaid_board === undefined && ' (업데이트 SQL 20261231 실행 후 사용 가능)'}
        </small>
      </label>

      <label className="checkbox">
        <input type="checkbox" checked={!!f.receipts_public} disabled={!isAdmin || org.receipts_public === undefined}
          onChange={(e) => setF({ ...f, receipts_public: e.target.checked })} />
        <span>
          지출 <b>영수증 사진을 회원 모두에게</b> 보여 주기
          <span className="muted small"> — 끄면 운영진만 봅니다. 「수입·지출」 메뉴를 볼 수 있는 회원에게만 보입니다.
            영수증에 다른 사람의 이름·연락처가 적혀 있으면 가리고 올려 주세요.
            {org.receipts_public === undefined && ' (업데이트 SQL 20270101 실행 후 사용 가능)'}</span>
        </span>
      </label>

      <label className="checkbox">
        <input type="checkbox" checked={!!f.birthday_board} disabled={!isAdmin || org.birthday_board === undefined}
          onChange={(e) => setF({ ...f, birthday_board: e.target.checked })} />
        <span>
          홈 화면에 <b>이번 달 생일</b> 보여 주기
          <span className="muted small"> — 이름과 월·일만 보입니다(음력은 올해 양력 날짜로). 회원은 내 정보에서 자기 생일을 숨길 수 있습니다.
            {org.birthday_board === undefined && ' (업데이트 SQL 20270102 실행 후 사용 가능)'}</span>
        </span>
      </label>

      <div className="org-preview">
        <b className="small">미리보기 — 가입 화면</b>
        <p className="small">
          {f.org_name.trim() || '모임'} 회원가입 · 이름 *
          {f.group1_label?.trim() && ` · ${f.group1_label.trim()}${f.group1_required ? ' *' : ''}`}
          {f.group2_label?.trim() && ` · ${f.group2_label.trim()}`}
          {' '}· 휴대전화
        </p>
        <p className="small muted">승인 안내: 운영진이 {f.member_word.trim() || '회원'} 여부를 확인한 뒤 승인합니다.</p>
      </div>

      <button className="btn btn-primary" disabled={busy || !isAdmin}>{busy ? '저장 중…' : isAdmin ? '저장' : '🔒 관리자 전용'}</button>
    </form>
  )
}
