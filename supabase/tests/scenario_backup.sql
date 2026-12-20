-- 전체 백업 기록(관리자만) 검증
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
update org_private_settings set last_backup_at = null, last_backup_by = null;

select pg_temp.login('gina@x.com');
select pg_temp.expect_error($$select record_backup()$$, 'member cannot record backup');
select pg_temp.login('carol@x.com');
select pg_temp.expect_error($$select record_backup()$$, 'auditor cannot record backup');
with u as (update org_private_settings set last_backup_at = now() returning 1)
select pg_temp.check(count(*) = 0, 'auditor cannot set backup time directly') from u;

select pg_temp.login('bob@x.com');
select pg_temp.check(record_backup() is not null, 'admin records backup');
select pg_temp.check((select last_backup_by = current_member_id() from org_private_settings), 'backup by is the admin');

select pg_temp.login('gina@x.com');
select pg_temp.check((select last_backup_at is not null from org_private_settings), 'member can see last backup time');

reset role; set role anon;
select pg_temp.expect_error($$select public.record_backup()$$, 'anon cannot record backup');
reset role;

select '전체 백업 시나리오 통과' as result;
