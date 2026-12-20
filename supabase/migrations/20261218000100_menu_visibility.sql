-- =====================================================================
-- 7. 메뉴별 공개 범위 설정 (관리자가 [관리자 설정 > 메뉴 공개 범위]에서 선택)
-- ---------------------------------------------------------------------
--  all   : 승인된 회원 전체
--  staff : 운영진(최고관리자·일반관리자·감사)   ※ 건의는 + 작성자 본인
--  admin : 관리자(최고관리자·일반관리자)만      ※ 건의는 + 작성자 본인
-- 화면 숨김이 아니라 RLS(서버 규칙)가 이 설정을 따른다.
-- 이 파일은 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if not exists (select 1 from pg_type where typname = 'visibility_level' and typnamespace = 'public'::regnamespace) then
    create type public.visibility_level as enum ('all', 'staff', 'admin');
  end if;
end
$$;

create table if not exists public.menu_settings (
  menu_key    text primary key,
  visibility  public.visibility_level not null default 'all',
  updated_by  uuid references public.members (id),
  updated_at  timestamptz not null default now(),
  constraint menu_settings_key_ck check (menu_key in
    ('members', 'dues', 'finance', 'events', 'notices', 'suggestions', 'polls', 'condolences', 'albums', 'reports')),
  -- 회계·명부 관련 메뉴는 감사가 항상 볼 수 있어야 하므로 '관리자만'을 허용하지 않음
  constraint menu_settings_finance_ck check (
    menu_key not in ('members', 'dues', 'finance', 'reports') or visibility in ('all', 'staff'))
);
comment on table public.menu_settings is '메뉴별 공개 범위. 행 추가·삭제 없이 visibility 만 바꾼다';

insert into public.menu_settings (menu_key, visibility)
select v.k, v.vis::public.visibility_level from (values
  ('members', 'all'),        -- 회원 명부(연락처는 항상 본인·운영진만)
  ('dues', 'staff'),         -- 다른 회원 회비 납부 현황(미납자 명단). 본인 회비는 항상 본인에게 보임
  ('finance', 'all'),        -- 수입·지출(일반회원에게 입금자명 마스킹)
  ('events', 'all'),
  ('notices', 'all'),
  ('suggestions', 'staff'),  -- 새로 쓰는 건의의 공개 범위(작성자 본인은 항상 봄)
  ('polls', 'all'),
  ('condolences', 'all'),
  ('albums', 'all'),
  ('reports', 'all')
) as v(k, vis)
where not exists (select 1 from public.menu_settings s where s.menu_key = v.k);

alter table public.menu_settings enable row level security;

drop trigger if exists set_updated_at on public.menu_settings;
create trigger set_updated_at before update on public.menu_settings
  for each row execute function public.set_updated_at();
drop trigger if exists zz_audit on public.menu_settings;
create trigger zz_audit after insert or update or delete on public.menu_settings
  for each row execute function public.audit_row_change();

create or replace function public.menu_settings_stamp()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  new.updated_by := public.current_member_id();
  return new;
end
$$;
drop trigger if exists menu_settings_stamp on public.menu_settings;
create trigger menu_settings_stamp before update on public.menu_settings
  for each row execute function public.menu_settings_stamp();

drop policy if exists menu_settings_select on public.menu_settings;
create policy menu_settings_select on public.menu_settings
  for select to authenticated using ((select public.is_approved()));
drop policy if exists menu_settings_update on public.menu_settings;
create policy menu_settings_update on public.menu_settings
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 권한 확인 함수
-- ---------------------------------------------------------------------
create or replace function public.visibility_allows(p_level public.visibility_level)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select case coalesce(p_level, 'all')
    when 'all'   then public.is_approved()
    when 'staff' then public.can_view_all()
    when 'admin' then public.is_admin()
  end
$$;

