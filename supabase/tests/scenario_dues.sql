-- 메뉴 공개 범위 설정 검증 (scenario.sql, scenario_phase1b.sql 이후 실행)
\set ON_ERROR_STOP 1
create or replace function pg_temp.login(p_email text) returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claim.sub', coalesce((select id::text from auth.users where email = p_email), ''), false);
  execute 'set role authenticated';
end $$;
create or replace function pg_temp.expect_error(p_sql text, p_label text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then raise notice 'OK (blocked) %: %', p_label, sqlerrm; return; end;
  raise exception 'FAIL: % should have failed', p_label;
end $$;
create or replace function pg_temp.check(p_cond boolean, p_label text) returns void language plpgsql as $$
begin if p_cond is not true then raise exception 'FAIL: %', p_label; end if; raise notice 'OK %', p_label; end $$;
grant execute on all functions in schema pg_temp to authenticated;

-- 회비·거래내역 올리기·입금 매칭 (앞 시나리오 이후 실행. 2026 상반기는 결산 확정 상태)
select pg_temp.login('frank@x.com');
select pg_temp.expect_error($$select generate_dues_assessments((select id from dues_types where code='condolence'), 2027)$$, 'member cannot assess');
select pg_temp.expect_error($$select import_bank_transactions('a.xlsx', '카카오뱅크', null, '[{"occurred_at":"2027-01-02T10:00:00+09:00","direction":"income","amount":1000,"balance_after":1}]')$$, 'member cannot import');

select pg_temp.login('bob@x.com');
select pg_temp.expect_error($$select generate_dues_assessments((select id from dues_types where code='condolence'), 2027)$$, 'assess without policy');
select revise_dues_policy((select id from dues_types where code='condolence'), 2027, 50000, '2027-03-31', '2027 연회비');
select pg_temp.check(generate_dues_assessments((select id from dues_types where code='condolence'), 2027) = (select count(*)::int from members where status='approved' and deleted_at is null), 'assess all approved');
select pg_temp.check(generate_dues_assessments((select id from dues_types where code='condolence'), 2027) = 0, 'assess is idempotent');

-- 거래내역: 입금 2건, 출금 1건, 잔액 없음 1건, 잠긴 기간 1건, 파일 안 중복 1건
create temp table r as select import_bank_transactions('kakao.xlsx', '카카오뱅크', 'abc', $j$[
 {"row_no":1,"occurred_at":"2027-01-05T09:00:00+09:00","direction":"income","amount":50000,"counterparty_name":"박보비","balance_after":2000000,"raw":{"a":1}},
 {"row_no":2,"occurred_at":"2027-01-06T09:00:00+09:00","direction":"income","amount":100000,"counterparty_name":"프랭크엄마","balance_after":2100000},
 {"row_no":3,"occurred_at":"2027-01-07T09:00:00+09:00","direction":"expense","amount":30000,"counterparty_name":"식당","balance_after":2070000},
 {"row_no":4,"occurred_at":"2027-01-08T09:00:00+09:00","direction":"income","amount":10000,"counterparty_name":"무잔액"},
 {"row_no":5,"occurred_at":"2026-02-01T09:00:00+09:00","direction":"income","amount":10000,"counterparty_name":"옛날","balance_after":5},
 {"row_no":6,"occurred_at":"2027-01-05T09:00:00+09:00","direction":"income","amount":50000,"counterparty_name":"박보비","balance_after":2000000}
]$j$::jsonb) as res;
select pg_temp.check((select (res->>'inserted')::int = 3 and (res->>'duplicates')::int = 1 and (res->>'errors')::int = 2 from r), 'import counts');
select pg_temp.check((select count(*) from transaction_import_rows where status='error' and error_message like '%잔액%') = 1, 'no-balance row error');
select pg_temp.check((select count(*) from transaction_import_rows where status='error' and error_message like '%결산%') = 1, 'locked row error');
select pg_temp.check((select count(*) from transactions where source='csv') = 3, 'csv transactions inserted');
-- 같은 파일 다시 올리면 모두 중복
select pg_temp.check((import_bank_transactions('kakao.xlsx', '카카오뱅크', 'abc', $j$[
 {"row_no":1,"occurred_at":"2027-01-05T09:00:00+09:00","direction":"income","amount":50000,"counterparty_name":"박보비 ","balance_after":2000000}]$j$::jsonb)->>'duplicates')::int = 1, 're-upload duplicate');

-- 매칭: 프랭크엄마 10만원 → frank 연회비 5만 + 별칭 저장
select allocate_payment(
  (select id from transactions where counterparty_name='프랭크엄마'),
  (select id from members where email='frank@x.com'),
  jsonb_build_array(jsonb_build_object('assessment_id',
     (select id from dues_assessments where fiscal_year=2027 and member_id=(select id from members where email='frank@x.com')), 'amount', 50000)));
select pg_temp.check((select status from dues_assessments where fiscal_year=2027 and member_id=(select id from members where email='frank@x.com')) = 'paid', 'allocation marks paid');
select pg_temp.check((select category from transactions where counterparty_name='프랭크엄마') = '회비', 'category set');
select pg_temp.check(exists(select 1 from member_aliases where alias='프랭크엄마'), 'alias saved');
select pg_temp.expect_error($$select allocate_payment(
  (select id from transactions where counterparty_name='프랭크엄마'),
  (select id from members where email='frank@x.com'),
  jsonb_build_array(jsonb_build_object('assessment_id',
     (select id from dues_assessments where fiscal_year=2027 and member_id=(select id from members where email='frank@x.com')), 'amount', 60000)))$$, 'over allocation via rpc');
select pg_temp.expect_error($$select allocate_payment(
  (select id from transactions where counterparty_name='프랭크엄마'),
  (select id from members where email='frank@x.com'),
  jsonb_build_array(jsonb_build_object('assessment_id',
     (select id from dues_assessments where fiscal_year=2027 and member_id=(select id from members where email='bob@x.com')), 'amount', 1000)))$$, 'allocate to other member assessment');
select pg_temp.expect_error($$select allocate_payment((select id from transactions where counterparty_name='식당'), (select id from members where email='bob@x.com'),
  jsonb_build_array(jsonb_build_object('assessment_id', (select id from dues_assessments where fiscal_year=2027 and member_id=(select id from members where email='bob@x.com')), 'amount', 1000)))$$, 'allocate expense');

-- 현금 납부
select record_manual_payment((select id from members where email='bob@x.com'), 50000, '2027-01-10T12:00:00+09:00', null,
  jsonb_build_array(jsonb_build_object('assessment_id', (select id from dues_assessments where fiscal_year=2027 and member_id=(select id from members where email='bob@x.com')), 'amount', 50000)));
select pg_temp.check((select status from dues_assessments where fiscal_year=2027 and member_id=(select id from members where email='bob@x.com')) = 'paid', 'manual payment paid');

-- 감사는 볼 수 있지만 실행 불가
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from transaction_imports) = 2, 'auditor sees imports');
select pg_temp.expect_error($$select record_manual_payment((select id from members where email='carol@x.com'), 1000, now(), null, '[]')$$, 'auditor cannot record');

