// public/favicon.svg 로 PWA 아이콘(PNG)을 만든다. 실행: npm run icons
// 사전 설치된 Playwright(Chromium)를 사용합니다.
import { readFileSync, mkdirSync } from 'node:fs'
import { createRequire } from 'node:module'

const require = createRequire(import.meta.url)
const { chromium } = require('playwright')

const svg = readFileSync(new URL('../public/favicon.svg', import.meta.url), 'utf8')
const outDir = new URL('../public/icons/', import.meta.url)
mkdirSync(outDir, { recursive: true })

const targets = [
  { file: 'icon-192.png', size: 192, pad: 0 },
  { file: 'icon-512.png', size: 512, pad: 0 },
  { file: 'apple-touch-icon.png', size: 180, pad: 0 },
  // maskable: 안전 영역(가운데 80%) 안에 들어가도록 여백 + 배경색
  { file: 'icon-maskable-512.png', size: 512, pad: 0.12 },
]

const browser = await chromium.launch()
const page = await browser.newPage()
for (const t of targets) {
  const inner = Math.round(t.size * (1 - t.pad * 2))
  await page.setViewportSize({ width: t.size, height: t.size })
  await page.setContent(`<html><body style="margin:0;background:#1f4e8c;display:flex;align-items:center;justify-content:center;width:${t.size}px;height:${t.size}px">
    <div style="width:${inner}px;height:${inner}px">${svg.replace('<svg ', `<svg width="${inner}" height="${inner}" `)}</div></body></html>`)
  await page.screenshot({ path: new URL(t.file, outDir).pathname, omitBackground: false })
  console.log('created', t.file)
}
await browser.close()
