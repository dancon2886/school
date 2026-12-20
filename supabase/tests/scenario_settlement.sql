-- 올해 결산 검증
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

create temp table s (k text primary key, v jsonb);
grant all on s to authenticated;

select pg_temp.login('bob@x.com');
insert into events (title, starts_at) values ('2030 송년회', '2030-12-10 18:00+09');
insert into transactions (occurred_at, direction, amount, counterparty_name, balance_after, category, member_id) values
  ('2030-01-05 10:00+09', 'income', 100000, '윤지나', 1100000, '회비', (select id from members where email='gina@x.com')),
  ('2030-03-01 10:00+09', 'expense', 30000, '꽃집', 1070000, '경조사', null),
  ('2030-12-10 20:00+09', 'expense', 200000, '맛있는식당', 870000, '행사비', null),
  ('2030-12-11 09:00+09', 'income', 150000, '박철수', 1020000, null, null);
update transactions set event_id = (select id from events where title='2030 송년회') where occurred_at >= '2030-12-10' and occurred_at < '2031-01-01';
insert into transaction_receipts (transaction_id, storage_path, file_name, amount)
  select id, 'txn/' || id || '/a.jpg', 'a.jpg', 200000 from transactions where counterparty_name = '맛있는식당' and occurred_at >= '2030-01-01';
insert into s select 'staff', get_year_settlement(2030);
reset role;

select pg_temp.check((select (v->>'opening_balance')::bigint = coalesce(
    (select balance_after from transactions where deleted_at is null and balance_after is not null and occurred_at < '2030-01-01 00:00+09' order by occurred_at desc, created_at desc, id desc limit 1), 1000000) from s where k='staff'), 'opening balance');
select pg_temp.check((select (v->>'income')::bigint = 250000 and (v->>'expense')::bigint = 230000 and (v->>'income_count')::int = 2 and (v->>'expense_count')::int = 2 from s where k='staff'), 'income/expense totals');
select pg_temp.check((select (v->>'bank_balance')::bigint = 1020000 from s where k='staff'), 'bank balance at year end');
select pg_temp.check((select v->'categories' @> '[{"direction":"income","category":"미분류","amount":150000}]' and v->'categories' @> '[{"direction":"expense","category":"행사비","amount":200000,"count":1}]' from s where k='staff'), 'categories');
select pg_temp.check((select v->'events' @> '[{"title":"2030 송년회","income":150000,"expense":200000}]' from s where k='staff'), 'per-event totals');
select pg_temp.check((select v->'top_expenses'->0->>'counterparty' = '맛있는식당' and (v->'top_expenses'->0->>'has_receipt')::boolean and not (v->'top_expenses'->1->>'has_receipt')::boolean from s where k='staff'), 'top expenses with receipt flag');
select pg_temp.check((select v->'receipts' = '{"expense_count":2,"with_receipt":1}' from s where k='staff'), 'receipt counts');
select pg_temp.check((select v->'dues' ? 'unpaid_total' and v->'lock' = 'null'::jsonb from s where k='staff'), 'dues block and no lock');

-- 일반회원: 통계 메뉴가 공개면 볼 수 있음
select pg_temp.login('gina@x.com');
insert into s select 'member', get_year_settlement(2030);
reset role;
select pg_temp.check((select (v->>'income')::bigint = 250000 from s where k='member'), 'member sees settlement when reports open');

-- 통계를 운영진 전용으로 바꾸면 일반회원은 못 봄
select pg_temp.login('bob@x.com');
update menu_settings set visibility = 'staff' where menu_key = 'reports';
select pg_temp.login('gina@x.com');
select pg_temp.expect_error($$select get_year_settlement(2030)$$, 'member blocked when reports staff-only');
select pg_temp.login('carol@x.com');
select pg_temp.check((get_year_settlement(2030)->>'expense')::bigint = 230000, 'auditor still sees');
select pg_temp.login('bob@x.com');
update menu_settings set visibility = 'all' where menu_key = 'reports';
select pg_temp.expect_error($$select get_year_settlement(1800)$$, 'bad year');
reset role;
set role anon;
select pg_temp.expect_error($$select get_year_settlement(2030)$$, 'anon blocked');
reset role;
select '올해 결산 시나리오 통과';
