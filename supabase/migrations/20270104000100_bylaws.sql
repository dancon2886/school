-- =====================================================================
-- 회칙
--
-- 「회칙」 메뉴: 승인 회원 누구나 지금 회칙과 지난 판을 읽는다.
-- 관리자는 템플릿으로 초안을 만들거나 고쳐서 「새 판으로 저장」한다.
--   · 고칠 때마다 새 판(1판, 2판 …)이 쌓이고, 지난 판은 지워지지 않는다
--   · 잘못 올린 판은 관리자가 「내리기」(숨김) 할 수 있다 — 운영진은 계속 본다
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.is_admin()') is null or to_regprocedure('public.audit_row_change()') is null then
    raise exception '먼저 setup.sql(기본 설치)을 실행하세요';
  end if;
end $$;

create table if not exists public.bylaws_versions (
  id             uuid primary key default gen_random_uuid(),
  version        integer not null unique check (version > 0),
  title          text not null check (char_length(title) between 1 and 100),
  body           text not null check (char_length(body) between 1 and 100000),
  effective_date date,
  note           text check (note is null or char_length(note) <= 500),
  created_by     uuid references public.members(id) on delete set null,
  created_at     timestamptz not null default now(),
  deleted_at     timestamptz
);
comment on table public.bylaws_versions is '회칙 판(버전) 기록 — 고칠 때마다 새 판';

alter table public.bylaws_versions enable row level security;

drop policy if exists bylaws_select on public.bylaws_versions;
create policy bylaws_select on public.bylaws_versions
  for select to authenticated
  using ((select public.can_view_all()) or ((select public.is_approved()) and deleted_at is null));
-- 쓰기 정책 없음: 아래 함수로만 쓴다

drop trigger if exists zz_audit on public.bylaws_versions;
create trigger zz_audit after insert or update or delete on public.bylaws_versions
  for each row execute function public.audit_row_change();

-- 새 판 저장 (관리자). 20270107(총회·회의록)이 안건 연결을 더한 판으로 바꾼다 → 이미 있으면 그대로 둔다
do $do$
begin
  if to_regprocedure('public.save_bylaws(text, text, date, text, uuid)') is null then
    execute $sql$
create or replace function public.save_bylaws(p_title text, p_body text, p_effective_date date default null, p_note text default null)
returns integer
language plpgsql security definer set search_path = ''
as $f$
declare v_version integer;
begin
  if not public.is_admin() then
    raise exception '회칙은 관리자만 고칠 수 있습니다' using errcode = '42501';
  end if;
  if coalesce(btrim(p_title), '') = '' then raise exception '회칙 제목을 적어 주세요'; end if;
  if coalesce(btrim(p_body), '') = '' then raise exception '회칙 내용이 비어 있습니다'; end if;
  lock table public.bylaws_versions in share row exclusive mode;
  select coalesce(max(version), 0) + 1 into v_version from public.bylaws_versions;
  insert into public.bylaws_versions (version, title, body, effective_date, note, created_by)
  values (v_version, btrim(p_title), p_body, p_effective_date, nullif(btrim(coalesce(p_note, '')), ''), public.current_member_id());
  return v_version;
end $f$
$sql$;
  end if;
end $do$;

-- 판 내리기 / 되살리기 (관리자)
create or replace function public.hide_bylaws_version(p_id uuid, p_hide boolean default true)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception '회칙은 관리자만 고칠 수 있습니다' using errcode = '42501';
  end if;
  update public.bylaws_versions
     set deleted_at = case when p_hide then coalesce(deleted_at, now()) else null end
   where id = p_id;
  if not found then raise exception '회칙 판을 찾을 수 없습니다'; end if;
end $$;

revoke all on function public.hide_bylaws_version(uuid, boolean) from public, anon;
do $do$
begin
  if to_regprocedure('public.save_bylaws(text, text, date, text)') is not null then
    revoke all on function public.save_bylaws(text, text, date, text) from public, anon;
    grant execute on function public.save_bylaws(text, text, date, text) to authenticated;
  end if;
end $do$;
grant execute on function public.hide_bylaws_version(uuid, boolean) to authenticated;

select '회칙 설치 완료' as result;
