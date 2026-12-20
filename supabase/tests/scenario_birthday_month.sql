-- 이번 달 생일 검증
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
select pg_temp.check(birthday_in_year(2026, 8, 15, true) = '2026-09-25', 'lunar 8/15 2026 = 9/25 (추석)');
select pg_temp.check(birthday_in_year(2026, 2, 30, true) = '2026-04-16', 'lunar small month day 30 -> 29');
select pg_temp.check(birthday_in_year(2027, 2, 29, false) = '2027-02-28' and birthday_in_year(2028, 2, 29, false) = '2028-02-29', 'solar 2/29 in common year');

select pg_temp.login('bob@x.com');
insert into members (name, cohort, birth_month, birth_day, birth_lunar, birth_year) values
  ('일월양력', '50회', 1, 15, false, 1970),
  ('음력섣달', '50회', 12, 20, true, null),   -- 2027년 1월 27일
  ('음력동짓달', '50회', 11, 25, true, null), -- 2027년 1월 2일
  ('비공개생일', '50회', 1, 10, false, null),
  ('이월생일', '50회', 2, 1, false, null);
update members set birthday_public = false where name = '비공개생일';
insert into s select 'staff', get_month_birthdays(2027, 1);
select pg_temp.login('gina@x.com');
insert into s select 'member', get_month_birthdays(2027, 1);
reset role;

select pg_temp.check((select array(select e->>'name' from jsonb_array_elements(v->'items') e where e->>'cohort' = '50회') = array['음력동짓달','비공개생일','일월양력','음력섣달'] from s where k='staff'), 'staff: january list in date order incl. lunar from previous lunar year');
select pg_temp.check((select (select e->>'date' from jsonb_array_elements(v->'items') e where e->>'name' = '음력섣달') = '2027-01-27' from s where k='staff'), 'lunar 12/20 -> 2027-01-27');
select pg_temp.check((select not exists (select 1 from jsonb_array_elements(v->'items') e where e->>'name' = '비공개생일') from s where k='member'), 'member does not see hidden birthday');
select pg_temp.check((select not (v::text like '%1970%') from s where k='member'), 'birth year not exposed');
select pg_temp.check((select not exists (select 1 from jsonb_array_elements(v->'items') e where e->>'name' = '이월생일') from s where k='member'), 'other months excluded');

-- 본인이 「내 생일 알리기」를 끄고 켤 수 있다
select pg_temp.login('gina@x.com');
update members set birthday_public = false where user_id = auth.uid();
reset role;
select pg_temp.check((select not birthday_public from members where email = 'gina@x.com'), 'member toggles own birthday_public');

-- 관리자가 끄면 일반회원에게는 안 보이고, 운영진은 본다
select pg_temp.login('bob@x.com');
update org_settings set birthday_board = false where id;
select pg_temp.login('gina@x.com');
select pg_temp.check(get_month_birthdays(2027, 1) = '{"enabled":false,"items":[]}', 'board off for member');
select pg_temp.login('carol@x.com');
select pg_temp.check(jsonb_array_length(get_month_birthdays(2027, 1)->'items') >= 4, 'auditor still sees');
select pg_temp.login('bob@x.com');
update org_settings set birthday_board = true where id;
select pg_temp.expect_error($$select get_month_birthdays(2027, 13)$$, 'bad month');
reset role;
set role anon;
select pg_temp.expect_error($$select get_month_birthdays(2027, 1)$$, 'anon blocked');
reset role;
select pg_temp.check((select count(*) from lunar_months) > 600, 'lunar table loaded');
select '이번 달 생일 시나리오 통과';
