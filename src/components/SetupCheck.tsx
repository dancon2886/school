import { useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'

const RAW = 'https://raw.githubusercontent.com/dancon2886/school/main/supabase/migrations/'
const SQL_EDITOR = 'https://supabase.com/dashboard/project/uxnsufeopzlowprvzbtq/sql/new'

interface Update {
  file: string
  what: string
  done: string
  /** true 면 이미 설치됨 */
  probe: () => Promise<boolean>
}

/** 함수가 아예 없을 때 PostgREST 가 주는 오류인지 */
function missingFn(err: { code?: string; message?: string } | null): boolean {
  return !!err && (err.code === 'PGRST202' || /Could not find the function/i.test(err.message ?? ''))
}

const ZERO = '00000000-0000-0000-0000-000000000000'

const UPDATES: Update[] = [
  {
    file: '20261218000100_menu_visibility.sql',
    what: '메뉴 공개 범위 설정',
    done: '메뉴 공개 범위 설정 설치 완료',
    probe: async () => !(await supabase.from('menu_settings').select('menu_key').limit(1)).error,
  },
  {
    file: '20261219000100_dues_and_bank_import.sql',
    what: '통장 내역 올리기·입금 매칭',
    done: '회비·거래내역 기능 설치 완료',
    // 없는 거래로 호출하면 아무것도 바뀌지 않고 "찾을 수 없음" 오류만 난다
    probe: async () => !missingFn((await supabase.rpc('allocate_payment', {
      p_transaction_id: ZERO, p_member_id: ZERO, p_allocations: [], p_save_alias: false,
    })).error),
  },
  {
    file: '20261220000100_monthly_dues_and_reports.sql',
    what: '월회비·통계·미납 알림',
    done: '월회비·통계 기능 설치 완료',
    // 잘못된 달(13월)은 아무것도 보내지 않고 바로 거절된다
    probe: async () => !missingFn((await supabase.rpc('send_dues_reminders', { p_year: 1900, p_month: 13 })).error)
      && !(await supabase.from('dues_types').select('billing_cycle').limit(1)).error,
  },
  {
    file: '20261221000100_org_settings.sql',
    what: '모임 정보 설정(동창회 외 모임에도 쓰기)',
    done: '모임 정보 설정 설치 완료',
    probe: async () => !(await supabase.from('org_settings').select('org_name').limit(1)).error,
  },
  {
    file: '20261222000100_dues_share_links.sql',
    what: '링크로 내 납부 현황 보기',
    done: '납부 현황 링크 기능 설치 완료',
    // 엉터리 열쇠로 부르면 "링크가 올바르지 않음"만 돌아온다(아무것도 안 바뀜)
    probe: async () => !missingFn((await supabase.rpc('get_dues_by_link', { p_token: 'x' })).error),
  },
  {
    file: '20261223000100_big_text_default.sql',
    what: '큰 글씨(어르신 모드) 기본값',
    done: '큰 글씨 기본값 설치 완료',
    probe: async () => !(await supabase.from('org_settings').select('big_text_default').limit(1)).error,
  },
  {
    file: '20261224000100_dues_start_month.sql',
    what: '가입한 달부터 회비',
    done: '가입 달부터 회비 설치 완료',
    probe: async () => !missingFn((await supabase.rpc('set_member_dues_start', { p_member_id: ZERO, p_month: null })).error),
  },
  {
    file: '20261225000100_condolence_requests.sql',
    what: '회원이 올리는 경조사',
    done: '경조사 회원 등록 설치 완료',
    probe: async () => !missingFn((await supabase.rpc('reject_condolence', { p_id: ZERO, p_reason: null })).error),
  },
  {
    file: '20261226000100_kakao_login.sql',
    what: '카카오 로그인 가입',
    done: '카카오 로그인 설치 완료',
    // 동의 없이 부르면 "동의가 필요합니다"만 돌아온다(아무것도 안 만듦)
    probe: async () => !missingFn((await supabase.rpc('complete_social_signup', { p_name: '', p_privacy_consent: false })).error),
  },
  {
    file: '20261227000100_transaction_receipts.sql',
    what: '지출 영수증 첨부',
    done: '영수증 첨부 설치 완료',
    probe: async () => !(await supabase.from('transaction_receipts').select('id').limit(1)).error,
  },
  {
    file: '20261228000100_id_login.sql',
    what: '아이디로 가입 · 비밀번호 초기화',
    done: '아이디 가입 설치 완료',
    // 없는 회원 번호로 부르면 "로그인 계정이 있는 회원이 아닙니다"만 돌아온다(아무것도 안 바꿈)
    probe: async () => !missingFn((await supabase.rpc('admin_reset_password', { p_member_id: ZERO })).error),
  },
  {
    file: '20261229000100_birthday.sql',
    what: '가입할 때 생일(양력·음력)',
    done: '생일 설치 완료',
    probe: async () => !(await supabase.from('members').select('birth_lunar').limit(1)).error,
  },
  {
    file: '20261230000100_year_settlement.sql',
    what: '올해 결산 자동 정리',
    done: '올해 결산 설치 완료',
    // 잘못된 연도로 부르면 "연도가 올바르지 않습니다"만 돌아온다
    probe: async () => !missingFn((await supabase.rpc('get_year_settlement', { p_year: 1 })).error),
  },
  {
    file: '20261231000100_unpaid_board.sql',
    what: '메인 화면 전체 미납 현황',
    done: '미납 현황 설치 완료',
    probe: async () => !missingFn((await supabase.rpc('get_unpaid_board')).error),
  },
  {
    file: '20270101000100_receipts_public.sql',
    what: '영수증 사진 회원 공개',
    done: '영수증 공개 설치 완료',
    probe: async () => !(await supabase.from('org_settings').select('receipts_public').limit(1)).error,
  },
  {
    file: '20270102000100_birthday_month.sql',
    what: '홈 화면 이번 달 생일',
    done: '이번 달 생일 설치 완료',
    // 범위 밖 연도로 부르면 "연도가 올바르지 않습니다"만 돌아온다
    probe: async () => !missingFn((await supabase.rpc('get_month_birthdays', { p_year: 1, p_month: 1 })).error),
  },
  {
    file: '20270103000100_role_handover.sql',
    what: '운영진 넘겨주기(인수인계)',
    done: '운영진 넘겨주기 설치 완료',
    // 없는 번호로 부르면 "찾을 수 없습니다"만 돌아온다(아무것도 안 바꿈)
    probe: async () => !missingFn((await supabase.rpc('cancel_handover', { p_id: ZERO })).error),
  },
  {
    file: '20270104000100_bylaws.sql',
    what: '회칙(템플릿·판 기록)',
    done: '회칙 설치 완료',
    probe: async () => !(await supabase.from('bylaws_versions').select('id').limit(1)).error,
  },
  {
    file: '20270105000100_member_invites.sql',
    what: '회원 초대 링크·QR',
    done: '회원 초대 링크 설치 완료',
    probe: async () => !missingFn((await supabase.rpc('get_member_invite', { p_code: 'x' })).error),
  },
  {
    file: '20270106000100_event_fee_settlement.sql',
    what: '비정기 모임 참석비 자동 정산',
    done: '참석비 정산 설치 완료',
    // 없는 행사로 부르면 "찾을 수 없습니다"만 돌아온다
    probe: async () => !missingFn((await supabase.rpc('get_event_settlement', { p_event: ZERO })).error),
  },
  {
    file: '20270107000100_meetings.sql',
    what: '총회 안건·회의록 (회칙 개정 이력 연결)',
    done: '총회·회의록 설치 완료',
    probe: async () => !(await supabase.from('meetings').select('id').limit(1)).error,
  },
  {
    file: '20270108000100_dues_account.sql',
    what: '회비 안내 문구 · 회비 계좌',
    done: '회비 계좌 설치 완료',
    probe: async () => !(await supabase.from('org_private_settings').select('id').limit(1)).error,
  },
  {
    file: '20270109000100_backup.sql',
    what: '전체 백업 기록 (홈 화면 백업 알림)',
    done: '전체 백업 설치 완료',
    probe: async () => !(await supabase.from('org_private_settings').select('last_backup_at').limit(1)).error,
  },
  {
    file: '20270110000100_auto_monthly_dues.sql',
    what: '월회비 매월 1일 자동 부과',
    done: '월회비 자동 부과 설치 완료',
    probe: async () => !(await supabase.from('dues_types').select('auto_monthly').limit(1)).error,
  },
  {
    file: '20270111000100_multi_tenant.sql',
    what: '여러 모임 (다른 모임도 이 사이트에서 따로 운영)',
    done: '여러 모임(멀티 테넌트) 설치 완료',
    probe: async () => !(await supabase.from('org_settings').select('org_id').limit(1)).error,
  },
  {
    file: '20270112000100_delete_org.sql',
    what: '모임 삭제 (최고관리자만)',
    done: '모임 삭제 설치 완료',
    // 함수는 있는지 직접 물을 수 없어, 틀린 이름으로 불러 "없는 함수" 오류인지만 본다(아무것도 지워지지 않음)
    probe: async () => (await supabase.rpc('delete_org', { p_confirm_name: '' })).error?.code !== 'PGRST202',
  },
  {
    file: '20270113000100_remove_fiscal_approval.sql',
    what: '장부 마감(감사 승인) 기능 삭제',
    done: '장부 마감(감사 승인) 삭제 완료',
    // 잠금 검사 함수가 항상 「잠김 없음」이면 적용된 것
    probe: async () => {
      const { data, error } = await supabase.rpc('is_date_locked', { p_date: '2000-01-01' })
      return !error && data === false && (await supabase.rpc('approve_fiscal_close', { p_period_id: '00000000-0000-0000-0000-000000000000' })).error?.code === 'PGRST202'
    },
  },
  {
    file: '20270114000100_plans_and_coupons.sql',
    what: '요금제(무료·기본·넉넉)와 쿠폰',
    done: '쿠폰 코드',
    probe: async () => !missingFn((await supabase.rpc('org_plan')).error),
  },
  {
    file: '20270115000100_beta_free.sql',
    what: '베타 기간 무료와 베타 모임 혜택(첫 1년 50% 할인)',
    done: '베타 마지막 날',
    probe: async () => !missingFn((await supabase.rpc('beta_info')).error),
  },
]

/** 관리자 홈 화면: 아직 실행하지 않은 업데이트 SQL 안내 (휴대폰에서도 「복사 → 붙여넣기 → Run」 한 번이면 끝) */
export function SetupCheck() {
  const [missing, setMissing] = useState<Update[]>([])
  const [sql, setSql] = useState<string | null>(null)
  const [loadError, setLoadError] = useState(false)
  const [copied, setCopied] = useState<'ok' | 'fail' | null>(null)

  useEffect(() => {
    let alive = true
    void Promise.all(UPDATES.map(async (u) => ((await u.probe().catch(() => true)) ? null : u)))
      .then((r) => { if (alive) setMissing(r.filter((u): u is Update => !!u)) })
    return () => { alive = false }
  }, [])

  // 복사 버튼을 누르는 순간 바로 복사되도록 미리 받아 둔다(휴대폰은 누른 직후에만 복사를 허락함)
  useEffect(() => {
    if (missing.length === 0) return
    let alive = true
    // 확인이 틀려 중간 파일이 빠지는 일이 없도록, 처음 빠진 파일부터 끝까지 모두 넣는다(모두 다시 실행해도 안전)
    const from = UPDATES.indexOf(missing[0])
    void Promise.all(UPDATES.slice(from).map(async (u) => {
      const res = await fetch(RAW + u.file, { cache: 'no-store' })
      if (!res.ok) throw new Error(u.file)
      return `-- ===== ${u.file} (${u.what}) =====\n${await res.text()}\n`
    }))
      .then((parts) => { if (alive) setSql(parts.join('\n')) })
      .catch(() => { if (alive) setLoadError(true) })
    return () => { alive = false }
  }, [missing])

  async function copyAll() {
    if (!sql) return
    try {
      await navigator.clipboard.writeText(sql)
      setCopied('ok')
    } catch {
      setCopied('fail')
    }
  }

  if (missing.length === 0) return null
  const last = UPDATES[UPDATES.length - 1]
  return (
    <section className="card setup-check">
      <h3>🛠️ 데이터베이스 업데이트 필요 · {missing.length}개</h3>
      <p className="small">새 기능({missing.map((u) => u.what).join(', ')})을 쓰려면 Supabase 에서 한 번 실행해야 합니다. <b>휴대폰으로도 됩니다.</b></p>
      <ol className="small setup-steps">
        <li>
          <button type="button" className="btn btn-primary btn-sm" onClick={copyAll} disabled={!sql}>
            {sql ? `📋 업데이트 한 번에 복사` : loadError ? '불러오기 실패' : '준비 중…'}
          </button>
          {copied === 'ok' && <span className="ok-text"> ✓ 복사됨</span>}
        </li>
        <li><a href={SQL_EDITOR} target="_blank" rel="noreferrer">Supabase SQL Editor 열기</a> → 빈 칸을 길게 눌러 <b>붙여넣기</b> → <b>Run</b></li>
        <li>맨 아래에 「{last.done}」 글자가 보이면 성공입니다. 이 화면을 새로고침하면 이 안내가 사라집니다.</li>
      </ol>
      {copied === 'fail' && sql && (
        <>
          <p className="small">자동 복사가 안 됐습니다. 아래 칸을 길게 눌러 <b>전체 선택 → 복사</b> 하세요.</p>
          <textarea className="setup-sql" readOnly value={sql} onFocus={(e) => e.currentTarget.select()} />
        </>
      )}
      <details className="small">
        <summary>파일을 하나씩 실행하려면</summary>
        <ol>
          {missing.map((u) => (
            <li key={u.file}>
              <a href={RAW + u.file} target="_blank" rel="noreferrer">{u.what} 파일 열기</a> → 전부 복사 → SQL Editor 에 붙여넣기 → Run
              <br /><span className="muted">성공하면 「{u.done}」</span>
            </li>
          ))}
        </ol>
      </details>
      <p className="muted small">Supabase 화면이 휴대폰에서 좁으면 브라우저 메뉴(⋮)의 「데스크톱 사이트」를 켜세요.</p>
    </section>
  )
}