-- 월회비
select pg_temp.login('bob@x.com');
select pg_temp.check((select name from dues_types where billing_cycle='monthly') = '월회비', 'monthly dues type exists');
select revise_dues_policy((select id from dues_types where billing_cycle='monthly'), 2027, 10000, null, '2027 월회비', null, 31);
select pg_temp.check(generate_dues_assessments((select id from dues_types where billing_cycle='monthly'), 2027, '', null, array[1,2]) = 2 * (select count(*)::int from members where status='approved' and deleted_at is null), 'monthly assess 2 months');
select pg_temp.check((select due_date from dues_assessments a join dues_types t on t.id=a.dues_type_id where t.billing_cycle='monthly' and period_label='02' limit 1) = '2027-02-28', 'due day clamps to month end');
select pg_temp.check(generate_dues_assessments((select id from dues_types where billing_cycle='monthly'), 2027) = 10 * (select count(*)::int from members where status='approved' and deleted_at is null), 'monthly assess rest of year');
select pg_temp.expect_error($$select generate_dues_assessments((select id from dues_types where billing_cycle='monthly'), 2027, '', null, array[13])$$, 'invalid month');
select pg_temp.check((get_finance_summary(2027)->>'income')::bigint = 200000, 'summary income');
select pg_temp.check(jsonb_array_length(get_finance_summary(2027)->'months') = 12, 'summary 12 months');
select pg_temp.check((select count(*) from jsonb_array_elements(get_finance_summary(2027)->'dues') d where d->>'billing_cycle'='monthly') = 12, 'summary monthly dues rows');
-- 통계 공개 범위: 운영진만이면 일반회원 차단
update menu_settings set visibility='staff' where menu_key='reports';
select pg_temp.login('frank@x.com');
select pg_temp.expect_error($$select get_finance_summary(2027)$$, 'member blocked from summary');
select pg_temp.login('bob@x.com');
update menu_settings set visibility='all' where menu_key='reports';
select pg_temp.login('frank@x.com');
select pg_temp.check((get_finance_summary(2027)->>'expense')::bigint = 30000, 'member reads summary when all');
-- 미납 알림
select pg_temp.expect_error($$select send_dues_reminders(2025, 3)$$, 'member cannot send reminders');
select pg_temp.login('bob@x.com');
select revise_dues_policy((select id from dues_types where billing_cycle='monthly'), 2025, 10000, null, '2025 월회비', null, 10);
select generate_dues_assessments((select id from dues_types where billing_cycle='monthly'), 2025);
select pg_temp.check((send_dues_reminders(2025, 3)->>'sent')::int = (select count(distinct member_id)::int from dues_assessments a where fiscal_year=2025 and period_label='03' and status in ('unpaid','partial')), 'reminders sent to unpaid');
select pg_temp.check((send_dues_reminders(2025, 3)->>'sent')::int = 0, 'reminder not repeated within 12h');
select pg_temp.check((select count(*) from notifications where title = '회비 미납 안내 (2025년 3월)' and body like '3월 월회비, 10,000원%') > 0, 'reminder body text');
select pg_temp.check((send_dues_reminders(2025)->>'sent')::int > 0, 'whole-year reminder not blocked by month reminder');
select pg_temp.check((select count(*) from notifications where title = '회비 미납 안내 (2025년)' and body like '1월 월회비 등 12건, 120,000원%') > 0, 'whole-year reminder names earliest month');
select pg_temp.check((send_dues_reminders(2027, 5)->>'sent')::int = 0, 'future months are not reminded');
select pg_temp.expect_error($$select send_dues_reminders(2025, 0)$$, 'reminder invalid month');
select '회비 시나리오 통과';
