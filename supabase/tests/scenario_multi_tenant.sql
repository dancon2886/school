-- 여러 모임(멀티 테넌트) 격리 검증: 모임 A(기존) · 모임 B(새로 만든 것)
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
grant execute on all functions in schema pg_temp to authenticated, anon;
create temp table o (k text primary key, id uuid, code text);
grant all on o to authenticated, anon;
insert into o (k, id) select 'A', id from public.orgs;

-- 0) 서버 함수 소유자: RLS 를 건너뛰는 것은 정해진 목록뿐
select pg_temp.check((select count(*) from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prosecdef
     and pg_get_userbyid(p.proowner) <> 'app_definer'
     and p.proname not in ('_uid', '_single_org', 'current_org_id', '_x_digest', '_x_random_bytes',
       'audit_row_change', '_apply_invite', 'handle_new_user', 'apply_member_invite', 'handle_deleted_user',
       '_anonymize_member', 'admin_reset_password', 'complete_social_signup', 'get_member_invite',
       'get_dues_by_link', 'bootstrap_super_admin', '_seed_org', '_set_active_org', '_consent_ok',
       'create_org', 'my_orgs', 'set_active_org', 'join_org_by_invite', '_run_auto_monthly_dues_all')
     and coalesce(obj_description(p.oid, 'pg_proc'), '') not like 'tenant:bypass%') = 0,
  'only whitelisted definer functions bypass RLS');
select pg_temp.check((select count(*) from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
   and c.relname not in ('orgs', 'user_prefs', 'lunar_months')
   and not exists (select 1 from pg_policies p where p.tablename = c.relname and p.policyname = 'org_isolation')) = 0,
  'every table has org isolation policy');

-- 1) 모임이 하나일 때 가입 → 그 모임(승인 대기)
insert into auth.users(email, raw_user_meta_data) values ('olive@x.com', '{"name":"올리브","privacy_consent":"true"}');
select pg_temp.check((select count(*) from public.members where email = 'olive@x.com' and status = 'pending') = 1,
  'single org: signup joins it');

-- 「새 모임 만들기」로 가입하면 기존 모임에 들어가지 않는다
insert into auth.users(email, raw_user_meta_data) values ('rex@x.com', '{"name":"렉스","privacy_consent":"true","new_org":"true"}');
select pg_temp.check((select count(*) from public.members where email = 'rex@x.com') = 0, 'new_org signup joins nothing');

-- 2) 새 모임 만들기
select pg_temp.login('olive@x.com');
select pg_temp.expect_error($$select public.create_org('', 'club')$$, 'empty org name');
select pg_temp.expect_error($$select public.create_org('x', 'nope')$$, 'bad org type');
insert into o (k, id) values ('B', public.create_org('산악회 B', 'club', '올리브', null));
select pg_temp.check(public.current_org_id() = (select id from o where k = 'B'), 'creator now views new org');
select pg_temp.check((select count(*) from public.my_orgs()) = 2, 'my_orgs lists both');
select pg_temp.check((select is_current from public.my_orgs() where org_id = (select id from o where k = 'B')), 'my_orgs marks current');
select pg_temp.check(public.is_super_admin(), 'creator is super admin of new org');
select pg_temp.check((select count(*) from public.members) = 1, 'new org has only creator');
select pg_temp.check((select org_name || '/' || member_word from public.org_settings) = '산악회 B/회원', 'org settings seeded');
select pg_temp.check((select count(*) from public.dues_types) = 3, 'dues types seeded');
select pg_temp.check((select count(*) from public.menu_settings) = 10, 'menu settings seeded');
select pg_temp.check((select count(*) from public.org_private_settings) = 1, 'private settings seeded');
select pg_temp.check((select count(*) from public.get_member_directory()) = 1, 'directory shows only own org');
select pg_temp.check((select count(*) from public.notices) = 0, 'no notices from other org');
insert into public.notices (title, body) values ('B 공지', 'B 모임만');
update o set code = public.create_member_invite('B 단톡', true, 30, null) where k = 'B';
insert into public.albums (title) values ('B 앨범');
insert into o (k, id) select 'albumB', id from public.albums where title = 'B 앨범';
insert into storage.objects (bucket_id, name) select 'photos', id || '/b.jpg' from o where k = 'albumB';
select pg_temp.check((select count(*) from storage.objects) = 1, 'B sees only own files');

-- 모임 바꾸기
select public.set_active_org((select id from o where k = 'A'));
select pg_temp.check(public.current_org_id() = (select id from o where k = 'A'), 'switch to org A');
select pg_temp.check(not public.is_approved(), 'pending in org A');
select pg_temp.expect_error($$select public.set_active_org(gen_random_uuid())$$, 'cannot switch to unknown org');
select public.set_active_org((select id from o where k = 'B'));