create or replace function public.can_view_menu(p_menu_key text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select public.visibility_allows(
    (select s.visibility from public.menu_settings s where s.menu_key = p_menu_key))
$$;

-- ---------------------------------------------------------------------
-- 일반 콘텐츠 메뉴: 공지·행사·투표·경조사·사진첩
-- (보관 처리된 행은 운영진만)
-- ---------------------------------------------------------------------
do $$
declare
  pair text[];
  pairs text[][] := array[
    ['notices', 'notices'], ['events', 'events'], ['polls', 'polls'],
    ['condolences', 'condolences'], ['albums', 'albums'], ['photos', 'albums']
  ];
  i int;
begin
  for i in 1 .. array_length(pairs, 1) loop
    execute format('drop policy if exists %1$s_select on public.%1$I', pairs[i][1]);
    execute format($f$
      create policy %1$s_select on public.%1$I
        for select to authenticated
        using ((select public.can_view_menu(%2$L)) and (deleted_at is null or (select public.can_view_all())))
    $f$, pairs[i][1], pairs[i][2]);
  end loop;
end
$$;

drop policy if exists poll_options_select on public.poll_options;
create policy poll_options_select on public.poll_options
  for select to authenticated using ((select public.can_view_menu('polls')));

drop policy if exists poll_votes_insert on public.poll_votes;
create policy poll_votes_insert on public.poll_votes
  for insert to authenticated
  with check ((select public.can_view_menu('polls')) and member_id = (select public.current_member_id()));

drop policy if exists event_attendees_select on public.event_attendees;
create policy event_attendees_select on public.event_attendees
  for select to authenticated using ((select public.can_view_menu('events')));
drop policy if exists event_attendees_insert on public.event_attendees;
create policy event_attendees_insert on public.event_attendees
  for insert to authenticated
  with check (
    (select public.is_admin())
    or ((select public.can_view_menu('events')) and member_id = (select public.current_member_id()))
  );
drop policy if exists event_attendees_update on public.event_attendees;
create policy event_attendees_update on public.event_attendees
  for update to authenticated
  using ((select public.is_admin()) or ((select public.can_view_menu('events')) and member_id = (select public.current_member_id())))
  with check ((select public.is_admin()) or ((select public.can_view_menu('events')) and member_id = (select public.current_member_id())));

-- 결산 기간(통계·결산 메뉴)
drop policy if exists fiscal_periods_select on public.fiscal_periods;
create policy fiscal_periods_select on public.fiscal_periods
  for select to authenticated using ((select public.can_view_menu('reports')));

-- ---------------------------------------------------------------------
-- 회비: 본인 것은 항상, 다른 회원 것은 설정이 '전체 회원'일 때만(운영진은 항상)
-- ---------------------------------------------------------------------
drop policy if exists dues_assessments_select on public.dues_assessments;
create policy dues_assessments_select on public.dues_assessments
  for select to authenticated
  using (
    (select public.can_view_all())
    or (
      (select public.is_approved()) and deleted_at is null
      and (member_id = (select public.current_member_id()) or (select public.can_view_menu('dues')))
    )
  );

drop policy if exists payment_allocations_select on public.payment_allocations;
create policy payment_allocations_select on public.payment_allocations
  for select to authenticated
  using (
    (select public.can_view_all())
    or (
      (select public.is_approved()) and deleted_at is null
      and (
        (select public.can_view_menu('dues'))
        or exists (
          select 1 from public.dues_assessments a
          where a.id = assessment_id and a.member_id = (select public.current_member_id())
        )
      )
    )
  );

-- ---------------------------------------------------------------------
-- 건의: 작성 시점의 공개 범위를 건의마다 저장(설정을 바꿔도 이미 쓴 건의는 그대로)
-- ---------------------------------------------------------------------
alter table public.suggestions
  add column if not exists visibility public.visibility_level not null default 'staff';

create or replace function public.suggestions_set_visibility()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  new.visibility := coalesce(
    (select s.visibility from public.menu_settings s where s.menu_key = 'suggestions'), 'staff');
  return new;
end
$$;
drop trigger if exists suggestions_set_visibility on public.suggestions;
create trigger suggestions_set_visibility before insert on public.suggestions
  for each row execute function public.suggestions_set_visibility();

drop policy if exists suggestions_select on public.suggestions;
create policy suggestions_select on public.suggestions
  for select to authenticated
  using (
    (select public.is_admin())
    or (
      deleted_at is null
      and (
        ((select public.is_approved()) and author_id = (select public.current_member_id()))
        or (select public.visibility_allows(visibility))
      )
    )
  );

-- ---------------------------------------------------------------------
-- 서버 함수에도 같은 규칙 적용
-- ---------------------------------------------------------------------
create or replace function public.get_member_directory()
returns table (
  id uuid, name text, cohort text, class_name text, company text, job_title text,
  phone text, email text, role public.app_role, is_me boolean
)
language sql stable security definer set search_path = ''
as $$
  with me as (
    select public.is_approved() as approved, public.can_view_all() as staff, auth.uid() as uid,
           public.can_view_menu('members') as menu_ok
  )
  select m.id,
         -- 명부가 운영진 전용이면 일반회원에게는 본인만 보임
         m.name, m.cohort, m.class_name, m.company, m.job_title,
         case when me.staff or m.user_id = me.uid then m.phone end,
         case when me.staff or m.user_id = me.uid then m.email end,
         coalesce(r.role, 'member'::public.app_role),
         coalesce(m.user_id = me.uid, false)
    from public.members m
    cross join me
    left join public.membership_roles r on r.member_id = m.id
   where me.approved
     and m.status = 'approved'
     and m.deleted_at is null
     and (me.menu_ok or me.staff or m.user_id = me.uid)
   order by m.cohort nulls last, m.name
$$;

-- 이름 조회용(공지 작성자, 행사 응답자, 경조사 당사자 표시 등). 명부 공개 여부와 무관하게 이름만
create or replace function public.get_member_names()
returns table (id uuid, name text)
language sql stable security definer set search_path = ''
as $$
  select m.id, m.name
    from public.members m
   where public.is_approved() and m.deleted_at is null and m.status in ('approved', 'withdrawn')
$$;

create or replace function public.get_transactions_public(p_from date default null, p_to date default null)
returns table (
  id uuid, occurred_at timestamptz, direction public.txn_direction, amount bigint, counterparty_name text,
  balance_after bigint, category text, description text, event_id uuid, source public.txn_source,
  corrects_transaction_id uuid, is_mine boolean
)
language sql stable security definer set search_path = ''
as $$
  with me as (
    select public.is_approved() as approved, public.can_view_all() as staff, public.current_member_id() as mid,
           public.can_view_menu('finance') as menu_ok
  )
  select t.id, t.occurred_at, t.direction, t.amount,
         case when me.staff or t.member_id = me.mid then t.counterparty_name
              else public.mask_name(t.counterparty_name) end,
         t.balance_after, t.category, t.description, t.event_id, t.source, t.corrects_transaction_id,
         coalesce(t.member_id = me.mid, false)
    from public.transactions t
    cross join me
   where me.approved
     and (me.menu_ok or me.staff)
     and t.deleted_at is null
     and (p_from is null or public.kst_date(t.occurred_at) >= p_from)
     and (p_to is null or public.kst_date(t.occurred_at) <= p_to)
   order by t.occurred_at desc
$$;

create or replace function public.get_poll_results(p_poll_id uuid)
returns table (option_id uuid, label text, sort_order int, votes bigint)
language sql stable security definer set search_path = ''
as $$
  select o.id, o.label, o.sort_order, count(v.id)
    from public.poll_options o
    join public.polls p on p.id = o.poll_id and p.deleted_at is null
    left join public.poll_votes v on v.option_id = o.id
   where o.poll_id = p_poll_id and public.can_view_menu('polls')
   group by o.id, o.label, o.sort_order
   order by o.sort_order, o.label
$$;

-- ---------------------------------------------------------------------
-- 사진 파일(Storage)도 사진첩 공개 범위를 따름
-- ---------------------------------------------------------------------
drop policy if exists "photos: approved members read" on storage.objects;
drop policy if exists "photos: menu visibility read" on storage.objects;
create policy "photos: menu visibility read" on storage.objects
  for select to authenticated
  using (bucket_id = 'photos' and (select public.can_view_menu('albums')));

-- 함수 실행 권한
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
revoke execute on function public._anonymize_member(uuid, boolean) from authenticated;
revoke execute on function public._redact_personal(jsonb) from authenticated;
revoke execute on function public.bootstrap_super_admin(text) from authenticated;
revoke execute on function public.handle_new_user() from authenticated;
revoke execute on function public.handle_deleted_user() from authenticated;
revoke all on public.menu_settings from anon;

select '메뉴 공개 범위 설정 설치 완료' as result;
