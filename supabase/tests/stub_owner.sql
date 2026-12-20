-- Supabase 의 postgres 계정 흉내: 최고 권한(superuser)이 아닌 일반 관리 계정으로 마이그레이션을 실행한다.
-- (역할 만들기·RLS 우회는 되지만, 남의 역할로 바꾸기 등은 따로 권한이 있어야 한다)
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supa_owner') then
    create role supa_owner login createrole bypassrls;
  end if;
end $$;
grant anon, authenticated, service_role to supa_owner with admin option;
grant create, usage on schema public to supa_owner;
grant all on schema extensions to supa_owner;
grant usage on schema auth to supa_owner;
grant select, insert, update, delete, references, trigger on auth.users to supa_owner;
grant execute on function auth.uid() to supa_owner;
grant usage on schema storage to supa_owner;
grant all on storage.buckets to supa_owner;
alter table storage.objects owner to supa_owner;
alter default privileges for role supa_owner in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges for role supa_owner in schema public grant all on functions to anon, authenticated, service_role;
alter default privileges for role supa_owner in schema public grant all on sequences to anon, authenticated, service_role;
