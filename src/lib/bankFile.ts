/**
 * 은행 거래내역 파일 읽기 (모두 휴대폰·브라우저 안에서 처리, 파일과 비밀번호는 서버로 보내지 않음)
 *
 * - 비밀번호가 걸린 엑셀(.xlsx, 카카오뱅크 등): Office 표준 암호(Agile)를 풀어서 읽는다
 * - 엑셀(.xlsx), CSV(UTF-8 / EUC-KR), HTML 표로 된 .xls 를 읽는다
 * - 머리글(거래일시·금액·잔액 등)을 찾아 열을 자동으로 맞추고, 화면에서 바꿀 수 있게 한다
 */
import CFB from 'cfb'
import { unzipSync, strFromU8 } from 'fflate'
import { cbc } from '@noble/ciphers/aes.js'
import { sha1 } from '@noble/hashes/legacy.js'
import { sha256, sha384, sha512 } from '@noble/hashes/sha2.js'

export type Table = string[][]

export class PasswordRequiredError extends Error {
  constructor() {
    super('비밀번호가 걸린 파일입니다. 파일 비밀번호를 입력하세요.')
  }
}
export class WrongPasswordError extends Error {
  constructor() {
    super('비밀번호가 맞지 않습니다. (카카오뱅크는 보통 생년월일 6자리입니다)')
  }
}

// ---------------------------------------------------------------------
// 파일 → 표
// ---------------------------------------------------------------------
export async function readBankFile(file: File, password?: string): Promise<Table> {
  const buf = new Uint8Array(await file.arrayBuffer())
  if (isCfb(buf)) {
    // 비밀번호가 걸린 Office 파일(또는 옛날 .xls)
    const cfb = CFB.read(buf, { type: 'array' })
    const info = CFB.find(cfb, 'EncryptionInfo')
    const pkg = CFB.find(cfb, 'EncryptedPackage')
    if (!info || !pkg) {
      throw new Error('옛날 엑셀(.xls) 형식은 읽을 수 없습니다. 엑셀에서 .xlsx 또는 CSV로 다시 저장해 주세요.')
    }
    if (!password) throw new PasswordRequiredError()
    const plain = decryptAgile(toU8(info.content), toU8(pkg.content), password)
    return readXlsx(plain)
  }
  if (buf[0] === 0x50 && buf[1] === 0x4b) return readXlsx(buf) // PK.. = zip = xlsx
  const text = decodeText(buf)
  if (/<table/i.test(text)) return readHtmlTable(text)
  return readCsv(text)
}

function isCfb(b: Uint8Array) {
  return b.length > 8 && b[0] === 0xd0 && b[1] === 0xcf && b[2] === 0x11 && b[3] === 0xe0
}

function toU8(c: unknown): Uint8Array {
  if (c instanceof Uint8Array) return c
  return Uint8Array.from(c as number[])
}

function decodeText(buf: Uint8Array): string {
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(buf).replace(/^\uFEFF/, '')
  } catch {
    return new TextDecoder('euc-kr').decode(buf)
  }
}

// ---------------------------------------------------------------------
// Office Agile 암호 풀기 (MS-OFFCRYPTO 2.3.4.10 ~ 2.3.4.15)
// ---------------------------------------------------------------------
type HashFn = (m: Uint8Array) => Uint8Array

const HASHES: Record<string, HashFn> = {
  SHA1: sha1, 'SHA-1': sha1, SHA256: sha256, 'SHA-256': sha256,
  SHA384: sha384, 'SHA-384': sha384, SHA512: sha512, 'SHA-512': sha512,
}

const BLOCK_VERIFIER_INPUT = new Uint8Array([0xfe, 0xa7, 0xd2, 0x76, 0x3b, 0x4b, 0x9e, 0x79])
const BLOCK_VERIFIER_VALUE = new Uint8Array([0xd7, 0xaa, 0x0f, 0x6d, 0x30, 0x61, 0x34, 0x4e])
const BLOCK_KEY_VALUE = new Uint8Array([0x14, 0x6e, 0x0b, 0xe7, 0xab, 0xac, 0xd0, 0xd6])

