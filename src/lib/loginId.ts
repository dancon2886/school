/**
 * 아이디 로그인
 *
 * Supabase 로그인은 이메일 주소를 요구하므로, 아이디를
 * '<아이디>@members.invalid' 꼴의 로그인용 주소로 바꿔 넘긴다.
 * (.invalid 는 실제로 존재할 수 없는 주소라 메일이 가지 않는다.
 *  서버의 is_id_login_email() 과 같은 규칙이어야 한다.)
 */
export const ID_DOMAIN = 'members.invalid'

/** 입력값 정리: 앞뒤 공백 제거, 소문자로. 전화번호처럼 숫자·하이픈만 있으면 하이픈을 뺀다. */
export function normalizeLoginId(raw: string): string {
  const v = raw.trim().toLowerCase()
  if (/^[0-9\s-]+$/.test(v)) return v.replace(/[^0-9]/g, '')
  return v
}

/** 아이디 규칙 검사. 문제가 없으면 null */
export function loginIdError(id: string): string | null {
  if (!id) return '아이디를 입력하세요.'
  if (/[ㄱ-ㅎㅏ-ㅣ가-힣]/.test(id)) return '아이디는 한글을 쓸 수 없습니다. 영문·숫자로 정하거나 휴대전화 번호를 쓰세요.'
  if (id.includes('@')) return '아이디에는 @ 를 쓸 수 없습니다. 이메일로 가입하려면 위에서 「이메일로 가입」을 고르세요.'
  if (id.length < 4 || id.length > 20) return '아이디는 4~20자로 정하세요.'
  if (!/^[a-z0-9][a-z0-9._-]*$/.test(id)) return '아이디는 영문 소문자·숫자와 . _ - 만 쓸 수 있습니다.'
  return null
}

export function idToEmail(id: string): string {
  return `${id}@${ID_DOMAIN}`
}

/** 로그인 칸에 넣은 값 → 로그인용 주소. @ 가 있으면 이메일, 없으면 아이디로 본다. */
export function loginToEmail(input: string): string {
  const v = input.trim()
  return v.includes('@') ? v : idToEmail(normalizeLoginId(v))
}

export function isIdEmail(email: string | null | undefined): boolean {
  return !!email && email.toLowerCase().endsWith(`@${ID_DOMAIN}`)
}

/** 화면 표시용: 아이디 계정이면 '아이디 hong123', 아니면 이메일 그대로 */
export function accountText(email: string | null | undefined): string {
  if (!email) return ''
  return isIdEmail(email) ? `아이디 ${email.slice(0, email.lastIndexOf('@'))}` : email
}
