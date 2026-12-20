import { useEffect } from 'react'
import { useSearchParams } from 'react-router-dom'

/** 카톡 링크(?id=…)로 들어오면 그 카드로 내려가서 잠깐 강조한다 */
export function useScrollToId(prefix: string, ready: boolean): string | null {
  const [params] = useSearchParams()
  const id = params.get('id')
  useEffect(() => {
    if (!ready || !id) return
    const el = document.getElementById(prefix + id)
    if (!el) return
    el.scrollIntoView({ behavior: 'smooth', block: 'start' })
    el.classList.add('flash')
    const t = setTimeout(() => el.classList.remove('flash'), 2500)
    return () => clearTimeout(t)
  }, [prefix, ready, id])
  return id
}
