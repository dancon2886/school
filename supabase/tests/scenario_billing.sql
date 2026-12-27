-- 요금제 제한과 쿠폰 검증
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
grant execute on all functions in schema pg_temp to authenticated, anon;
create temp table v (k text primary key, id uuid, txt text);
grant all on v to authenticated, anon;
-- 요금제 제한을 보려고 베타(모두 넉넉)를 먼저 끈다. 베타는 맨 아래 7)에서 본다
update billing.settings set beta_until = now() - interval '1 second';

-- 0) 쿠폰이 만들어졌다
select pg_temp.check((select count(*) from billing.coupons where kind = 'free' and batch = 'friends-2027') = 10, '10 free coupons');
select pg_temp.check((select count(*) from billing.coupons where kind = 'discount') = 2, '2 discount coupons');
select pg_temp.check((select count(distinct code) from billing.coupons) = 12, 'coupon codes unique');
select pg_temp.check((select bool_and(code ~ '^(FREE|SALE|EARLY)-[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$') from billing.coupons), 'coupon code format');
insert into v (k, txt) select 'free1', code from billing.coupons where batch = 'friends-2027' order by code limit 1;
insert into v (k, txt) select 'free2', code from billing.coupons where batch = 'friends-2027' order by code offset 1 limit 1;
insert into v (k, txt) select 'sale', code from billing.coupons where batch = 'sale-2027';
insert into v (k, txt) select 'early', code from billing.coupons where batch = 'early-2027';

-- 1) 처음 모임(운영자 모임)은 넉넉 무기한
select pg_temp.check((select plan = 'plus' and plan_until is null and plan_note = 'operator'
                        from public.orgs order by created_at, id limit 1), 'first org is plus forever');

-- 회원은 쿠폰 표를 못 읽는다
select pg_temp.login('alice@x.com');
select pg_temp.expect_error($$select count(*) from billing.coupons$$, 'member cannot read coupons');
select pg_temp.expect_error($$select billing.add_coupon('free')$$, 'member cannot make coupons');
select pg_temp.check((public.org_plan() ->> 'plan') = 'plus', 'org_plan shows plus');

-- 2) 새 모임은 30일 기본 체험
reset role;
insert into auth.users(email, raw_user_meta_data) values ('bill@x.com', '{"name":"빌","privacy_consent":"true","new_org":"true"}');
select pg_temp.login('bill@x.com');
insert into v (k, id) values ('C', public.create_org('계모임 C', 'club', '빌', true));
select pg_temp.check((public.org_plan() ->> 'plan') = 'basic' and (public.org_plan() ->> 'plan_note') = 'trial', 'new org gets basic trial');
select pg_temp.check((public.org_plan() ->> 'plan_until')::timestamptz between now() + interval '29 days' and now() + interval '31 days', 'trial is 30 days');
select pg_temp.check((public.org_plan() ->> 'max_members')::int = 100, 'basic allows 100 members');

-- 체험이 끝나면 무료
reset role;
update public.orgs set plan_until = now() - interval '1 minute' where id = (select id from v where k = 'C');
select pg_temp.login('bill@x.com');
select pg_temp.check((public.org_plan() ->> 'plan') = 'free' and (public.org_plan() ->> 'stored_plan') = 'basic', 'expired trial falls back to free');
select pg_temp.check((public.org_plan() ->> 'max_members')::int = 30, 'free allows 30 members');

