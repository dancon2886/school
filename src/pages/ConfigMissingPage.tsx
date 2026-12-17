export function ConfigMissingPage() {
  return (
    <div className="auth-screen">
      <div className="card auth-card">
        <h1>설정이 필요합니다</h1>
        <p>Supabase 연결 정보가 없습니다. 아래 두 값을 환경변수로 넣은 뒤 다시 배포(또는 개발 서버 재시작)하세요.</p>
        <ul className="plain-list">
          <li><code>VITE_SUPABASE_URL</code></li>
          <li><code>VITE_SUPABASE_ANON_KEY</code></li>
        </ul>
        <p className="muted">자세한 방법은 README.md 의 “Vercel 배포” 항목을 참고하세요.</p>
      </div>
    </div>
  )
}
