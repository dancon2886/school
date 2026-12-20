-- 회칙 판 기록 검증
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

-- 관리자: 새 판 저장
select pg_temp.login('bob@x.com');
select pg_temp.check(public.save_bylaws('회칙', '제1조 이 모임은…', '2027-01-01', '처음 제정') = 1, 'admin saves version 1');
select pg_temp.check(public.save_bylaws('회칙', '제1조 고친 내용', null, '회비 변경') = 2, 'admin saves version 2');
select pg_temp.expect_error($$select public.save_bylaws('회칙', '   ')$$, 'empty body rejected');

-- 회원: 읽기만
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from public.bylaws_versions) = 2, 'member reads both versions');
select pg_temp.expect_error($$select public.save_bylaws('회칙', '몰래 고침')$$, 'member cannot save');
select pg_temp.expect_error($$insert into public.bylaws_versions (version, title, body) values (9, 'x', 'y')$$, 'member cannot insert directly');
with u as (update public.bylaws_versions set body = '변조' returning 1)
select pg_temp.check(count(*) = 0, 'member cannot update') from u;
select pg_temp.expect_error($$select public.hide_bylaws_version((select id from public.bylaws_versions where version = 1))$$, 'member cannot hide');

-- 감사: 읽기만
select pg_temp.login('carol@x.com');
select pg_temp.expect_error($$select public.save_bylaws('회칙', '감사가 고침')$$, 'auditor cannot save');

-- 관리자: 판 내리기 → 회원은 안 보이고 운영진은 보임
select pg_temp.login('bob@x.com');
select public.hide_bylaws_version((select id from public.bylaws_versions where version = 2));
select pg_temp.login('gina@x.com');
select pg_temp.check((select count(*) from public.bylaws_versions) = 1, 'member no longer sees hidden version');
select pg_temp.login('carol@x.com');
select pg_temp.check((select count(*) from public.bylaws_versions) = 2, 'auditor still sees hidden version');
select pg_temp.login('alice@x.com');
select public.hide_bylaws_version((select id from public.bylaws_versions where version = 2), false);
select pg_temp.check(public.save_bylaws('회칙', '제3판') = 3, 'version numbers keep increasing');
reset role;
select pg_temp.check((select count(*) from public.audit_logs where table_name = 'bylaws_versions') >= 3, 'bylaws changes are audited');

select '회칙 시나리오 통과';
