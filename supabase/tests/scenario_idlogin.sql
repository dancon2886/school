-- 아이디 가입·관리자 비밀번호 초기화 검증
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
insert into auth.users(email, raw_user_meta_data, raw_app_meta_data, encrypted_password) values
  ('01012345678@members.invalid', '{"name":"이아이","privacy_consent":true}', '{"provider":"email"}', 'old'),
  ('staffid@members.invalid', '{"name":"박운영","privacy_consent":true}', '{"provider":"email"}', 'old');
select pg_temp.check(is_id_login_email('01012345678@MEMBERS.invalid') and not is_id_login_email('a@x.com') and not is_id_login_email(null), 'id email detector');
select pg_temp.check((select count(*) from members where email like '%@members.invalid' and status = 'pending') = 2, 'id signups become pending members');

-- 승인 대기 중에도 초기화 가능 / 일반 회원 대상
select pg_temp.login('bob@x.com');
select pg_temp.check(length(admin_reset_password((select id from members where email='01012345678@members.invalid'))) = 8, 'admin resets pending id member');
select pg_temp.login('alice@x.com');
select approve_member(id) from members where email like '%@members.invalid';
select set_member_role((select id from members where email='staffid@members.invalid'), 'auditor');

create temp table pw (v text);
grant all on pw to authenticated;
select pg_temp.login('bob@x.com');
insert into pw select admin_reset_password((select id from members where email='01012345678@members.invalid'));
reset role;
select pg_temp.check((select encrypted_password = extensions.crypt((select v from pw), encrypted_password) from auth.users where email='01012345678@members.invalid'), 'new password hash matches');
select pg_temp.check((select v ~ '^[a-hj-km-np-z2-9]{8}$' from pw), 'temp password is 8 readable chars');
select pg_temp.check((select count(*) from audit_logs where action='PASSWORD_RESET' and table_name='members') = 2, 'audit logged');
select pg_temp.check((select count(*) from audit_logs where action='PASSWORD_RESET' and new_data::text like '%' || (select v from pw) || '%') = 0, 'password not in audit log');

select pg_temp.login('bob@x.com');
select pg_temp.expect_error($$select admin_reset_password((select id from members where email='staffid@members.invalid'))$$, 'general admin cannot reset staff');
select pg_temp.expect_error($$select admin_reset_password((select id from members where email='gina@x.com'))$$, 'email account not resettable');
select pg_temp.expect_error($$select admin_reset_password((select id from members where email='bob@x.com'))$$, 'not own account');
select pg_temp.expect_error($$select admin_reset_password(gen_random_uuid())$$, 'unknown member');
select pg_temp.login('carol@x.com');
select pg_temp.expect_error($$select admin_reset_password((select id from members where email='01012345678@members.invalid'))$$, 'auditor cannot reset');
select pg_temp.login('01012345678@members.invalid');
select pg_temp.expect_error($$select admin_reset_password((select id from members where email='staffid@members.invalid'))$$, 'member cannot reset');
reset role;
set role anon;
select pg_temp.expect_error($$select admin_reset_password((select id from members limit 1))$$, 'anon cannot reset');
reset role;
select pg_temp.login('alice@x.com');
select pg_temp.check(length(admin_reset_password((select id from members where email='staffid@members.invalid'))) = 8, 'super admin resets staff');
reset role;
select '아이디 가입 시나리오 통과';
