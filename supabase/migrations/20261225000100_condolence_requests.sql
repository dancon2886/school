-- =====================================================================
-- 업데이트: 회원이 직접 올리는 경조사 소식
-- ---------------------------------------------------------------------
-- - 회원은 submit_condolence 로 "확인 대기" 소식을 올린다(경조금은 못 정함).
--   운영진(관리자)에게 알림이 간다.
-- - 관리자가 publish_condolence 로 공개하면 회원 모두에게 알림(선택).
--   reject_condolence 로 반려하면 올린 회원에게 사유가 간다.
-- - 확인 대기·반려 소식은 올린 본인과 운영진(관리자·감사)만 본다.
-- - 관리자가 직접 등록한 소식은 지금처럼 바로 공개된다.
-- 먼저 20261218000100_menu_visibility.sql 을 실행해야 한다. 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.can_view_menu(text)') is null then
    raise exception '먼저 20261218000100_menu_visibility.sql 을 실행하세요';
  end if;
end $$;

alter table public.condolences add column if not exists status text not null default 'published';
alter table public.condolences add column if not exists reviewed_by uuid references public.members (id);
alter table public.condolences add column if not exists reviewed_at timestamptz;
alter table public.condolences add column if not exists reject_reason text;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'condolences_status_ck') then
    alter table public.condolences add constraint condolences_status_ck check (status in ('pending', 'published', 'rejected'));
  end if;
end $$;
create index if not exists condolences_pending_idx on public.condolences (created_at) where status = 'pending' and deleted_at is null;
comment on column public.condolences.status is 'pending=확인 대기(회원이 올림), published=공개, rejected=반려';

-- 보기: 공개된 소식 + 내가 올린 소식, 운영진은 모두
drop policy if exists condolences_select on public.condolences;
create policy condolences_select on public.condolences
  for select to authenticated
  using (
    ((select public.can_view_menu('condolences')) and deleted_at is null
      and (status = 'published' or created_by = (select public.current_member_id())))
    or (select public.can_view_all())
  );

