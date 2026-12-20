-- =====================================================================
-- 여러 모임(멀티 테넌트): 사이트 하나에서 여러 모임이 각자 따로 운영
-- ---------------------------------------------------------------------
-- · 모든 표에 org_id(어느 모임 것인지)를 붙이고, 서버(RLS)가 "지금 보고 있는 모임"
--   것만 보이게 막는다. 앱 화면에서 숨기는 것이 아니라 DB 가 막는다.
-- · 지금까지의 자료는 모두 "첫 모임"(기존 모임)으로 들어간다. 모임이 하나뿐이면
--   지금과 똑같이 동작한다.
-- · 서버 함수(보안 정의자 함수)는 app_definer 라는 전용 역할이 소유하도록 바꿔,
--   함수 안에서도 RLS 가 적용되게 한다(다른 모임 자료를 건드릴 수 없음).
-- · 새 모임 만들기, 모임 바꾸기, 초대 링크로 다른 모임 들어가기 함수를 추가한다.
--
-- [개발자 메모] 이 파일 이후의 마이그레이션은 끝에 반드시
--   select public._apply_tenant_rules();
-- 를 넣는다. 새 표에 격리 정책을 붙이고, 새 서버 함수의 소유자를 app_definer 로
-- 바꾼다. RLS 를 건너뛰어야 하는 함수(로그인 계정·여러 모임을 다루는 것)만
-- _apply_tenant_rules 안의 v_keep 목록에 넣고, 그 함수 안에서 모임을 직접 확인한다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.ensure_auto_monthly_dues()') is null then
    raise exception '먼저 20270110000100_auto_monthly_dues.sql 을 실행하세요';
  end if;
end $$;

create extension if not exists btree_gist with schema extensions;

-- ---------------------------------------------------------------------
-- 1) 모임 목록 · 사용자별 "지금 보는 모임"
-- ---------------------------------------------------------------------
create table if not exists public.orgs (
  id          uuid primary key default gen_random_uuid(),
  created_by  uuid references auth.users (id) on delete set null,
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  plan        text not null default 'free'
);
comment on table public.orgs is '모임 목록. 모임 이름 등은 org_settings 에 있다';
alter table public.orgs enable row level security;   -- 직접 읽기 금지(my_orgs 함수로만)

create table if not exists public.user_prefs (
  user_id        uuid primary key references auth.users (id) on delete cascade,
  active_org_id  uuid references public.orgs (id) on delete set null,
  updated_at     timestamptz not null default now()
);
comment on table public.user_prefs is '로그인 사용자가 지금 보고 있는 모임';
alter table public.user_prefs enable row level security;   -- 직접 읽기 금지(함수로만)

-- 기존 자료가 들어갈 첫 모임
insert into public.orgs (created_at)
select coalesce((select min(created_at) from public.members), now())
 where not exists (select 1 from public.orgs);

-- ---------------------------------------------------------------------
-- 2) 기본 함수: 로그인 사용자 · 모임 하나뿐인지 · 지금 모임
-- ---------------------------------------------------------------------
-- auth.uid() 와 같다. app_definer 소유 함수는 auth 스키마를 못 쓰므로 이것을 쓴다
create or replace function public._uid()
returns uuid language sql stable set search_path = ''
as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
  )::uuid
$$;
grant execute on function public._uid() to anon, authenticated;

create or replace function public._single_org()
returns uuid language sql stable security definer set search_path = ''
as $$
  select case when count(*) = 1 then min(id::text)::uuid end
    from public.orgs where deleted_at is null
$$;

-- 지금 보고 있는 모임
--  1. 서버 함수가 잠깐 정해 둔 모임(app.org_id) — 로그인 없음(예약 작업) 또는 그 모임 회원일 때만
--  2. 사용자가 고른 모임(user_prefs) — 그 모임 회원일 때만
--  3. 사용자가 속한 모임(승인 → 대기 → 반려 순)
--  4. 모임이 하나뿐이면 그 모임(로그인 화면·처음 설치·SQL 편집기)
create or replace function public.current_org_id()
returns uuid language plpgsql stable security definer set search_path = ''
as $$
declare
  v_g   text := nullif(current_setting('app.org_id', true), '');
  v_uid uuid := public._uid();
  v     uuid;
begin
  if v_g is not null then
    v := v_g::uuid;
    if v_uid is null or exists (select 1 from public.members m where m.org_id = v and m.user_id = v_uid) then
      return v;
    end if;
    v := null;
  end if;

  if v_uid is not null then
    select p.active_org_id into v
      from public.user_prefs p
      join public.orgs o on o.id = p.active_org_id and o.deleted_at is null
     where p.user_id = v_uid
       and exists (select 1 from public.members m
                    where m.org_id = p.active_org_id and m.user_id = v_uid
                      and m.deleted_at is null and m.status <> 'withdrawn');
    if v is not null then return v; end if;

    select m.org_id into v
      from public.members m
      join public.orgs o on o.id = m.org_id and o.deleted_at is null
     where m.user_id = v_uid and m.deleted_at is null and m.status <> 'withdrawn'
     order by case m.status when 'approved' then 0 when 'pending' then 1 else 2 end, m.created_at
     limit 1;
    if v is not null then return v; end if;
  end if;

  return public._single_org();
end
$$;
grant execute on function public.current_org_id() to anon, authenticated;

-- 확장 함수 감싸기(app_definer 는 extensions 스키마를 직접 못 쓴다)
create or replace function public._x_digest(p text, p_alg text)
returns bytea language sql immutable security definer set search_path = ''
as $$ select extensions.digest(p, p_alg) $$;
create or replace function public._x_digest(p bytea, p_alg text)
returns bytea language sql immutable security definer set search_path = ''
as $$ select extensions.digest(p, p_alg) $$;
create or replace function public._x_random_bytes(n int)
returns bytea language sql volatile security definer set search_path = ''
as $$ select extensions.gen_random_bytes(n) $$;

