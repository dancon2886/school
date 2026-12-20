/** 생일 입력: 년(선택)·월·일 고르기 + 양력/음력. 음력은 30일까지, 양력은 달에 맞게. */
export interface Birthday {
  year: string
  month: string
  day: string
  lunar: boolean
}

export const EMPTY_BIRTHDAY: Birthday = { year: '', month: '', day: '', lunar: false }

export function maxDay(month: number, lunar: boolean): number {
  if (lunar) return 30
  if (month === 2) return 29
  return [4, 6, 9, 11].includes(month) ? 30 : 31
}

/** 비어 있으면 null, 반쯤 넣었으면 오류 문구, 괜찮으면 '' */
export function birthdayError(b: Birthday): string | null {
  if (!b.month && !b.day && !b.year) return null
  if (!b.month || !b.day) return '생일은 월과 일을 모두 골라주세요. (년은 비워도 됩니다)'
  if (Number(b.day) > maxDay(Number(b.month), b.lunar)) return `${b.lunar ? '음력' : '양력'} ${b.month}월에는 ${b.day}일이 없습니다.`
  return ''
}

/** DB 저장용 값 */
export function birthdayColumns(b: Birthday) {
  const has = !!b.month && !!b.day
  return {
    birth_year: has && b.year ? Number(b.year) : null,
    birth_month: has ? Number(b.month) : null,
    birth_day: has ? Number(b.day) : null,
    birth_lunar: has ? b.lunar : false,
  }
}

export function birthdayFromMember(m: { birth_year?: number | null; birth_month?: number | null; birth_day?: number | null; birth_lunar?: boolean | null }): Birthday {
  return {
    year: m.birth_year ? String(m.birth_year) : '',
    month: m.birth_month ? String(m.birth_month) : '',
    day: m.birth_day ? String(m.birth_day) : '',
    lunar: !!m.birth_lunar,
  }
}

/** 화면 표시: '1975년 3월 5일 (양력)' / '2월 30일 (음력)' / '' */
export function birthdayText(m: { birth_year?: number | null; birth_month?: number | null; birth_day?: number | null; birth_lunar?: boolean | null }): string {
  if (!m.birth_month || !m.birth_day) return ''
  return `${m.birth_year ? `${m.birth_year}년 ` : ''}${m.birth_month}월 ${m.birth_day}일 (${m.birth_lunar ? '음력' : '양력'})`
}

const THIS_YEAR = new Date().getFullYear()
const YEARS = Array.from({ length: THIS_YEAR - 1930 + 1 }, (_, i) => THIS_YEAR - i)

export function BirthdayInput({ value, onChange, label = '생일' }: { value: Birthday; onChange: (b: Birthday) => void; label?: string }) {
  const set = (patch: Partial<Birthday>) => {
    const next = { ...value, ...patch }
    // 달·음력을 바꿔 그 날이 없어지면 일을 비운다
    if (next.month && next.day && Number(next.day) > maxDay(Number(next.month), next.lunar)) next.day = ''
    onChange(next)
  }
  const days = maxDay(Number(value.month) || 1, value.lunar)
  return (
    <div className="field birthday-field">
      <span>{label}</span>
      <div className="birthday-row">
        <select aria-label="태어난 해" value={value.year} onChange={(e) => set({ year: e.target.value })}>
          <option value="">년</option>
          {YEARS.map((y) => <option key={y} value={y}>{y}년</option>)}
        </select>
        <select aria-label="태어난 달" value={value.month} onChange={(e) => set({ month: e.target.value })}>
          <option value="">월</option>
          {Array.from({ length: 12 }, (_, i) => i + 1).map((m) => <option key={m} value={m}>{m}월</option>)}
        </select>
        <select aria-label="태어난 날" value={value.day} onChange={(e) => set({ day: e.target.value })}>
          <option value="">일</option>
          {Array.from({ length: days }, (_, i) => i + 1).map((d) => <option key={d} value={d}>{d}일</option>)}
        </select>
      </div>
      <div className="birthday-cal-row">
        <div className="segmented birthday-cal" role="group" aria-label="양력 음력">
          <button type="button" className={!value.lunar ? 'active' : ''} onClick={() => set({ lunar: false })}>양력</button>
          <button type="button" className={value.lunar ? 'active' : ''} onClick={() => set({ lunar: true })}>음력</button>
        </div>
        <small className="muted">년은 비워도 됩니다</small>
      </div>
    </div>
  )
}
