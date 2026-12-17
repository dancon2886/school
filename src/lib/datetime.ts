/** ISO 시각 → <input type="datetime-local"> 값(사용자 기기 시간대) */
export function toLocalInput(iso: string | null | undefined): string {
  if (!iso) return ''
  const d = new Date(iso)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`
}

/** <input type="datetime-local"> 값 → ISO 시각(빈 값이면 null) */
export function fromLocalInput(value: string): string | null {
  if (!value) return null
  return new Date(value).toISOString()
}

const WEEKDAY = ['일', '월', '화', '수', '목', '금', '토']

/** 2026. 12. 20.(일) 오후 6:00 */
export function formatEventTime(iso: string | null | undefined): string {
  if (!iso) return '-'
  const d = new Date(iso)
  const date = d.toLocaleDateString('ko-KR', { year: 'numeric', month: 'numeric', day: 'numeric' })
  const time = d.toLocaleTimeString('ko-KR', { hour: 'numeric', minute: '2-digit' })
  return `${date}(${WEEKDAY[d.getDay()]}) ${time}`
}
