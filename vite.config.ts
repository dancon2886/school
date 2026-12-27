import { defineConfig, loadEnv } from 'vite'
import react from '@vitejs/plugin-react'
import { VitePWA } from 'vite-plugin-pwa'
import { readFileSync } from 'node:fs'

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), '')
  const appName = env.VITE_APP_NAME || '동창회'
  // index.html 의 %VITE_APP_NAME% 치환용(값이 없을 때 기본값)
  process.env.VITE_APP_NAME = appName
  // 사이트 대표 주소(카톡 미리보기 그림 주소, 예전 주소에서 옮겨 가기). site.config.json 에서 바꾼다
  const site = JSON.parse(readFileSync(new URL('./site.config.json', import.meta.url), 'utf8')) as { siteUrl: string }
  process.env.VITE_SITE_URL = (env.VITE_SITE_URL || site.siteUrl).replace(/\/+$/, '')

  // 화면 아래 버전 표시: package.json 버전 + 만든 날(한국 시간)
  const pkg = JSON.parse(readFileSync(new URL('./package.json', import.meta.url), 'utf8')) as { version: string }
  const built = new Date().toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }).replace(/-/g, '.')

  return {
    define: { __APP_VERSION__: JSON.stringify(`${pkg.version} · ${built}`) },
    plugins: [
      react(),
      VitePWA({
        registerType: 'autoUpdate',
        includeAssets: ['favicon.svg', 'icons/apple-touch-icon.png'],
        manifest: {
          name: appName,
          short_name: appName,
          description: '동창회 통합 운영 플랫폼',
          lang: 'ko',
          start_url: '/',
          scope: '/',
          display: 'standalone',
          background_color: '#f5f7fb',
          theme_color: '#1f4e8c',
          icons: [
            { src: '/icons/icon-192.png', sizes: '192x192', type: 'image/png' },
            { src: '/icons/icon-512.png', sizes: '512x512', type: 'image/png' },
            { src: '/icons/icon-maskable-512.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
          ],
        },
        workbox: {
          navigateFallback: '/index.html',
          globPatterns: ['**/*.{js,css,html,svg,png,ico,webmanifest}'],
          // 업데이트 SQL(관리자 안내용)은 회원 휴대폰에 미리 받아 두지 않는다. 필요할 때만 불러온다
          globIgnores: ['**/node_modules/**/*', 'assets/20[0-9][0-9]*_*.js'],
        },
      }),
    ],
  }
})
