-- 회원 초대 링크 검증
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
grant execute on all functions in schema pg_temp to anon;
create temp table inv (k text primary key, code text);
grant all on inv to authenticated, anon;

-- 관리자: 링크 만들기
select pg_temp.login('bob@x.com');
insert into inv values ('plain', public.create_member_invite('단톡방용', false, 30, null));
insert into inv values ('auto', public.create_member_invite('총회 QR', true, 7, 2));
insert into inv values ('cut', public.create_member_invite(null, true, null, null));
select pg_temp.check((select count(*) from inv where code ~ '^[a-z0-9]{10}$') = 3, 'admin creates 3 invite codes');
select pg_temp.check((select count(*) from public.member_invites) >= 3, 'admin sees invites');
select public.revoke_member_invite((select id from public.member_invites where code = (select code from inv where k = 'cut')));
select pg_temp.expect_error($$select public.create_member_invite('x', false, 999)$$, 'days out of range');

-- 감사·회원: 못 보고 못 만든다
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from public.member_invites) = 0, 'auditor cannot read invite codes');
select pg_temp.expect_error($$select public.create_member_invite('x')$$, 'auditor cannot create');
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from public.member_invites) = 0, 'member cannot read invite codes');
select pg_temp.expect_error($$select public.create_member_invite('x')$$, 'member cannot create');
select pg_temp.expect_error($$select public.revoke_member_invite((select id from public.member_invites limit 1))$$, 'member cannot revoke');

-- 로그인 없이: 모임 이름과 상태만
reset role; set role anon;
select pg_temp.check((select (public.get_member_invite(code) ->> 'valid')::boolean from inv where k = 'plain'), 'anon: plain invite valid');
select pg_temp.check((select (public.get_member_invite(code) ->> 'auto_approve')::boolean from inv where k = 'auto'), 'anon: auto flag shown');
select pg_temp.check((select not (public.get_member_invite(code) ->> 'valid')::boolean from inv where k = 'cut'), 'anon: revoked invite invalid');
select pg_temp.check(not (public.get_member_invite('nosuchcode1') ->> 'valid')::boolean, 'anon: unknown code invalid');
select pg_temp.check(public.get_member_invite('nosuchcode1') ? 'org_name' and not (public.get_member_invite('nosuchcode1') ? 'auto_approve'), 'anon: no details for bad code');
select pg_temp.check((select count(*) from public.member_invites) = 0, 'anon cannot read invites');
reset role;

-- 가입: 일반 링크 → 승인 대기, 바로 승인 링크 → 승인
insert into auth.users(email, raw_user_meta_data)
select 'inv1@members.invalid', jsonb_build_object('name', '초대대기', 'privacy_consent', true, 'invite_code', code) from inv where k = 'plain';
insert into auth.users(email, raw_user_meta_data)
select 'inv2@members.invalid', jsonb_build_object('name', '초대승인', 'privacy_consent', true, 'invite_code', upper(code)) from inv where k = 'auto';
insert into auth.users(email, raw_user_meta_data)
select 'inv3@members.invalid', jsonb_build_object('name', '끊긴링크', 'privacy_consent', true, 'invite_code', code) from inv where k = 'cut';
insert into auth.users(email, raw_user_meta_data) values
  ('inv4@members.invalid', '{"name":"엉터리코드","privacy_consent":true,"invite_code":"zzzz!!"}');
select pg_temp.check((select status = 'pending' and joined_invite_id is not null from members where email = 'inv1@members.invalid'), 'plain invite: pending, invite recorded');
select pg_temp.check((select status = 'approved' and approved_at is not null and approved_by is not null from members where email = 'inv2@members.invalid'), 'auto invite: approved');
select pg_temp.check((select role = 'member' from membership_roles r join members m on m.id = r.member_id where m.email = 'inv2@members.invalid'), 'auto invite: member role');
select pg_temp.check((select count(*) from notifications n join members m on m.id = n.member_id where m.email = 'inv2@members.invalid') = 1, 'auto invite: welcome notice');
select pg_temp.check((select status = 'pending' and joined_invite_id is null from members where email = 'inv3@members.invalid'), 'revoked invite: pending, signup still works');
select pg_temp.check((select status = 'pending' from members where email = 'inv4@members.invalid'), 'garbage code: pending, signup still works');

-- 최대 인원 2명: 세 번째는 승인 대기
insert into auth.users(email, raw_user_meta_data)
select 'inv5@members.invalid', jsonb_build_object('name', '두번째', 'privacy_consent', true, 'invite_code', code) from inv where k = 'auto';
insert into auth.users(email, raw_user_meta_data)
select 'inv6@members.invalid', jsonb_build_object('name', '세번째', 'privacy_consent', true, 'invite_code', code) from inv where k = 'auto';
select pg_temp.check((select status from members where email = 'inv5@members.invalid') = 'approved', 'second use approved');
select pg_temp.check((select status from members where email = 'inv6@members.invalid') = 'pending', 'over max uses: pending');
select pg_temp.check((select use_count from member_invites where code = (select code from inv where k = 'auto')) = 2, 'use count stops at max');

-- 기한 지남
update member_invites set expires_at = now() - interval '1 minute' where code = (select code from inv where k = 'plain');
insert into auth.users(email, raw_user_meta_data)
select 'inv7@members.invalid', jsonb_build_object('name', '만료', 'privacy_consent', true, 'invite_code', code) from inv where k = 'plain';
select pg_temp.check((select joined_invite_id is null from members where email = 'inv7@members.invalid'), 'expired invite not applied');

-- 본인이 가입 경로를 바꿀 수 없다
insert into inv select 'id', id::text from member_invites limit 1;
select pg_temp.login('gina@x.com');
select pg_temp.expect_error($$update members set joined_invite_id = (select code::uuid from inv where k = 'id') where user_id = auth.uid()$$, 'member cannot edit joined_invite_id');

select '회원 초대 링크 시나리오 통과';
