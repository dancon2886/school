import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// 기본값: 이 동창회의 Supabase 프로젝트.
// publishable 키는 브라우저에 공개되어도 안전한 키입니다(실제 보안은 DB 의 RLS 가 담당).
// 다른 프로젝트에 연결하려면 배포 서비스(Cloudflare Pages 등)의 환경변수 VITE_SUPABASE_URL / VITE_SUPABASE_ANON_KEY 로 덮어쓰세요.
// ⚠️ 여기에 sb_secret_ / service_role 키를 넣으면 절대 안 됩니다.
const DEFAULT_URL = 'https://uxnsufeopzlowprvzbtq.supabase.co'
const DEFAULT_PUBLISHABLE_KEY = 'sb_publishable_Q5HxZyT5qAuTV6GZSYtSdQ_YXJWMEgW'

/** http(s) 주소의 호스트 이름(소문자, 끝의 점 뺌). 주소로 읽을 수 없으면 null */
function hostOf(address: string): string | null {
  try {
    const u = new URL(address)
    return /^https?:$/.test(u.protocol) ? u.hostname.replace(/\.+$/, '') : null
  } catch {
    return null
  }
}

/**
 * 개발자 PC 에서 시험으로 켠 화면인지(npm run dev, npm run preview).
 * 공유기 안의 다른 기기에서 숫자 주소(192.168.x.x 등)로 열어도 시험 화면이다. 실제 사이트는 언제나 도메인 이름으로 열린다.
 */
const pageHost = location.hostname.replace(/\.+$/, '')
export const isLocalRun =
  import.meta.env.DEV ||
  !pageHost.includes('.') || // localhost, 컴퓨터 이름, [::1] 같은 IPv6
  /^\d+(\.\d+){3}$/.test(pageHost) || // IPv4
  /\.(localhost|local)$/.test(pageHost)

// 시험하다가 진짜 회원 자료를 바꾸지 않도록, 시험으로 켠 화면은 위의 운영 프로젝트에 절대 연결하지 않는다.
// 시험용 Supabase 프로젝트의 값을 .env.development.local 에 넣어야 앱이 열린다.
const wantedUrl = import.meta.env.VITE_SUPABASE_URL?.trim() || DEFAULT_URL
const wantedHost = hostOf(wantedUrl)
const PROD_REF = hostOf(DEFAULT_URL)!.split('.')[0]
const url = isLocalRun && (!wantedHost || wantedHost.split('.').includes(PROD_REF)) ? '' : wantedUrl
const anonKey = import.meta.env.VITE_SUPABASE_ANON_KEY?.trim() || (isLocalRun ? '' : DEFAULT_PUBLISHABLE_KEY)

/** 로그인 방법 설정 확인 등 Supabase 주소를 직접 써야 할 때 */
export const SUPABASE_URL = url
export const SUPABASE_KEY = anonKey

/** 연결값이 없으면(시험 화면에서 운영 연결을 막은 때 포함) 앱 대신 설정 안내 화면을 보여준다. */
export const isSupabaseConfigured = Boolean(url && anonKey)

export const supabase: SupabaseClient = isSupabaseConfigured
  ? createClient(url!, anonKey!, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
    })
  : (null as unknown as SupabaseClient)

export const APP_NAME = import.meta.env.VITE_APP_NAME?.trim() || '동창회'
