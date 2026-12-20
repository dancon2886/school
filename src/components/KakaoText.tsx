import { useState } from 'react'
import { copyText, shareOrCopy } from '../lib/share'

/**
 * 「💬 카톡 문구」 버튼 → 미리보기(고칠 수 있음) → 카톡으로 보내기 / 복사
 * 문구는 화면에서만 만들고 어디에도 저장하지 않는다.
 */
export function KakaoTextButton({ build, title, label = '💬 카톡 문구', className = 'btn btn-ghost btn-sm' }: {
  build: () => string
  title?: string
  label?: string
  className?: string
}) {
  const [text, setText] = useState<string | null>(null)
  return (
    <>
      <button type="button" className={className} onClick={() => setText((t) => (t === null ? build() : null))} aria-expanded={text !== null}>
        {label}
      </button>
      {text !== null && <KakaoTextPanel text={text} onChange={setText} title={title} onClose={() => setText(null)} />}
    </>
  )
}

export function KakaoTextPanel({ text, onChange, title, onClose, onSent }: {
  text: string
  onChange: (t: string) => void
  title?: string
  onClose?: () => void
  onSent?: () => void
}) {
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)
  async function share() {
    const r = await shareOrCopy(text, title)
    if (r === 'copied') setMsg({ ok: true, text: '복사했습니다. 카톡 대화창에 붙여 넣으세요.' })
    else if (r === 'failed') return
    onSent?.()
  }
  async function copy() {
    if (await copyText(text)) { setMsg({ ok: true, text: '복사했습니다. 카톡 대화창에 붙여 넣으세요.' }); onSent?.() }
    else setMsg({ ok: false, text: '복사하지 못했습니다. 글을 길게 눌러 직접 복사해 주세요.' })
  }
  return (
    <div className="kakao-panel">
      <textarea aria-label="보낼 글" rows={Math.min(14, Math.max(5, text.split('\n').length + 1))} value={text} onChange={(e) => onChange(e.target.value)} />
      {msg && <div className={`alert ${msg.ok ? 'alert-info' : 'alert-error'}`}>{msg.text}</div>}
      <div className="btn-row">
        <button type="button" className="btn btn-primary btn-sm" onClick={share}>카톡으로 보내기</button>
        <button type="button" className="btn btn-secondary btn-sm" onClick={copy}>복사</button>
        {onClose && <button type="button" className="btn btn-ghost btn-sm" onClick={onClose}>닫기</button>}
      </div>
      <p className="muted small">글은 고쳐서 보내도 됩니다. 「카톡으로 보내기」를 누르고 카카오톡 → 보낼 방을 고르세요.</p>
    </div>
  )
}
