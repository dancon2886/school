import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// 기본값: 이 동창회의 Supabase 프로젝트.
// publishable 키는 브라우저에 공개되어도 안전한 키입니다(실제 보안은 DB 의 RLS 가 담당).
// 다른 프로젝트에 연결하려면 배포 서비스(Cloudflare Pages 등)의 환경변수 VITE_SUPABASE_URL / VITE_SUPABASE_ANON_KEY 로 덮어쓰세요.
// ⚠️ 여기에 sb_secret_ / service_role 키를 넣으면 절대 안 됩니다.
const DEFAULT_URL = 'https://uxnsufeopzlowprvzbtq.supabase.co'
const DEFAULT_PUBLISHABLE_KEY = 'sb_publishable_Q5HxZyT5qAuTV6GZSYtSdQ_YXJWMEgW'

const url = import.meta.env.VITE_SUPABASE_URL?.trim() || DEFAULT_URL
const anonKey = import.meta.env.VITE_SUPABASE_ANON_KEY?.trim() || DEFAULT_PUBLISHABLE_KEY

/** 환경변수가 비어 있으면 앱 대신 설정 안내 화면을 보여준다. */
/** 로그인 방법 설정 확인 등 Supabase 주소를 직접 써야 할 때 */
export const SUPABASE_URL = url
export const SUPABASE_KEY = anonKey

export const isSupabaseConfigured = Boolean(url && anonKey)

export const supabase: SupabaseClient = isSupabaseConfigured
  ? createClient(url!, anonKey!, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
    })
  : (null as unknown as SupabaseClient)

export const APP_NAME = import.meta.env.VITE_APP_NAME?.trim() || '동창회'
