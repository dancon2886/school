-- 회원이 올리는 경조사 검증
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
insert into auth.users(email, raw_user_meta_data) values ('hank@x.com','{"name":"한행크","privacy_consent":true}');
select pg_temp.login('alice@x.com');
select approve_member(id) from members where email='hank@x.com';
reset role;
create temp table c (k text primary key, id uuid);
grant all on c to authenticated;

set role anon;
select pg_temp.expect_error($$select submit_condolence('wedding', '익명 소식')$$, 'anon cannot submit');
reset role;

select pg_temp.login('gina@x.com');
insert into c values ('a', submit_condolence('funeral', '윤지나 회원 부친상', (select id from members where email='gina@x.com'), '2027-01-10', '○○병원 장례식장', '조문 안내'));
select pg_temp.check((select status from condolences where id=(select id from c where k='a')) = 'pending', 'member post is pending');
select pg_temp.check((select support_amount is null from condolences where id=(select id from c where k='a')), 'no support amount from member');
select pg_temp.expect_error($$select publish_condolence((select id from c where k='a'))$$, 'member cannot publish');
update condolences set status = 'published' where id = (select id from c where k='a');
select pg_temp.expect_error($$insert into condolences (kind, title) values ('other', '직접 넣기')$$, 'member cannot insert directly');
select pg_temp.expect_error($$select submit_condolence('other', 'x')$$, 'title too short');

select pg_temp.login('hank@x.com');
select pg_temp.check((select count(*) from condolences where id=(select id from c where k='a')) = 0, 'others cannot see pending');

select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from condolences where id=(select id from c where k='a')) = 1, 'auditor sees pending');

select pg_temp.login('bob@x.com');
select pg_temp.check((select status from condolences where id=(select id from c where k='a')) = 'pending', 'member could not self-publish');
select pg_temp.check(exists(select 1 from notifications where member_id=current_member_id() and title='경조사 소식 확인 요청'), 'admin notified');
select pg_temp.check(publish_condolence((select id from c where k='a')) = (select count(*)::int from members where status='approved' and deleted_at is null and user_id is not null), 'publish notifies all members');
select pg_temp.check(publish_condolence((select id from c where k='a')) = 0, 'no duplicate notifications');
select pg_temp.check((select status from condolences where id=(select id from c where k='a')) = 'published', 'published');

select pg_temp.login('hank@x.com');
select pg_temp.check((select count(*) from condolences where id=(select id from c where k='a')) = 1, 'others see published');
select pg_temp.check(exists(select 1 from notifications where title like '%경조사 소식' and body like '윤지나 회원 부친상 (1월 10일)%'), 'member got notification');

select pg_temp.login('gina@x.com');
select pg_temp.check(exists(select 1 from notifications where title='경조사 소식이 공개되었습니다'), 'submitter told published');
insert into c values ('b', submit_condolence('other', '잘못 올린 소식'));
select pg_temp.login('bob@x.com');
select reject_condolence((select id from c where k='b'), '내용 확인 필요');
select pg_temp.expect_error($$select reject_condolence((select id from c where k='b'))$$, 'cannot reject twice');
select pg_temp.login('gina@x.com');
select pg_temp.check((select status = 'rejected' and reject_reason = '내용 확인 필요' from condolences where id=(select id from c where k='b')), 'submitter sees rejection');
select pg_temp.check(exists(select 1 from notifications where title='경조사 소식이 반려되었습니다' and body like '%내용 확인 필요'), 'submitter told rejected');
select submit_condolence('other', '도배 ' || g) from generate_series(1, 5) g;
select pg_temp.expect_error($$select submit_condolence('other', '여섯 번째')$$, 'pending limit');
select pg_temp.login('hank@x.com');
select pg_temp.check((select count(*) from condolences where status <> 'published') = 0, 'others never see pending or rejected');
reset role;
select '경조사 시나리오 통과';