function concat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0))
  let o = 0
  for (const p of parts) { out.set(p, o); o += p.length }
  return out
}
function le32(n: number): Uint8Array {
  return new Uint8Array([n & 0xff, (n >>> 8) & 0xff, (n >>> 16) & 0xff, (n >>> 24) & 0xff])
}
function b64(s: string): Uint8Array {
  return Uint8Array.from(atob(s), (c) => c.charCodeAt(0))
}
/** 길이 맞추기: 길면 자르고 짧으면 0x36 으로 채움 */
function fit(b: Uint8Array, len: number, pad = 0x36): Uint8Array {
  if (b.length >= len) return b.slice(0, len)
  const out = new Uint8Array(len).fill(pad)
  out.set(b)
  return out
}
function aesDecrypt(key: Uint8Array, iv: Uint8Array, data: Uint8Array): Uint8Array {
  return cbc(key, iv, { disablePadding: true }).decrypt(data)
}
function equal(a: Uint8Array, b: Uint8Array) {
  return a.length === b.length && a.every((v, i) => v === b[i])
}

export function decryptAgile(infoStream: Uint8Array, pkgStream: Uint8Array, password: string): Uint8Array {
  const major = infoStream[0] | (infoStream[1] << 8)
  const minor = infoStream[2] | (infoStream[3] << 8)
  if (!(major === 4 && minor === 4)) {
    throw new Error('지원하지 않는 암호 방식입니다. 엑셀에서 비밀번호를 해제한 뒤 다시 저장해 올려 주세요.')
  }
  const xml = new TextDecoder('utf-8').decode(infoStream.slice(8))
  const doc = new DOMParser().parseFromString(xml, 'application/xml')
  const keyData = doc.getElementsByTagName('keyData')[0]
  const enc = doc.getElementsByTagNameNS('http://schemas.microsoft.com/office/2006/keyEncryptor/password', 'encryptedKey')[0]
  if (!keyData || !enc) throw new Error('암호 정보를 읽을 수 없습니다.')
  const attr = (el: Element, n: string) => el.getAttribute(n) ?? ''

  const H = HASHES[attr(enc, 'hashAlgorithm')]
  const HD = HASHES[attr(keyData, 'hashAlgorithm')]
  if (!H || !HD || attr(enc, 'cipherAlgorithm') !== 'AES' || attr(keyData, 'cipherAlgorithm') !== 'AES') {
    throw new Error('지원하지 않는 암호 방식입니다.')
  }
  const spin = Number(attr(enc, 'spinCount'))
  const pwSalt = b64(attr(enc, 'saltValue'))
  const pwKeyLen = Number(attr(enc, 'keyBits')) / 8
  const pwBlock = Number(attr(enc, 'blockSize'))

  // 비밀번호 해시 반복
  const pw = new Uint8Array(password.length * 2)
  for (let i = 0; i < password.length; i++) {
    const c = password.charCodeAt(i)
    pw[i * 2] = c & 0xff
    pw[i * 2 + 1] = c >> 8
  }
  let h = H(concat(pwSalt, pw))
  const buf = new Uint8Array(4 + h.length)
  for (let i = 0; i < spin; i++) {
    buf.set(le32(i), 0)
    buf.set(h, 4)
    h = H(buf)
  }
  const derive = (block: Uint8Array) => fit(H(concat(h, block)), pwKeyLen)
  const iv = fit(pwSalt, pwBlock)

  // 비밀번호 확인
  const verInput = aesDecrypt(derive(BLOCK_VERIFIER_INPUT), iv, b64(attr(enc, 'encryptedVerifierHashInput')))
  const verValue = aesDecrypt(derive(BLOCK_VERIFIER_VALUE), iv, b64(attr(enc, 'encryptedVerifierHashValue')))
  const hashSize = Number(attr(enc, 'hashSize'))
  const calc = H(verInput.slice(0, Number(attr(enc, 'saltSize')) || 16))
  if (!equal(calc.slice(0, hashSize), verValue.slice(0, hashSize))) throw new WrongPasswordError()

  // 실제 파일 열쇠
  const secret = aesDecrypt(derive(BLOCK_KEY_VALUE), iv, b64(attr(enc, 'encryptedKeyValue')))
    .slice(0, Number(attr(keyData, 'keyBits')) / 8)

  // 본문: 앞 8바이트 = 원래 크기, 이후 4096바이트 단위로 암호화
  const dv = new DataView(pkgStream.buffer, pkgStream.byteOffset, pkgStream.byteLength)
  const size = dv.getUint32(0, true) + dv.getUint32(4, true) * 2 ** 32
  const body = pkgStream.subarray(8)
  const dataSalt = b64(attr(keyData, 'saltValue'))
  const dataBlock = Number(attr(keyData, 'blockSize'))
  const out = new Uint8Array(Math.ceil(body.length / 16) * 16)
  const SEG = 4096
  for (let i = 0, off = 0; off < body.length; i++, off += SEG) {
    let chunk = body.subarray(off, Math.min(off + SEG, body.length))
    if (chunk.length % 16) chunk = fit(chunk, Math.ceil(chunk.length / 16) * 16, 0)
    const segIv = fit(HD(concat(dataSalt, le32(i))), dataBlock)
    out.set(aesDecrypt(secret, segIv, chunk), off)
  }
  return out.slice(0, size)
}

