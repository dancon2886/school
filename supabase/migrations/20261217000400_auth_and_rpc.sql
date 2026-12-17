-- =====================================================================
-- 4/6. 가입·승인·역할·탈퇴, 마스킹 조회, 결산, 회비 기준 변경 등 서버 함수(RPC)
-- ---------------------------------------------------------------------
-- 모든 함수는 첫 줄에서 권한을 직접 확인합니다(security definer 이므로 RLS 를 우회하기 때문).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 가입: auth.users 에 계정이 생기면 승인 대기 회원 행을 만든다
-- 개인정보 수집·이용 동의가 없으면 가입 자체를 거부(서버 측 강제)
-- ---------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
begin
  if coalesce(meta ->> 'privacy_consent', '') <> 'true' then
    raise exception '개인정보 수집·이용 동의가 필요합니다.' using errcode = 'P0001';
  end if;

  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (user_id, name, email, phone, cohort, class_name, status, privacy_consent_at, privacy_consent_version)
  values (
    new.id,
    coalesce(nullif(btrim(meta ->> 'name'), ''), split_part(new.email, '@', 1)),
    new.email,
    nullif(btrim(meta ->> 'phone'), ''),
    nullif(btrim(meta ->> 'cohort'), ''),
    nullif(btrim(meta ->> 'class_name'), ''),
    'pending',
    now(),
    coalesce(nullif(meta ->> 'privacy_consent_version', ''), 'v1')
  );
  perform set_config('app.member_rpc', 'off', true);
  return new;
end
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------
-- 내부: 회원 익명화(탈퇴). 개인정보는 지우고 회계 기록은 '탈퇴회원-XXXXXX' 로 남김
-- ---------------------------------------------------------------------
create or replace function public._redact_personal(p jsonb)
returns jsonb
language sql immutable set search_path = ''
as $$
  select case when p is null then null
    else (p - array['name','email','phone','address','company','job_title','bank_name','bank_account',
                    'counterparty_name','counterparty_account','alias','raw','rejected_reason'])
         || jsonb_build_object('redacted', true)
  end
$$;

create or replace function public._anonymize_member(p_member_id uuid, p_delete_auth_user boolean)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  m public.members%rowtype;
  v_label text;
begin
  select * into m from public.members where id = p_member_id for update;
  if not found then
    raise exception '회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  if m.anonymized_at is not null then
    return;
  end if;

  if exists (select 1 from public.membership_roles r where r.member_id = p_member_id and r.role = 'super_admin')
     and (select count(*) from public.membership_roles r
            join public.members x on x.id = r.member_id
           where r.role = 'super_admin' and x.status = 'approved') <= 1 then
    raise exception '마지막 최고관리자는 탈퇴할 수 없습니다. 다른 회원을 최고관리자로 지정한 뒤 탈퇴하세요.'
      using errcode = 'P0001';
  end if;

  v_label := '탈퇴회원-' || upper(left(replace(p_member_id::text, '-', ''), 6));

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
   where (l.table_name in ('members', 'membership_roles') and
            (l.record_id = p_member_id::text or l.old_data ->> 'member_id' = p_member_id::text))
      or (l.table_name in ('member_aliases', 'transactions') and
            (l.old_data ->> 'member_id' = p_member_id::text or l.new_data ->> 'member_id' = p_member_id::text));
  perform set_config('app.audit_redact', 'off', true);

  perform set_config('app.anonymizing', 'off', true);
  perform set_config('app.member_rpc', 'off', true);

  -- 5) 로그인 계정 삭제
  if p_delete_auth_user and m.user_id is not null then
    delete from auth.users where id = m.user_id;
  end if;
end
$$;

-- 대시보드에서 auth 사용자를 직접 지운 경우에도 개인정보 파기·익명화가 일어나도록
create or replace function public.handle_deleted_user()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_member_id uuid;
begin
  select id into v_member_id from public.members where user_id = old.id;
  if v_member_id is not null then
    perform public._anonymize_member(v_member_id, false);
  end if;
  return old;
end
$$;

drop trigger if exists on_auth_user_deleted on auth.users;
create trigger on_auth_user_deleted
  before delete on auth.users
  for each row execute function public.handle_deleted_user();

-- 본인 탈퇴
create or replace function public.withdraw_membership()
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_member_id uuid := public.current_member_id();
begin
  if v_member_id is null then
    raise exception '회원 정보를 찾을 수 없습니다.' using errcode = '42501';
  end if;
  perform public._anonymize_member(v_member_id, true);
end
$$;

