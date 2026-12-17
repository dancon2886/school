import { useEffect, useState } from 'react'
import { supabase } from './supabase'
import type { DirectoryEntry } from './types'

let cache: Promise<Map<string, string>> | null = null

/**
 * 회원 id → 이름. get_member_directory() 를 한 번만 불러 재사용한다.
 * (일반회원은 members 테이블을 직접 볼 수 없으므로 명부 함수를 쓴다)
 */
export function useMemberNames(): Map<string, string> {
  const [names, setNames] = useState<Map<string, string>>(new Map())
  useEffect(() => {
    if (!cache) {
      cache = Promise.resolve(supabase.rpc('get_member_directory')).then(({ data }) => {
        const m = new Map<string, string>()
        for (const r of (data as DirectoryEntry[] | null) ?? []) m.set(r.id, r.name)
        return m
      })
      cache.catch(() => { cache = null })
    }
    let alive = true
    cache.then((m) => alive && setNames(m))
    return () => { alive = false }
  }, [])
  return names
}

export function nameOf(names: Map<string, string>, id: string | null | undefined): string {
  if (!id) return '-'
  return names.get(id) ?? '(탈퇴·비공개 회원)'
}
