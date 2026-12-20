#!/usr/bin/env bash
# 개발자용: 로컬 PostgreSQL 에서 마이그레이션 + 권한(RLS) 시나리오 테스트를 실행한다.
# Supabase 의 auth/storage 스키마와 anon/authenticated 역할은 stub.sql 이 흉내 낸다.
# 사용법: PGHOST=... PGPORT=... PGUSER=postgres bash supabase/tests/run-local.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
DB=${TEST_DB:-alumni_test}
P="psql -v ON_ERROR_STOP=1 -q"
$P -d postgres -c "drop database if exists $DB" -c "create database $DB" >/dev/null
# app_definer 는 클러스터 전체 역할: 새로 설치하듯 매번 지우고 시작(마이그레이션이 만든다)
$P -d postgres -c "drop role if exists app_definer" >/dev/null 2>&1 || true
$P -d "$DB" -f supabase/tests/stub.sql >/dev/null
$P -d "$DB" -f supabase/tests/stub_owner.sql >/dev/null
$P -d "$DB" -c "alter database $DB owner to supa_owner" >/dev/null
# 마이그레이션은 Supabase 처럼 superuser 가 아닌 계정(supa_owner)으로 실행한다
( echo 'begin;'; cat supabase/migrations/*.sql; echo 'commit;' ) | $P -U supa_owner -d "$DB" 2>&1 | grep -v NOTICE || true
$P -d "$DB" -t -A -f supabase/tests/scenario.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_phase1b.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_visibility.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_dues.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_org.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_links.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_dues_start.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_condolence.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_kakao.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_receipts.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_idlogin.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_birthday.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_settlement.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_unpaid_board.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_receipts_public.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_birthday_month.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_handover.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_bylaws.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_invites.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_event_fee.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_meetings.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_dues_account.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_backup.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_auto_dues.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_multi_tenant.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
$P -d "$DB" -t -A -f supabase/tests/scenario_billing.sql 2>&1 | grep -E 'OK|FAIL|ERROR|통과'