-- ---------------------------------------------------------------------
-- 3) 서버 함수 전용 역할
-- ---------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'app_definer') then
    create role app_definer nologin noinherit;
  end if;
  -- Supabase 의 postgres 는 최고 권한이 아니다. 역할을 만들면 "관리" 권한만 생기고
  -- 그 역할로 바꾸는(SET) 권한은 없으므로, 함수 소유자를 넘길 수 있게 직접 준다.
  begin
    execute format('grant app_definer to %I with inherit true, set true', current_user);
  exception when syntax_error then
    -- PostgreSQL 15 이하(WITH SET 문법 없음)
    execute format('grant app_definer to %I', current_user);
  end;
  if not pg_has_role(current_user, 'app_definer', 'USAGE') then
    raise exception '현재 계정(%)이 app_definer 역할을 쓸 수 없습니다. SQL Editor 에서 postgres 계정으로 실행하세요.', current_user;
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 4) 모든 표에 org_id — 기존 자료는 첫 모임으로
--    (상수 기본값으로 붙이면 표를 다시 쓰지 않고, 트리거도 돌지 않는다)
-- ---------------------------------------------------------------------
do $$
declare
  v_first uuid := (select id from public.orgs order by created_at, id limit 1);
  t record;
begin
  for t in
    select c.relname from pg_class c
     where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
       and c.relname not in ('orgs', 'user_prefs', 'lunar_months')
       and not exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'org_id' and not a.attisdropped)
  loop
    execute format('alter table public.%I add column org_id uuid not null default %L references public.orgs (id)',
                   t.relname, v_first);
  end loop;
end $$;

-- 모임마다 따로 있어야 하는 "하나뿐" 규칙들
do $$
begin
  -- 회원: 한 계정이 여러 모임에 가입할 수 있다(모임마다 한 번)
  alter table public.members drop constraint if exists members_user_id_key;
  if not exists (select 1 from pg_constraint where conname = 'members_org_user_key') then
    alter table public.members add constraint members_org_user_key unique (org_id, user_id);
  end if;
  create index if not exists members_user_id_idx on public.members (user_id);

  alter table public.dues_types drop constraint if exists dues_types_code_key;
  if not exists (select 1 from pg_constraint where conname = 'dues_types_org_code_key') then
    alter table public.dues_types add constraint dues_types_org_code_key unique (org_id, code);
  end if;

  alter table public.transactions drop constraint if exists transactions_dedupe_hash_key;
  if not exists (select 1 from pg_constraint where conname = 'transactions_org_dedupe_key') then
    alter table public.transactions add constraint transactions_org_dedupe_key unique (org_id, dedupe_hash);
  end if;

  alter table public.bylaws_versions drop constraint if exists bylaws_versions_version_key;
  if not exists (select 1 from pg_constraint where conname = 'bylaws_versions_org_version_key') then
    alter table public.bylaws_versions add constraint bylaws_versions_org_version_key unique (org_id, version);
  end if;

  alter table public.menu_settings drop constraint if exists menu_settings_pkey;
  if not exists (select 1 from pg_constraint where conname = 'menu_settings_org_pkey') then
    alter table public.menu_settings add constraint menu_settings_org_pkey primary key (org_id, menu_key);
  end if;

  -- 모임 정보 한 줄 → 모임마다 한 줄 (id 열은 앱 호환을 위해 남긴다. 항상 true)
  alter table public.org_settings drop constraint if exists org_settings_pkey;
  if not exists (select 1 from pg_constraint where conname = 'org_settings_org_pkey') then
    alter table public.org_settings add constraint org_settings_org_pkey primary key (org_id);
  end if;
  alter table public.org_private_settings drop constraint if exists org_private_settings_pkey;
  if not exists (select 1 from pg_constraint where conname = 'org_private_settings_org_pkey') then
    alter table public.org_private_settings add constraint org_private_settings_org_pkey primary key (org_id);
  end if;

  -- 결산 기간 겹침 금지: 같은 모임 안에서만
  alter table public.fiscal_periods drop constraint if exists fiscal_periods_no_overlap;
  if not exists (select 1 from pg_constraint where conname = 'fiscal_periods_org_no_overlap') then
    alter table public.fiscal_periods add constraint fiscal_periods_org_no_overlap
      exclude using gist (org_id with =, daterange(start_date, end_date, '[]') with &&);
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 5) RLS 를 건너뛰는 함수들 — 모임을 직접 확인하도록 고침
-- ---------------------------------------------------------------------

-- 감사 기록: 바뀐 행의 모임으로 남긴다
create or replace function public.audit_row_change()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  v_old     jsonb;
  v_new     jsonb;
  v_row     jsonb;
  v_action  text := tg_op;
  v_changed text[];
  v_record  text;
begin
  if tg_op in ('UPDATE', 'DELETE') then v_old := to_jsonb(old); end if;
  if tg_op in ('INSERT', 'UPDATE') then v_new := to_jsonb(new); end if;

  if tg_op = 'UPDATE' then
    select coalesce(array_agg(n.key order by n.key), '{}')
      into v_changed
      from jsonb_each(v_new) n
     where n.key <> 'updated_at'
       and n.value is distinct from (v_old -> n.key);

    if cardinality(v_changed) = 0 then
      return null;
    end if;

    if (v_old ->> 'deleted_at') is null and (v_new ->> 'deleted_at') is not null then
      v_action := 'SOFT_DELETE';
    elsif (v_old ->> 'deleted_at') is not null and (v_new ->> 'deleted_at') is null then
      v_action := 'RESTORE';
    end if;
  end if;

  v_row := coalesce(v_new, v_old);
  v_record := coalesce(v_row ->> 'id', concat_ws(':', v_row ->> 'event_id', v_row ->> 'member_id'));

  insert into public.audit_logs
    (org_id, actor_user_id, actor_member_id, actor_role, action, table_name, record_id, old_data, new_data, changed_fields)
  values
    (coalesce((v_row ->> 'org_id')::uuid, public.current_org_id()),
     auth.uid(), public.current_member_id(), public.current_app_role(),
     v_action, tg_table_name, v_record, v_old, v_new, v_changed);

  return null;
end
$$;

