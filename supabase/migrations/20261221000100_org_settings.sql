-- =====================================================================
-- 업데이트: 모임 정보 설정 (동창회 외 동호회·계모임 등에도 쓰기)
-- ---------------------------------------------------------------------
-- 모임 이름, 모임 종류, 회원 호칭(동문/회원/계원…), 회원 구분 항목 이름
-- (기수·반 → 원하는 이름 또는 사용 안 함)을 관리자가 바꿀 수 있다.
-- 이 파일은 여러 번 실행해도 안전하다.
-- =====================================================================

create table if not exists public.org_settings (
  id              boolean primary key default true,
  org_name        text not null default '우리 모임',
  org_type        text not null default 'other',
  member_word     text not null default '회원',
  group1_label    text,                       -- 예: 기수. 비어 있으면 사용 안 함 (members.cohort 에 저장)
  group1_required boolean not null default false,
  group2_label    text,                       -- 예: 반. 비어 있으면 사용 안 함 (members.class_name 에 저장)
  updated_by      uuid references public.members (id),
  updated_at      timestamptz not null default now(),
  constraint org_settings_single_row check (id),
  constraint org_settings_type_ck check (org_type in ('alumni', 'club', 'gye', 'religion', 'parents', 'work', 'other')),
  constraint org_settings_name_ck check (length(btrim(org_name)) between 1 and 40),
  constraint org_settings_word_ck check (length(btrim(member_word)) between 1 and 10),
  constraint org_settings_g1_ck check (group1_label is null or length(btrim(group1_label)) between 1 and 12),
  constraint org_settings_g2_ck check (group2_label is null or length(btrim(group2_label)) between 1 and 12)
);
comment on table public.org_settings is '모임 정보(한 줄). 이름·종류·회원 호칭·회원 구분 항목 이름';

-- 이미 쓰던 설치는 동창회이므로 지금까지와 같은 말로 시작한다
insert into public.org_settings (id, org_name, org_type, member_word, group1_label, group1_required, group2_label)
select true, '동창회', 'alumni', '동문', '기수', true, '반'
 where not exists (select 1 from public.org_settings);

alter table public.org_settings enable row level security;

drop trigger if exists set_updated_at on public.org_settings;
create trigger set_updated_at before update on public.org_settings
  for each row execute function public.set_updated_at();
drop trigger if exists zz_audit on public.org_settings;
create trigger zz_audit after insert or update or delete on public.org_settings
  for each row execute function public.audit_row_change();

create or replace function public.org_settings_stamp()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  new.updated_by := public.current_member_id();
  new.org_name := btrim(new.org_name);
  new.member_word := btrim(new.member_word);
  new.group1_label := nullif(btrim(new.group1_label), '');
  new.group2_label := nullif(btrim(new.group2_label), '');
  if new.group1_label is null then
    new.group1_required := false;
  end if;
  return new;
end
$$;
drop trigger if exists org_settings_stamp on public.org_settings;
create trigger org_settings_stamp before update on public.org_settings
  for each row execute function public.org_settings_stamp();

-- 모임 이름은 로그인 화면에도 보여야 하므로 누구나 읽을 수 있다(민감 정보 없음)
drop policy if exists org_settings_select on public.org_settings;
create policy org_settings_select on public.org_settings
  for select to anon, authenticated using (true);
-- 바꾸기는 관리자만. 행 추가·삭제 정책은 없다(항상 한 줄)
drop policy if exists org_settings_update on public.org_settings;
create policy org_settings_update on public.org_settings
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

select '모임 정보 설정 설치 완료' as result;
