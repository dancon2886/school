-- 납부 현황 링크 검증 (다른 시나리오 이후 실행)
\set ON_ERROR_STOP 1
create or replace function pg_temp.login(p_email text) returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claim.sub', coalesce((select id::text from auth.users where email = p_email), ''), false);
  execute 'set role authenticated';
end $$;
create or replace function pg_temp.anon() returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claim.sub', '', false);
  execute 'set role anon';
end $$;
create or replace function pg_temp.expect_error(p_sql text, p_label text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then raise notice 'OK (blocked) %: %', p_label, sqlerrm; return; end;
  raise exception 'FAIL: % should have failed', p_label;
end $$;
create or replace function pg_temp.check(p_cond boolean, p_label text) returns void language plpgsql as $$
begin if p_cond is not true then raise exception 'FAIL: %', p_label; end if; raise notice 'OK %', p_label; end $$;
grant execute on all functions in schema pg_temp to authenticated, anon;
create temp table tok (k text primary key, v text);
grant all on tok to authenticated, anon;
-- 회원 id 를 미리 꺼내 둔다(권한 때문에 막히는 것과 헷갈리지 않게)
insert into tok select 'id_frank', m.id::text from members m join auth.users u on u.id = m.user_id where u.email = 'frank@x.com';
insert into tok select 'id_bob', m.id::text from members m join auth.users u on u.id = m.user_id where u.email = 'bob@x.com';

-- 만들기 권한
select pg_temp.anon();
select pg_temp.expect_error($$select create_dues_link((select v::uuid from tok where k = 'id_frank'))$$, 'anon cannot create');
select pg_temp.login('frank@x.com');
select pg_temp.expect_error($$select create_dues_link((select v::uuid from tok where k = 'id_bob'))$$, 'member cannot create for others');
insert into tok values ('frank1', create_dues_link(current_member_id()));
select pg_temp.check((select length(v) = 24 from tok where k = 'frank1'), 'member creates own link (24 chars)');
select pg_temp.check((select count(*) = 1 from dues_share_links), 'member sees only own link row');
select pg_temp.login('carol@x.com');
select pg_temp.expect_error($$select create_dues_link((select v::uuid from tok where k = 'id_frank'))$$, 'auditor cannot create for others');

-- 토큰 원문은 저장 안 됨
reset role;
select pg_temp.check((select count(*) from dues_share_links l join tok t on t.v = l.token_hash) = 0
  and (select count(*) from dues_share_links l join tok t on t.k = 'frank1' and l.token_hash = encode(extensions.digest(t.v, 'sha256'), 'hex')) = 1, 'raw token not stored, only its hash');

-- 로그인 없이 보기
select pg_temp.anon();
select pg_temp.check((select get_dues_by_link(v)->>'member_name' from tok where k = 'frank1') like '%*%', 'anon views via link (masked name)');
select pg_temp.check((select jsonb_typeof(get_dues_by_link(v)->'items') from tok where k = 'frank1') = 'array', 'items array');
select pg_temp.check((select (get_dues_by_link(v)::text) !~ '010-|@x.com|bank' from tok where k = 'frank1'), 'no phone/email/account in link view');
select pg_temp.expect_error($$select get_dues_by_link('aaaaaaaaaaaaaaaaaaaaaaaa')$$, 'wrong token');
select pg_temp.expect_error($$select get_dues_by_link('short')$$, 'short token');
select pg_temp.check((select count(*) from dues_share_links) = 0, 'anon cannot read link table');
reset role;
select pg_temp.check((select use_count = 3 and last_used_at is not null from dues_share_links where revoked_at is null), 'use count recorded');

-- 다시 만들면 예전 링크는 끊김
select pg_temp.login('bob@x.com');
insert into tok values ('frank2', create_dues_link((select v::uuid from tok where k = 'id_frank')));
select pg_temp.anon();
select pg_temp.expect_error($$select get_dues_by_link((select v from tok where k = 'frank1'))$$, 'old link revoked by new one');
select pg_temp.check((select get_dues_by_link(v) is not null from tok where k = 'frank2'), 'new link works');

-- 관리자가 끊기
select pg_temp.login('bob@x.com');
select pg_temp.check(revoke_dues_link((select v::uuid from tok where k = 'id_frank')) = 1, 'admin revokes');
select pg_temp.anon();
select pg_temp.expect_error($$select get_dues_by_link((select v from tok where k = 'frank2'))$$, 'revoked link blocked');

-- 만료
select pg_temp.login('frank@x.com');
insert into tok values ('frank3', create_dues_link(current_member_id()));
reset role;
update dues_share_links set expires_at = now() - interval '1 minute' where revoked_at is null;
select pg_temp.anon();
select pg_temp.expect_error($$select get_dues_by_link((select v from tok where k = 'frank3'))$$, 'expired link blocked');

-- 탈퇴하면 링크 삭제
select pg_temp.login('frank@x.com');
insert into tok values ('frank4', create_dues_link(current_member_id()));
select withdraw_membership();
reset role;
select pg_temp.check((select count(*) from dues_share_links l join members m on m.id = l.member_id where m.status = 'withdrawn') = 0, 'links deleted on withdrawal');
select pg_temp.anon();
select pg_temp.expect_error($$select get_dues_by_link((select v from tok where k = 'frank4'))$$, 'withdrawn member link blocked');
reset role;
select '링크 시나리오 통과';
