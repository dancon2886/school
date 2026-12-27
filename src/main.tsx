import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { BrowserRouter } from 'react-router-dom'
import { App } from './App'
import 'pretendard/dist/web/variable/pretendardvariable-dynamic-subset.css'
import './styles.css'
import { applyStoredTextPref } from './lib/display'

applyStoredTextPref()

// 예전 주소(*.vercel.app)로 들어오면 대표 주소로 옮긴다. 초대·회비 링크도 같은 경로로 이어진다
const SITE_URL = import.meta.env.VITE_SITE_URL ?? ''
const movedAway = !!SITE_URL && location.hostname.endsWith('.vercel.app') && !SITE_URL.includes(location.hostname)
if (movedAway) location.replace(SITE_URL + location.pathname + location.search + location.hash)

if (!movedAway) createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <BrowserRouter>
      <App />
    </BrowserRouter>
  </StrictMode>,
)
