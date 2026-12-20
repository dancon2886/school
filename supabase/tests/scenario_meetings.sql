-- 총회·회의록 검증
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
create temp table mt (k text primary key, id uuid);
grant all on mt to authenticated;

-- 관리자: 안건 먼저 올리기
select pg_temp.login('bob@x.com');
insert into mt values ('m', public.save_meeting(null, '{"kind":"general","title":"2027 정기총회","held_on":"2027-01-10","location":"한우집",
  "agendas":[{"title":"2026 결산 승인"},{"title":"회칙 개정(회비 인상)","description":"연회비 5만원 → 6만원"},{"title":"  "}]}'::jsonb));
select pg_temp.check((select count(*) from meeting_agendas where meeting_id = (select id from mt where k = 'm')) = 2, 'blank agenda skipped, 2 saved');

-- 회원: 미리 본다, 못 쓴다
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from meetings where title = '2027 정기총회') = 1, 'member sees planned meeting');
select pg_temp.check((select count(*) from meeting_agendas where meeting_id = (select id from mt where k = 'm')) = 2, 'member sees agendas');
select pg_temp.expect_error($$select public.save_meeting(null, '{"title":"몰래","held_on":"2027-01-01"}'::jsonb)$$, 'member cannot save meeting');
select pg_temp.expect_error($$insert into meetings(title, held_on) values ('직접', '2027-01-01')$$, 'member cannot insert directly');
with u as (update meetings set minutes = '변조' returning 1) select pg_temp.check(count(*) = 0, 'member cannot update meeting') from u;
select pg_temp.login('carol@x.com');
select pg_temp.expect_error($$select public.save_meeting(null, '{"title":"감사","held_on":"2027-01-01"}'::jsonb)$$, 'auditor cannot save meeting');

-- 관리자: 회의 결과 적기 (첫 안건 가결, 둘째 가결, 셋째 새로 추가, 첫째 빼면 숨김)
select pg_temp.login('bob@x.com');
insert into mt select 'a2', id from meeting_agendas where meeting_id = (select id from mt where k = 'm') and sort_order = 2;
select public.save_meeting((select id from mt where k = 'm'), jsonb_build_object(
  'kind', 'general', 'title', '2027 정기총회', 'held_on', '2027-01-10', 'attendees', '25', 'status', 'done',
  'minutes', '개회 … 폐회',
  'agendas', jsonb_build_array(
    jsonb_build_object('id', (select id from mt where k = 'a2'), 'title', '회칙 개정(회비 인상)', 'result', 'approved', 'votes_for', '20', 'votes_against', '2', 'votes_abstain', '3'),
    jsonb_build_object('title', '새 임원 선출', 'result', 'approved', 'result_note', '회장 홍길동'))));
select pg_temp.check((select status = 'done' and attendees = 25 from meetings where id = (select id from mt where k = 'm')), 'meeting done with attendees');
select pg_temp.check((select count(*) from meeting_agendas where meeting_id = (select id from mt where k = 'm') and deleted_at is null) = 2, 'removed agenda hidden');
select pg_temp.check((select sort_order = 1 and votes_for = 20 and result = 'approved' from meeting_agendas where id = (select id from mt where k = 'a2')), 'agenda result saved and reordered');

-- 회칙 판을 안건과 연결
select pg_temp.check(public.save_bylaws('회칙', '제1조 … 연회비 6만원', '2027-02-01', '2027 정기총회 의결', (select id from mt where k = 'a2')) > 0, 'bylaws saved with agenda');
select pg_temp.check((select agenda_id = (select id from mt where k = 'a2') from bylaws_versions order by version desc limit 1), 'bylaws version linked to agenda');
select pg_temp.expect_error($$select public.save_bylaws('회칙', 'x', null, null, gen_random_uuid())$$, 'unknown agenda rejected');
select pg_temp.check(public.save_bylaws('회칙', '안건 없이') > 0, 'bylaws still saves without agenda');

-- 회원은 숨긴 안건을 못 본다, 지운 회의도 못 본다
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from meeting_agendas where meeting_id = (select id from mt where k = 'm')) = 2, 'member does not see hidden agenda');
select pg_temp.login('bob@x.com');
select public.delete_meeting((select id from mt where k = 'm'));
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from meetings where id = (select id from mt where k = 'm')) = 0, 'member does not see deleted meeting');
select pg_temp.check((select count(*) from meeting_agendas where meeting_id = (select id from mt where k = 'm')) = 0, 'member does not see agendas of deleted meeting');
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from meetings where id = (select id from mt where k = 'm')) = 1, 'auditor still sees deleted meeting');
reset role;
select pg_temp.check((select count(*) from audit_logs where table_name in ('meetings', 'meeting_agendas')) >= 4, 'meeting changes audited');

select '총회·회의록 시나리오 통과';