// ---------------------------------------------------------------------
// xlsx (첫 번째 시트)
// ---------------------------------------------------------------------
export function readXlsx(data: Uint8Array): Table {
  let files: Record<string, Uint8Array>
  try {
    files = unzipSync(data)
  } catch {
    throw new Error('엑셀 파일을 열 수 없습니다. 파일이 손상되었거나 비밀번호가 틀렸을 수 있습니다.')
  }
  const xml = (path: string) => (files[path] ? new DOMParser().parseFromString(strFromU8(files[path]), 'application/xml') : null)
  const byTag = (d: Document | Element, tag: string) => Array.from(d.getElementsByTagNameNS('*', tag))

  // 공유 문자열
  const shared: string[] = []
  const sst = xml('xl/sharedStrings.xml')
  if (sst) for (const si of byTag(sst, 'si')) shared.push(byTag(si, 't').map((t) => t.textContent ?? '').join(''))

  // 날짜 서식 스타일(숫자로 저장된 날짜를 알아보기 위함)
  const dateStyles = new Set<number>()
  const styles = xml('xl/styles.xml')
  if (styles) {
    const custom = new Map<number, string>()
    for (const f of byTag(styles, 'numFmt')) custom.set(Number(f.getAttribute('numFmtId')), f.getAttribute('formatCode') ?? '')
    const cellXfs = byTag(styles, 'cellXfs')[0]
    if (cellXfs) {
      byTag(cellXfs, 'xf').forEach((xf, i) => {
        const id = Number(xf.getAttribute('numFmtId') ?? 0)
        const code = custom.get(id) ?? ''
        if ((id >= 14 && id <= 22) || (id >= 45 && id <= 47) || /[ymdhs]/i.test(code.replace(/"[^"]*"|\[[^\]]*\]/g, ''))) dateStyles.add(i)
      })
    }
  }

  // 첫 시트 경로
  let sheetPath = 'xl/worksheets/sheet1.xml'
  const wb = xml('xl/workbook.xml')
  const rels = xml('xl/_rels/workbook.xml.rels')
  const first = wb ? byTag(wb, 'sheet')[0] : null
  if (first && rels) {
    const rid = first.getAttribute('r:id') ?? first.getAttributeNS('http://schemas.openxmlformats.org/officeDocument/2006/relationships', 'id')
    const rel = byTag(rels, 'Relationship').find((r) => r.getAttribute('Id') === rid)
    const target = rel?.getAttribute('Target')
    if (target) sheetPath = target.startsWith('/') ? target.slice(1) : `xl/${target.replace(/^\.\//, '')}`
  }
  const sheet = xml(sheetPath) ?? xml(Object.keys(files).find((k) => k.startsWith('xl/worksheets/sheet')) ?? '')
  if (!sheet) throw new Error('엑셀 시트를 찾을 수 없습니다.')

  const table: Table = []
  for (const row of byTag(sheet, 'row')) {
    const r = Number(row.getAttribute('r') ?? table.length + 1) - 1
    const cells: string[] = []
    let col = 0
    for (const c of byTag(row, 'c')) {
      const ref = c.getAttribute('r')
      if (ref) col = colIndex(ref.replace(/\d+/g, ''))
      const t = c.getAttribute('t')
      const v = byTag(c, 'v')[0]?.textContent ?? ''
      let val: string
      if (t === 's') val = shared[Number(v)] ?? ''
      else if (t === 'inlineStr') val = byTag(c, 't').map((x) => x.textContent ?? '').join('')
      else if (t === 'b') val = v === '1' ? 'TRUE' : 'FALSE'
      else if (!t || t === 'n') {
        const s = Number(c.getAttribute('s') ?? -1)
        val = v !== '' && dateStyles.has(s) ? excelSerialToText(Number(v)) : v
      } else val = v
      cells[col] = val
      col++
    }
    table[r] = Array.from(cells, (x) => (x ?? '').trim())
  }
  return Array.from(table, (r) => r ?? []).filter((r) => r.some((x) => x !== ''))
}

function colIndex(letters: string): number {
  let n = 0
  for (const ch of letters.toUpperCase()) n = n * 26 + (ch.charCodeAt(0) - 64)
  return n - 1
}

/** 엑셀 날짜 숫자(1900 기준) → 'YYYY-MM-DD HH:MM:SS' */
function excelSerialToText(serial: number): string {
  const ms = Math.round((serial - 25569) * 86400 * 1000)
  const d = new Date(ms)
  const p = (n: number) => String(n).padStart(2, '0')
  return `${d.getUTCFullYear()}-${p(d.getUTCMonth() + 1)}-${p(d.getUTCDate())} ${p(d.getUTCHours())}:${p(d.getUTCMinutes())}:${p(d.getUTCSeconds())}`
}

// ---------------------------------------------------------------------
// CSV / HTML 표
// ---------------------------------------------------------------------
export function readCsv(text: string): Table {
  const firstLine = text.split(/\r?\n/, 1)[0] ?? ''
  const sep = (firstLine.match(/\t/g)?.length ?? 0) > (firstLine.match(/,/g)?.length ?? 0) ? '\t' : ','
  const rows: Table = []
  let row: string[] = []
  let cell = ''
  let quoted = false
  for (let i = 0; i < text.length; i++) {
    const ch = text[i]
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') { cell += '"'; i++ }
      else if (ch === '"') quoted = false
      else cell += ch
    } else if (ch === '"') quoted = true
    else if (ch === sep) { row.push(cell.trim()); cell = '' }
    else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i++
      row.push(cell.trim()); rows.push(row); row = []; cell = ''
    } else cell += ch
  }
  if (cell !== '' || row.length) { row.push(cell.trim()); rows.push(row) }
  return rows.filter((r) => r.some((x) => x !== ''))
}

