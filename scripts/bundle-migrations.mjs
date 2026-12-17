// supabase/migrations/*.sql 을 순서대로 합쳐 supabase/setup.sql 하나로 만든다.
// Supabase SQL Editor 에 한 번에 붙여넣어 실행하기 위한 파일. 실행: npm run db:bundle
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'

const dir = new URL('../supabase/migrations/', import.meta.url)
const files = readdirSync(dir).filter((f) => f.endsWith('.sql')).sort()

let out = `-- =====================================================================
-- 동창회 통합 운영 플랫폼 · 데이터베이스 전체 설치 스크립트
-- 자동 생성 파일입니다(npm run db:bundle). 직접 고치지 말고 supabase/migrations/ 를 고치세요.
-- 사용법: Supabase 대시보드 > SQL Editor > New query 에 전체를 붙여넣고 Run.
-- 전체가 하나의 트랜잭션으로 실행되므로, 중간에 오류가 나면 아무것도 적용되지 않습니다.
-- 포함 파일: ${files.join(', ')}
-- =====================================================================

begin;
`
for (const f of files) {
  out += `\n-- >>>>>>>>>>>>>>>>>>>> ${f}\n` + readFileSync(new URL(f, dir), 'utf8') + '\n'
}
out += `\ncommit;\n\nselect '설치 완료: 테이블 ' || count(*) || '개' as result from pg_tables where schemaname = 'public';\n`

writeFileSync(new URL('../supabase/setup.sql', import.meta.url), out)
console.log(`supabase/setup.sql 생성 (${files.length}개 파일)`)
