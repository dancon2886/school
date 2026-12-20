-- 비정기 모임 참석비 정산 검증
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
update menu_settings set visibility = 'all' where menu_key in ('finance', 'events');
insert into events(title, starts_at, fee) values ('정산테스트번개', now() + interval '3 days', 30000);
insert into event_attendees(event_id, member_id, status, guest_count)
select e.id, m.id, 'attending', case when m.email = 'gina@x.com' then 1 else 0 end
  from events e, members m where e.title = '정산테스트번개' and m.email in ('gina@x.com', 'hank@x.com', 'bob@x.com');
insert into transactions(occurred_at, direction, amount, counterparty_name, category, event_id)
select now(), 'expense', 100000, '정산테스트식당', '행사비', id from events where title = '정산테스트번개';
insert into transactions(occurred_at, direction, amount, counterparty_name, category, event_id)
select now(), 'income', 60000, '참가비', '행사비', id from events where title = '정산테스트번개';
create temp table ev as select id from events where title = '정산테스트번개';
grant select on ev to authenticated;

-- 관리자: 받음 표시
select pg_temp.login('bob@x.com');
select public.set_event_fee_paid((select id from ev), (select id from members where email = 'gina@x.com'), 60000);
select public.set_event_fee_paid((select id from ev), (select id from members where email = 'hank@x.com'), 10000);
select pg_temp.check((select (s ->> 'headcount')::int = 4 and (s ->> 'due_total')::bigint = 120000
                         and (s ->> 'paid_total')::bigint = 70000 and (s ->> 'unpaid_members')::int = 2
                         and (s ->> 'unpaid_total')::bigint = 50000
                         and (s ->> 'expense')::bigint = 100000 and (s ->> 'income')::bigint = 60000
                         and jsonb_array_length(s -> 'people') = 3
                       from (select public.get_event_settlement((select id from ev)) s) q), 'admin sees full settlement');
select public.set_event_fee_paid((select id from ev), (select id from members where email = 'hank@x.com'), 0);
select pg_temp.check((select (public.get_event_settlement((select id from ev)) ->> 'paid_total')::bigint = 60000), 'unmark payment');

-- 회원: 합계와 내 것만, 표시는 못 함
select pg_temp.login('gina@x.com');
select pg_temp.check((select jsonb_array_length(s -> 'people') = 0 and (s -> 'me' ->> 'paid')::bigint = 60000
                         and (s -> 'me' ->> 'due')::bigint = 60000 and (s ->> 'headcount')::int = 4
                       from (select public.get_event_settlement((select id from ev)) s) q), 'member sees totals and own status only');
select pg_temp.check((select count(*) from event_fee_payments) = 1, 'member sees only own payment row');
select pg_temp.expect_error($$select public.set_event_fee_paid((select id from ev), (select id from members where email = 'hank@x.com'), 30000)$$, 'member cannot mark paid');
select pg_temp.expect_error($$insert into event_fee_payments(event_id, member_id, amount) select id, current_member_id(), 30000 from ev$$, 'member cannot insert payment');
select pg_temp.login('hank@x.com');
select pg_temp.check((select count(*) from event_fee_payments) = 0, 'other member cannot see gina payment');

-- 감사: 다 보지만 표시는 못 함
select pg_temp.login('carol@x.com');
select pg_temp.check((select jsonb_array_length(public.get_event_settlement((select id from ev)) -> 'people') = 3), 'auditor sees people');
select pg_temp.expect_error($$select public.set_event_fee_paid((select id from ev), (select id from members where email = 'hank@x.com'), 30000)$$, 'auditor cannot mark paid');

-- 참석 취소한 사람의 받음 표시는 따로 보인다
reset role;
update event_attendees set status = 'not_attending' where event_id = (select id from ev) and member_id = (select id from members where email = 'gina@x.com');
select pg_temp.login('bob@x.com');
select pg_temp.check((select jsonb_array_length(s -> 'not_attending_paid') = 1 and (s ->> 'headcount')::int = 2 from (select public.get_event_settlement((select id from ev)) s) q), 'cancelled attendee payment listed');

select '참석비 정산 시나리오 통과';
