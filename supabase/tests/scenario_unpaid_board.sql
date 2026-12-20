-- 메인 화면 미납 현황 검증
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

create temp table s (k text primary key, v jsonb);
grant all on s to authenticated;
select pg_temp.login('bob@x.com');
insert into members (name, cohort) values ('미납갑돌', '40회'), ('미납을순', '41회');
create temp table y as select extract(year from kst_date(now()))::int as yy, extract(month from kst_date(now()))::int as mm;
grant all on y to authenticated;
insert into dues_assessments (member_id, dues_type_id, fiscal_year, period_label, amount)
select m.id, (select id from dues_types order by created_at limit 1), x.fy, x.lbl, x.amt
  from members m, y,
  lateral (values (y.yy, lpad(y.mm::text, 2, '0'), 10000::bigint),   -- 이번 달: 미납
                  (y.yy + 1, '01', 10000::bigint),                     -- 내년: 예정(빼기)
                  (y.yy - 1, 'z-연회비', 50000::bigint)) x(fy, lbl, amt)  -- 작년 연회비: 미납
 where m.name = '미납갑돌';
insert into dues_assessments (member_id, dues_type_id, fiscal_year, period_label, amount, waived_at, waived_reason)
select m.id, (select id from dues_types order by created_at limit 1), y.yy, 'z-면제', 30000, now(), '테스트'
  from members m, y where m.name = '미납을순';
reset role;

-- 처음에는 꺼짐
select pg_temp.login('gina@x.com');
select pg_temp.check(get_unpaid_board() = '{"mode":"off"}', 'off by default');
with u as (update org_settings set unpaid_board = 'full' where id returning 1) select pg_temp.check(count(*) = 0, 'member cannot change setting') from u;
reset role;
select pg_temp.check((select unpaid_board from org_settings) = 'off', 'setting unchanged by member');

-- 이름 가려서
select pg_temp.login('bob@x.com');
update org_settings set unpaid_board = 'masked' where id;
select pg_temp.login('gina@x.com');
insert into s select 'masked', get_unpaid_board();
select pg_temp.login('bob@x.com');
insert into s select 'staff', get_unpaid_board();
reset role;
select pg_temp.check((select v->>'mode' = 'masked' and not (v->>'names_shown')::boolean from s where k='masked'), 'masked mode for member');
select pg_temp.check((select exists (select 1 from jsonb_array_elements(v->'items') e where e->>'name' = mask_name('미납갑돌') and (e->>'amount')::bigint = 60000 and (e->>'count')::int = 2 and e->'cohort' = 'null'::jsonb) from s where k='masked'), 'masked name, due-only amount, no cohort');
select pg_temp.check((select not exists (select 1 from jsonb_array_elements(v->'items') e where e->>'name' like '미납을%' or e->>'name' like '미*을%' or e->>'name' = mask_name('미납을순')) from s where k='masked'), 'waived not listed');
select pg_temp.check((select not (v::text like '%미납갑돌%') from s where k='masked'), 'full name not leaked to member');
select pg_temp.check((select (v->>'names_shown')::boolean and exists (select 1 from jsonb_array_elements(v->'items') e where e->>'name' = '미납갑돌' and e->>'cohort' = '40회') from s where k='staff'), 'staff sees full names');

-- 이름 그대로
select pg_temp.login('bob@x.com');
update org_settings set unpaid_board = 'full' where id;
select pg_temp.login('gina@x.com');
select pg_temp.check(exists (select 1 from jsonb_array_elements(get_unpaid_board()->'items') e where e->>'name' = '미납갑돌'), 'full mode shows names');

-- 회비 메뉴가 운영진 전용이면 일반회원에게는 안 보임
select pg_temp.login('bob@x.com');
update menu_settings set visibility = 'staff' where menu_key = 'dues';
select pg_temp.login('gina@x.com');
select pg_temp.check(get_unpaid_board() = '{"mode":"off"}', 'hidden when dues menu staff-only');
select pg_temp.login('carol@x.com');
select pg_temp.check(get_unpaid_board()->>'mode' = 'full', 'auditor still sees');
select pg_temp.login('bob@x.com');
update menu_settings set visibility = 'all' where menu_key = 'dues';
update org_settings set unpaid_board = 'off' where id;
select pg_temp.expect_error($$update org_settings set unpaid_board = 'everyone' where id$$, 'bad mode rejected');
reset role;
set role anon;
select pg_temp.expect_error($$select get_unpaid_board()$$, 'anon blocked');
reset role;
select '미납 현황 시나리오 통과';
