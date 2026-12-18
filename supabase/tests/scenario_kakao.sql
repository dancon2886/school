-- 카카오(소셜) 로그인 가입 검증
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
insert into auth.users(email, raw_user_meta_data, raw_app_meta_data)
values ('kim@kakao.test', '{"name":"카카오닉네임","avatar_url":"x"}', '{"provider":"kakao","providers":["kakao"]}'),
       (null, '{"name":"이메일없음"}', '{"provider":"kakao","providers":["kakao"]}');
select pg_temp.check((select count(*) from members m join auth.users u on u.id = m.user_id where u.raw_app_meta_data->>'provider' = 'kakao') = 0, 'kakao signup creates no member yet');
select pg_temp.expect_error($$insert into auth.users(email, raw_user_meta_data, raw_app_meta_data) values ('e@x.com', '{"name":"동의없음"}', '{"provider":"email"}')$$, 'email signup still needs consent');

set role anon;
select pg_temp.expect_error($$select complete_social_signup('익명', true)$$, 'anon cannot complete');
reset role;

select pg_temp.login('kim@kakao.test');
select pg_temp.expect_error($$select complete_social_signup('김카카', false)$$, 'needs consent');
select pg_temp.expect_error($$select complete_social_signup('   ', true)$$, 'needs name');
select complete_social_signup(' 김카카 ', true, 'v2-kakao', '010-2222-3333', '30회', '2반');
select pg_temp.check((select status = 'pending' and name = '김카카' and email = 'kim@kakao.test' and cohort = '30회' and privacy_consent_at is not null and privacy_consent_version = 'v2-kakao' from members where user_id = auth.uid()), 'pending member created');
select pg_temp.expect_error($$select complete_social_signup('김카카', true)$$, 'cannot sign up twice');
select pg_temp.check(current_app_role() is null, 'no role before approval');
select pg_temp.check((select count(*) from members) = 1, 'pending sees only self');

reset role;
select set_config('request.jwt.claim.sub', (select id::text from auth.users where raw_user_meta_data->>'name' = '이메일없음'), false);
set role authenticated;
select complete_social_signup('이메일없음', true);
select pg_temp.check((select email is null from members where user_id = auth.uid()), 'kakao user without email ok');

select pg_temp.login('alice@x.com');
select approve_member(id) from members where email = 'kim@kakao.test';
select pg_temp.login('kim@kakao.test');
select pg_temp.check(current_app_role() = 'member', 'approved kakao member');
reset role;
select '카카오 로그인 시나리오 통과';
