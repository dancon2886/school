/** 이름 마스킹(화면용). DB 의 public.mask_name 과 같은 규칙: 홍길동 → 홍*동 */
export function maskName(name: string | null | undefined): string {
  if (!name) return ''
  const s = name.trim()
  const chars = Array.from(s)
  if (chars.length <= 1) return '*'
  if (chars.length === 2) return chars[0] + '*'
  return chars[0] + '*'.repeat(chars.length - 2) + chars[chars.length - 1]
}

export function formatWon(n: number | null | undefined): string {
  return `${(n ?? 0).toLocaleString('ko-KR')}원`
}

export function formatDate(iso: string | null | undefined): string {
  if (!iso) return '-'
  return new Date(iso).toLocaleDateString('ko-KR', { timeZone: 'Asia/Seoul', year: 'numeric', month: 'long', day: 'numeric' })
}

export function formatDateTime(iso: string | null | undefined): string {
  if (!iso) return '-'
  return new Date(iso).toLocaleString('ko-KR', {
    timeZone: 'Asia/Seoul', year: 'numeric', month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit',
  })
}

/** Supabase 오류를 한국어 안내문으로 */
export function errorMessage(err: unknown): string {
  const msg =
    typeof err === 'string' ? err
    : err && typeof err === 'object' && 'message' in err ? String((err as { message: unknown }).message)
    : '알 수 없는 오류가 발생했습니다.'

  const map: [RegExp, string][] = [
    [/Invalid login credentials/i, '이메일 또는 비밀번호가 올바르지 않습니다.'],
    [/Email not confirmed/i, '이메일 인증이 아직 완료되지 않았습니다. 메일함의 인증 링크를 눌러주세요.'],
    [/User already registered/i, '이미 가입된 이메일입니다. 로그인하거나 비밀번호 찾기를 이용하세요.'],
    [/Password should be at least/i, '비밀번호가 너무 짧습니다.'],
    [/rate limit/i, '요청이 너무 많습니다. 잠시 후 다시 시도하세요.'],
    [/Database error saving new user/i, '가입 처리 중 오류가 발생했습니다. 개인정보 동의 여부를 확인하고 다시 시도하세요.'],
    [/row-level security/i, '권한이 없습니다.'],
    [/permission denied/i, '권한이 없습니다.'],
    [/Failed to fetch|NetworkError/i, '서버에 연결할 수 없습니다. 인터넷 연결을 확인하세요.'],
  ]
  for (const [re, ko] of map) if (re.test(msg)) return ko
  return msg
}
