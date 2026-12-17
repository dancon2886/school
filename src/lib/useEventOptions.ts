import { useEffect, useState } from 'react'
import { supabase } from './supabase'

export interface EventOption {
  id: string
  title: string
  starts_at: string
}

/** 거래를 행사에 연결할 때 고를 행사 목록(최근 2년 + 앞으로) */
export function useEventOptions(enabled: boolean): EventOption[] {
  const [list, setList] = useState<EventOption[]>([])
  useEffect(() => {
    if (!enabled) return
    const since = new Date(Date.now() - 730 * 86400_000).toISOString()
    void supabase.from('events').select('id, title, starts_at').is('deleted_at', null)
      .gte('starts_at', since).order('starts_at', { ascending: false }).limit(200)
      .then(({ data }) => setList((data as EventOption[]) ?? []))
  }, [enabled])
  return list
}

export function eventLabel(e: EventOption): string {
  const d = new Date(e.starts_at)
  return `${e.title} (${d.getFullYear()}.${d.getMonth() + 1}.${d.getDate()})`
}