function readHtmlTable(html: string): Table {
  const doc = new DOMParser().parseFromString(html, 'text/html')
  return Array.from(doc.querySelectorAll('tr'))
    .map((tr) => Array.from(tr.querySelectorAll('td,th'), (td) => (td.textContent ?? '').replace(/\s+/g, ' ').trim()))
    .filter((r) => r.some((x) => x !== ''))
}

// ---------------------------------------------------------------------
// 열 찾기
// ---------------------------------------------------------------------
export type Field = 'date' | 'time' | 'type' | 'amount' | 'income' | 'expense' | 'balance' | 'name' | 'memo'

export const FIELD_LABEL: Record<Field, string> = {
  date: '거래일시(날짜)',
  time: '거래시간(따로 있을 때)',
  type: '입금/출금 구분',
  amount: '거래금액',
  income: '입금액(따로 있을 때)',
  expense: '출금액(따로 있을 때)',
  balance: '거래 후 잔액',
  name: '입금자명·내용',
  memo: '메모·적요',
}

export type Mapping = Partial<Record<Field, number>>

const PATTERNS: [Field, RegExp][] = [
  ['date', /^(거래)?일시$|거래일시|거래일자|거래일|^일자$|^날짜$|^거래날짜/],
  ['time', /^(거래)?시간$|거래시각/],
  ['balance', /잔액|잔고/],
  ['income', /^입금(액|금액)?$|맡기신|입금금액/],
  ['expense', /^출금(액|금액)?$|찾으신|지급(액|금액)|출금금액/],
  ['amount', /^(거래)?금액$|거래금액/],
  ['type', /^구분$|입출금|입\/출|거래구분|^구분명$/],
  ['name', /^내용$|입금자|보낸|받는|기재내용|거래내용|^적요$|^거래처|의뢰인|상대/],
  ['memo', /메모|비고|^적요$/],
]

/** 머리글 줄을 찾고 열을 추측한다 */
export function detectHeader(table: Table): { headerRow: number; mapping: Mapping } {
  let best = { headerRow: 0, mapping: {} as Mapping, score: 0 }
  for (let r = 0; r < Math.min(table.length, 40); r++) {
    const mapping: Mapping = {}
    table[r].forEach((raw, c) => {
      const h = raw.replace(/\s+/g, '')
      for (const [field, re] of PATTERNS) {
        if (mapping[field] === undefined && re.test(h)) {
          mapping[field] = c
          break
        }
      }
    })
    const score = Object.keys(mapping).length
    if (score > best.score) best = { headerRow: r, mapping, score }
  }
  // '거래구분' 처럼 입금/출금이 아닌 값이 든 열은 구분으로 쓰지 않는다
  const m = best.mapping
  if (m.type !== undefined) {
    const vals = table.slice(best.headerRow + 1, best.headerRow + 30).map((r) => r[m.type!] ?? '')
    if (!vals.some((v) => /입금|출금|^\+$|^-$/.test(v))) {
      if (m.name === undefined) m.name = m.type
      delete m.type
    }
  }
  return { headerRow: best.headerRow, mapping: m }
}

