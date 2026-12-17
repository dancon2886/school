import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react'
import type { Session } from '@supabase/supabase-js'
import { supabase } from './supabase'
import type { AppRole, Member } from './types'

interface AuthContextValue {
  /** 처음 세션·회원 정보를 불러오는 중 */
  loading: boolean
  session: Session | null
  /** 로그인한 사람의 members 행(승인 전이어도 본인 행은 보임) */
  member: Member | null
  /** 승인된 회원의 역할. 승인 전/반려/탈퇴면 null */
  role: AppRole | null
  /** 비밀번호 재설정 메일 링크로 들어온 상태 */
  passwordRecovery: boolean
  refresh: () => Promise<void>
  signOut: () => Promise<void>
  clearPasswordRecovery: () => void
}

const AuthContext = createContext<AuthContextValue | null>(null)

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null)
  const [member, setMember] = useState<Member | null>(null)
  const [role, setRole] = useState<AppRole | null>(null)
  const [loading, setLoading] = useState(true)
  const [passwordRecovery, setPasswordRecovery] = useState(false)

  const loadProfile = useCallback(async (s: Session | null) => {
    if (!s) {
      setMember(null)
      setRole(null)
      return
    }
    const [{ data: m }, { data: r }] = await Promise.all([
      supabase.from('members').select('*').eq('user_id', s.user.id).maybeSingle(),
      supabase.rpc('current_app_role'),
    ])
    setMember((m as Member | null) ?? null)
    setRole((r as AppRole | null) ?? null)
  }, [])

  useEffect(() => {
    let active = true
    supabase.auth.getSession().then(async ({ data }) => {
      if (!active) return
      setSession(data.session)
      await loadProfile(data.session)
      if (active) setLoading(false)
    })

    const { data: sub } = supabase.auth.onAuthStateChange((event, s) => {
      if (event === 'PASSWORD_RECOVERY') setPasswordRecovery(true)
      setSession(s)
      // onAuthStateChange 콜백 안에서 바로 Supabase 를 호출하면 교착될 수 있어 한 박자 늦춘다
      setTimeout(() => {
        void loadProfile(s)
      }, 0)
    })
    return () => {
      active = false
      sub.subscription.unsubscribe()
    }
  }, [loadProfile])

  const value = useMemo<AuthContextValue>(
    () => ({
      loading,
      session,
      member,
      role,
      passwordRecovery,
      refresh: () => loadProfile(session),
      signOut: async () => {
        await supabase.auth.signOut()
        setMember(null)
        setRole(null)
      },
      clearPasswordRecovery: () => setPasswordRecovery(false),
    }),
    [loading, session, member, role, passwordRecovery, loadProfile],
  )

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>
}

export function useAuth(): AuthContextValue {
  const ctx = useContext(AuthContext)
  if (!ctx) throw new Error('useAuth 는 AuthProvider 안에서만 사용할 수 있습니다.')
  return ctx
}