-- 3) 무료 요금제: 유료 기능은 서버가 막는다
select pg_temp.expect_error($$select public.get_year_settlement(2026)$$, 'free: year settlement blocked');
select pg_temp.expect_error($$select public.send_dues_reminders(2026, 12)$$, 'free: reminders blocked');
select pg_temp.expect_error($$select public.ensure_auto_monthly_dues()$$, 'free: auto dues blocked');
select pg_temp.expect_error($$select public.create_dues_link(public.current_member_id())$$, 'free: dues link blocked');
select pg_temp.expect_error($$select public.import_bank_transactions('a.xlsx', '농협', 'abc', '[{"occurred_at":"2027-01-02T10:00:00+09:00","direction":"income","amount":1000,"balance_after":1}]'::jsonb)$$, 'free: bank import blocked');
select pg_temp.expect_error($$insert into public.transaction_imports (file_name) values ('x.xlsx')$$, 'free: direct import insert blocked');
select pg_temp.check((select count(*) from public.dues_types) = 3, 'free: data still readable');
-- 원래 함수는 앱에서 직접 못 부른다
select pg_temp.expect_error($$select public._paid_get_year_settlement(2026)$$, 'core settlement not callable');
select pg_temp.expect_error($$select public._paid_send_dues_reminders(2026, 12)$$, 'core reminders not callable');
select pg_temp.expect_error($$select public._require_paid('x')$$, 'require_paid not callable');
select pg_temp.expect_error($$select public.org_plan_of(gen_random_uuid())$$, 'org_plan_of not callable');

-- 4) 회원 수 한도(무료 30명)
reset role;
insert into public.members (org_id, name, status)
select (select id from v where k = 'C'), '회원' || g, 'approved' from generate_series(1, 29) g;
select pg_temp.login('bill@x.com');
select pg_temp.check((public.org_plan() ->> 'members')::int = 30, '30 approved members');
select pg_temp.expect_error($$insert into public.members (name, status) values ('서른한번째', 'approved')$$, 'admin cannot add 31st approved');
-- 초대 링크 자동 승인 가입은 막지 않고 승인 대기로
update v set txt = public.create_member_invite('C 단톡', true, 30, null) where k = 'C';
insert into v (k, txt) values ('invC2', public.create_member_invite('C 일반', false, 30, null));
reset role;
select set_config('request.jwt.claim.sub', '', false);
insert into auth.users(email, raw_user_meta_data)
select 'cathy@x.com', jsonb_build_object('name', '캐시', 'privacy_consent', 'true', 'invite_code', txt) from v where k = 'C';
insert into auth.users(email, raw_user_meta_data)
select 'dave@x.com', jsonb_build_object('name', '데이브', 'privacy_consent', 'true', 'invite_code', txt) from v where k = 'invC2';
select pg_temp.check((select status from public.members where email = 'cathy@x.com') = 'pending', 'auto-approve invite over limit stays pending');
select pg_temp.check((select status from public.members where email = 'dave@x.com') = 'pending', 'normal invite pending');
select pg_temp.check((select count(*) from public.members where org_id = (select id from v where k = 'C') and status = 'approved') = 30, 'still 30 approved');
select pg_temp.login('bill@x.com');
select pg_temp.expect_error($$select public.approve_member((select id from public.members where email = 'cathy@x.com'))$$, 'cannot approve 31st');
-- 탈퇴해서 자리가 나면 다시 승인된다
select public.admin_withdraw_member((select id from public.members where name = '회원1'));
select public.approve_member((select id from public.members where email = 'cathy@x.com'));
select pg_temp.check((select status from public.members where email = 'cathy@x.com') = 'approved', 'approve after a seat frees');

-- 5) 사진 용량(무료 500MB)
insert into public.albums (title) values ('C 앨범');
insert into v (k, id) select 'albumC', id from public.albums where title = 'C 앨범';
reset role;
insert into storage.objects (bucket_id, name, metadata)
select 'photos', id || '/big.jpg', '{"size": 524288000}' from v where k = 'albumC';
select pg_temp.login('bill@x.com');
select pg_temp.check((public.org_plan() ->> 'photo_bytes')::bigint = 524288000, 'photo usage counted');
select pg_temp.expect_error($$insert into storage.objects (bucket_id, name) select 'photos', id || '/more.jpg' from v where k = 'albumC'$$, 'photo quota full blocks upload');

-- 6) 쿠폰
-- 일반 회원은 쿠폰을 못 넣는다
select pg_temp.login('cathy@x.com');
select public.set_active_org((select id from v where k = 'C'));
select pg_temp.expect_error($$select public.redeem_coupon('FREE-AAAA-AAAA')$$, 'non-admin cannot redeem');
select pg_temp.check(public.org_plan() is not null, 'member can see plan');

