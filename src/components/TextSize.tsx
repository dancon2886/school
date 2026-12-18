import { useLocation } from 'react-router-dom'
import { useDisplay } from '../lib/display'
import { useOrg } from '../lib/org'

/** 위쪽 바의 「가+ / 가−」 한 번 누르면 큰 글씨 켜고 끄기 */
export function TextSizeButton({ className = 'icon-btn text-size-btn', withText = false }: { className?: string; withText?: boolean }) {
  const { big, setBig } = useDisplay()
  if (withText) {
    return (
      <button type="button" className={className} onClick={() => setBig(!big)} aria-pressed={big}>
        {big ? '가− 글씨 보통으로' : '가+ 글씨 크게 보기'}
      </button>
    )
  }
  return (
    <button type="button" className={className} onClick={() => setBig(!big)}
      aria-pressed={big} aria-label={big ? '글씨 보통 크기로' : '글씨 크게 보기'} title={big ? '글씨 보통 크기로' : '글씨 크게 보기'}>
      가{big ? '−' : '+'}
    </button>
  )
}

/** 처음 들어온 사람에게 한 번만 묻는다. 고르면 다시 묻지 않음 */
export function TextSizePrompt() {
  const { chosen, setBig } = useDisplay()
  const org = useOrg()
  const location = useLocation()
  // 링크로 보는 내 회비 화면은 이미 큰 글씨라 묻지 않는다
  if (chosen || org.loading || location.pathname.startsWith('/d/')) return null
  return (
    <div className="text-prompt-backdrop">
      <div className="text-prompt" role="dialog" aria-modal="true" aria-labelledby="text-prompt-title">
        <h2 id="text-prompt-title">글씨 크기를 골라 주세요</h2>
        <p className="muted">나중에 화면 위쪽 「가+」 버튼이나 「내 정보」에서 언제든 바꿀 수 있어요.</p>
        <button type="button" className="text-choice text-choice-big" onClick={() => setBig(true)}>
          <span className="text-sample-big">가나다</span>
          <b>크게 보기</b>
        </button>
        <button type="button" className="text-choice" onClick={() => setBig(false)}>
          <span className="text-sample">가나다</span>
          <b>보통으로</b>
        </button>
      </div>
    </div>
  )
}

/** 내 정보 → 화면 설정 */
export function TextSizeSetting() {
  const { big, setBig } = useDisplay()
  return (
    <section className="card">
      <h3>화면 설정</h3>
      <div className="choice-grid two">
        <button type="button" className={`choice ${!big ? 'active' : ''}`} aria-pressed={!big} onClick={() => setBig(false)}>보통 글씨</button>
        <button type="button" className={`choice ${big ? 'active' : ''}`} aria-pressed={big} onClick={() => setBig(true)}>큰 글씨 (어르신 모드)</button>
      </div>
      <p className="muted small">큰 글씨로 하면 글씨와 버튼이 커지고, 처음 화면이 큰 버튼 몇 개로 간단해집니다. 이 휴대폰에만 적용됩니다.</p>
    </section>
  )
}
