-- =====================================================================
-- 회비 받는 계좌 (회비 안내 문구에 들어감)
--
-- 모임 이름 설정(org_settings)은 로그인 화면에서도 보이도록 누구나 읽을 수 있으므로,
-- 모임 통장 계좌는 따로 두고 「승인된 회원」만 읽게 한다. 바꾸기는 관리자만.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.is_approved()') is null then
    raise exception '먼저 setup.sql(기본 설치)을 실행하세요';
  end if;
end $$;

create table if not exists public.org_private_settings (
  id            boolean primary key default true check (id),
  dues_account  text check (dues_account is null or char_length(dues_account) <= 100),
  updated_by    uuid references public.members(id) on delete set null,
  updated_at    timestamptz not null default now()
);
comment on table public.org_private_settings is '승인 회원만 보는 모임 설정(회비 계좌 등)';
insert into public.org_private_settings (id) select true where not exists (select 1 from public.org_private_settings);

alter table public.org_private_settings enable row level security;
drop policy if exists org_private_settings_select on public.org_private_settings;
create policy org_private_settings_select on public.org_private_settings
  for select to authenticated using ((select public.is_approved()));
drop policy if exists org_private_settings_update on public.org_private_settings;
create policy org_private_settings_update on public.org_private_settings
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

create or replace function public.org_private_settings_stamp()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  new.updated_at := now();
  new.updated_by := public.current_member_id();
  return new;
end $$;
drop trigger if exists org_private_settings_stamp on public.org_private_settings;
create trigger org_private_settings_stamp before update on public.org_private_settings
  for each row execute function public.org_private_settings_stamp();
drop trigger if exists zz_audit on public.org_private_settings;
create trigger zz_audit after insert or update or delete on public.org_private_settings
  for each row execute function public.audit_row_change();

select '회비 계좌 설치 완료' as result;