-- 3) 모임 A 운영진은 B 를 못 보고 못 바꾼다
select pg_temp.login('alice@x.com');
select pg_temp.check(public.current_org_id() = (select id from o where k = 'A'), 'alice views org A');
select pg_temp.check((select count(*) from public.notices where title = 'B 공지') = 0, 'A cannot read B notice');
select pg_temp.check((select count(*) from public.members where org_id = (select id from o where k = 'B')) = 0, 'A cannot read B members');
select pg_temp.check((select count(*) from public.org_settings) = 1 and (select org_name from public.org_settings) <> '산악회 B', 'A sees only own settings');
select pg_temp.check((select count(*) from public.member_invites where org_id = (select id from o where k = 'B')) = 0, 'A cannot read B invites');
select pg_temp.check((select count(*) from storage.objects where name = (select id || '/b.jpg' from o where k = 'albumB')) = 0, 'A cannot read B files');
select pg_temp.expect_error($$insert into storage.objects (bucket_id, name) select 'photos', id || '/x.jpg' from o where k = 'albumB'$$, 'A cannot upload into B album');
select pg_temp.expect_error($$insert into public.notices (org_id, title, body) values ((select id from o where k = 'B'), '침입', 'x')$$, 'A cannot insert into B');
update public.notices set title = '바꿈' where org_id = (select id from o where k = 'B');
select pg_temp.expect_error($$select public.set_member_role((select id from public.members where email = 'olive@x.com' and org_id = (select id from o where k = 'B')), 'member')$$, 'A cannot change B roles');
select pg_temp.expect_error($$select public.admin_withdraw_member((select m.id from public.members m, o where m.email = 'olive@x.com' and o.k = 'B' and m.org_id = o.id))$$, 'A cannot withdraw B member');
-- 스스로 모임 값을 바꿔 끼워도 무시
select set_config('app.org_id', (select id::text from o where k = 'B'), false);
select pg_temp.check(public.current_org_id() = (select id from o where k = 'A'), 'forged app.org_id ignored');
select set_config('app.org_id', '', false);
select pg_temp.check((select count(*) from public.my_orgs()) = 1, 'alice in one org');
reset role;
select pg_temp.check((select title from public.notices where org_id = (select id from o where k = 'B')) = 'B 공지', 'B notice untouched');
select pg_temp.check((select role from public.membership_roles r join public.members m on m.id = r.member_id
                       where m.email = 'olive@x.com' and m.org_id = (select id from o where k = 'B')) = 'super_admin', 'B role untouched');

-- 감사: 자기 모임 기록만
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from public.audit_logs where org_id = (select id from o where k = 'B')) = 0, 'A auditor cannot read B audit');

-- 4) 로그인 없이: 모임이 여럿이면 모임 정보 없음, 초대 링크는 그 모임 이름
reset role;
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select pg_temp.check((select count(*) from public.org_settings) = 0, 'anon: no default org once several');
select pg_temp.check((public.get_member_invite((select code from o where k = 'B')) ->> 'org_name') = '산악회 B', 'invite preview shows its org');
reset role;

-- 5) 모임이 여럿일 때 초대 없이 가입 → 회원 행 없음 → 초대 링크로 들어가기
insert into auth.users(email, raw_user_meta_data) values ('pat@x.com', '{"name":"패트","privacy_consent":"true"}');
select pg_temp.check((select count(*) from public.members where email = 'pat@x.com') = 0, 'multi org: plain signup joins nothing');
select pg_temp.login('pat@x.com');
select pg_temp.check(public.current_org_id() is null, 'no org for unjoined user');
select pg_temp.check((select count(*) from public.members) = 0 and (select count(*) from public.notices) = 0, 'unjoined user sees nothing');
select pg_temp.expect_error($$select public.join_org_by_invite('nope1234')$$, 'bad invite code');
select pg_temp.check(public.join_org_by_invite((select code from o where k = 'B')) = (select id from o where k = 'B'), 'join by invite');
select pg_temp.check(public.is_approved(), 'auto-approve invite');
select pg_temp.check((select count(*) from public.notices where title = 'B 공지') = 1, 'joined member reads B notice');

-- 초대 링크로 가입
reset role;
insert into auth.users(email, raw_user_meta_data)
select 'quinn@x.com', jsonb_build_object('name', '퀸', 'privacy_consent', 'true', 'invite_code', code) from o where k = 'B';
select pg_temp.check((select org_id = (select id from o where k = 'B') and status = 'approved' from public.members where email = 'quinn@x.com'),
  'signup with invite joins that org');