select pg_temp.login('bill@x.com');
select pg_temp.check((public.redeem_coupon('FREE-ZZZZ-ZZZZ') ->> 'ok')::boolean = false, 'wrong code rejected');
select pg_temp.check((select public.redeem_coupon(lower(replace(txt, '-', ' '))) ->> 'ok' from v where k = 'free1')::boolean, 'free coupon redeemed (case/space insensitive)');
select pg_temp.check((public.org_plan() ->> 'plan') = 'plus' and (public.org_plan() ->> 'plan_note') = 'coupon', 'coupon gives plus');
select pg_temp.check((public.org_plan() ->> 'plan_until')::timestamptz between now() + interval '364 days' and now() + interval '366 days', 'coupon lasts a year');
select pg_temp.check((select public.redeem_coupon(txt) ->> 'message' from v where k = 'free1') like '%이미 쓴%', 'same coupon twice rejected');
select pg_temp.check((select count(*) from public.audit_logs where action = 'COUPON') = 1, 'coupon audit logged');
-- 넉넉이 되면 제한이 풀린다
select public.approve_member((select id from public.members where email = 'dave@x.com'));
select pg_temp.check((select status from public.members where email = 'dave@x.com') = 'approved', 'plus: approve beyond 30');
insert into storage.objects (bucket_id, name) select 'photos', id || '/more.jpg' from v where k = 'albumC';
select pg_temp.check(public.get_year_settlement(2026) is not null, 'plus: settlement works');
-- 두 번째 무료 쿠폰은 1년 더
select pg_temp.check((select public.redeem_coupon(txt) ->> 'ok' from v where k = 'free2')::boolean, 'second free coupon redeemed');
select pg_temp.check((public.org_plan() ->> 'plan_until')::timestamptz between now() + interval '729 days' and now() + interval '731 days', 'second coupon extends');

-- 할인 쿠폰
select pg_temp.check((select public.redeem_coupon(txt) ->> 'ok' from v where k = 'early')::boolean, 'early discount redeemed');
select pg_temp.check((public.org_plan() ->> 'discount_percent')::int = 50 and (public.org_plan() ->> 'discount_until') is null, 'early: 50% forever');
select pg_temp.check((select public.redeem_coupon(txt) ->> 'message' from v where k = 'sale') like '%더 큰 할인%', 'smaller discount rejected');

-- 1개 모임용 쿠폰은 다른 모임에서 못 쓴다
reset role;
insert into auth.users(email, raw_user_meta_data) values ('eve@x.com', '{"name":"이브","privacy_consent":"true","new_org":"true"}');
select pg_temp.login('eve@x.com');
insert into v (k, id) values ('D', public.create_org('동호회 D', 'club', '이브', true));
select pg_temp.check((select public.redeem_coupon(txt) ->> 'message' from v where k = 'free1') like '%다 쓴%', 'single-use coupon used up');
select pg_temp.check((select public.redeem_coupon(txt) ->> 'ok' from v where k = 'sale')::boolean, 'sale coupon in another org');
select pg_temp.check((public.org_plan() ->> 'discount_percent')::int = 30, 'sale: 30%');
select pg_temp.check((public.org_plan() ->> 'discount_until')::timestamptz between now() + interval '11 months' and now() + interval '13 months', 'sale: 12 months');
-- 틀린 번호를 많이 넣으면 잠시 막는다
do $$ declare i int; begin for i in 1..10 loop perform public.redeem_coupon('NOPE-' || i); end loop; end $$;
select pg_temp.check((select public.redeem_coupon(txt) ->> 'message' from v where k = 'free2') like '%너무 많이%', 'rate limit after 10 wrong codes');

-- 기간이 지난 쿠폰
reset role;
select billing.add_coupon('free', 'OLD-CODE', p_valid_until => now() - interval '1 day');
select pg_temp.login('bill@x.com');
select pg_temp.check((public.redeem_coupon('OLD-CODE') ->> 'message') like '%기간이 끝난%', 'expired coupon rejected');