-- ---------------------------------------------------------------------
-- 회원이 경조사 소식 올리기(확인 대기)
-- ---------------------------------------------------------------------
create or replace function public.submit_condolence(
  p_kind public.condolence_kind,
  p_title text,
  p_member_id uuid default null,
  p_occurred_on date default null,
  p_location text default null,
  p_description text default null
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_me uuid := public.current_member_id();
  v_id uuid;
  v_title text := btrim(coalesce(p_title, ''));
begin
  if v_me is null or not public.is_approved() then
    raise exception '승인된 회원만 경조사 소식을 올릴 수 있습니다.' using errcode = '42501';
  end if;
  if length(v_title) not between 2 and 80 then
    raise exception '제목은 2~80자로 입력하세요.' using errcode = 'P0001';
  end if;
  if length(coalesce(p_description, '')) > 2000 or length(coalesce(p_location, '')) > 200 then
    raise exception '내용이 너무 깁니다.' using errcode = 'P0001';
  end if;
  if p_member_id is not null and not exists (
       select 1 from public.members where id = p_member_id and status = 'approved' and deleted_at is null) then
    raise exception '당사자 회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  -- 도배 방지: 확인 대기 중인 소식은 한 사람당 5건까지
  if (select count(*) from public.condolences
       where created_by = v_me and status = 'pending' and deleted_at is null) >= 5 then
    raise exception '확인 대기 중인 소식이 너무 많습니다. 운영진 확인 후 다시 올려 주세요.' using errcode = 'P0001';
  end if;

  insert into public.condolences (kind, title, member_id, occurred_on, location, description, status)
  values (p_kind, v_title, p_member_id, p_occurred_on, nullif(btrim(p_location), ''), nullif(btrim(p_description), ''), 'pending')
  returning id into v_id;

  -- 관리자에게 확인 요청
  insert into public.notifications (member_id, title, body, link)
  select r.member_id, '경조사 소식 확인 요청',
         (select name from public.members where id = v_me) || ' 님이 올린 「' || v_title || '」을 확인해 주세요.',
         '/condolences'
    from public.membership_roles r
    join public.members m on m.id = r.member_id
   where r.role in ('super_admin', 'admin') and m.status = 'approved' and m.deleted_at is null
     and r.member_id <> v_me;
  return v_id;
end
$$;

-- ---------------------------------------------------------------------
-- 관리자: 공개(확인 대기 소식 승인, 또는 직접 올린 소식 알리기). 반환: 알림 보낸 수
-- ---------------------------------------------------------------------
create or replace function public.publish_condolence(p_id uuid, p_notify boolean default true)
returns int
language plpgsql security definer set search_path = ''
as $$
declare
  c public.condolences%rowtype;
  v_count int := 0;
  v_icon text;
begin
  if not public.is_admin() then
    raise exception '관리자만 공개할 수 있습니다.' using errcode = '42501';
  end if;
  select * into c from public.condolences where id = p_id and deleted_at is null;
  if not found then
    raise exception '경조사 소식을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  update public.condolences
     set status = 'published', reviewed_by = public.current_member_id(), reviewed_at = now(), reject_reason = null
   where id = p_id;

  if c.status = 'pending' and c.created_by is not null then
    insert into public.notifications (member_id, title, body, link)
    values (c.created_by, '경조사 소식이 공개되었습니다', '「' || c.title || '」', '/condolences');
  end if;

  if p_notify then
    v_icon := case c.kind when 'wedding' then '💍' when 'funeral' then '🕯️' when 'birth' then '👶' when 'hospital' then '🏥' else '📌' end;
    -- 같은 소식으로 12시간 안에 다시 보내지 않는다
    insert into public.notifications (member_id, title, body, link)
    select m.id, v_icon || ' 경조사 소식', c.title
           || case when c.occurred_on is not null then ' (' || to_char(c.occurred_on, 'FMMM"월" FMDD"일"') || ')' else '' end,
           '/condolences'
      from public.members m
     where m.status = 'approved' and m.deleted_at is null and m.user_id is not null
       and not exists (select 1 from public.notifications n
                        where n.member_id = m.id and n.link = '/condolences'
                          and starts_with(n.body, c.title) and n.created_at > now() - interval '12 hours'
                          and n.title like '%경조사 소식');
    get diagnostics v_count = row_count;
  end if;
  return v_count;
end
$$;

create or replace function public.reject_condolence(p_id uuid, p_reason text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  c public.condolences%rowtype;
begin
  if not public.is_admin() then
    raise exception '관리자만 반려할 수 있습니다.' using errcode = '42501';
  end if;
  select * into c from public.condolences where id = p_id and deleted_at is null and status = 'pending';
  if not found then
    raise exception '확인 대기 중인 소식이 아닙니다.' using errcode = 'P0001';
  end if;
  update public.condolences
     set status = 'rejected', reviewed_by = public.current_member_id(), reviewed_at = now(),
         reject_reason = nullif(btrim(p_reason), '')
   where id = p_id;
  if c.created_by is not null then
    insert into public.notifications (member_id, title, body, link)
    values (c.created_by, '경조사 소식이 반려되었습니다',
            '「' || c.title || '」' || coalesce(' — ' || nullif(btrim(p_reason), ''), ''), '/condolences');
  end if;
end
$$;

revoke execute on function public.submit_condolence(public.condolence_kind, text, uuid, date, text, text) from public, anon;
revoke execute on function public.publish_condolence(uuid, boolean) from public, anon;
revoke execute on function public.reject_condolence(uuid, text) from public, anon;
grant execute on function public.submit_condolence(public.condolence_kind, text, uuid, date, text, text) to authenticated;
grant execute on function public.publish_condolence(uuid, boolean) to authenticated;
grant execute on function public.reject_condolence(uuid, text) to authenticated;

select '경조사 회원 등록 설치 완료' as result;
