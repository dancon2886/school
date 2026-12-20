-- 회비 계좌(승인 회원만) 검증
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

reset role; set role anon;
select pg_temp.check((select count(*) from public.org_private_settings) = 0, 'anon cannot read dues account');
reset role;

select pg_temp.login('bob@x.com');
with u as (update org_private_settings set dues_account = '농협 302-0000-0000-00 ○○동창회' returning 1)
select pg_temp.check(count(*) = 1, 'admin sets dues account') from u;

select pg_temp.login('gina@x.com');
select pg_temp.check((select dues_account like '농협%' from org_private_settings), 'approved member reads dues account');
with u as (update org_private_settings set dues_account = '내 계좌' returning 1)
select pg_temp.check(count(*) = 0, 'member cannot change dues account') from u;
select pg_temp.expect_error($$insert into org_private_settings (id) values (false)$$, 'no second row');

select pg_temp.login('carol@x.com');
with u as (update org_private_settings set dues_account = '감사 계좌' returning 1)
select pg_temp.check(count(*) = 0, 'auditor cannot change dues account') from u;

-- 승인 대기 회원은 못 본다
reset role;
insert into auth.users(email, raw_user_meta_data) values ('acct-pending@members.invalid', '{"name":"계좌대기","privacy_consent":true}');
select pg_temp.login('acct-pending@members.invalid');
select pg_temp.check((select count(*) from org_private_settings) = 0, 'pending member cannot read dues account');
reset role;
select pg_temp.check((select updated_by is not null from org_private_settings), 'update stamped');

select '회비 계좌 시나리오 통과';