-- 6) 한 사람이 두 모임: alice 가 B 에 들어가도 B 에서는 일반 회원
select pg_temp.login('alice@x.com');
select public.join_org_by_invite((select code from o where k = 'B'));
select pg_temp.check((select count(*) from public.my_orgs()) = 2, 'alice now in two orgs');
select pg_temp.check(public.current_org_id() = (select id from o where k = 'B'), 'joined org becomes current');
select pg_temp.check(not public.is_admin(), 'alice is plain member in B');
select pg_temp.expect_error($$select public.create_member_invite('x')$$, 'alice cannot admin B');
select pg_temp.check((select count(*) from public.get_member_directory()) = 4, 'B directory: olive pat quinn alice');
-- B 에서만 탈퇴: 계정과 A 회원 자격은 남는다
select public.withdraw_membership();
select pg_temp.check(public.current_org_id() = (select id from o where k = 'A'), 'after leaving B, back to A');
select pg_temp.check(public.is_super_admin(), 'alice still super admin of A');
reset role;
select pg_temp.check((select count(*) from auth.users where email = 'alice@x.com') = 1, 'account kept when other memberships remain');

-- 7) 계정 삭제: 들어 있던 모임에서 탈퇴 처리
delete from auth.users where email = 'quinn@x.com';
select pg_temp.check((select count(*) from public.members where status = 'withdrawn' and org_id = (select id from o where k = 'B')) = 2,
  'deleted account anonymized in its org');

-- 8) 월회비 자동 부과(모든 모임) · 규칙 다시 적용해도 안전
select public._run_auto_monthly_dues_all();
select public._apply_tenant_rules();
select pg_temp.check((select count(*) from public.dues_types where code = 'annual') = 2, 'same dues code in each org');

-- 9) 만들 수 있는 모임 수 제한
select pg_temp.login('olive@x.com');
select public.create_org('두번째', 'gye');
select public.create_org('세번째', 'other');
select pg_temp.expect_error($$select public.create_org('네번째', 'other')$$, 'org creation limit');
reset role;

-- 10) 모임 삭제(최고관리자만, 이름 확인)
select pg_temp.login('pat@x.com');
select pg_temp.check(public.current_org_id() = (select id from o where k = 'B'), 'pat views B');
select pg_temp.expect_error($$select public.delete_org('산악회 B')$$, 'plain member cannot delete org');
select pg_temp.login('olive@x.com');
select public.set_active_org((select id from o where k = 'B'));
select pg_temp.expect_error($$select public.delete_org('산악회')$$, 'wrong name blocks delete');
select public.delete_org('산악회 B');
select pg_temp.check(public.current_org_id() <> (select id from o where k = 'B'), 'deleter moved off deleted org');
select pg_temp.check(not exists (select 1 from public.my_orgs() where org_id = (select id from o where k = 'B')), 'deleted org gone from my_orgs');
select pg_temp.expect_error($$select public.set_active_org((select id from o where k = 'B'))$$, 'cannot switch to deleted org');
select pg_temp.login('pat@x.com');
select pg_temp.check(public.current_org_id() is null, 'member of deleted org has no org');
select pg_temp.check((select count(*) from public.notices) = 0, 'deleted org data hidden');
reset role;
select pg_temp.check((select count(*) from public.members where org_id = (select id from o where k = 'B') and anonymized_at is null) = 0,
  'all members of deleted org anonymized');
select pg_temp.check((select count(*) from auth.users where email in ('olive@x.com', 'pat@x.com')) = 2, 'accounts kept');
select pg_temp.check((select count(*) from public.member_invites where org_id = (select id from o where k = 'B') and revoked_at is null) = 0,
  'invites of deleted org revoked');
select pg_temp.check((public.get_member_invite((select code from o where k = 'B')) ->> 'valid')::boolean = false, 'invite link dead');

-- 시험 모임을 다 지우면 다시 모임 하나: 로그인 전 화면도 그 모임
select pg_temp.login('olive@x.com');
select public.set_active_org(org_id) from public.my_orgs() where org_name = '두번째';
select public.delete_org('두번째');
select public.set_active_org(org_id) from public.my_orgs() where org_name = '세번째';
select public.delete_org('세번째');
reset role;
select pg_temp.check(public._single_org() = (select id from o where k = 'A'), 'back to single org');
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select pg_temp.check((select count(*) from public.org_settings) = 1, 'anon sees the only org again');
reset role;
select pg_temp.login('alice@x.com');
select pg_temp.expect_error($$select public.delete_org('틀린 이름')$$, 'A super admin needs exact name');
select pg_temp.check(public.is_super_admin(), 'A untouched');
reset role;

select '여러 모임 시나리오 통과' as result;
