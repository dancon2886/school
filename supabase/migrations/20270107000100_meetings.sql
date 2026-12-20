-- =====================================================================
-- 총회 안건 · 회의록 (+ 회칙 개정 이력 연결)
--
-- 메뉴 「총회·회의록」
--   · 관리자가 회의(정기총회·임시총회·운영진 회의)를 만들고 안건을 미리 올린다 → 회원 모두 미리 본다
--   · 회의가 끝나면 안건마다 가결/부결/보류와 찬성·반대 수, 회의록을 적고 「회의록 확정」
--   · 회칙을 고친 안건은 회칙 판과 연결: 「회칙 3판 — 2027 정기총회 제2호 안건 의결(찬성 20·반대 2)」
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.bylaws_versions') is null then
    raise exception '먼저 20270104000100_bylaws.sql 을 실행하세요';
  end if;
end $$;

create table if not exists public.meetings (
  id          uuid primary key default gen_random_uuid(),
  kind        text not null default 'general' check (kind in ('general', 'extra', 'board', 'other')),
  title       text not null check (char_length(title) between 1 and 100),
  held_on     date not null,
  location    text check (location is null or char_length(location) <= 200),
  attendees   integer check (attendees is null or attendees between 0 and 100000),
  status      text not null default 'planned' check (status in ('planned', 'done')),
  minutes     text check (minutes is null or char_length(minutes) <= 50000),
  created_by  uuid references public.members(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
comment on table public.meetings is '총회·회의 (안건과 회의록)';

create table if not exists public.meeting_agendas (
  id             uuid primary key default gen_random_uuid(),
  meeting_id     uuid not null references public.meetings(id),
  sort_order     integer not null default 1,
  title          text not null check (char_length(title) between 1 and 200),
  description    text check (description is null or char_length(description) <= 5000),
  result         text not null default 'pending' check (result in ('pending', 'approved', 'rejected', 'tabled', 'reported')),
  votes_for      integer check (votes_for is null or votes_for >= 0),
  votes_against  integer check (votes_against is null or votes_against >= 0),
  votes_abstain  integer check (votes_abstain is null or votes_abstain >= 0),
  result_note    text check (result_note is null or char_length(result_note) <= 2000),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz
);
create index if not exists meeting_agendas_meeting_idx on public.meeting_agendas (meeting_id, sort_order);

alter table public.bylaws_versions
  add column if not exists agenda_id uuid references public.meeting_agendas(id) on delete set null;
comment on column public.bylaws_versions.agenda_id is '이 판을 의결한 회의 안건';

alter table public.meetings enable row level security;
alter table public.meeting_agendas enable row level security;

drop policy if exists meetings_select on public.meetings;
create policy meetings_select on public.meetings
  for select to authenticated
  using ((select public.can_view_all()) or ((select public.is_approved()) and deleted_at is null));

create or replace function public.meeting_alive(p_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.meetings m where m.id = p_id and m.deleted_at is null) $$;

drop policy if exists meeting_agendas_select on public.meeting_agendas;
create policy meeting_agendas_select on public.meeting_agendas
  for select to authenticated
  using ((select public.can_view_all())
         or ((select public.is_approved()) and deleted_at is null and public.meeting_alive(meeting_id)));
-- 쓰기 정책 없음: save_meeting / delete_meeting 으로만

do $$
declare t text;
begin
  foreach t in array array['meetings', 'meeting_agendas'] loop
    execute format('drop trigger if exists set_updated_at on public.%I', t);
    execute format('create trigger set_updated_at before update on public.%I for each row execute function public.set_updated_at()', t);
    execute format('drop trigger if exists zz_audit on public.%I', t);
    execute format('create trigger zz_audit after insert or update or delete on public.%I for each row execute function public.audit_row_change()', t);
  end loop;
end $$;

create or replace function public._int_or_null(p text)
returns integer
language plpgsql immutable set search_path = ''
as $$ begin return case when p ~ '^\d{1,6}$' then p::integer else null end; end $$;

-- 회의 저장(새로 만들기·고치기) + 안건 한꺼번에 (관리자)
create or replace function public.save_meeting(p_id uuid, p jsonb)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid := p_id;
  v_keep uuid[] := '{}';
  a jsonb;
  v_aid uuid;
  k integer := 0;
begin
  if not public.is_admin() then
    raise exception '회의록은 관리자만 쓸 수 있습니다.' using errcode = '42501';
  end if;
  if coalesce(btrim(p ->> 'title'), '') = '' then raise exception '회의 이름을 적어 주세요.'; end if;
  if coalesce(p ->> 'held_on', '') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception '회의 날짜를 골라 주세요.'; end if;
  if jsonb_typeof(coalesce(p -> 'agendas', '[]'::jsonb)) <> 'array' then raise exception '안건 형식이 올바르지 않습니다.'; end if;
  if jsonb_array_length(coalesce(p -> 'agendas', '[]'::jsonb)) > 50 then raise exception '안건은 50개까지 올릴 수 있습니다.'; end if;

  if v_id is null then
    insert into public.meetings (kind, title, held_on, location, attendees, status, minutes, created_by)
    values (coalesce(p ->> 'kind', 'general'), btrim(p ->> 'title'), (p ->> 'held_on')::date,
            nullif(btrim(coalesce(p ->> 'location', '')), ''), public._int_or_null(p ->> 'attendees'),
            coalesce(p ->> 'status', 'planned'), nullif(p ->> 'minutes', ''), public.current_member_id())
    returning id into v_id;
  else
    update public.meetings
       set kind = coalesce(p ->> 'kind', kind), title = btrim(p ->> 'title'), held_on = (p ->> 'held_on')::date,
           location = nullif(btrim(coalesce(p ->> 'location', '')), ''), attendees = public._int_or_null(p ->> 'attendees'),
           status = coalesce(p ->> 'status', status), minutes = nullif(p ->> 'minutes', '')
     where id = v_id and deleted_at is null;
    if not found then raise exception '회의를 찾을 수 없습니다.' using errcode = 'P0001'; end if;
  end if;

  for a in select * from jsonb_array_elements(coalesce(p -> 'agendas', '[]'::jsonb)) loop
    if coalesce(btrim(a ->> 'title'), '') = '' then continue; end if;
    k := k + 1;
    v_aid := null;
    if coalesce(a ->> 'id', '') ~ '^[0-9a-f-]{36}$' then
      update public.meeting_agendas
         set sort_order = k, title = btrim(a ->> 'title'), description = nullif(a ->> 'description', ''),
             result = coalesce(nullif(a ->> 'result', ''), 'pending'),
             votes_for = public._int_or_null(a ->> 'votes_for'), votes_against = public._int_or_null(a ->> 'votes_against'),
             votes_abstain = public._int_or_null(a ->> 'votes_abstain'), result_note = nullif(a ->> 'result_note', ''),
             deleted_at = null
       where id = (a ->> 'id')::uuid and meeting_id = v_id
      returning id into v_aid;
    end if;
    if v_aid is null then
      insert into public.meeting_agendas (meeting_id, sort_order, title, description, result, votes_for, votes_against, votes_abstain, result_note)
      values (v_id, k, btrim(a ->> 'title'), nullif(a ->> 'description', ''), coalesce(nullif(a ->> 'result', ''), 'pending'),
              public._int_or_null(a ->> 'votes_for'), public._int_or_null(a ->> 'votes_against'),
              public._int_or_null(a ->> 'votes_abstain'), nullif(a ->> 'result_note', ''))
      returning id into v_aid;
    end if;
    v_keep := v_keep || v_aid;
  end loop;

  -- 목록에서 뺀 안건은 숨김(기록은 남김)
  update public.meeting_agendas set deleted_at = now()
   where meeting_id = v_id and deleted_at is null and not (id = any (v_keep));
  return v_id;
end $$;

create or replace function public.delete_meeting(p_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception '회의록은 관리자만 지울 수 있습니다.' using errcode = '42501';
  end if;
  update public.meetings set deleted_at = coalesce(deleted_at, now()) where id = p_id;
  if not found then raise exception '회의를 찾을 수 없습니다.'; end if;
end $$;

-- 회칙 저장: 의결한 안건을 함께 남긴다 (20270104 의 save_bylaws 를 바꿈)
drop function if exists public.save_bylaws(text, text, date, text);
create or replace function public.save_bylaws(p_title text, p_body text, p_effective_date date default null,
                                              p_note text default null, p_agenda_id uuid default null)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_version integer;
begin
  if not public.is_admin() then
    raise exception '회칙은 관리자만 고칠 수 있습니다' using errcode = '42501';
  end if;
  if coalesce(btrim(p_title), '') = '' then raise exception '회칙 제목을 적어 주세요'; end if;
  if coalesce(btrim(p_body), '') = '' then raise exception '회칙 내용이 비어 있습니다'; end if;
  if p_agenda_id is not null and not exists (
       select 1 from public.meeting_agendas a join public.meetings m on m.id = a.meeting_id
        where a.id = p_agenda_id and a.deleted_at is null and m.deleted_at is null) then
    raise exception '연결할 안건을 찾을 수 없습니다';
  end if;
  lock table public.bylaws_versions in share row exclusive mode;
  select coalesce(max(version), 0) + 1 into v_version from public.bylaws_versions;
  insert into public.bylaws_versions (version, title, body, effective_date, note, created_by, agenda_id)
  values (v_version, btrim(p_title), p_body, p_effective_date, nullif(btrim(coalesce(p_note, '')), ''),
          public.current_member_id(), p_agenda_id);
  return v_version;
end $$;

revoke all on function public._int_or_null(text) from public, anon, authenticated;
revoke all on function public.save_meeting(uuid, jsonb) from public, anon;
revoke all on function public.delete_meeting(uuid) from public, anon;
revoke all on function public.save_bylaws(text, text, date, text, uuid) from public, anon;
grant execute on function public.save_meeting(uuid, jsonb) to authenticated;
grant execute on function public.delete_meeting(uuid) to authenticated;
grant execute on function public.save_bylaws(text, text, date, text, uuid) to authenticated;

select '총회·회의록 설치 완료' as result;
