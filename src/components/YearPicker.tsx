export function YearPicker({ year, onChange }: { year: number; onChange: (y: number) => void }) {
  return (
    <div className="year-picker" role="group" aria-label="연도 선택">
      <button type="button" className="btn btn-ghost btn-sm" onClick={() => onChange(year - 1)} aria-label="이전 해">‹</button>
      <b>{year}년</b>
      <button type="button" className="btn btn-ghost btn-sm" onClick={() => onChange(year + 1)} aria-label="다음 해">›</button>
    </div>
  )
}
