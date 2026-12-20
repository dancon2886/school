/** 카톡 등으로 글 보내기: 휴대폰은 공유 창(카톡 고르기), 안 되면 복사 */
export async function shareOrCopy(text: string, title?: string): Promise<'shared' | 'copied' | 'failed'> {
  if (navigator.share) {
    try {
      await navigator.share(title ? { title, text } : { text })
      return 'shared'
    } catch (e) {
      // 사용자가 공유 창을 닫은 경우: 아무것도 안 함
      if (e instanceof DOMException && e.name === 'AbortError') return 'failed'
    }
  }
  return (await copyText(text)) ? 'copied' : 'failed'
}

export async function copyText(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text)
    return true
  } catch {
    return false
  }
}

/** 긴 글은 앞부분만 (카톡 미리보기용) */
export function clip(text: string, max = 500): string {
  const t = text.trim()
  return t.length <= max ? t : `${t.slice(0, max).trimEnd()}…`
}

let linkOrg: string | null = null
/** 지금 보는 모임(OrgProvider 가 정함). 카톡 링크에 붙여, 여러 모임에 든 사람도 그 모임 화면으로 열리게 */
export function setLinkOrg(id: string | null) {
  linkOrg = id
}

export function appUrl(path: string): string {
  if (!linkOrg) return `${window.location.origin}${path}`
  return `${window.location.origin}${path}${path.includes('?') ? '&' : '?'}org=${linkOrg}`
}
