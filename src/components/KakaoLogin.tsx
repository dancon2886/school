import { useEffect, useState } from 'react'
import { supabase, SUPABASE_KEY, SUPABASE_URL } from '../lib/supabase'
import { errorMessage } from '../lib/format'

/**
 * Supabase 에서 카카오 로그인을 켰는지 확인한다(공개 설정 주소, 키 필요 없음).
 * 꺼져 있으면 버튼을 숨겨 "provider is not enabled" 오류 화면을 보지 않게 한다.
 */
let cached: Promise<boolean> | null = null
function kakaoEnabled(): Promise<boolean> {
  cached ??= fetch(`${SUPABASE_URL}/auth/v1/settings`, { headers: { apikey: SUPABASE_KEY ?? '' } })
    .then((r) => (r.ok ? r.json() : null))
    .then((s: { external?: Record<string, boolean> } | null) => !!s?.external?.kakao)
    .catch(() => false)
  return cached
}

export function useKakaoEnabled(): boolean | null {
  const [on, setOn] = useState<boolean | null>(null)
  useEffect(() => {
    let alive = true
    void kakaoEnabled().then((v) => { if (alive) setOn(v) })
    return () => { alive = false }
  }, [])
  return on
}

/** 카카오 로그인 버튼(카카오 디자인 가이드: 노란 바탕 #FEE500, 검은 말풍선) */
export function KakaoButton({ label = '카카오로 시작하기', onError }: { label?: string; onError: (msg: string) => void }) {
  const enabled = useKakaoEnabled()
  const [busy, setBusy] = useState(false)
  if (!enabled) return null

  async function go() {
    setBusy(true)
    const { error } = await supabase.auth.signInWithOAuth({
      provider: 'kakao',
      // 실패하면 로그인 화면에서 이유를 보여 주고, 성공하면 로그인 화면이 처음 화면으로 넘긴다
      options: { redirectTo: `${window.location.origin}/login` },
    })
    if (error) {
      setBusy(false)
      onError(errorMessage(error))
    }
  }

  return (
    <>
      <button type="button" className="btn btn-block btn-kakao" onClick={go} disabled={busy}>
        <svg width="20" height="20" viewBox="0 0 24 24" aria-hidden focusable="false">
          <path fill="#000" d="M12 3C6.48 3 2 6.5 2 10.82c0 2.8 1.87 5.25 4.68 6.64l-.95 3.5c-.08.3.26.55.52.37l4.17-2.77c.52.06 1.05.1 1.58.1 5.52 0 10-3.5 10-7.84S17.52 3 12 3z" />
        </svg>
        {busy ? '카카오로 이동 중…' : label}
      </button>
      <div className="auth-divider"><span>또는 이메일로</span></div>
    </>
  )
}

/** 카카오에서 돌아올 때 주소에 붙은 오류(취소 등)를 읽는다 */
export function oauthErrorFromUrl(): string | null {
  const params = new URLSearchParams(window.location.search)
  const hash = new URLSearchParams(window.location.hash.replace(/^#/, ''))
  const code = params.get('error') ?? hash.get('error')
  const desc = params.get('error_description') ?? hash.get('error_description')
  if (!code && !desc) return null
  if (code === 'access_denied') return '카카오 로그인을 취소했습니다.'
  if (desc && /email/i.test(desc)) return '카카오 계정 이메일을 받지 못했습니다. 운영진에게 문의하세요. (카카오 동의 항목 설정 필요)'
  return `카카오 로그인에 실패했습니다. ${desc ?? code}`
}
