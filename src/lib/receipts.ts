import { supabase } from './supabase'

export interface Receipt {
  id: string
  transaction_id: string
  storage_path: string
  file_name: string | null
  mime_type: string | null
  amount: number | null
  vendor: string | null
  paid_on: string | null
  note: string | null
  created_at: string
}

/** 올리기 전 영수증(사진 고른 상태) */
export interface ReceiptDraft {
  key: string
  file: File
  preview: string | null
  amount: string
  vendor: string
}

const MAX_BYTES = 10 * 1024 * 1024

export function isPdf(mime: string | null | undefined, name?: string | null): boolean {
  return mime === 'application/pdf' || !!name?.toLowerCase().endsWith('.pdf')
}

/**
 * 휴대폰 사진은 커서(5~10MB) 긴 쪽 2000px JPEG 로 줄여 올린다. 글씨는 충분히 읽힘.
 * PDF·HEIC 등 줄일 수 없는 파일은 그대로.
 */
async function shrink(file: File): Promise<{ blob: Blob; type: string; ext: string }> {
  const ext = (file.name.split('.').pop() || 'bin').toLowerCase()
  if (!/^image\/(jpeg|png|webp)$/.test(file.type)) return { blob: file, type: file.type || 'application/octet-stream', ext }
  try {
    const bmp = await createImageBitmap(file)
    const scale = Math.min(1, 2000 / Math.max(bmp.width, bmp.height))
    if (scale === 1 && file.size < 1_500_000) return { blob: file, type: file.type, ext }
    const canvas = document.createElement('canvas')
    canvas.width = Math.round(bmp.width * scale)
    canvas.height = Math.round(bmp.height * scale)
    const ctx = canvas.getContext('2d')!
    ctx.fillStyle = '#fff'
    ctx.fillRect(0, 0, canvas.width, canvas.height)
    ctx.drawImage(bmp, 0, 0, canvas.width, canvas.height)
    const blob = await new Promise<Blob | null>((r) => canvas.toBlob(r, 'image/jpeg', 0.82))
    return blob ? { blob, type: 'image/jpeg', ext: 'jpg' } : { blob: file, type: file.type, ext }
  } catch {
    return { blob: file, type: file.type, ext }
  }
}

/** 영수증 한 장 올리기: 저장소에 파일 → 표에 한 줄 */
export async function uploadReceipt(transactionId: string, d: ReceiptDraft): Promise<string | null> {
  const { blob, type, ext } = await shrink(d.file)
  if (blob.size > MAX_BYTES) return `${d.file.name}: 파일이 너무 큽니다(10MB까지).`
  const path = `txn/${transactionId}/${crypto.randomUUID()}.${ext}`
  const up = await supabase.storage.from('receipts').upload(path, blob, { contentType: type, upsert: false })
  if (up.error) return `${d.file.name}: ${up.error.message}`
  const amount = parseInt(d.amount.replace(/[^0-9]/g, ''), 10)
  const { error } = await supabase.from('transaction_receipts').insert({
    transaction_id: transactionId,
    storage_path: path,
    file_name: d.file.name.slice(0, 200),
    mime_type: type,
    amount: Number.isFinite(amount) ? amount : null,
    vendor: d.vendor.trim() || null,
  })
  return error ? `${d.file.name}: ${error.message}` : null
}

export function draftsTotal(list: ReceiptDraft[]): number | null {
  const nums = list.map((d) => parseInt(d.amount.replace(/[^0-9]/g, ''), 10)).filter(Number.isFinite)
  return nums.length ? nums.reduce((a, b) => a + b, 0) : null
}

/** 저장소 파일 보기용 주소(10분) */
export async function signedUrls(paths: string[]): Promise<Map<string, string>> {
  if (paths.length === 0) return new Map()
  const { data } = await supabase.storage.from('receipts').createSignedUrls(paths, 600)
  const m = new Map<string, string>()
  for (const x of data ?? []) if (x.path && x.signedUrl) m.set(x.path, x.signedUrl)
  return m
}