// ---------------------------------------------------------------------
// 행 → 거래
// ---------------------------------------------------------------------
export interface ParsedTxn {
  row_no: number
  occurred_at: string | null
  direction: 'income' | 'expense' | null
  amount: number | null
  counterparty_name: string | null
  balance_after: number | null
  description: string | null
  raw: Record<string, string>
  error?: string
}

function num(s: string | undefined): number | null {
  if (s === undefined) return null
  const t = s.replace(/[,\s원₩]/g, '')
  if (t === '' || t === '-') return null
  const n = Number(t)
  return Number.isFinite(n) ? n : null
}

/** 'YYYY.MM.DD HH:MM(:SS)' 등 → ISO(한국 시간) */
export function parseKoreanDateTime(date: string, time?: string): string | null {
  const s = `${date} ${time ?? ''}`.trim()
  const m = s.match(/(\d{4})[.\-/년\s]*(\d{1,2})[.\-/월\s]*(\d{1,2})일?(?:[\sT]+(\d{1,2})[:시]?(\d{2})?(?:[:분]?(\d{2}))?)?/)
  const compact = s.match(/^(\d{4})(\d{2})(\d{2})(?:\s*(\d{2}):?(\d{2}):?(\d{2})?)?/)
  const g = m ?? compact
  if (!g) return null
  const [, y, mo, d, hh, mi, ss] = g
  const p = (v: string | undefined, def = '00') => (v ?? def).padStart(2, '0')
  const iso = `${y}-${p(mo)}-${p(d)}T${p(hh)}:${p(mi)}:${p(ss)}+09:00`
  return Number.isNaN(Date.parse(iso)) ? null : iso
}

export function parseRows(table: Table, headerRow: number, mapping: Mapping): ParsedTxn[] {
  const header = table[headerRow] ?? []
  const out: ParsedTxn[] = []
  for (let r = headerRow + 1; r < table.length; r++) {
    const row = table[r]
    const get = (f: Field) => (mapping[f] !== undefined ? row[mapping[f]!] ?? '' : undefined)
    const raw: Record<string, string> = {}
    header.forEach((h, i) => { if (row[i]) raw[h || `열${i + 1}`] = row[i] })

    const dateText = get('date') ?? ''
    if (!dateText && !Object.keys(raw).length) continue
    // 합계 줄 등 날짜 없는 줄은 건너뜀
    const occurred_at = parseKoreanDateTime(dateText, get('time'))
    if (!occurred_at && !/\d/.test(dateText)) continue

    let direction: ParsedTxn['direction'] = null
    let amount: number | null = null
    const inc = num(get('income'))
    const exp = num(get('expense'))
    if (inc || exp) {
      if (inc && inc !== 0) { direction = 'income'; amount = Math.abs(inc) }
      else if (exp && exp !== 0) { direction = 'expense'; amount = Math.abs(exp) }
    } else {
      const a = num(get('amount'))
      const t = get('type') ?? ''
      if (a !== null) {
        amount = Math.abs(a)
        if (/출금|지급|^-$/.test(t)) direction = 'expense'
        else if (/입금|^\+$/.test(t)) direction = 'income'
        else direction = a < 0 ? 'expense' : 'income'
      }
    }
    const name = (get('name') ?? '').replace(/\s+/g, ' ').trim()
    const memo = (get('memo') ?? '').trim()
    const txn: ParsedTxn = {
      row_no: r + 1,
      occurred_at,
      direction,
      amount,
      counterparty_name: name || null,
      balance_after: num(get('balance')),
      description: memo && memo !== name ? memo : null,
      raw,
    }
    if (!occurred_at) txn.error = '날짜를 읽을 수 없음'
    else if (!amount) txn.error = '금액을 읽을 수 없음'
    else if (!direction) txn.error = '입금/출금을 알 수 없음'
    else if (txn.balance_after === null) txn.error = '잔액 없음'
    out.push(txn)
  }
  return out
}

/** 파일 지문(같은 파일을 또 올렸는지 기록용) */
export async function sha256Hex(file: File): Promise<string> {
  const d = sha256(new Uint8Array(await file.arrayBuffer()))
  return Array.from(d, (b) => b.toString(16).padStart(2, '0')).join('')
}
