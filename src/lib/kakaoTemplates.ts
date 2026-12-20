import { formatDate, formatWon } from './format'
import { formatEventTime } from './datetime'
import { appUrl, clip } from './share'

/** 카톡 단톡방에 올릴 알림 문구들. 링크를 누르면 앱의 그 화면이 열린다(로그인 후) */

export function noticeText(org: string, n: { id: string; title: string; body: string; is_pinned?: boolean }): string {
  return [
    `📢 [${org}] ${n.is_pinned ? '중요 ' : ''}공지`,
    '',
    `■ ${n.title.trim()}`,
    '',
    clip(n.body, 600),
    '',
    `👉 앱에서 보기: ${appUrl(`/notices?id=${n.id}`)}`,
  ].join('\n')
}

export function eventText(org: string, e: {
  id: string; title: string; starts_at: string; ends_at?: string | null; location?: string | null
  fee?: number | null; capacity?: number | null; rsvp_deadline?: string | null; description?: string | null
}, headcount?: number): string {
  return [
    `📅 [${org}] 모임 안내`,
    '',
    `■ ${e.title.trim()}`,
    `• 일시: ${formatEventTime(e.starts_at)}${e.ends_at ? ` ~ ${formatEventTime(e.ends_at)}` : ''}`,
    e.location ? `• 장소: ${e.location}` : null,
    `• 참가비: ${e.fee ? formatWon(e.fee) : '없음'}`,
    e.capacity ? `• 정원: ${e.capacity}명${headcount != null ? ` (지금 ${headcount}명 신청)` : ''}` : headcount ? `• 지금 ${headcount}명 신청` : null,
    e.rsvp_deadline ? `• 신청 마감: ${formatEventTime(e.rsvp_deadline)}` : null,
    ...(e.description ? ['', clip(e.description, 400)] : []),
    '',
    `✋ 참석 여부를 앱에서 눌러 주세요: ${appUrl(`/events?id=${e.id}`)}`,
  ].filter((l) => l !== null).join('\n')
}

export function pollText(org: string, p: { id: string; title: string; description?: string | null; ends_at?: string | null; is_anonymous?: boolean }): string {
  return [
    `🗳️ [${org}] 투표 부탁드립니다`,
    '',
    `■ ${p.title.trim()}`,
    ...(p.description ? [clip(p.description, 300)] : []),
    p.ends_at ? `• 마감: ${formatEventTime(p.ends_at)}` : null,
    p.is_anonymous ? '• 익명 투표입니다 (누가 골랐는지 아무도 모릅니다)' : null,
    '',
    `👉 투표하기: ${appUrl(`/polls?id=${p.id}`)}`,
  ].filter((l) => l !== null).join('\n')
}

type CondKind = 'wedding' | 'funeral' | 'birth' | 'hospital' | 'other'
const COND_HEAD: Record<CondKind, string> = { wedding: '💍 경사 알림', funeral: '🕯️ 부고', birth: '👶 경사 알림', hospital: '🏥 병문안 알림', other: '📌 경조사 알림' }
const COND_TAIL: Record<CondKind, string> = {
  wedding: '축하의 마음을 함께 전해 주세요.',
  funeral: '삼가 고인의 명복을 빕니다.',
  birth: '축하의 마음을 함께 전해 주세요.',
  hospital: '빠른 쾌유를 빕니다.',
  other: '',
}

export function condolenceText(org: string, c: {
  id: string; kind: CondKind; title: string; description?: string | null; occurred_on?: string | null; location?: string | null
}): string {
  return [
    `${COND_HEAD[c.kind]} [${org}]`,
    '',
    `■ ${c.title.trim()}`,
    c.occurred_on ? `• 날짜: ${formatDate(c.occurred_on)}` : null,
    c.location ? `• 장소: ${c.location}` : null,
    ...(c.description ? ['', clip(c.description, 500)] : []),
    ...(COND_TAIL[c.kind] ? ['', COND_TAIL[c.kind]] : []),
    '',
    `👉 자세히: ${appUrl(`/condolences?id=${c.id}`)}`,
  ].filter((l) => l !== null).join('\n')
}
