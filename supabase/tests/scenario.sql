\set ON_ERROR_STOP 1
\set QUIET 1
-- helpers (test only)
create or replace function pg_temp.login(p_email text) returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claim.sub', coalesce((select id::text from auth.users where email = p_email), ''), false);
  execute 'set role authenticated';
end $$;
create or replace function pg_temp.expect_error(p_sql text, p_label text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    raise notice 'OK (blocked) %: %', p_label, sqlerrm;
    return;
  end;
  raise exception 'FAIL: % should have failed', p_label;
end $$;
create or replace function pg_temp.check(p_cond boolean, p_label text) returns void language plpgsql as $$
begin
  if p_cond is not true then raise exception 'FAIL: %', p_label; end if;
  raise notice 'OK %', p_label;
end $$;
grant execute on all functions in schema pg_temp to authenticated;

-- 1. 동의 없는 가입 거부
select pg_temp.expect_error($$insert into auth.users(email, raw_user_meta_data) values ('x@x.com', '{"name":"엑스"}')$$, 'signup without consent');
-- 2. 가입
insert into auth.users(email, raw_user_meta_data) values
 ('alice@x.com','{"name":"김앨리","privacy_consent":true,"cohort":"30"}'),
 ('bob@x.com','{"name":"박보비","privacy_consent":true,"cohort":"30"}'),
 ('carol@x.com','{"name":"최캐롤","privacy_consent":true,"cohort":"31"}'),
 ('dave@x.com','{"name":"홍길동","privacy_consent":true,"cohort":"31","phone":"010-1111-2222"}'),
 ('eve@x.com','{"name":"이브","privacy_consent":true}');
select pg_temp.check((select count(*) from members where status='pending') = 5, 'members pending created');

-- 3. 승인 전 회원은 아무것도 못 봄
select pg_temp.login('alice@x.com');
select pg_temp.check((select count(*) from members) = 1, 'pending sees only own row');
select pg_temp.check((select count(*) from dues_types) = 0, 'pending sees no dues_types');
select pg_temp.check((select count(*) from get_member_directory()) = 0, 'pending directory empty');
select pg_temp.check((select count(*) from fiscal_periods) = 0, 'pending sees no fiscal');
select pg_temp.expect_error($$select bootstrap_super_admin('alice@x.com')$$, 'bootstrap via API');
select pg_temp.expect_error($$select approve_member((select id from members limit 1))$$, 'pending cannot approve');
reset role;

-- 4. 첫 최고관리자
select bootstrap_super_admin('alice@x.com');
select pg_temp.expect_error($$select bootstrap_super_admin('bob@x.com')$$, 'second bootstrap');

-- 5. 승인 + 역할
select pg_temp.login('alice@x.com');
select pg_temp.check((select count(*) from members where status='pending') = 4, 'super admin sees pending list');
select approve_member(id) from members where email in ('bob@x.com','carol@x.com','dave@x.com');
select reject_member(id, '동문 확인 불가') from members where email = 'eve@x.com';
select set_member_role((select id from members where email='bob@x.com'), 'admin');
select set_member_role((select id from members where email='carol@x.com'), 'auditor');
select pg_temp.expect_error($$select set_member_role((select id from members where email='alice@x.com'), 'member')$$, 'demote last super admin');

-- 6. 일반회원 dave
select pg_temp.login('dave@x.com');
select pg_temp.check(current_app_role() = 'member', 'dave is member');
select pg_temp.check((select count(*) from members) = 1, 'member sees only own row in members table');
select pg_temp.check((select count(*) from get_member_directory()) = 4, 'directory shows approved members');
select pg_temp.check((select count(*) from get_member_directory() where phone is not null and not is_me) = 0, 'others phones hidden');
select pg_temp.check((select phone from get_member_directory() where is_me) = '010-1111-2222', 'own phone visible');
update members set phone = '010-9999-0000' where user_id = auth.uid();
select pg_temp.check((select phone from members where user_id = auth.uid()) = '010-9999-0000', 'member updates own phone');
select pg_temp.expect_error($$update members set name='해커' where user_id = auth.uid()$$, 'member changes own name');
select pg_temp.expect_error($$update members set status='withdrawn' where user_id = auth.uid()$$, 'member changes status');
select pg_temp.expect_error($$insert into notices(title, body) values ('x','y')$$, 'member inserts notice');
select pg_temp.expect_error($$insert into membership_roles(member_id, role) values (current_member_id(), 'super_admin')$$, 'member self-promotes');
select pg_temp.check((select count(*) from audit_logs) = 0, 'member cannot read audit logs');
select pg_temp.check((select count(*) from notifications) = 1, 'member got approval notification');
update members set phone='000' where email='alice@x.com';
reset role;
select pg_temp.check((select phone from members where email='alice@x.com') is null, 'member cannot edit others');
select pg_temp.login('dave@x.com');


-- eve (rejected)
select pg_temp.login('eve@x.com');
select pg_temp.check((select count(*) from dues_types) = 0, 'rejected sees nothing');
select pg_temp.check((select status from members) = 'rejected', 'rejected sees own status');

-- 7. 관리자 bob: 거래·회비
select pg_temp.login('bob@x.com');
insert into notices(title, body) values ('첫 공지', '안녕하세요');
select pg_temp.check((select author_id from notices) = current_member_id(), 'notice author auto set');
insert into transactions(occurred_at, direction, amount, counterparty_name, balance_after, category, member_id, counterparty_account)
values ('2026-03-02 10:00:00+09', 'income', 80000, '홍길동', 1080000, '회비', (select id from members where email='dave@x.com'), '110-123-456789'),
       ('2026-03-03 11:00:00+09', 'income', 50000, '박보비', 1130000, '회비', (select id from members where email='bob@x.com'), null),
       ('2026-03-05 12:00:00+09', 'expense', 30000, '맛있는식당', 1100000, '행사비', null, null);
select pg_temp.check((select count(*) from transactions where dedupe_hash is not null) = 3, 'dedupe hash computed');
select pg_temp.expect_error($$insert into transactions(occurred_at, direction, amount, counterparty_name, balance_after) values ('2026-03-02 10:00:00+09', 'income', 80000, '홍길동 ', 1080000)$$, 'duplicate CSV row');
insert into dues_assessments(member_id, dues_type_id, fiscal_year, amount)
select m.id, (select id from dues_types where code='annual'), 2026, 50000 from members m where m.status='approved';
insert into dues_assessments(member_id, dues_type_id, fiscal_year, amount)
values ((select id from members where email='dave@x.com'), (select id from dues_types where code='special'), 2026, 30000);
-- 8만원 입금 → 연회비 5만 + 특별회비 3만 배분
insert into payment_allocations(transaction_id, assessment_id, amount)
select t.id, a.id, a.amount from transactions t, dues_assessments a
 where t.counterparty_name='홍길동' and a.member_id = t.member_id;
select pg_temp.check((select count(*) from dues_assessments where status='paid') = 2, 'allocation marks paid');
select pg_temp.expect_error($$insert into payment_allocations(transaction_id, assessment_id, amount)
  select t.id, a.id, 1000 from transactions t, dues_assessments a, members m
   where t.counterparty_name='홍길동' and a.member_id = m.id and m.email='alice@x.com'$$, 'over-allocation');
select revise_dues_policy((select id from dues_types where code='annual'), 2026, 50000, '2026-03-31', '최초 설정');
select revise_dues_policy((select id from dues_types where code='annual'), 2026, 60000, '2026-03-31', '총회 의결로 인상');
select pg_temp.check((select count(*) from dues_policies) = 2 and (select amount from dues_policies where superseded_at is null) = 60000, 'dues policy history');
select pg_temp.expect_error($$update dues_policies set amount = 1 where superseded_at is null$$, 'overwrite policy amount');
delete from transactions;  -- no delete policy: 0 rows
select pg_temp.check((select count(*) from transactions) = 3, 'hard delete has no effect');
select pg_temp.check((select count(*) from audit_logs) = 0, 'general admin cannot read audit logs');
select pg_temp.expect_error($$select set_member_role((select id from members where email='dave@x.com'), 'admin')$$, 'general admin grants role');
select pg_temp.expect_error($$update members set status='pending' where email='dave@x.com'$$, 'admin changes status directly');
update members set phone='010-0000-0000' where email='dave@x.com';
insert into members(name, cohort, status) values ('오프라인회원', '29', 'pending');
select pg_temp.check((select status from members where name='오프라인회원') = 'approved' and (select user_id from members where name='오프라인회원') is null, 'admin registers offline member');


-- 8. 일반회원 dave: 본인 회비만, 마스킹된 거래
select pg_temp.login('dave@x.com');
select pg_temp.check((select count(*) from dues_assessments) = 2, 'member sees only own assessments');
select pg_temp.check((select count(*) from transactions) = 0, 'member cannot read raw transactions');
select pg_temp.check((select counterparty_name from get_transactions_public() where amount = 50000) = '박*비', 'others masked');
select pg_temp.check((select counterparty_name from get_transactions_public() where amount = 80000) = '홍길동', 'own name unmasked');
select pg_temp.check((select count(*) from payment_allocations) = 2, 'member sees own allocations');
-- 참석/투표/건의
reset role;
insert into events(title, starts_at) values ('송년회', '2026-12-20 18:00+09');
insert into polls(title, starts_at) values ('총회 장소', now() - interval '1 hour');
insert into poll_options(poll_id, label, sort_order) select id, x, n from polls, unnest(array['강남','종로']) with ordinality u(x, n);
select pg_temp.login('dave@x.com');
insert into event_attendees(event_id, member_id) select id, current_member_id() from events;
select pg_temp.expect_error($$insert into event_attendees(event_id, member_id) select e.id, m.id from events e, get_member_directory() m where not m.is_me limit 1$$, 'rsvp for another member');
insert into poll_votes(poll_id, option_id, member_id) select poll_id, id, current_member_id() from poll_options where label='강남';
select pg_temp.expect_error($$insert into poll_votes(poll_id, option_id, member_id) select poll_id, id, current_member_id() from poll_options where label='종로'$$, 'double vote');
select pg_temp.check((select votes from get_poll_results((select id from polls)) where label='강남') = 1, 'poll results');
insert into suggestions(title, body) values ('건의', '주차 공간');
select pg_temp.check((select count(*) from suggestions) = 1, 'member sees own suggestion');

-- 9. 결산: 관리자 요청 → 감사 승인 → 잠금
select pg_temp.login('bob@x.com');
insert into fiscal_periods(name, start_date, end_date) values ('2026 상반기', '2026-01-01', '2026-06-30');
select pg_temp.expect_error($$update fiscal_periods set status='closed'$$, 'admin closes directly');
select request_fiscal_close(id) from fiscal_periods;
select pg_temp.expect_error($$select approve_fiscal_close((select id from fiscal_periods))$$, 'admin approves own close');
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from transactions) = 3, 'auditor reads transactions');
select pg_temp.check((select count(*) from audit_logs) > 0, 'auditor reads audit logs');
select pg_temp.check((select count(*) from dues_assessments where status='unpaid') = 3, 'auditor sees unpaid list');
select pg_temp.expect_error($$insert into notices(title, body) values ('x','y')$$, 'auditor writes notice');
update transactions set amount = 1;  -- no effect (no update policy for auditor)
select pg_temp.check((select count(*) from transactions where amount = 1) = 0, 'auditor cannot update');
select approve_fiscal_close(id, '이상 없음') from fiscal_periods;
select pg_temp.check((select status from fiscal_periods) = 'closed', 'period closed');
select pg_temp.login('bob@x.com');
select pg_temp.expect_error($$update transactions set description = '수정' where amount = 50000$$, 'update locked txn');
select pg_temp.expect_error($$update transactions set deleted_at = now() where amount = 50000$$, 'soft delete locked txn');
select pg_temp.expect_error($$insert into transactions(occurred_at, direction, amount) values ('2026-04-01 09:00+09', 'expense', 1000)$$, 'insert into locked period');
select pg_temp.expect_error($$update fiscal_periods set name = 'x'$$, 'edit closed period');
select create_correction_transaction((select id from transactions where amount = 30000), 'income', 5000, '식당 영수증 과다 청구 환불', '2026-12-01 10:00+09');
select pg_temp.check((select count(*) from transactions where source='correction') = 1, 'correction transaction');
reset role;
select pg_temp.expect_error($$delete from transactions$$, 'hard delete as owner');
select pg_temp.expect_error($$delete from audit_logs$$, 'delete audit logs as owner');

