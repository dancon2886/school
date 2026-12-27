import { isLocalRun } from '../lib/supabase'

export function ConfigMissingPage() {
  return (
    <div className="auth-screen">
      <div className="card auth-card">
        <h1>설정이 필요합니다</h1>
        {isLocalRun ? (
          <p>시험으로 켠 화면은 진짜 회원 자료에 연결하지 않습니다. <code>.env.development.local</code> 파일에 <b>시험용</b> Supabase 프로젝트의 아래 두 값을 넣고 <code>npm run dev</code> 로 다시 켜세요.</p>
        ) : (
          <p>Supabase 연결 정보가 없습니다. 아래 두 값을 환경변수로 넣은 뒤 다시 배포하세요.</p>
        )}
        <ul className="plain-list">
          <li><code>VITE_SUPABASE_URL</code></li>
          <li><code>VITE_SUPABASE_ANON_KEY</code></li>
        </ul>
        <p className="muted">자세한 방법은 README.md 의 “{isLocalRun ? '로컬 실행' : '사이트 올리기'}” 항목을 참고하세요.</p>
      </div>
    </div>
  )
}
