-- 가입 달부터 회비(회비 시작 달) 검증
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

create temp table ids as select
  (select id from members where email='gina@x.com') as frank,
  (select id from members where status='withdrawn' limit 1) as eve,
  (select id from dues_types where billing_cycle='monthly') as monthly,
  (select id from dues_types where code='condolence') as yearly,
  (select count(*)::int from members where status='approved' and deleted_at is null) as n;
grant select on ids to authenticated;

select pg_temp.login('gina@x.com');
select pg_temp.expect_error($$select set_member_dues_start((select frank from ids), '2028-01-01')$$, 'member cannot set start');
select pg_temp.expect_error($$update members set dues_start_month = '2030-01-01' where id = (select frank from ids)$$, 'member cannot edit own start');

select pg_temp.login('bob@x.com');
select revise_dues_policy((select monthly from ids), 2028, 10000, null, '2028 월회비', null, 10);
select set_member_dues_start((select frank from ids), '2028-04-15');
select pg_temp.check((select count(*) from dues_assessments where member_id=(select frank from ids) and fiscal_year < 2028 and deleted_at is null and paid_amount = 0 and waived_at is null) = 0, 'older unpaid dues removed');
select pg_temp.check((select dues_start_month from members where id = (select frank from ids)) = '2028-04-01', 'start normalized to 1st');
select pg_temp.check(generate_dues_assessments((select monthly from ids), 2028) = 12 * ((select n from ids) - 1) + 9, 'months before start skipped');
select pg_temp.check((select min(period_label) from dues_assessments where member_id=(select frank from ids) and fiscal_year=2028 and deleted_at is null) = '04', 'first month is April');

-- 시작 달을 늦추면 그 전 '안 낸' 건은 지워진다
select pg_temp.check(set_member_dues_start((select frank from ids), '2028-06-01') = 2, 'later start removes Apr, May');
select pg_temp.check((select count(*) from dues_assessments where member_id=(select frank from ids) and fiscal_year=2028 and deleted_at is null) = 7, '7 months left');
select pg_temp.check((select count(*) from dues_assessments where member_id=(select frank from ids) and fiscal_year=2028 and deleted_at is not null and note like '%이전이라 지움%') = 2, 'removed rows kept with note');

-- 처음부터 회원으로 되돌리고 다시 부과하면 빈 달이 채워진다
select pg_temp.check(set_member_dues_start((select frank from ids), null) = 0, 'clear start');
select pg_temp.check(generate_dues_assessments((select monthly from ids), 2028) = 5, 'regenerate fills Jan-May');

-- 연회비: 시작한 해부터
select set_member_dues_start((select frank from ids), '2029-03-01');
select revise_dues_policy((select yearly from ids), 2028, 50000, '2028-12-31', '2028 연회비');
select pg_temp.check(generate_dues_assessments((select yearly from ids), 2028) = (select n from ids) - 1, 'yearly skipped before start year');
select pg_temp.check((select count(*) from dues_assessments where member_id=(select frank from ids) and fiscal_year=2028 and deleted_at is null and period_label <> '' ) = 0, 'later start year removes 2028 monthly');

select pg_temp.expect_error($$select set_member_dues_start((select eve from ids), '2028-01-01')$$, 'not approved member');
select pg_temp.expect_error($$select set_member_dues_start((select frank from ids), '2099-01-01')$$, 'too far future');
select set_member_dues_start((select frank from ids), null);
reset role;
select '회비 시작 달 시나리오 통과';
