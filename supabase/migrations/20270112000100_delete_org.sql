-- =====================================================================
-- 모임 삭제 (최고관리자만)
-- ---------------------------------------------------------------------
-- · 지금 보고 있는 모임을 지운다. 모임 이름을 똑같이 입력해야 지워진다.
-- · 그 모임 회원은 모두 탈퇴 처리(개인정보 파기, 회계 기록은 이름만 익명화)된다.
--   로그인 계정은 지우지 않는다(다른 모임에 들어가거나 새 모임을 만들 수 있게).
-- · 모임 목록에서는 바로 사라지고 되살릴 수 없다.
-- · 시험 모임을 지워 모임이 하나만 남으면, 로그인 화면·가입이 다시 그 모임 기준으로 돌아간다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.create_org(text,text,text,boolean)') is null then
    raise exception '먼저 20270111000100_multi_tenant.sql 을 실행하세요';
  end if;
end $$;

alter table public.orgs add column if not exists deleted_by uuid references auth.users (id) on delete set null;

-- 모임을 지우는 중에는 그 모임 기준으로 검사가 돌게 한다(지우는 사람 회원 행이 먼저 없어져도)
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
    if v_uid is null
       or v_g = nullif(current_setting('app.deleting_user_org', true), '')
       or exists (select 1 from public.members m where m.org_id = v and m.user_id = v_uid) then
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

-- 탈퇴 처리: 모임 삭제 중에는 "마지막 최고관리자" 검사를 건너뛴다
create or replace function public._anonymize_member(p_member_id uuid, p_delete_auth_user boolean)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  m public.members%rowtype;
  v_label text;
  v_prev text := current_setting('app.org_id', true);
begin
  select * into m from public.members where id = p_member_id for update;
  -- 지금 모임의 회원만(계정 삭제·모임 삭제는 그 회원의 모임을 직접 알려 준다)
  if not found or m.org_id is distinct from
       coalesce(nullif(current_setting('app.deleting_user_org', true), '')::uuid, public.current_org_id()) then
    raise exception '회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  if m.anonymized_at is not null then
    return;
  end if;

  if not public._flag('app.org_deleting')
     and exists (select 1 from public.membership_roles r where r.member_id = p_member_id and r.role = 'super_admin')
     and (select count(*) from public.membership_roles r
            join public.members x on x.id = r.member_id
           where r.role = 'super_admin' and x.status = 'approved' and x.org_id = m.org_id) <= 1 then
    raise exception '마지막 최고관리자는 탈퇴할 수 없습니다. 다른 회원을 최고관리자로 지정한 뒤 탈퇴하세요.'
      using errcode = 'P0001';
  end if;

  v_label := '탈퇴회원-' || upper(left(replace(p_member_id::text, '-', ''), 6));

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
revoke all on function public._anonymize_member(uuid, boolean) from public, anon, authenticated;

create or replace function public.delete_org(p_confirm_name text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid := public.current_org_id();
  v_name text;
  v_me uuid;
  r record;
begin
  if v_uid is null or v_org is null then
    raise exception '로그인이 필요합니다.' using errcode = '42501';
  end if;
  select m.id into v_me
    from public.members m
    join public.membership_roles x on x.member_id = m.id and x.role = 'super_admin'
   where m.org_id = v_org and m.user_id = v_uid and m.status = 'approved' and m.deleted_at is null;
  if v_me is null then
    raise exception '모임 삭제는 최고관리자만 할 수 있습니다.' using errcode = '42501';
  end if;
  select org_name into v_name from public.org_settings where org_id = v_org;
  if btrim(coalesce(p_confirm_name, '')) <> btrim(coalesce(v_name, '')) then
    raise exception '모임 이름이 맞지 않습니다. 「%」 를 똑같이 입력하세요.', v_name using errcode = 'P0001';
  end if;

  perform set_config('app.org_id', v_org::text, true);
  perform set_config('app.deleting_user_org', v_org::text, true);
  perform set_config('app.org_deleting', 'on', true);

  -- 회원 모두 탈퇴 처리(지우는 사람은 마지막에)
  for r in select id from public.members
            where org_id = v_org and anonymized_at is null
            order by (id = v_me), created_at loop
    perform public._anonymize_member(r.id, false);
  end loop;

  -- 회비 확인 링크·초대 링크는 바로 못 쓰게
  update public.dues_share_links set revoked_at = coalesce(revoked_at, now()) where org_id = v_org;
  update public.member_invites set revoked_at = coalesce(revoked_at, now()) where org_id = v_org;

  update public.orgs set deleted_at = now(), deleted_by = v_uid where id = v_org;
  update public.user_prefs set active_org_id = null, updated_at = now() where active_org_id = v_org;

  perform set_config('app.org_deleting', 'off', true);
  perform set_config('app.deleting_user_org', '', true);
  perform set_config('app.org_id', '', true);
end
$$;
comment on function public.delete_org(text) is 'tenant:bypass 지금 모임의 최고관리자만, 모임 이름 확인 후 삭제';
revoke all on function public.delete_org(text) from public, anon;
grant execute on function public.delete_org(text) to authenticated;

-- 격리 규칙 적용기: 'tenant:bypass' 표시 함수도 건너뛰도록
create or replace function public._apply_tenant_rules()
returns text language plpgsql set search_path = ''
as $$
declare
  -- 모임과 상관없는 표
  v_skip text[] := array['orgs', 'user_prefs', 'lunar_months'];
  -- RLS 를 건너뛰는 함수(안에서 모임을 직접 확인한다). 그 밖의 보안 정의자 함수는 모두 app_definer 소유.
  -- 새로 추가하는 것은 이 목록 대신 comment on function ... is 'tenant:bypass ...' 로 표시한다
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

select '모임 삭제 설치 완료' as result;
