-- 모임 정보 설정 검증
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

reset role;
set role anon;
select pg_temp.check((select org_name from org_settings) = '동창회', 'anon reads org name');
update org_settings set org_name = '해킹';  -- 0 rows (no policy)
reset role;
select pg_temp.check((select org_name from org_settings) = '동창회', 'anon cannot change');

select pg_temp.login('frank@x.com');
update org_settings set org_name = '해킹';
select pg_temp.check((select org_name from org_settings) = '동창회', 'member cannot change');
select pg_temp.expect_error($$insert into org_settings (id) values (true)$$, 'no second row');

select pg_temp.login('bob@x.com');
update org_settings set org_name = '  북한산 산악회 ', org_type = 'club', member_word = '회원', group1_label = '  ', group1_required = true, group2_label = '조';
select pg_temp.check((select org_name from org_settings) = '북한산 산악회', 'admin renames (trimmed)');
select pg_temp.check((select group1_label is null and not group1_required from org_settings), 'blank label turns off and not required');
select pg_temp.check((select updated_by from org_settings) = current_member_id(), 'updated_by stamped');
select pg_temp.expect_error($$update org_settings set org_type = 'mafia'$$, 'invalid type');
select pg_temp.expect_error($$update org_settings set org_name = ''$$, 'empty name');
update org_settings set org_name = '동창회', org_type = 'alumni', member_word = '동문', group1_label = '기수', group1_required = true, group2_label = '반';
select pg_temp.check((select not big_text_default from org_settings), 'big text default off');
update org_settings set big_text_default = true;
select pg_temp.check((select big_text_default from org_settings), 'admin turns big text default on');
select pg_temp.login('frank@x.com');
update org_settings set big_text_default = false;
select pg_temp.check((select big_text_default from org_settings), 'member cannot change big text default');
select pg_temp.login('bob@x.com');
update org_settings set big_text_default = false;
select '모임 정보 시나리오 통과';
