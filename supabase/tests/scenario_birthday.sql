-- 생일 검증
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
insert into auth.users(email, raw_user_meta_data) values
  ('b1@members.invalid', '{"name":"생일양력","privacy_consent":true,"birth_year":"1975","birth_month":"3","birth_day":"5","birth_lunar":"false"}'),
  ('b2@members.invalid', '{"name":"생일음력","privacy_consent":true,"birth_month":"2","birth_day":"30","birth_lunar":"true"}'),
  ('b3@members.invalid', '{"name":"생일엉터리","privacy_consent":true,"birth_year":"abc","birth_month":"2","birth_day":"30","birth_lunar":"false"}'),
  ('b4@members.invalid', '{"name":"생일없음","privacy_consent":true}');
select pg_temp.check((select birth_year = 1975 and birth_month = 3 and birth_day = 5 and not birth_lunar from members where email='b1@members.invalid'), 'solar birthday saved');
select pg_temp.check((select birth_year is null and birth_month = 2 and birth_day = 30 and birth_lunar from members where email='b2@members.invalid'), 'lunar 2/30 saved without year');
select pg_temp.check((select birth_month is null and birth_day is null and status = 'pending' from members where email='b3@members.invalid'), 'bad birthday dropped, signup kept');
select pg_temp.check((select birth_month is null and not birth_lunar from members where email='b4@members.invalid'), 'no birthday ok');
select pg_temp.expect_error($$update members set birth_month = 2, birth_day = 30, birth_lunar = false where email='b4@members.invalid'$$, 'solar 2/30 rejected by check');

select pg_temp.login('alice@x.com');
select approve_member(id) from members where email like 'b_@members.invalid';

-- 본인이 고치기
select pg_temp.login('b4@members.invalid');
update members set birth_year = 1980, birth_month = 12, birth_day = 25, birth_lunar = true where user_id = auth.uid();
reset role;
select pg_temp.check((select birth_year = 1980 and birth_month = 12 and birth_day = 25 and birth_lunar from members where email='b4@members.invalid'), 'member edits own birthday');
select pg_temp.login('b4@members.invalid');
with u as (update members set birth_month = 1, birth_day = 1 where email='b1@members.invalid' returning 1) select pg_temp.check(count(*) = 0, 'cannot edit others birthday') from u;
reset role;
select pg_temp.check((select birth_month = 3 from members where email='b1@members.invalid'), 'others birthday unchanged');
select pg_temp.login('b4@members.invalid');
select pg_temp.expect_error($$update members set name = '바꿈' where user_id = auth.uid()$$, 'still cannot edit name');
select pg_temp.check((select count(*) from members where birth_month is not null and user_id <> auth.uid()) = 0, 'member cannot see others birthday rows');

-- 운영진은 본다
select pg_temp.login('carol@x.com');
select pg_temp.check((select birth_day from members where email='b1@members.invalid') = 5, 'auditor sees birthday');

-- 탈퇴하면 지운다(감사 로그 포함)
select pg_temp.login('b1@members.invalid');
select withdraw_membership();
reset role;
select pg_temp.check((select birth_year is null and birth_month is null and birth_day is null and not birth_lunar from members where name like '탈퇴회원-%' and anonymized_at > now() - interval '1 minute' limit 1), 'birthday wiped on withdraw');
select pg_temp.check(not exists (select 1 from audit_logs where table_name = 'members' and (old_data ? 'birth_month' or new_data ? 'birth_month') and (old_data ->> 'birth_year' = '1975' or new_data ->> 'birth_year' = '1975')), 'birthday redacted from audit logs');
select '생일 시나리오 통과';
