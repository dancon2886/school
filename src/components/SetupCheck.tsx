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
    probe: async () => !(await supabase.from('menu_settings').select('menu_key', { head: true })).error,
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
      && !(await supabase.from('dues_types').select('billing_cycle', { head: true })).error,
  },
  {
    file: '20261221000100_org_settings.sql',
    what: '모임 정보 설정(동창회 외 모임에도 쓰기)',
    done: '모임 정보 설정 설치 완료',
    probe: async () => !(await supabase.from('org_settings').select('org_name', { head: true })).error,
  },
  {
    file: '20261222000100_dues_share_links.sql',
    what: '링크로 내 납부 현황 보기',
    done: '납부 현황 링크 기능 설치 완료',
    // 엉터리 열쇠로 부르면 "링크가 올바르지 않음"만 돌아온다(아무것도 안 바뀜)
    probe: async () => !missingFn((await supabase.rpc('get_dues_by_link', { p_token: 'x' })).error),
  },
]

/** 관리자 대시보드: 아직 실행하지 않은 업데이트 SQL 안내 */
export function SetupCheck() {
  const [missing, setMissing] = useState<Update[]>([])
  useEffect(() => {
    let alive = true
    void Promise.all(UPDATES.map(async (u) => ((await u.probe().catch(() => true)) ? null : u)))
      .then((r) => { if (alive) setMissing(r.filter((u): u is Update => !!u)) })
    return () => { alive = false }
  }, [])

  if (missing.length === 0) return null
  return (
    <section className="card setup-check">
      <h3>🛠️ 데이터베이스 업데이트 필요 · {missing.length}개</h3>
      <p className="small">새 기능을 쓰려면 Supabase 에서 아래 파일을 <b>위에서부터 차례대로</b> 한 번씩 실행하세요. 다 하면 이 안내는 사라집니다.</p>
      <ol className="small">
        <li><a href={SQL_EDITOR} target="_blank" rel="noreferrer">Supabase SQL Editor 열기</a></li>
        {missing.map((u) => (
          <li key={u.file}>
            <a href={RAW + u.file} target="_blank" rel="noreferrer">{u.what} 파일 열기</a> → 나온 글을 <b>전부 복사</b> → SQL Editor 에 붙여넣기 → <b>Run</b>
            <br /><span className="muted">성공하면 맨 아래에 「{u.done}」이 보입니다.</span>
          </li>
        ))}
      </ol>
    </section>
  )
}