-- 초대 링크 적용(가입 직후 · 로그인한 사람이 다른 모임에 들어갈 때)
create or replace function public._apply_invite(p_member uuid, p_invite uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_org  uuid;
  v_auto boolean;
  v_by   uuid;
begin
  select org_id into v_org from public.members where id = p_member and status = 'pending' and deleted_at is null;
  if v_org is null then return false; end if;

  update public.member_invites i
     set use_count = i.use_count + 1
   where i.id = p_invite and i.org_id = v_org and public._invite_usable(i)
  returning i.auto_approve, i.created_by into v_auto, v_by;
  if not found then return false; end if;

  perform set_config('app.member_rpc', 'on', true);
  update public.members
     set joined_invite_id = p_invite,
         status      = case when v_auto then 'approved' else status end,
         approved_at = case when v_auto then now() else approved_at end,
         approved_by = case when v_auto then v_by else approved_by end
   where id = p_member;
  perform set_config('app.member_rpc', 'off', true);

  if v_auto then
    insert into public.membership_roles (org_id, member_id, role, granted_by)
    values (v_org, p_member, 'member', v_by)
    on conflict (member_id) do nothing;
    insert into public.notifications (org_id, member_id, title, body, link)
    values (v_org, p_member, '가입을 환영합니다', '초대 링크로 가입되어 바로 모든 메뉴를 쓸 수 있습니다.', '/');
  end if;
  return true;
exception when others then
  -- 초대 처리에 문제가 있어도 가입 자체는 막지 않는다(승인 대기로 남음)
  perform set_config('app.member_rpc', 'off', true);
  return false;
end
$$;

-- 회원가입(로그인 계정이 생길 때): 초대 링크의 모임으로. 모임이 하나뿐이면 그 모임으로.
-- 모임이 여럿인데 초대 링크가 없으면 회원 행을 만들지 않는다(앱에서 새 모임 만들기 / 초대 링크).
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_provider text := coalesce(new.raw_app_meta_data ->> 'provider', 'email');
  v_lunar boolean := coalesce(meta ->> 'birth_lunar', '') = 'true';
  v_y smallint := public._meta_smallint(meta ->> 'birth_year');
  v_m smallint := public._meta_smallint(meta ->> 'birth_month');
  v_d smallint := public._meta_smallint(meta ->> 'birth_day');
  v_code text := lower(btrim(coalesce(meta ->> 'invite_code', '')));
  v_invite public.member_invites;
  v_org uuid;
  v_member uuid;
begin
  if coalesce(meta ->> 'privacy_consent', '') <> 'true' then
    -- 카카오 등 소셜 로그인: 동의는 앱의 「가입 마무리」 화면에서 받는다(회원 행은 그때 만든다)
    if v_provider not in ('email', 'phone') then
      return new;
    end if;
    raise exception '개인정보 수집·이용 동의가 필요합니다.' using errcode = 'P0001';
  end if;

  if v_code <> '' then
    select * into v_invite from public.member_invites where code = v_code;
    if v_invite.id is not null and public._invite_usable(v_invite) then
      v_org := v_invite.org_id;
    else
      v_invite := null;
    end if;
  end if;
  if v_org is null then
    -- 「새 모임 만들기」로 가입: 회원 행은 모임을 만들 때 생긴다
    if coalesce(meta ->> 'new_org', '') = 'true' then
      return new;
    end if;
    v_org := public._single_org();
    if v_org is null then
      return new;
    end if;
  end if;

  if not (
    v_m between 1 and 12
    and v_d between 1 and case when v_lunar then 30 when v_m = 2 then 29 when v_m in (4, 6, 9, 11) then 30 else 31 end
    and (v_y is null or v_y between 1900 and 2100)
  ) or v_m is null or v_d is null then
    v_y := null; v_m := null; v_d := null; v_lunar := false;
  end if;

  perform set_config('app.org_id', v_org::text, true);
  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (org_id, user_id, name, email, phone, cohort, class_name, status, privacy_consent_at, privacy_consent_version,
     birth_year, birth_month, birth_day, birth_lunar)
  values (
    v_org,
    new.id,
    coalesce(nullif(btrim(meta ->> 'name'), ''), split_part(new.email, '@', 1)),
    new.email,
    nullif(btrim(meta ->> 'phone'), ''),
    nullif(btrim(meta ->> 'cohort'), ''),
    nullif(btrim(meta ->> 'class_name'), ''),
    'pending',
    now(),
    coalesce(nullif(meta ->> 'privacy_consent_version', ''), 'v1'),
    v_y, v_m, v_d, v_lunar
  )
  returning id into v_member;
  perform set_config('app.member_rpc', 'off', true);

  if v_invite.id is not null then
    perform public._apply_invite(v_member, v_invite.id);
  end if;
  return new;
end
$$;

-- 초대 링크 적용은 handle_new_user 가 한다(같은 트리거가 남아 있어도 아무것도 안 함)
create or replace function public.apply_member_invite()
returns trigger language plpgsql security definer set search_path = ''
as $$ begin return new; end $$;

-- 로그인 계정 삭제: 그 계정이 들어 있는 모든 모임에서 탈퇴 처리
create or replace function public.handle_deleted_user()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare r record;
begin
  for r in select id, org_id from public.members where user_id = old.id loop
    perform set_config('app.org_id', r.org_id::text, true);
    perform set_config('app.deleting_user_org', r.org_id::text, true);
    perform public._anonymize_member(r.id, false);
  end loop;
  perform set_config('app.deleting_user_org', '', true);
  perform set_config('app.org_id', '', true);
  return old;
end
$$;

-- 탈퇴(개인정보 파기·회계 익명화): 지금 모임의 회원만. 로그인 계정은 다른 모임에 없을 때만 삭제
create or replace function public._anonymize_member(p_member_id uuid, p_delete_auth_user boolean)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  m public.members%rowtype;
  v_label text;
  v_prev text := current_setting('app.org_id', true);
begin
  select * into m from public.members where id = p_member_id for update;
  -- 지금 모임의 회원만(계정 삭제 트리거는 그 회원의 모임을 직접 알려 준다)
  if not found or m.org_id is distinct from
       coalesce(nullif(current_setting('app.deleting_user_org', true), '')::uuid, public.current_org_id()) then
    raise exception '회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  if m.anonymized_at is not null then
    return;
  end if;

  if exists (select 1 from public.membership_roles r where r.member_id = p_member_id and r.role = 'super_admin')
     and (select count(*) from public.membership_roles r
            join public.members x on x.id = r.member_id
           where r.role = 'super_admin' and x.status = 'approved' and x.org_id = m.org_id) <= 1 then
    raise exception '마지막 최고관리자는 탈퇴할 수 없습니다. 다른 회원을 최고관리자로 지정한 뒤 탈퇴하세요.'
      using errcode = 'P0001';
  end if;

  v_label := '탈퇴회원-' || upper(left(replace(p_member_id::text, '-', ''), 6));

  -- 아래 변경에 따라 도는 검사들이 이 모임 기준으로 돌게 한다
  perform set_config('app.org_id', m.org_id::text, true);
  perform set_config('app.member_rpc', 'on', true);
  perform set_config('app.anonymizing', 'on', true);

  -- 1) 회계 기록: 금액·일시·잔액은 보존, 이름·계좌만 익명화 (결산 확정 기간도 이 변경만 허용)
  update public.transactions
     set counterparty_name = v_label, counterparty_account = null
   where member_id = p_member_id;

  update public.transaction_import_rows r
     set counterparty_name = v_label, raw = null
   where r.transaction_id in (select t.id from public.transactions t where t.member_id = p_member_id);

  -- 2) 개인정보가 담긴 부가 데이터 파기
  delete from public.member_aliases where member_id = p_member_id;
  delete from public.notifications where member_id = p_member_id;
  update public.membership_roles set role = 'member' where member_id = p_member_id;

  -- 3) 회원 행 익명화
  update public.members
     set name = v_label, email = null, phone = null, address = null, company = null, job_title = null,
         bank_name = null, bank_account = null, rejected_reason = null,
         user_id = null, status = 'withdrawn', withdrawn_at = coalesce(withdrawn_at, now()), anonymized_at = now()
   where id = p_member_id;

  -- 4) 감사 로그에 남아 있는 개인정보 제거(금액 등 회계 정보는 유지)
  perform set_config('app.audit_redact', 'on', true);
  update public.audit_logs l
     set old_data = public._redact_personal(l.old_data),
         new_data = public._redact_personal(l.new_data)
   where l.org_id = m.org_id
     and ((l.table_name in ('members', 'membership_roles') and
            (l.record_id = p_member_id::text or l.old_data ->> 'member_id' = p_member_id::text))
      or (l.table_name in ('member_aliases', 'transactions') and
            (l.old_data ->> 'member_id' = p_member_id::text or l.new_data ->> 'member_id' = p_member_id::text)));
  perform set_config('app.audit_redact', 'off', true);

  perform set_config('app.anonymizing', 'off', true);
  perform set_config('app.member_rpc', 'off', true);
  perform set_config('app.org_id', coalesce(v_prev, ''), true);

  -- 5) 로그인 계정 삭제: 다른 모임에도 가입돼 있으면 계정은 남긴다(이 모임에서만 탈퇴)
  if p_delete_auth_user and m.user_id is not null
     and not exists (select 1 from public.members x where x.user_id = m.user_id) then
    delete from auth.users where id = m.user_id;
  end if;
