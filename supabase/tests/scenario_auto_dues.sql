-- 월회비 매월 1일 자동 부과 검증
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

reset role;
create temp table v as select extract(year from public.kst_date(now()))::int as y,
  lpad(extract(month from public.kst_date(now()))::int::text, 2, '0') as lbl;
grant select on v to authenticated;
insert into dues_types (code, name, billing_cycle, auto_monthly) values ('auto_t1', '자동월회비', 'monthly', false);
insert into dues_policies (dues_type_id, fiscal_year, amount, due_day)
  select id, (select y from v), 7000, 10 from dues_types where code = 'auto_t1';
-- 작년 금액만 있는 종류(새해 이어 쓰기)
insert into dues_types (code, name, billing_cycle, auto_monthly) values ('auto_t2', '작년금액회비', 'monthly', true);
insert into dues_policies (dues_type_id, fiscal_year, amount)
  select id, (select y from v) - 1, 3000 from dues_types where code = 'auto_t2';

-- 꺼져 있으면 부과 안 함 (t2 만 켜짐)
select pg_temp.login('gina@x.com');
select pg_temp.check(ensure_auto_monthly_dues() > 0, 'member opening app runs auto dues');
reset role;
select pg_temp.check((select count(*) from dues_assessments a join dues_types t on t.id = a.dues_type_id where t.code = 'auto_t1') = 0, 'off type not assessed');
select pg_temp.check((select count(*) from dues_policies p join dues_types t on t.id = p.dues_type_id
  where t.code = 'auto_t2' and p.fiscal_year = (select y from v) and p.amount = 3000 and p.superseded_at is null) = 1, 'new year carries last year amount');
select pg_temp.check((select count(*) from notifications where title like '%작년금액회비 금액을 작년과 같게%') >= 1, 'admins notified about carried amount');
select pg_temp.check((select count(*) from dues_assessments a join dues_types t on t.id = a.dues_type_id
  where t.code = 'auto_t2' and a.period_label = (select lbl from v) and a.amount = 3000) > 0, 'carried type assessed this month');

-- 일반회원은 켜고 끌 수 없음
select pg_temp.login('gina@x.com');
with u as (update dues_types set auto_monthly = true where code = 'auto_t1' returning 1)
select pg_temp.check(count(*) = 0, 'member cannot turn on auto dues') from u;
select pg_temp.expect_error($$select public._run_auto_monthly_dues()$$, 'member cannot call internal runner');

-- 관리자가 켜면 이번 달 부과
select pg_temp.login('bob@x.com');
with u as (update dues_types set auto_monthly = true where code = 'auto_t1' returning 1)
select pg_temp.check(count(*) = 1, 'admin turns on auto dues') from u;
select pg_temp.check(ensure_auto_monthly_dues() > 0, 'admin run assesses this month');
reset role;
select pg_temp.check((select count(*) from dues_assessments a join dues_types t on t.id = a.dues_type_id
  where t.code = 'auto_t1' and a.period_label = (select lbl from v) and a.amount = 7000 and a.due_date is not null) > 0, 'this month assessed with due date');
select pg_temp.check((select count(*) from dues_assessments a join dues_types t on t.id = a.dues_type_id
  where t.code = 'auto_t1' and a.period_label <> (select lbl from v)) = 0, 'only this month assessed');
select pg_temp.check((select count(*) from dues_assessments a join dues_types t on t.id = a.dues_type_id join members m on m.id = a.member_id
  where t.code = 'auto_t1' and m.status <> 'approved') = 0, 'only approved members');

-- 두 번 돌려도 그대로, 지운 건 다시 안 만듦
select pg_temp.login('gina@x.com');
select pg_temp.check(ensure_auto_monthly_dues() = 0, 'second run adds nothing');
reset role;
update dues_assessments a set deleted_at = now() from dues_types t, members m
 where t.id = a.dues_type_id and t.code = 'auto_t1' and m.id = a.member_id
   and m.user_id = (select id from auth.users where email = 'gina@x.com');
select pg_temp.login('gina@x.com');
select pg_temp.check(ensure_auto_monthly_dues() = 0, 'deleted assessment not recreated');

reset role; set role anon;
select pg_temp.expect_error($$select public.ensure_auto_monthly_dues()$$, 'anon cannot run auto dues');
reset role;

-- 뒷정리(다른 시나리오에 영향 없게)
update dues_assessments set deleted_at = now() where deleted_at is null and dues_type_id in (select id from dues_types where code in ('auto_t1','auto_t2'));
update dues_policies set deleted_at = now() where deleted_at is null and dues_type_id in (select id from dues_types where code in ('auto_t1','auto_t2'));
update dues_types set auto_monthly = false, is_active = false, deleted_at = now() where code in ('auto_t1','auto_t2');

select '월회비 자동 부과 시나리오 통과' as result;
