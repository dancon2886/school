-- 메뉴 공개 범위 설정 검증 (scenario.sql, scenario_phase1b.sql 이후 실행)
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

-- 기본값
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from menu_settings) = 10, 'member reads menu settings');
update menu_settings set visibility = 'all' where menu_key = 'suggestions';  -- 0 rows (no policy)
select pg_temp.check((select visibility from menu_settings where menu_key='suggestions') = 'staff', 'member cannot change settings');
select pg_temp.check((select count(*) from notices) = 1, 'notices visible (all)');

-- 공지를 관리자 전용으로: 회원·감사 차단, 관리자 가능
select pg_temp.login('bob@x.com');
update menu_settings set visibility = 'admin' where menu_key = 'notices';
select pg_temp.check((select updated_by from menu_settings where menu_key='notices') = current_member_id(), 'updated_by stamped');
select pg_temp.check((select count(*) from notices where deleted_at is null) = 1, 'admin sees admin-only notices');
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from notices) = 0, 'member blocked from admin-only notices');
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from notices where deleted_at is null) = 0, 'auditor blocked from admin-only notices');
update menu_settings set visibility = 'all' where menu_key = 'notices';  -- 감사: 0 rows
select pg_temp.check((select visibility from menu_settings where menu_key='notices') = 'admin', 'auditor cannot change settings');

-- 회계 메뉴는 '관리자만' 불가
select pg_temp.login('bob@x.com');
select pg_temp.expect_error($$update menu_settings set visibility='admin' where menu_key='finance'$$, 'finance admin-only');

-- 행사를 운영진 전용으로: 회원은 조회·참석신청 불가, 감사는 조회 가능
update menu_settings set visibility = 'staff' where menu_key = 'events';
reset role;
select id as eid from events where title = '신년회' \gset
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from events) = 0, 'member blocked from staff-only events');
select pg_temp.expect_error(format('insert into event_attendees(event_id, member_id) values (%L, current_member_id())', :'eid'), 'member rsvp on hidden event');
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from events where deleted_at is null) >= 1, 'auditor sees staff-only events');

-- 투표 비공개 시 결과 함수도 차단
select pg_temp.login('bob@x.com');
update menu_settings set visibility = 'admin' where menu_key = 'polls';
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from get_poll_results((select id from polls limit 1))) = 0, 'poll results hidden');
select pg_temp.check((select count(*) from poll_options) = 0, 'poll options hidden');

-- 건의: 작성 시점 공개 범위 저장
select pg_temp.login('alice@x.com');
update menu_settings set visibility = 'all' where menu_key = 'suggestions';
select pg_temp.login('frank@x.com');
insert into suggestions(title, body, visibility) values ('공개 건의', '모두 보세요', 'admin');
select pg_temp.check((select visibility from suggestions where title='공개 건의') = 'all', 'visibility taken from setting, not client');
reset role;
insert into auth.users(email, raw_user_meta_data) values ('gina@x.com','{"name":"윤지나","privacy_consent":true}');
select pg_temp.login('alice@x.com');
select approve_member(id) from members where email='gina@x.com';
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from suggestions where title='공개 건의') = 1, 'public suggestion visible to others');
select pg_temp.check((select count(*) from suggestions where title='회비 계좌') = 0, 'old private suggestion stays private');
select pg_temp.login('alice@x.com');
update menu_settings set visibility = 'admin' where menu_key = 'suggestions';
select pg_temp.login('gina@x.com');
insert into suggestions(title, body) values ('비밀 건의', '관리자만');
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from suggestions where title='공개 건의') = 1, 'earlier public suggestion still public');
select pg_temp.check((select count(*) from suggestions where title='비밀 건의') = 0, 'admin-only suggestion hidden from members');
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from suggestions where title='비밀 건의') = 0, 'admin-only suggestion hidden from auditor');
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from suggestions where title='비밀 건의') = 1, 'author sees own admin-only suggestion');

-- 회원 명부 운영진 전용: 회원은 본인만, 이름 함수는 동작
select pg_temp.login('alice@x.com');
update menu_settings set visibility = 'staff' where menu_key = 'members';
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from get_member_directory()) = 1 and (select bool_and(is_me) from get_member_directory()), 'directory restricted to self');
select pg_temp.check((select count(*) from get_member_names()) > 3, 'names still available');

-- 회비 공개: 'all' 이면 다른 회원 부과 내역도 조회
select pg_temp.check((select count(*) from dues_assessments) = 0, 'others dues hidden (staff)');
select pg_temp.login('alice@x.com');
update menu_settings set visibility = 'all' where menu_key = 'dues';
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from dues_assessments) > 0, 'others dues visible when all');

-- 사진 파일: 사진첩 비공개면 파일도 차단
select pg_temp.login('alice@x.com');
update menu_settings set visibility = 'admin' where menu_key = 'albums';
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from storage.objects where bucket_id='photos') = 0, 'photo files hidden');
select pg_temp.login('alice@x.com');
update menu_settings set visibility = 'all' where menu_key = 'albums';
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from storage.objects where bucket_id='photos') = 1, 'photo files visible');

-- 감사 로그에 설정 변경 기록
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from audit_logs where table_name='menu_settings') >= 5, 'settings changes audited');
reset role;
select '공개 범위 시나리오 통과' as result;