end
$$;

-- 아이디 회원 비밀번호 초기화: 지금 모임 회원이고, 다른 모임에는 없는 계정만
create or replace function public.admin_reset_password(p_member_id uuid)
returns text language plpgsql security definer set search_path = ''
as $$
declare
  v_org uuid := public.current_org_id();
  v_user_id uuid;
  v_status text;
  v_email text;
  v_role public.app_role;
  v_chars constant text := 'abcdefghjkmnpqrstuvwxyz23456789';  -- 헷갈리는 i l o 0 1 제외
  v_bytes bytea := extensions.gen_random_bytes(8);
  v_pw text := '';
  i int;
begin
  if not public.is_admin() then
    raise exception '관리자만 비밀번호를 초기화할 수 있습니다.' using errcode = '42501';
  end if;

  select m.user_id, m.status::text, u.email, coalesce(r.role, 'member'::public.app_role)
    into v_user_id, v_status, v_email, v_role
    from public.members m
    join auth.users u on u.id = m.user_id
    left join public.membership_roles r on r.member_id = m.id
   where m.id = p_member_id and m.deleted_at is null and m.org_id = v_org;

  if v_user_id is null or v_status = 'withdrawn' then
    raise exception '로그인 계정이 있는 회원이 아닙니다.' using errcode = 'P0001';
  end if;
  if v_user_id = auth.uid() then
    raise exception '본인 비밀번호는 내 정보 → 비밀번호 바꾸기에서 바꾸세요.' using errcode = 'P0001';
  end if;
  if not public.is_id_login_email(v_email) then
    raise exception '이메일로 가입한 회원입니다. 로그인 화면의 「비밀번호 찾기」로 직접 바꿀 수 있습니다.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.members x where x.user_id = v_user_id and x.org_id <> v_org) then
    raise exception '다른 모임에도 가입된 계정이라 여기서는 비밀번호를 초기화할 수 없습니다.' using errcode = 'P0001';
  end if;
  if v_role <> 'member' and not public.is_super_admin() then
    raise exception '운영진 계정의 비밀번호는 최고관리자만 초기화할 수 있습니다.' using errcode = '42501';
  end if;

  for i in 0..7 loop
    v_pw := v_pw || substr(v_chars, 1 + (get_byte(v_bytes, i) % length(v_chars)), 1);
  end loop;

  update auth.users
     set encrypted_password = extensions.crypt(v_pw, extensions.gen_salt('bf')),
         updated_at = now()
   where id = v_user_id;

  insert into public.audit_logs
    (org_id, actor_user_id, actor_member_id, actor_role, action, table_name, record_id, new_data)
  values
    (v_org, auth.uid(), public.current_member_id(), public.current_app_role(),
     'PASSWORD_RESET', 'members', p_member_id::text, jsonb_build_object('note', '관리자가 임시 비밀번호 발급'));

  return v_pw;
end
$$;

