/** 엑셀에서 바로 열리는 CSV(UTF-8 BOM) 내려받기 */
export function downloadCsv(fileName: string, header: string[], rows: (string | number | null | undefined)[][]) {
  const esc = (v: string | number | null | undefined) => {
    let s = v === null || v === undefined ? '' : String(v)
    // 엑셀 수식으로 해석되는 값(=, +, -, @ 로 시작) 무력화. 숫자는 그대로 둔다
    if (typeof v === 'string' && /^[=+\-@\t\r]/.test(s)) s = "'" + s
    return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s
  }
  const text = [header, ...rows].map((r) => r.map(esc).join(',')).join('\r\n')
  const blob = new Blob(['\uFEFF' + text], { type: 'text/csv;charset=utf-8' })
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  a.download = fileName
  document.body.appendChild(a)
  a.click()
  // 바로 지우면 일부 브라우저가 파일 이름을 잃는다
  setTimeout(() => {
    a.remove()
    URL.revokeObjectURL(url)
  }, 1500)
}
