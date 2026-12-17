import { useEffect, useState } from 'react'
import { supabase } from './supabase'
import type { DirectoryEntry } from './types'

let cache: Promise<Map<string, string>> | null = null

/**
 * 회원 id → 이름. 한 번만 불러 재사용한다.
 * (일반회원은 members 테이블을 직접 볼 수 없으므로 서버 함수를 쓴다)
 */
export function useMemberNames(): Map<string, string> {
  const [names, setNames] = useState<Map<string, string>>(new Map())
  useEffect(() => {
    if (!cache) {
      cache = (async () => {
        // get_member_names: 명부 공개 범위와 관계없이 이름만(공지 작성자·행사 응답자 표시용)
        let { data, error } = await supabase.rpc('get_member_names')
        if (error) ({ data } = await supabase.rpc('get_member_directory')) // DB 업데이트 전 호환
        const m = new Map<string, string>()
        for (const r of (data as Pick<DirectoryEntry, 'id' | 'name'>[] | null) ?? []) m.set(r.id, r.name)
        return m
      })()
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
