-- 운영진 넘겨주기 검증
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

create or replace function pg_temp.role_of(p_email text) returns text language sql as $$
  select coalesce(r.role::text, 'member') from members m left join membership_roles r on r.member_id = m.id where m.email = p_email $$;
grant execute on function pg_temp.role_of(text) to authenticated;
create temp table h (k text primary key, id uuid);
grant all on h to authenticated;

select pg_temp.login('gina@x.com');
select pg_temp.expect_error($$select start_handover((select id from members where email='hank@x.com'))$$, 'member cannot start');

select pg_temp.login('bob@x.com');
select pg_temp.expect_error($$select start_handover((select id from members where email='carol@x.com'))$$, 'cannot hand to staff');
select pg_temp.expect_error($$select start_handover((select id from members where email='bob@x.com'))$$, 'cannot hand to self');
select pg_temp.expect_error($$select start_handover((select id from members where user_id is null and status='approved' limit 1))$$, 'cannot hand to offline member');
insert into h select 'b2h', start_handover((select id from members where email='hank@x.com'), '통장은 농협, 체크카드는 총무 보관', false);
select pg_temp.expect_error($$select start_handover((select id from members where email='gina@x.com'))$$, 'one pending at a time');
reset role;
select pg_temp.check((select step_down and role = 'admin' and snapshot ? 'balance' and snapshot ? 'unpaid_total' and note like '통장은%' from role_handovers where id = (select id from h where k='b2h')), 'admin forced to step down, snapshot saved');
select pg_temp.check(exists (select 1 from notifications n join members m on m.id = n.member_id where m.email='hank@x.com' and n.title = '운영진 역할 인수 요청'), 'receiver notified');

select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from role_handovers) = 0, 'others cannot see handover');
select pg_temp.expect_error($$select accept_handover((select id from h where k='b2h'))$$, 'only receiver accepts');
select pg_temp.login('hank@x.com');
select pg_temp.check((select count(*) from role_handovers where id = (select id from h where k='b2h')) = 1, 'receiver sees handover');
select pg_temp.check(accept_handover((select id from h where k='b2h')) = 'accepted', 'accept returns accepted');
reset role;
select pg_temp.check(pg_temp.role_of('hank@x.com') = 'admin' and pg_temp.role_of('bob@x.com') = 'member', 'roles moved');
select pg_temp.check((select status = 'accepted' from role_handovers where id = (select id from h where k='b2h')), 'status accepted');
select pg_temp.check(exists (select 1 from audit_logs where table_name = 'membership_roles' and new_data->>'role' = 'admin' and record_id is not null), 'role change audited');

-- 거절
select pg_temp.login('hank@x.com');
insert into h select 'h2g', start_handover((select id from members where email='gina@x.com'), null);
select pg_temp.login('gina@x.com');
select decline_handover((select id from h where k='h2g'), '바빠서요');
reset role;
select pg_temp.check((select status = 'declined' and decided_note = '바빠서요' from role_handovers where id = (select id from h where k='h2g')) and pg_temp.role_of('hank@x.com') = 'admin', 'declined keeps roles');

-- 취소
select pg_temp.login('hank@x.com');
insert into h select 'h2g2', start_handover((select id from members where email='gina@x.com'));
select cancel_handover((select id from h where k='h2g2'));
select pg_temp.login('gina@x.com');
select pg_temp.expect_error($$select accept_handover((select id from h where k='h2g2'))$$, 'cannot accept cancelled');

-- 넘기는 사람 역할이 바뀌면 자동 취소
select pg_temp.login('hank@x.com');
insert into h select 'stale', start_handover((select id from members where email='gina@x.com'));
select pg_temp.login('alice@x.com');
select set_member_role((select id from members where email='hank@x.com'), 'member');
select pg_temp.login('gina@x.com');
select pg_temp.check(accept_handover((select id from h where k='stale')) = 'cancelled', 'stale handover returns cancelled');
reset role;
select pg_temp.check((select status = 'cancelled' from role_handovers where id = (select id from h where k='stale')), 'stale auto-cancelled');
select pg_temp.check(pg_temp.role_of('gina@x.com') = 'member', 'no role given on stale');

-- 최고관리자는 남기를 고를 수 있다
select pg_temp.login('alice@x.com');
insert into h select 'a2g', start_handover((select id from members where email='gina@x.com'), null, false);
select pg_temp.login('gina@x.com');
select accept_handover((select id from h where k='a2g'));
reset role;
select pg_temp.check(pg_temp.role_of('gina@x.com') = 'super_admin' and pg_temp.role_of('alice@x.com') = 'super_admin', 'super admin kept role');

-- 원래대로 돌려 두기(뒤 시나리오를 위해)
select pg_temp.login('alice@x.com');
select set_member_role((select id from members where email='gina@x.com'), 'member');
select set_member_role((select id from members where email='bob@x.com'), 'admin');
reset role;
set role anon;
select pg_temp.expect_error($$select start_handover(gen_random_uuid())$$, 'anon blocked');
reset role;
select '운영진 넘겨주기 시나리오 통과';