-- 소셜 로그인 「가입 마무리」: 초대 링크의 모임 또는 지금 모임으로
drop function if exists public.complete_social_signup(text, boolean, text, text, text, text);
create or replace function public.complete_social_signup(
  p_name text, p_privacy_consent boolean, p_consent_version text default null,
  p_phone text default null, p_cohort text default null, p_class_name text default null,
  p_invite_code text default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_name text := btrim(coalesce(p_name, ''));
  v_invite public.member_invites;
  v_org uuid;
  v_id uuid;
begin
  if v_uid is null then
    raise exception '로그인이 필요합니다.' using errcode = '42501';
  end if;
  if p_privacy_consent is not true then
    raise exception '개인정보 수집·이용 동의가 필요합니다.' using errcode = 'P0001';
  end if;
  if length(v_name) not between 1 and 30 then
    raise exception '이름을 정확히 입력하세요.' using errcode = 'P0001';
  end if;

  if nullif(btrim(p_invite_code), '') is not null then
    select * into v_invite from public.member_invites where code = lower(btrim(p_invite_code));
    if v_invite.id is not null and public._invite_usable(v_invite) then
      v_org := v_invite.org_id;
    else
      v_invite := null;
    end if;
  end if;
  v_org := coalesce(v_org, public.current_org_id());
  if v_org is null then
    raise exception '들어갈 모임이 정해지지 않았습니다. 초대 링크로 들어오거나 새 모임을 만드세요.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.members where user_id = v_uid and org_id = v_org) then
    raise exception '이미 가입 신청을 했습니다.' using errcode = 'P0001';
  end if;

  select nullif(btrim(u.email), '') into v_email from auth.users u where u.id = v_uid;

  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (org_id, user_id, name, email, phone, cohort, class_name, status, privacy_consent_at, privacy_consent_version)
  values (
    v_org, v_uid, v_name, v_email,
    nullif(btrim(left(p_phone, 30)), ''),
    nullif(btrim(left(p_cohort, 30)), ''),
    nullif(btrim(left(p_class_name, 30)), ''),
    'pending', now(),
    coalesce(nullif(left(p_consent_version, 40), ''), 'v1')
  )
  returning id into v_id;
  perform set_config('app.member_rpc', 'off', true);

  insert into public.user_prefs (user_id, active_org_id) values (v_uid, v_org)
  on conflict (user_id) do update set active_org_id = excluded.active_org_id, updated_at = now();

  perform set_config('app.org_id', v_org::text, true);
  if v_invite.id is not null then
    perform public._apply_invite(v_id, v_invite.id);
  end if;
  return v_id;
end
$$;
revoke all on function public.complete_social_signup(text, boolean, text, text, text, text, text) from public, anon;
grant execute on function public.complete_social_signup(text, boolean, text, text, text, text, text) to authenticated;

-- 초대 링크 미리 보기(로그인 전): 그 링크의 모임 이름
create or replace function public.get_member_invite(p_code text)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  i public.member_invites;
  o public.org_settings;
begin
  select * into i from public.member_invites where code = lower(btrim(coalesce(p_code, '')));
  if i.id is null or not public._invite_usable(i) then
    select * into o from public.org_settings where org_id = public._single_org();
    return jsonb_build_object('valid', false, 'org_name', o.org_name);
  end if;
  select * into o from public.org_settings where org_id = i.org_id;
  return jsonb_build_object(
    'valid', true,
    'org_id', i.org_id,
    'org_name', o.org_name,
    'org_type', o.org_type,
    'auto_approve', i.auto_approve,
    'expires_at', i.expires_at
  );
end
$$;

-- 회비 확인 링크(로그인 없이): 그 회원 모임의 이름
create or replace function public.get_dues_by_link(p_token text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_link public.dues_share_links%rowtype;
  v_member public.members%rowtype;
  v_year int := extract(year from now() at time zone 'Asia/Seoul')::int;
  v_org text;
  v_items jsonb;
begin
  if p_token is null or length(p_token) < 20 or length(p_token) > 64 then
    raise exception '링크가 올바르지 않거나 만료되었습니다. 총무에게 새 링크를 요청하세요.' using errcode = 'P0002';
  end if;

  select * into v_link from public.dues_share_links
   where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
     and revoked_at is null and expires_at > now();
  if not found then
    raise exception '링크가 올바르지 않거나 만료되었습니다. 총무에게 새 링크를 요청하세요.' using errcode = 'P0002';
  end if;

  select * into v_member from public.members
   where id = v_link.member_id and org_id = v_link.org_id and status = 'approved' and deleted_at is null;
  if not found then
    raise exception '링크가 올바르지 않거나 만료되었습니다. 총무에게 새 링크를 요청하세요.' using errcode = 'P0002';
  end if;

  perform set_config('app.org_id', v_link.org_id::text, true);
  update public.dues_share_links
     set last_used_at = now(), use_count = use_count + 1
   where id = v_link.id;

  select org_name into v_org from public.org_settings where org_id = v_link.org_id;

  select coalesce(jsonb_agg(jsonb_build_object(
           'type_name', dt.name, 'billing_cycle', dt.billing_cycle, 'sort_order', dt.sort_order,
           'fiscal_year', a.fiscal_year, 'period_label', a.period_label,
           'amount', a.amount, 'paid_amount', a.paid_amount, 'status', a.status, 'due_date', a.due_date)
         order by a.fiscal_year, dt.sort_order, a.period_label), '[]')
    into v_items
    from public.dues_assessments a
    join public.dues_types dt on dt.id = a.dues_type_id
   where a.member_id = v_member.id and a.deleted_at is null
     and (a.fiscal_year = v_year or (a.fiscal_year < v_year and a.status in ('unpaid', 'partial')));

  return jsonb_build_object(
    'org_name', coalesce(v_org, '우리 모임'),
    'member_name', public.mask_name(v_member.name),
    'year', v_year,
    'items', v_items,
    'expires_at', v_link.expires_at,
    'generated_at', now());
end
$$;

-- SQL 편집기용 첫 최고관리자 지정: 그 이메일 회원의 모임에서
create or replace function public.bootstrap_super_admin(p_email text)
returns text language plpgsql security definer set search_path = ''
as $$
declare
  v_member_id uuid;
  v_org uuid;
begin
  select id, org_id into v_member_id, v_org
    from public.members
   where lower(email) = lower(btrim(p_email)) and deleted_at is null and status <> 'withdrawn'
     and (public._single_org() is not null or org_id = public.current_org_id() or public.current_org_id() is null)
   order by created_at
   limit 1;
  if v_member_id is null then
    raise exception '% 로 가입한 회원이 없습니다. 먼저 앱에서 회원가입을 해주세요.', p_email;
  end if;

  if exists (
    select 1 from public.membership_roles r join public.members m on m.id = r.member_id
     where r.role = 'super_admin' and m.status = 'approved' and m.org_id = v_org
  ) then
    raise exception '이미 최고관리자가 있습니다. 앱의 [관리자 설정 > 역할 관리]에서 지정하세요.';
  end if;

  perform set_config('app.org_id', v_org::text, true);
  perform set_config('app.member_rpc', 'on', true);
  update public.members
     set status = 'approved', approved_at = coalesce(approved_at, now()), rejected_at = null, rejected_reason = null
   where id = v_member_id;
  perform set_config('app.member_rpc', 'off', true);

  insert into public.membership_roles (org_id, member_id, role)
  values (v_org, v_member_id, 'super_admin')
  on conflict (member_id) do update set role = 'super_admin', granted_at = now();

  return p_email || ' 님이 최고관리자로 지정되었습니다.';
end
$$;
revoke all on function public.bootstrap_super_admin(text) from public, anon, authenticated;

-- 첨부 파일이 지금 모임 것인지(사진: 앨범/…, 영수증: txn/거래/…, 은행 파일: 가져오기/…)
create or replace function public.storage_path_in_org(p_bucket text, p_name text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select case p_bucket
    when 'photos' then exists (select 1 from public.albums a where a.id::text = split_part(p_name, '/', 1))
    when 'receipts' then split_part(p_name, '/', 1) = 'txn'
                     and exists (select 1 from public.transactions t where t.id::text = split_part(p_name, '/', 2))
    when 'imports' then exists (select 1 from public.transaction_imports i where i.id::text = split_part(p_name, '/', 1))
    else true
  end
$$;

drop policy if exists "files: same org only" on storage.objects;
create policy "files: same org only" on storage.objects
  as restrictive for all to public
  using (bucket_id not in ('photos', 'receipts', 'imports') or (select public.storage_path_in_org(bucket_id, name)))
  with check (bucket_id not in ('photos', 'receipts', 'imports') or (select public.storage_path_in_org(bucket_id, name)));

-- ---------------------------------------------------------------------
-- 6) 새 모임 만들기 · 내 모임 목록 · 모임 바꾸기 · 초대 링크로 들어가기
-- ---------------------------------------------------------------------

-- 새 모임 기본 설정(모임 정보, 메뉴 공개 범위, 회비 종류)
create or replace function public._seed_org(p_org uuid, p_name text, p_type text)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.org_settings (org_id, org_name, org_type, member_word, group1_label, group1_required, group2_label)
  select p_org, p_name, p_type, x.w, x.g1, x.r1, x.g2
    from (values
      ('alumni',   '동문', '기수',            true,  '반'),
      ('club',     '회원', '기수',            false, null),
      ('gye',      '계원', null,              false, null),
      ('religion', '회원', '소속(구역·목장)', false, null),
      ('parents',  '회원', '자녀 학년',       false, '반'),
      ('work',     '회원', '부서',            false, null),
      ('other',    '회원', null,              false, null)
    ) as x(t, w, g1, r1, g2)
   where x.t = p_type
  on conflict (org_id) do nothing;

  insert into public.org_private_settings (org_id) values (p_org) on conflict (org_id) do nothing;

  insert into public.menu_settings (org_id, menu_key, visibility)
  select p_org, k, v::public.visibility_level
    from (values ('members', 'all'), ('dues', 'staff'), ('finance', 'all'), ('events', 'all'),
                 ('notices', 'all'), ('suggestions', 'staff'), ('polls', 'all'), ('condolences', 'all'),
                 ('albums', 'all'), ('reports', 'all')) as x(k, v)
  on conflict (org_id, menu_key) do nothing;

  insert into public.dues_types (org_id, code, name, description, is_recurring, sort_order, billing_cycle)
  values
    (p_org, 'annual',     '월회비',   '매달 내는 회비', true, 1, 'monthly'),
    (p_org, 'special',    '특별회비', '총회·행사 등 특별한 목적으로 걷는 회비', false, 2, 'once'),
    (p_org, 'condolence', '경조회비', '경조사 지원을 위한 적립 회비', true, 3, 'yearly')
  on conflict (org_id, code) do nothing;
end
$$;

create or replace function public._set_active_org(p_uid uuid, p_org uuid)
returns void language sql security definer set search_path = ''
as $$
  insert into public.user_prefs (user_id, active_org_id) values (p_uid, p_org)
  on conflict (user_id) do update set active_org_id = excluded.active_org_id, updated_at = now()
$$;

-- 가입 동의: 직접 체크했거나, 회원가입 때 동의했으면 통과
create or replace function public._consent_ok(p_uid uuid, p_consent boolean)
returns boolean language sql stable security definer set search_path = ''
as $$
  select coalesce(p_consent, false)
      or coalesce((select u.raw_user_meta_data ->> 'privacy_consent' from auth.users u where u.id = p_uid), '') = 'true'
$$;

create or replace function public.create_org(
  p_org_name text, p_org_type text default 'other', p_my_name text default null, p_privacy_consent boolean default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_name text := btrim(coalesce(p_org_name, ''));
  v_type text := coalesce(nullif(p_org_type, ''), 'other');
  v_email text;
  v_meta jsonb;
  v_my text;
  v_org uuid;
  v_member uuid;
begin
  if v_uid is null then
    raise exception '로그인이 필요합니다.' using errcode = '42501';
  end if;
  if length(v_name) not between 1 and 40 then
    raise exception '모임 이름을 1~40자로 입력하세요.' using errcode = 'P0001';
  end if;
  if v_type not in ('alumni', 'club', 'gye', 'religion', 'parents', 'work', 'other') then
    raise exception '모임 종류가 올바르지 않습니다.' using errcode = 'P0001';
  end if;
  if not public._consent_ok(v_uid, p_privacy_consent) then
    raise exception '개인정보 수집·이용 동의가 필요합니다.' using errcode = 'P0001';
  end if;
  if (select count(*) from public.orgs where created_by = v_uid and deleted_at is null) >= 3 then
    raise exception '한 사람이 만들 수 있는 모임은 3개까지입니다.' using errcode = 'P0001';
  end if;

  select nullif(btrim(u.email), ''), coalesce(u.raw_user_meta_data, '{}'::jsonb)
    into v_email, v_meta from auth.users u where u.id = v_uid;
  v_my := left(coalesce(nullif(btrim(p_my_name), ''), nullif(btrim(v_meta ->> 'name'), ''),
                        nullif(split_part(coalesce(v_email, ''), '@', 1), ''), '총무'), 30);

  insert into public.orgs (created_by) values (v_uid) returning id into v_org;

  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (org_id, user_id, name, email, status, approved_at, privacy_consent_at, privacy_consent_version)
  values (v_org, v_uid, v_my, v_email, 'approved', now(), now(), 'v1')
  returning id into v_member;
  perform set_config('app.member_rpc', 'off', true);

  perform set_config('app.org_id', v_org::text, true);
  insert into public.membership_roles (org_id, member_id, role) values (v_org, v_member, 'super_admin');
  perform public._seed_org(v_org, v_name, v_type);
  perform public._set_active_org(v_uid, v_org);
  return v_org;
end
$$;
revoke all on function public.create_org(text, text, text, boolean) from public, anon;
grant execute on function public.create_org(text, text, text, boolean) to authenticated;

-- 내가 들어 있는 모임들
create or replace function public.my_orgs()
returns table (org_id uuid, org_name text, org_type text, status text, role text, is_current boolean)
language sql stable security definer set search_path = ''
as $$
  select o.id, coalesce(s.org_name, '이름 없는 모임'), coalesce(s.org_type, 'other'), m.status::text,
         coalesce(r.role::text, 'member'), o.id = public.current_org_id()
    from public.members m
    join public.orgs o on o.id = m.org_id and o.deleted_at is null
    left join public.org_settings s on s.org_id = o.id
    left join public.membership_roles r on r.member_id = m.id
   where m.user_id = auth.uid() and m.deleted_at is null and m.status <> 'withdrawn'
   order by o.id = public.current_org_id() desc, case m.status when 'approved' then 0 when 'pending' then 1 else 2 end,
            s.org_name
$$;
revoke all on function public.my_orgs() from public, anon;
grant execute on function public.my_orgs() to authenticated;

create or replace function public.set_active_org(p_org_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception '로그인이 필요합니다.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.members m join public.orgs o on o.id = m.org_id and o.deleted_at is null
                  where m.org_id = p_org_id and m.user_id = v_uid and m.deleted_at is null and m.status <> 'withdrawn') then
    raise exception '들어 있지 않은 모임입니다.' using errcode = '42501';
  end if;
  perform public._set_active_org(v_uid, p_org_id);
end
$$;
revoke all on function public.set_active_org(uuid) from public, anon;
grant execute on function public.set_active_org(uuid) to authenticated;

-- 로그인한 사람이 초대 링크로 다른 모임에 들어가기
create or replace function public.join_org_by_invite(
  p_code text, p_my_name text default null, p_privacy_consent boolean default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_invite public.member_invites;
  v_email text;
  v_meta jsonb;
  v_my text;
  v_member uuid;
begin
  if v_uid is null then
    raise exception '로그인이 필요합니다.' using errcode = '42501';
  end if;
  select * into v_invite from public.member_invites where code = lower(btrim(coalesce(p_code, '')));
  if v_invite.id is null or not public._invite_usable(v_invite) then
    raise exception '초대 링크가 끊겼거나 만료되었습니다. 총무에게 새 링크를 요청하세요.' using errcode = 'P0001';
  end if;

  -- 이미 들어 있으면 그 모임으로 바꾸기만
  if exists (select 1 from public.members where org_id = v_invite.org_id and user_id = v_uid and deleted_at is null) then
    perform public._set_active_org(v_uid, v_invite.org_id);
    return v_invite.org_id;
  end if;

  if not public._consent_ok(v_uid, p_privacy_consent) then
    raise exception '개인정보 수집·이용 동의가 필요합니다.' using errcode = 'P0001';
  end if;

  select nullif(btrim(u.email), ''), coalesce(u.raw_user_meta_data, '{}'::jsonb)
    into v_email, v_meta from auth.users u where u.id = v_uid;
  v_my := left(coalesce(nullif(btrim(p_my_name), ''), nullif(btrim(v_meta ->> 'name'), ''),
                        nullif(split_part(coalesce(v_email, ''), '@', 1), ''), '회원'), 30);

  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (org_id, user_id, name, email, phone, status, privacy_consent_at, privacy_consent_version)
  values (v_invite.org_id, v_uid, v_my, v_email, nullif(btrim(v_meta ->> 'phone'), ''), 'pending', now(), 'v1')
  returning id into v_member;
  perform set_config('app.member_rpc', 'off', true);

  perform set_config('app.org_id', v_invite.org_id::text, true);
  perform public._apply_invite(v_member, v_invite.id);
  perform public._set_active_org(v_uid, v_invite.org_id);
  return v_invite.org_id;
end
$$;
revoke all on function public.join_org_by_invite(text, text, boolean) from public, anon;
grant execute on function public.join_org_by_invite(text, text, boolean) to authenticated;

-- 월회비 자동 부과: 모든 모임을 차례로
create or replace function public._run_auto_monthly_dues_all()
returns int language plpgsql security definer set search_path = ''
as $$
declare
  r record;
  v_total int := 0;
  v_n int;
begin
  for r in select id from public.orgs where deleted_at is null order by created_at loop
    perform set_config('app.org_id', r.id::text, true);
    begin
      v_n := public._run_auto_monthly_dues();
      v_total := v_total + coalesce(v_n, 0);
    exception when others then
      raise warning '모임 % 월회비 자동 부과 실패: %', r.id, sqlerrm;
    end;
  end loop;
  perform set_config('app.org_id', '', true);
  return v_total;
end
$$;

-- 내부용 함수는 앱에서 부를 수 없게
revoke all on function public._single_org() from public, anon, authenticated;
-- 해시·난수 감싸기는 계산만 하므로 로그인 회원에게 열어 둔다(입출금 중복 검사 등에서 쓰임)
revoke all on function public._x_digest(text, text) from public, anon;
revoke all on function public._x_digest(bytea, text) from public, anon;
revoke all on function public._x_random_bytes(int) from public, anon;
grant execute on function public._x_digest(text, text) to authenticated;
grant execute on function public._x_digest(bytea, text) to authenticated;
grant execute on function public._x_random_bytes(int) to authenticated;
revoke all on function public._apply_invite(uuid, uuid) from public, anon, authenticated;
revoke all on function public._seed_org(uuid, text, text) from public, anon, authenticated;
revoke all on function public._set_active_org(uuid, uuid) from public, anon, authenticated;
revoke all on function public._consent_ok(uuid, boolean) from public, anon, authenticated;
revoke all on function public._anonymize_member(uuid, boolean) from public, anon, authenticated;
revoke all on function public._run_auto_monthly_dues_all() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 7) 격리 규칙 적용기 (이 파일과 이후 마이그레이션 끝에서 부른다)
-- ---------------------------------------------------------------------
create or replace function public._apply_tenant_rules()
returns text language plpgsql set search_path = ''
as $$
declare
  -- 모임과 상관없는 표
  v_skip text[] := array['orgs', 'user_prefs', 'lunar_months'];
  -- RLS 를 건너뛰는 함수(안에서 모임을 직접 확인한다). 그 밖의 보안 정의자 함수는 모두 app_definer 소유
  v_keep text[] := array[
    '_uid', '_single_org', 'current_org_id', '_x_digest', '_x_random_bytes',
    'audit_row_change', '_apply_invite', 'handle_new_user', 'apply_member_invite', 'handle_deleted_user',
    '_anonymize_member', 'admin_reset_password', 'complete_social_signup', 'get_member_invite',
    'get_dues_by_link', 'bootstrap_super_admin', '_seed_org', '_set_active_org', '_consent_ok',
    'create_org', 'my_orgs', 'set_active_org', 'join_org_by_invite', '_run_auto_monthly_dues_all',
    '_apply_tenant_rules'];
  t record;
  f record;
  v_has boolean;
  v_def text;
  v_new text;
  v_tables int := 0;
  v_funcs int := 0;
begin
  -- 1) 표: org_id + 격리 정책
  for t in
    select c.oid, c.relname from pg_class c
     where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
       and not (c.relname = any (v_skip))
       and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
  loop
    if not exists (select 1 from pg_attribute a where a.attrelid = t.oid and a.attname = 'org_id' and not a.attisdropped) then
      execute format('select exists (select 1 from public.%I)', t.relname) into v_has;
      if v_has then
        raise exception '표 % 에 org_id 가 없는데 자료가 있습니다. 어느 모임 자료인지 먼저 정해 주세요.', t.relname;
      end if;
      execute format('alter table public.%I add column org_id uuid not null default public.current_org_id() references public.orgs (id)', t.relname);
    end if;
    execute format('alter table public.%I alter column org_id set default public.current_org_id()', t.relname);
    execute format('create index if not exists %I on public.%I (org_id)', t.relname || '_org_id_idx', t.relname);
    execute format('alter table public.%I enable row level security', t.relname);
    execute format('drop policy if exists org_isolation on public.%I', t.relname);
    execute format('create policy org_isolation on public.%I as restrictive for all to public '
                   'using (org_id = (select public.current_org_id())) with check (org_id = (select public.current_org_id()))',
                   t.relname);
    execute format('drop policy if exists org_app_definer on public.%I', t.relname);
    execute format('create policy org_app_definer on public.%I for all to app_definer using (true) with check (true)',
                   t.relname);
    v_tables := v_tables + 1;
  end loop;

  drop policy if exists org_app_definer on public.lunar_months;
  create policy org_app_definer on public.lunar_months for select to app_definer using (true);

  -- 2) 권한
  grant usage, create on schema public to app_definer;
  grant select, insert, update, delete on all tables in schema public to app_definer;
  grant usage, select on all sequences in schema public to app_definer;
  grant execute on all functions in schema public to app_definer;
  alter default privileges in schema public grant select, insert, update, delete on tables to app_definer;
  alter default privileges in schema public grant usage, select on sequences to app_definer;
  alter default privileges in schema public grant execute on functions to app_definer;

  -- 3) 함수: auth·extensions 직접 호출을 바꾸고, 보안 정의자 함수는 app_definer 소유로
  for f in
    select p.oid, p.proname, p.prosecdef, pg_get_userbyid(p.proowner) as owner
      from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
       and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
  loop
    -- 목록에 있거나, 설명(comment)이 'tenant:bypass' 로 시작하는 함수는 RLS 를 건너뛴다(안에서 모임을 직접 확인)
    if f.proname = any (v_keep) or coalesce(obj_description(f.oid, 'pg_proc'), '') like 'tenant:bypass%' then
      if f.prosecdef and f.owner = 'app_definer' then
        execute format('alter function %s owner to %I', f.oid::regprocedure, current_user);
      end if;
      continue;
    end if;
    v_def := pg_get_functiondef(f.oid);
    v_new := regexp_replace(v_def, 'auth\.uid\(\s*\)', 'public._uid()', 'g');
    v_new := replace(v_new, 'extensions.digest(', 'public._x_digest(');
    v_new := replace(v_new, 'extensions.gen_random_bytes(', 'public._x_random_bytes(');
    if v_new <> v_def then
      execute v_new;
    end if;
    if v_new ~ '\m(auth|extensions|storage|cron)\.[a-z_]+' then
      raise exception '함수 % 가 다른 스키마(%)를 직접 씁니다. _apply_tenant_rules 의 v_keep 에 넣고 모임 확인을 직접 하세요.',
        f.oid::regprocedure, substring(v_new from '\m((auth|extensions|storage|cron)\.[a-z_]+)');
    end if;
    if f.prosecdef and f.owner <> 'app_definer' then
      execute format('alter function %s owner to app_definer', f.oid::regprocedure);
      v_funcs := v_funcs + 1;
    end if;
  end loop;

  return format('표 %s개 격리, 함수 %s개 소유자 변경', v_tables, v_funcs);
end
$$;
revoke all on function public._apply_tenant_rules() from public, anon, authenticated;

select public._apply_tenant_rules();

-- ---------------------------------------------------------------------
-- 8) 서버 예약(월회비 자동 부과)을 모든 모임 대상으로
-- ---------------------------------------------------------------------
do $$
begin
  if to_regnamespace('cron') is null then
    return;
  end if;
  begin
    perform cron.unschedule(jobid) from cron.job where jobname = 'auto-monthly-dues';
    perform cron.schedule('auto-monthly-dues', '5 15 * * *', 'select public._run_auto_monthly_dues_all()');
  exception when others then
    raise notice '서버 예약 변경 실패, 앱을 열 때 자동 부과합니다: %', sqlerrm;
  end;
end $$;

select '여러 모임(멀티 테넌트) 설치 완료' as result;
