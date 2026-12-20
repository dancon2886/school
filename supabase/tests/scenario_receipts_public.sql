-- 영수증 회원 공개 검증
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

select pg_temp.login('bob@x.com');
insert into transactions (occurred_at, direction, amount, counterparty_name, category) values ('2031-02-01 10:00+09', 'expense', 50000, '공개테스트상점', '운영비');
insert into transaction_receipts (transaction_id, storage_path, file_name, amount)
  select id, 'txn/' || id || '/' || x || '.jpg', x || '.jpg', 25000 from transactions, (values ('a'), ('b')) v(x) where counterparty_name = '공개테스트상점';
update transaction_receipts set deleted_at = now() where storage_path like '%/b.jpg';
reset role;
create temp table tx as select id from transactions where counterparty_name = '공개테스트상점';
grant select on tx to authenticated;
insert into storage.objects (bucket_id, name) select 'receipts', storage_path from transaction_receipts r join transactions t on t.id = r.transaction_id where t.counterparty_name = '공개테스트상점';
insert into storage.objects (bucket_id, name) values ('imports', 'x.csv');

select pg_temp.check((select receipts_public from org_settings), 'public by default');
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from transaction_receipts where storage_path like 'txn/%/a.jpg' and file_name = 'a.jpg') >= 1, 'member sees receipt when public');
select pg_temp.check((select count(*) from transaction_receipts where file_name = 'b.jpg') = 0, 'member cannot see deleted receipt');
select pg_temp.check((select count(*) from storage.objects where bucket_id = 'receipts' and name like '%/a.jpg') >= 1, 'member reads receipt file');
select pg_temp.check((select count(*) from storage.objects where bucket_id = 'receipts' and name like '%/b.jpg') = 0, 'member cannot read deleted receipt file');
select pg_temp.check((select count(*) from storage.objects where bucket_id = 'imports') = 0, 'member cannot read bank files');
select pg_temp.expect_error($$insert into transaction_receipts (transaction_id, storage_path, file_name) select id, 'txn/' || id || '/c.jpg', 'c.jpg' from tx$$, 'member cannot upload');
with u as (update transaction_receipts set amount = 1 returning 1) select pg_temp.check(count(*) = 0, 'member cannot edit receipts') from u;

-- 끄면 운영진만
select pg_temp.login('bob@x.com');
update org_settings set receipts_public = false where id;
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from transaction_receipts) = 0, 'hidden from member when off');
select pg_temp.check((select count(*) from storage.objects where bucket_id = 'receipts') = 0, 'files hidden when off');
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from transaction_receipts where file_name = 'b.jpg' and transaction_id in (select id from tx)) = 1, 'auditor sees deleted too');

-- 켜도 수입·지출 메뉴가 운영진 전용이면 안 보임
select pg_temp.login('bob@x.com');
update org_settings set receipts_public = true where id;
update menu_settings set visibility = 'staff' where menu_key = 'finance';
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from transaction_receipts) = 0, 'hidden when finance staff-only');
select pg_temp.login('bob@x.com');
update menu_settings set visibility = 'all' where menu_key = 'finance';
reset role;
select '영수증 공개 시나리오 통과';