-- 운영자 모임은 무료 쿠폰이 필요 없다
reset role;
insert into v (k, txt) select 'free3', code from billing.coupons where batch = 'friends-2027' and used_count = 0 order by code limit 1;
select pg_temp.login('alice@x.com');
select pg_temp.check((select public.redeem_coupon(txt) ->> 'message' from v where k = 'free3') like '%기간 제한 없는%', 'operator org needs no free coupon');

-- 7) 베타 기간: 모두 넉넉, 베타 모임은 베타 종료 + 1년까지 50% 할인, 쿠폰 기간은 베타 뒤부터
reset role;
update billing.settings set beta_until = now() + interval '30 days';
update public.orgs set plan_until = now() - interval '1 minute' where id = (select id from v where k = 'D');
set role anon;
select pg_temp.check((public.beta_info() ->> 'active')::boolean, 'anon sees beta info');
reset role;
insert into auth.users(email, raw_user_meta_data) values ('fay@x.com', '{"name":"페이","privacy_consent":"true","new_org":"true"}');
select pg_temp.login('fay@x.com');
insert into v (k, id) values ('E', public.create_org('산악회 E', 'club', '페이', true));
select pg_temp.check((public.org_plan() ->> 'plan') = 'plus' and (public.org_plan() ->> 'beta')::boolean, 'beta: new org is plus');
select pg_temp.check((public.org_plan() ->> 'discount_percent')::int = 50 and (public.org_plan() ->> 'discount_code') = 'BETA', 'beta: new org gets 50%');
select pg_temp.check((public.org_plan() ->> 'discount_until')::timestamptz between now() + interval '30 days' + interval '364 days' and now() + interval '30 days' + interval '367 days', 'beta: discount until beta end + 1 year');
select pg_temp.check((public.org_plan() ->> 'after_beta_plan') = 'basic', 'beta: after beta falls to stored plan');
select pg_temp.check(public.get_year_settlement(2026) is not null, 'beta: paid feature works');
select pg_temp.check((select public.redeem_coupon(txt) ->> 'message' from v where k = 'sale') like '%더 큰 할인%', 'beta: smaller coupon rejected');
select pg_temp.check((select public.redeem_coupon(txt) ->> 'message' from v where k = 'free3') like '%베타%', 'beta: free coupon redeemed');
select pg_temp.check((public.org_plan() ->> 'plan_until')::timestamptz between now() + interval '30 days' + interval '364 days' and now() + interval '30 days' + interval '366 days', 'beta: coupon year starts after beta');
-- 만료된 무료 모임도 베타 중에는 넉넉
select pg_temp.login('eve@x.com');
select pg_temp.check((public.org_plan() ->> 'plan') = 'plus' and (public.org_plan() ->> 'after_beta_plan') = 'free', 'beta: expired org is plus during beta');
select pg_temp.check(public.get_year_settlement(2026) is not null, 'beta: expired org can use paid feature');
-- 평생 50% 할인은 베타 혜택보다 낫다(덮어쓰지 않음)
reset role;
select pg_temp.check(not public._beta_discount_better(50, null), 'forever 50% kept over beta');
select pg_temp.check(public._beta_discount_better(30, now() + interval '1 year'), '30% replaced by beta');
-- 베타가 끝나면 원래대로
update billing.settings set beta_until = now() - interval '1 second';
select pg_temp.login('eve@x.com');
select pg_temp.check((public.org_plan() ->> 'plan') = 'free' and not (public.org_plan() ->> 'beta')::boolean, 'after beta: back to free');
select pg_temp.expect_error($$select public.get_year_settlement(2026)$$, 'after beta: paid feature blocked');
select pg_temp.login('fay@x.com');
select pg_temp.check((public.org_plan() ->> 'plan') = 'plus', 'after beta: coupon plan continues');
select pg_temp.check((public.org_plan() ->> 'discount_percent')::int = 50, 'after beta: beta discount continues');
reset role;
select '요금제·쿠폰 시나리오 통과' as result;
