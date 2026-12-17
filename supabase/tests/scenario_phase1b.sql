-- 공지·행사·건의·투표 화면이 하는 DB 동작 검증 (scenario.sql 이후 실행)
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

-- 새 일반회원 frank
reset role;
insert into auth.users(email, raw_user_meta_data) values ('frank@x.com','{"name":"정프랭","privacy_consent":true}');
select pg_temp.login('alice@x.com');
select approve_member(id) from members where email='frank@x.com';

-- 공지: 관리자 작성·수정·보관
select pg_temp.login('bob@x.com');
insert into notices(title, body, is_pinned) values ('총회 안내', '12월 20일', true);
update notices set body = '12월 21일로 변경' where title = '총회 안내';
update notices set deleted_at = now() where title = '첫 공지';
select pg_temp.login('frank@x.com');
select pg_temp.check((select count(*) from notices where deleted_at is null) = 1, 'member sees only active notices');
select pg_temp.check((select count(*) from notices) = 1, 'soft-deleted notice hidden from member');

-- 행사: 참석 신청 upsert(INSERT ... ON CONFLICT DO UPDATE), 취소
reset role;
insert into events(title, starts_at, rsvp_deadline) values ('신년회', now() + interval '20 days', now() + interval '10 days');
insert into events(title, starts_at, rsvp_deadline) values ('마감된모임', now() + interval '5 days', now() - interval '1 day');
select pg_temp.login('frank@x.com');
insert into event_attendees(event_id, member_id, status, guest_count)
  select id, current_member_id(), 'maybe', 0 from events where title='신년회'
  on conflict (event_id, member_id) do update set status = excluded.status, guest_count = excluded.guest_count;
insert into event_attendees(event_id, member_id, status, guest_count)
  select id, current_member_id(), 'attending', 2 from events where title='신년회'
  on conflict (event_id, member_id) do update set status = excluded.status, guest_count = excluded.guest_count;
select pg_temp.check((select status = 'attending' and guest_count = 2 from event_attendees a join events e on e.id=a.event_id where e.title='신년회' and member_id=current_member_id()), 'rsvp upsert updates');
select pg_temp.expect_error($$insert into event_attendees(event_id, member_id) select id, current_member_id() from events where title='마감된모임'$$, 'rsvp after deadline');
delete from event_attendees where member_id = current_member_id() and event_id = (select id from events where title='신년회');
select pg_temp.check((select count(*) from event_attendees where member_id=current_member_id()) = 0, 'rsvp cancel');
select pg_temp.expect_error($$insert into events(title, starts_at) values ('x', now())$$, 'member creates event');

-- 건의: 회원 작성, 다른 회원은 못 봄, 관리자 답변, 감사는 답변 불가
insert into suggestions(title, body) values ('회비 계좌', '카카오뱅크도 받아주세요');
update suggestions set body = '수정' ;  -- no update policy → 0 rows
select pg_temp.check((select body from suggestions where title='회비 계좌') = '카카오뱅크도 받아주세요', 'member cannot edit after submit');
select pg_temp.login('alice@x.com');
select pg_temp.check((select count(*) from suggestions where title='회비 계좌') = 1, 'admin sees suggestion');
update suggestions set status='answered', answer='검토하겠습니다', answered_by=current_member_id(), answered_at=now() where title='회비 계좌';
select pg_temp.login('carol@x.com');
update suggestions set answer='감사 수정' where title='회비 계좌';
select pg_temp.check((select answer from suggestions where title='회비 계좌') = '검토하겠습니다', 'auditor cannot answer');
select pg_temp.login('frank@x.com');
select pg_temp.check((select answer from suggestions where title='회비 계좌') = '검토하겠습니다', 'author sees answer');

-- 투표: 관리자 생성(insert ... returning), 선택지, 회원 투표·재투표, 마감
select pg_temp.login('bob@x.com');
with p as (insert into polls(title, allow_multiple) values ('회식 메뉴', true) returning id)
insert into poll_options(poll_id, label, sort_order) select p.id, x, n from p, unnest(array['한식','중식','일식']) with ordinality u(x,n);
select pg_temp.login('frank@x.com');
insert into poll_votes(poll_id, option_id, member_id) select poll_id, id, current_member_id() from poll_options where label in ('한식','일식');
select pg_temp.check((select sum(votes) from get_poll_results((select id from polls where title='회식 메뉴'))) = 2, 'multi vote');
delete from poll_votes where member_id = current_member_id() and poll_id = (select id from polls where title='회식 메뉴');
insert into poll_votes(poll_id, option_id, member_id) select poll_id, id, current_member_id() from poll_options where label = '중식';
select pg_temp.check((select votes from get_poll_results((select id from polls where title='회식 메뉴')) where label='중식') = 1, 're-vote');
select pg_temp.login('bob@x.com');
update polls set ends_at = now() where title='회식 메뉴';
select pg_temp.check((select count(*) from poll_votes) = 0, 'anonymous poll votes hidden from admin');
select pg_temp.login('frank@x.com');
select pg_temp.expect_error($$delete from poll_votes where member_id = current_member_id() and poll_id = (select id from polls where title='회식 메뉴')$$, 'change vote after close');
reset role;
select '추가 시나리오 통과' as result;