-- 관리자가 탈퇴 처리
create or replace function public.admin_withdraw_member(p_member_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception '관리자만 탈퇴 처리할 수 있습니다.' using errcode = '42501';
  end if;
  perform public._anonymize_member(p_member_id, true);
end
$$;

-- ---------------------------------------------------------------------
-- 승인 / 반려
-- ---------------------------------------------------------------------
create or replace function public.approve_member(p_member_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception '관리자만 승인할 수 있습니다.' using errcode = '42501';
  end if;

  perform set_config('app.member_rpc', 'on', true);
  update public.members
     set status = 'approved', approved_at = now(), approved_by = public.current_member_id(),
         rejected_at = null, rejected_reason = null
   where id = p_member_id and status in ('pending', 'rejected') and deleted_at is null;
  if not found then
    raise exception '승인 대기(또는 반려) 상태의 회원이 아닙니다.' using errcode = 'P0001';
  end if;
  perform set_config('app.member_rpc', 'off', true);

  insert into public.membership_roles (member_id, role, granted_by)
  values (p_member_id, 'member', public.current_member_id())
  on conflict (member_id) do nothing;

  insert into public.notifications (member_id, title, body, link)
  values (p_member_id, '가입이 승인되었습니다', '이제 동창회 플랫폼의 모든 메뉴를 이용할 수 있습니다.', '/');
end
$$;

create or replace function public.reject_member(p_member_id uuid, p_reason text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception '관리자만 반려할 수 있습니다.' using errcode = '42501';
  end if;

  perform set_config('app.member_rpc', 'on', true);
  update public.members
     set status = 'rejected', rejected_at = now(), rejected_reason = nullif(btrim(p_reason), '')
   where id = p_member_id and status = 'pending' and deleted_at is null;
  if not found then
    raise exception '승인 대기 상태의 회원이 아닙니다.' using errcode = 'P0001';
  end if;
  perform set_config('app.member_rpc', 'off', true);
end
$$;

-- ---------------------------------------------------------------------
-- 역할 지정(최고관리자 전용). 마지막 최고관리자는 강등 불가
-- ---------------------------------------------------------------------
create or replace function public.set_member_role(p_member_id uuid, p_role public.app_role)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_current public.app_role;
begin
  if not public.is_super_admin() then
    raise exception '최고관리자만 역할을 지정할 수 있습니다.' using errcode = '42501';
  end if;

  if not exists (select 1 from public.members where id = p_member_id and status = 'approved' and deleted_at is null) then
    raise exception '승인된 회원에게만 역할을 지정할 수 있습니다.' using errcode = 'P0001';
  end if;

  select role into v_current from public.membership_roles where member_id = p_member_id;

  if v_current = 'super_admin' and p_role <> 'super_admin'
     and (select count(*) from public.membership_roles r
            join public.members m on m.id = r.member_id
           where r.role = 'super_admin' and m.status = 'approved') <= 1 then
    raise exception '최고관리자가 최소 1명은 있어야 합니다.' using errcode = 'P0001';
  end if;

  insert into public.membership_roles (member_id, role, granted_by, granted_at)
  values (p_member_id, p_role, public.current_member_id(), now())
  on conflict (member_id) do update
    set role = excluded.role, granted_by = excluded.granted_by, granted_at = excluded.granted_at;
end
$$;

-- 첫 최고관리자 지정: Supabase SQL Editor 에서만 실행(앱에서는 호출 불가)
-- 최고관리자가 이미 있으면 동작하지 않음
create or replace function public.bootstrap_super_admin(p_email text)
returns text
language plpgsql security definer set search_path = ''
as $$
declare v_member_id uuid;
begin
  if exists (
    select 1 from public.membership_roles r join public.members m on m.id = r.member_id
     where r.role = 'super_admin' and m.status = 'approved'
  ) then
    raise exception '이미 최고관리자가 있습니다. 앱의 [관리자 설정 > 역할 관리]에서 지정하세요.';
  end if;

  select id into v_member_id
    from public.members
   where lower(email) = lower(btrim(p_email)) and deleted_at is null and status <> 'withdrawn'
   order by created_at
   limit 1;
  if v_member_id is null then
    raise exception '% 로 가입한 회원이 없습니다. 먼저 앱에서 회원가입을 해주세요.', p_email;
  end if;

  perform set_config('app.member_rpc', 'on', true);
  update public.members
     set status = 'approved', approved_at = coalesce(approved_at, now()), rejected_at = null, rejected_reason = null
   where id = v_member_id;
  perform set_config('app.member_rpc', 'off', true);

  insert into public.membership_roles (member_id, role)
  values (v_member_id, 'super_admin')
  on conflict (member_id) do update set role = 'super_admin', granted_at = now();

  return p_email || ' 님이 최고관리자로 지정되었습니다.';
end
$$;

-- ---------------------------------------------------------------------
-- 회원 명부: 승인 회원 누구나. 연락처는 본인·관리자·감사에게만 보임
-- ---------------------------------------------------------------------
create or replace function public.get_member_directory()
returns table (
  id uuid,
  name text,
  cohort text,
  class_name text,
  company text,
  job_title text,
  phone text,
  email text,
  role public.app_role,
  is_me boolean
)
language sql stable security definer set search_path = ''
as $$
  with me as (
    select public.is_approved() as approved, public.can_view_all() as staff, auth.uid() as uid
  )
  select m.id, m.name, m.cohort, m.class_name, m.company, m.job_title,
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
   order by m.cohort nulls last, m.name
$$;

-- ---------------------------------------------------------------------
-- 수입·지출 공개 내역: 승인 회원 누구나.
-- 일반회원에게는 다른 사람의 입금자명을 마스킹(홍*동), 계좌번호·메모는 제외
-- ---------------------------------------------------------------------
create or replace function public.get_transactions_public(p_from date default null, p_to date default null)
returns table (
  id uuid,
  occurred_at timestamptz,
  direction public.txn_direction,
  amount bigint,
  counterparty_name text,
  balance_after bigint,
  category text,
  description text,
  event_id uuid,
  source public.txn_source,
  corrects_transaction_id uuid,
  is_mine boolean
)
language sql stable security definer set search_path = ''
as $$
  with me as (
    select public.is_approved() as approved, public.can_view_all() as staff, public.current_member_id() as mid
  )
  select t.id, t.occurred_at, t.direction, t.amount,
         case when me.staff or t.member_id = me.mid then t.counterparty_name
              else public.mask_name(t.counterparty_name) end,
         t.balance_after, t.category, t.description, t.event_id, t.source, t.corrects_transaction_id,
         coalesce(t.member_id = me.mid, false)
    from public.transactions t
    cross join me
   where me.approved
     and t.deleted_at is null
     and (p_from is null or public.kst_date(t.occurred_at) >= p_from)
     and (p_to is null or public.kst_date(t.occurred_at) <= p_to)
   order by t.occurred_at desc
$$;

-- ---------------------------------------------------------------------
-- 투표 결과(집계만)
-- ---------------------------------------------------------------------
create or replace function public.get_poll_results(p_poll_id uuid)
returns table (option_id uuid, label text, sort_order int, votes bigint)
language sql stable security definer set search_path = ''
as $$
  select o.id, o.label, o.sort_order, count(v.id)
    from public.poll_options o
    join public.polls p on p.id = o.poll_id and p.deleted_at is null
    left join public.poll_votes v on v.option_id = o.id
   where o.poll_id = p_poll_id and public.is_approved()
   group by o.id, o.label, o.sort_order
   order by o.sort_order, o.label
$$;

-- 알림 읽음 처리
create or replace function public.mark_notification_read(p_notification_id uuid)
returns void
language sql security definer set search_path = ''
as $$
  update public.notifications
     set read_at = coalesce(read_at, now())
   where id = p_notification_id and member_id = public.current_member_id()
$$;

-- ---------------------------------------------------------------------
-- 회비 기준 변경: 기존 기준은 보존(superseded), 새 버전 추가
-- ---------------------------------------------------------------------
create or replace function public.revise_dues_policy(
  p_dues_type_id uuid,
  p_fiscal_year int,
  p_amount bigint,
  p_due_date date default null,
  p_change_reason text default null,
  p_note text default null
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_old public.dues_policies%rowtype;
  v_new_id uuid;
begin
  if not public.is_admin() then
    raise exception '관리자만 회비 기준을 바꿀 수 있습니다.' using errcode = '42501';
  end if;

  select * into v_old from public.dues_policies
   where dues_type_id = p_dues_type_id and fiscal_year = p_fiscal_year
     and superseded_at is null and deleted_at is null
   for update;

  if found then
    update public.dues_policies set superseded_at = now() where id = v_old.id;
  end if;

  insert into public.dues_policies
    (dues_type_id, fiscal_year, amount, due_date, change_reason, note, version, created_by)
  values
    (p_dues_type_id, p_fiscal_year, p_amount, p_due_date, p_change_reason, p_note,
     coalesce(v_old.version, 0) + 1, public.current_member_id())
  returning id into v_new_id;

  if v_old.id is not null then
    update public.dues_policies set superseded_by = v_new_id where id = v_old.id;
  end if;
  return v_new_id;
end
$$;

-- ---------------------------------------------------------------------
-- 정정 거래: 확정된 거래는 고치지 않고, 현재 기간에 정정 거래를 추가
-- ---------------------------------------------------------------------
create or replace function public.create_correction_transaction(
  p_original_id uuid,
  p_direction public.txn_direction,
  p_amount bigint,
  p_description text,
  p_occurred_at timestamptz default now()
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  o public.transactions%rowtype;
  v_id uuid;
begin
  if not public.is_admin() then
    raise exception '관리자만 정정 거래를 등록할 수 있습니다.' using errcode = '42501';
  end if;
  if coalesce(btrim(p_description), '') = '' then
    raise exception '정정 사유를 입력하세요.' using errcode = 'P0001';
  end if;

  select * into o from public.transactions where id = p_original_id;
  if not found then
    raise exception '원거래를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  insert into public.transactions
    (occurred_at, direction, amount, counterparty_name, category, description, member_id, event_id,
     source, corrects_transaction_id, created_by)
  values
    (p_occurred_at, p_direction, p_amount, o.counterparty_name, o.category, p_description, o.member_id, o.event_id,
     'correction', o.id, public.current_member_id())
  returning id into v_id;
  return v_id;
end
$$;

-- ---------------------------------------------------------------------
-- 결산: 관리자가 요청 → 감사가 승인(확정). 요청 시점부터 해당 기간 거래 잠김
-- ---------------------------------------------------------------------
create or replace function public.request_fiscal_close(p_period_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare f public.fiscal_periods%rowtype;
begin
  if not public.is_admin() then
    raise exception '관리자만 결산을 요청할 수 있습니다.' using errcode = '42501';
  end if;
  select * into f from public.fiscal_periods where id = p_period_id for update;
  if not found or f.status <> 'open' then
    raise exception '진행 중(open)인 결산 기간이 아닙니다.' using errcode = 'P0001';
  end if;

  perform set_config('app.fiscal_rpc', 'on', true);
  update public.fiscal_periods
     set status = 'pending_approval',
         requested_by = public.current_member_id(),
         requested_at = now(),
         summary = (
           select jsonb_build_object(
             'income_total',  coalesce(sum(amount) filter (where direction = 'income'), 0),
             'expense_total', coalesce(sum(amount) filter (where direction = 'expense'), 0),
             'transaction_count', count(*),
             'computed_at', now()
           )
           from public.transactions t
           where t.deleted_at is null
             and public.kst_date(t.occurred_at) between f.start_date and f.end_date
         )
   where id = p_period_id;
  perform set_config('app.fiscal_rpc', 'off', true);
end
$$;

create or replace function public.cancel_fiscal_close(p_period_id uuid, p_reason text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not (public.is_admin() or public.is_auditor()) then
    raise exception '관리자 또는 감사만 결산 요청을 취소(반려)할 수 있습니다.' using errcode = '42501';
  end if;
  perform set_config('app.fiscal_rpc', 'on', true);
  update public.fiscal_periods
     set status = 'open', approval_note = nullif(btrim(p_reason), ''),
         requested_by = null, requested_at = null
   where id = p_period_id and status = 'pending_approval';
  if not found then
    raise exception '승인 대기 중인 결산이 아닙니다.' using errcode = 'P0001';
  end if;
  perform set_config('app.fiscal_rpc', 'off', true);
end
$$;

create or replace function public.approve_fiscal_close(p_period_id uuid, p_note text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_auditor() then
    raise exception '감사만 결산을 승인(확정)할 수 있습니다.' using errcode = '42501';
  end if;
  perform set_config('app.fiscal_rpc', 'on', true);
  update public.fiscal_periods
     set status = 'closed', approved_by = public.current_member_id(), approved_at = now(),
         approval_note = nullif(btrim(p_note), '')
   where id = p_period_id and status = 'pending_approval';
  if not found then
    raise exception '승인 대기 중인 결산이 아닙니다.' using errcode = 'P0001';
  end if;
  perform set_config('app.fiscal_rpc', 'off', true);
end
$$;

-- ---------------------------------------------------------------------
-- 함수 실행 권한
-- ---------------------------------------------------------------------
-- 로그인하지 않은 사용자는 어떤 함수도 실행 불가
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;

-- 내부 전용 / SQL Editor 전용 함수는 앱에서 호출 불가
revoke execute on function public._anonymize_member(uuid, boolean) from authenticated;
revoke execute on function public._redact_personal(jsonb) from authenticated;
revoke execute on function public.bootstrap_super_admin(text) from authenticated;
revoke execute on function public.handle_new_user() from authenticated;
revoke execute on function public.handle_deleted_user() from authenticated;
