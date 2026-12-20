-- 영수증·증빙 첨부 검증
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

select pg_temp.login('alice@x.com');
update menu_settings set visibility = 'all' where menu_key = 'finance';
reset role;
create temp table t (k text primary key, id uuid);
grant all on t to authenticated;

select pg_temp.login('bob@x.com');
with n as (insert into transactions (occurred_at, direction, amount, counterparty_name, category, description, source)
  values ('2028-03-01T12:00:00+09:00', 'expense', 50000, '맛있는식당', '행사비', '영수증 시험', 'manual') returning id) insert into t select 'x', id from n;
with n as (insert into transactions (occurred_at, direction, amount, counterparty_name, category, source)
  values ('2028-03-02T12:00:00+09:00', 'expense', 7000, '문구점', '운영비', 'manual') returning id) insert into t select 'y', id from n;
insert into transaction_receipts (transaction_id, storage_path, file_name, amount, vendor)
  values ((select id from t where k='x'), 'txn/' || (select id from t where k='x') || '/a.jpg', 'a.jpg', 30000, '맛있는식당');
insert into transaction_receipts (transaction_id, storage_path, amount)
  values ((select id from t where k='x'), 'txn/' || (select id from t where k='x') || '/b.jpg', 20000);
select pg_temp.check((select uploaded_by from transaction_receipts where storage_path like '%/a.jpg') = current_member_id(), 'uploader stamped');
select pg_temp.expect_error($$insert into transaction_receipts (transaction_id, storage_path) values ((select id from t where k='x'), 'txn/' || (select id from t where k='y') || '/c.jpg')$$, 'path must match transaction');
select pg_temp.expect_error($$insert into transaction_receipts (transaction_id, storage_path, amount) values ((select id from t where k='x'), 'txn/' || (select id from t where k='x') || '/d.jpg', -1)$$, 'negative amount');
select pg_temp.check((select receipt_count = 2 and receipt_total = 50000 from get_transactions_public() where id = (select id from t where k='x')), 'count and total');
select pg_temp.check((select receipt_count = 0 and receipt_total is null from get_transactions_public() where id = (select id from t where k='y')), 'no receipt');

select pg_temp.login('gina@x.com');
-- 20270101 이후에는 '영수증 공개'가 꺼져 있을 때만 회원에게 숨김
reset role;
update org_settings set receipts_public = false where id;
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from transaction_receipts) = 0, 'member cannot see receipt rows when not public');
select pg_temp.check((select receipt_count from get_transactions_public() where id = (select id from t where k='x')) = 2, 'member sees receipt count');
select pg_temp.expect_error($$insert into transaction_receipts (transaction_id, storage_path) values ((select id from t where k='y'), 'txn/' || (select id from t where k='y') || '/m.jpg')$$, 'member cannot upload');

reset role;
update org_settings set receipts_public = true where id;
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from transaction_receipts where transaction_id = (select id from t where k='x')) = 2, 'auditor sees receipts');
update transaction_receipts set amount = 1 where storage_path like '%/a.jpg';
select pg_temp.check((select amount from transaction_receipts where storage_path like '%/a.jpg') = 30000, 'auditor cannot edit');

select pg_temp.login('bob@x.com');
update transaction_receipts set amount = 25000, vendor = '식당' where storage_path like '%/b.jpg';
select pg_temp.expect_error($$update transaction_receipts set storage_path = 'txn/' || transaction_id || '/zz.jpg' where storage_path like '%/b.jpg'$$, 'path cannot change');
select pg_temp.expect_error($$update transaction_receipts set transaction_id = (select id from t where k='y') where storage_path like '%/b.jpg'$$, 'transaction cannot change');
update transaction_receipts set deleted_at = now() where storage_path like '%/b.jpg';
select pg_temp.check((select receipt_count = 1 and receipt_total = 30000 from get_transactions_public() where id = (select id from t where k='x')), 'deleted receipt not counted');
select pg_temp.expect_error($$update transaction_receipts set deleted_at = null where storage_path like '%/b.jpg'$$, 'cannot undelete');
delete from transaction_receipts;
select pg_temp.check((select count(*) from transaction_receipts) = 2, 'hard delete not allowed');
reset role;
select pg_temp.check(exists(select 1 from audit_logs where table_name = 'transaction_receipts'), 'audit logged');
select '영수증 시나리오 통과';