-- 10. 탈퇴: 개인정보 파기 + 회계 익명화(잠긴 기간 포함)
select pg_temp.login('dave@x.com');
select withdraw_membership();
reset role;
select pg_temp.check((select count(*) from auth.users where email='dave@x.com') = 0, 'auth user deleted');
select pg_temp.check((select name like '탈퇴회원-%' and phone is null and email is null and status='withdrawn' from members where name like '탈퇴회원-%'), 'member anonymized');
select pg_temp.check((select counterparty_name like '탈퇴회원-%' and counterparty_account is null from transactions where amount = 80000), 'transaction anonymized');
select pg_temp.check((select count(*) from dues_assessments a join members m on m.id=a.member_id where m.status='withdrawn') = 2, 'dues records kept');
select pg_temp.check((select count(*) from audit_logs where (old_data::text like '%홍길동%' or new_data::text like '%홍길동%' or old_data::text ~ '010-[0-9]{3,4}-[0-9]{4}' or new_data::text ~ '010-[0-9]{3,4}-[0-9]{4}')) = 0, 'audit logs redacted');
-- 대시보드에서 직접 계정 삭제(eve)
delete from auth.users where email = 'eve@x.com';
select pg_temp.check((select count(*) from members where status='withdrawn') = 2, 'dashboard delete anonymizes');

-- 11. 비로그인(anon)
set role anon;
select pg_temp.expect_error($$select * from members$$, 'anon reads members');
select pg_temp.expect_error($$select * from get_member_directory()$$, 'anon calls rpc');
reset role;

-- 12. 스토리지
select pg_temp.login('carol@x.com');
select pg_temp.expect_error($$insert into storage.objects(bucket_id, name) values ('photos', 'a.jpg')$$, 'auditor uploads photo');
select pg_temp.login('bob@x.com');
insert into albums(title) values ('봄 소풍');
insert into storage.objects(bucket_id, name)
select 'photos', a.id || '/a.jpg' from albums a where a.title = '봄 소풍'
union all
select 'receipts', 'txn/' || t.id || '/r.pdf' from transactions t where t.amount = 80000;
select pg_temp.expect_error($$insert into storage.objects(bucket_id, name) values ('photos', 'a.jpg')$$, 'upload outside an album');
select pg_temp.login('alice@x.com');
select pg_temp.check((select count(*) from storage.objects) = 2, 'super admin reads all files');
reset role;
select '모든 시나리오 통과' as result;
