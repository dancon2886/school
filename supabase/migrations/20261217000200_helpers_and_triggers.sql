-- =====================================================================
-- 2/6. 권한 확인 함수, 공통 트리거(수정시각·삭제금지·감사로그), 업무 규칙 트리거
-- =====================================================================

-- ---------------------------------------------------------------------
-- 권한 확인 함수 (RLS 정책에서 사용)
-- security definer: 정책 안에서 members 를 다시 조회할 때 RLS 무한 재귀를 막기 위함
-- ---------------------------------------------------------------------
create or replace function public.current_member_id()
returns uuid
language sql stable security definer set search_path = ''
as $$
  select m.id
  from public.members m
  where m.user_id = auth.uid() and m.deleted_at is null
  limit 1
$$;

-- 승인된 회원의 역할. 승인 전/반려/탈퇴/비로그인은 null
create or replace function public.current_app_role()
returns public.app_role
language sql stable security definer set search_path = ''
as $$
  select coalesce(r.role, 'member'::public.app_role)
  from public.members m
  left join public.membership_roles r on r.member_id = m.id
  where m.user_id = auth.uid()
    and m.status = 'approved'
    and m.deleted_at is null
  limit 1
$$;

create or replace function public.is_approved()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select public.current_app_role() is not null
$$;

create or replace function public.has_role(variadic roles public.app_role[])
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(public.current_app_role() = any (roles), false)
$$;

-- 최고관리자
create or replace function public.is_super_admin()
returns boolean language sql stable security definer set search_path = ''
as $$ select public.has_role('super_admin') $$;

-- 등록·수정 권한(최고관리자 + 일반관리자)
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = ''
as $$ select public.has_role('super_admin', 'admin') $$;

-- 감사
create or replace function public.is_auditor()
returns boolean language sql stable security definer set search_path = ''
as $$ select public.has_role('auditor') $$;

-- 전체 조회 권한(최고관리자 + 일반관리자 + 감사): 미납자 명단, 계좌번호, 연락처 등
create or replace function public.can_view_all()
returns boolean language sql stable security definer set search_path = ''
as $$ select public.has_role('super_admin', 'admin', 'auditor') $$;

-- ---------------------------------------------------------------------
-- 유틸리티
-- ---------------------------------------------------------------------
-- 이름 마스킹: 홍길동 → 홍*동, 홍길 → 홍*, 남궁민수 → 남**수
create or replace function public.mask_name(p_name text)
returns text
language sql immutable set search_path = ''
as $$
  select case
    when p_name is null then null
    when char_length(btrim(p_name)) <= 1 then '*'
    when char_length(btrim(p_name)) = 2 then left(btrim(p_name), 1) || '*'
    else left(btrim(p_name), 1)
         || repeat('*', char_length(btrim(p_name)) - 2)
         || right(btrim(p_name), 1)
  end
$$;

-- 한국 시간 기준 날짜
create or replace function public.kst_date(p_ts timestamptz)
returns date
language sql immutable set search_path = ''
as $$ select (p_ts at time zone 'Asia/Seoul')::date $$;

-- CSV 중복 검사용 해시: 거래일시(초 단위, KST) | 부호 있는 금액 | 입금자명(공백 정리) | 거래후잔액
create or replace function public.compute_transaction_hash(
  p_occurred_at timestamptz,
  p_direction public.txn_direction,
  p_amount bigint,
  p_counterparty_name text,
  p_balance_after bigint
)
returns text
language sql immutable set search_path = ''
as $$
  select encode(
    extensions.digest(
      concat_ws('|',
        to_char(p_occurred_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI:SS'),
        case when p_direction = 'expense' then -p_amount else p_amount end,
        coalesce(regexp_replace(btrim(p_counterparty_name), '\s+', ' ', 'g'), ''),
        p_balance_after
      ),
      'sha256'
    ),
    'hex'
  )
$$;

-- 해당 날짜가 결산 잠금 기간(승인 대기 또는 확정)에 속하는지
create or replace function public.is_date_locked(p_date date)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.fiscal_periods f
    where f.status in ('pending_approval', 'closed')
      and p_date between f.start_date and f.end_date
  )
$$;

-- 내부 함수(RPC)가 켜는 '우회 스위치'. 트랜잭션 안에서만 유효하며 클라이언트가 직접 켤 수 없음
create or replace function public._flag(p_name text)
returns boolean
language sql stable set search_path = ''
as $$ select coalesce(current_setting(p_name, true), '') = 'on' $$;

-- ---------------------------------------------------------------------
-- 공통 트리거 함수
-- ---------------------------------------------------------------------
create or replace function public.set_updated_at()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end
$$;

create or replace function public.prevent_hard_delete()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  raise exception '% 의 데이터는 삭제할 수 없습니다. deleted_at 을 기록하는 방식(보관 처리)으로 지워주세요.', tg_table_name
    using errcode = 'P0001';
end
$$;

-- 감사 로그 자동 기록
create or replace function public.audit_row_change()
returns trigger
language plpgsql security definer set search_path = ''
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

    -- 실제로 바뀐 값이 없으면 기록하지 않음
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
    (actor_user_id, actor_member_id, actor_role, action, table_name, record_id, old_data, new_data, changed_fields)
  values
    (auth.uid(), public.current_member_id(), public.current_app_role(),
     v_action, tg_table_name, v_record, v_old, v_new, v_changed);

  return null;
end
$$;

-- 감사 로그는 수정·삭제 불가(탈퇴 시 개인정보 제거만 예외)
create or replace function public.audit_logs_immutable()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and public._flag('app.audit_redact') then
    return new;
  end if;
  raise exception '감사 로그는 수정하거나 삭제할 수 없습니다.' using errcode = 'P0001';
end
$$;

create trigger audit_logs_immutable
  before update or delete on public.audit_logs
  for each row execute function public.audit_logs_immutable();

-- ---------------------------------------------------------------------
-- 공통 트리거 연결
-- ---------------------------------------------------------------------
do $$
declare
  t text;
  -- updated_at 자동 갱신
  updated_tables text[] := array[
    'members','member_aliases','membership_roles','dues_types','dues_policies','dues_assessments',
    'events','event_attendees','transaction_imports','transactions','payment_allocations',
    'fiscal_periods','notices','suggestions','polls','poll_options','albums','photos','condolences'
  ];
  -- 삭제 대신 보관 처리(soft delete)만 허용
  soft_delete_tables text[] := array[
    'members','dues_types','dues_policies','dues_assessments','events','transaction_imports',
    'transactions','payment_allocations','fiscal_periods','notices','suggestions','polls',
    'albums','photos','condolences'
  ];
  -- 감사 로그 기록 대상 (poll_votes 는 익명 투표 보호를 위해 제외, notifications/import_rows 는 양이 많아 제외)
  audited_tables text[] := array[
    'members','member_aliases','membership_roles','dues_types','dues_policies','dues_assessments',
    'events','event_attendees','transaction_imports','transactions','payment_allocations',
    'fiscal_periods','notices','suggestions','polls','poll_options','albums','photos','condolences'
  ];
begin
  foreach t in array updated_tables loop
    execute format(
      'create trigger set_updated_at before update on public.%I for each row execute function public.set_updated_at()', t);
  end loop;

  foreach t in array soft_delete_tables loop
    execute format(
      'create trigger prevent_hard_delete before delete on public.%I for each row execute function public.prevent_hard_delete()', t);
  end loop;

  foreach t in array audited_tables loop
    execute format(
      'create trigger zz_audit after insert or update or delete on public.%I for each row execute function public.audit_row_change()', t);
  end loop;
end
$$;

-- ---------------------------------------------------------------------
-- 회원: 본인은 연락처만, 상태·역할 관련 컬럼은 전용 함수(RPC)로만 변경
-- ---------------------------------------------------------------------
create or replace function public.members_guard()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  -- 본인이 직접 수정할 수 있는 컬럼
  self_editable text[] := array['phone', 'address', 'company', 'job_title', 'bank_name', 'bank_account', 'updated_at'];
  -- 승인·탈퇴 처리 함수만 바꿀 수 있는 컬럼
  rpc_only text[] := array[
    'user_id', 'status', 'privacy_consent_at', 'privacy_consent_version',
    'approved_at', 'approved_by', 'rejected_at', 'rejected_reason', 'withdrawn_at', 'anonymized_at', 'created_at'
  ];
begin
  -- 승인/반려/탈퇴/가입 처리 함수 내부
  if public._flag('app.member_rpc') then
    return new;
  end if;

  if tg_op = 'INSERT' then
    -- 관리자가 직접 등록하는 오프라인 회원: 계정 없이 승인 상태로 생성
    new.user_id := null;
    new.status := 'approved';
    new.approved_at := now();
    new.approved_by := public.current_member_id();
    new.rejected_at := null;
    new.rejected_reason := null;
    new.withdrawn_at := null;
    new.anonymized_at := null;
    return new;
  end if;

  if old.status = 'withdrawn' then
    raise exception '탈퇴한 회원 정보는 수정할 수 없습니다.' using errcode = 'P0001';
  end if;

  if public.is_admin() then
    if exists (
         select 1 from unnest(rpc_only) k
         where (to_jsonb(new) -> k) is distinct from (to_jsonb(old) -> k)
       ) then
      raise exception '회원 상태·계정 연결은 승인/반려/탈퇴 기능으로만 바꿀 수 있습니다.' using errcode = 'P0001';
    end if;
    return new;
  end if;

  -- 일반회원(본인): 허용된 컬럼 외 변경 금지
  if (to_jsonb(new) - self_editable) is distinct from (to_jsonb(old) - self_editable) then
    raise exception '본인 정보는 연락처(전화번호·주소·직장·계좌)만 수정할 수 있습니다.' using errcode = '42501';
  end if;
  return new;
end
$$;

create trigger members_guard
  before insert or update on public.members
  for each row execute function public.members_guard();

-- ---------------------------------------------------------------------
-- 회비 기준: 금액·연도는 덮어쓰지 않고 새 버전으로만 변경(이력 보존)
-- ---------------------------------------------------------------------
create or replace function public.dues_policies_guard()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  editable text[] := array['note', 'superseded_at', 'superseded_by', 'deleted_at', 'updated_at'];
begin
  if (to_jsonb(new) - editable) is distinct from (to_jsonb(old) - editable) then
    raise exception '회비 기준의 금액·연도·기한은 수정할 수 없습니다. revise_dues_policy() 로 새 버전을 만들어 주세요.'
      using errcode = 'P0001';
  end if;
  return new;
end
$$;

create trigger dues_policies_guard
  before update on public.dues_policies
  for each row execute function public.dues_policies_guard();

-- ---------------------------------------------------------------------
-- 거래: 결산 잠금 + 중복 해시
-- ---------------------------------------------------------------------
create or replace function public.transactions_guard()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  anon_editable text[] := array['counterparty_name', 'counterparty_account', 'updated_at'];
begin
  if tg_op = 'INSERT' then
    if public.is_date_locked(public.kst_date(new.occurred_at)) then
      raise exception '결산이 확정(또는 승인 대기)된 기간(%)에는 거래를 추가할 수 없습니다. 현재 기간에 정정 거래로 등록하세요.',
        public.kst_date(new.occurred_at) using errcode = 'P0001';
    end if;
    -- 해시는 서버에서만 계산(클라이언트 값 무시). 거래후잔액이 있는 은행 거래만 대상
    new.dedupe_hash := case
      when new.balance_after is null then null
      else public.compute_transaction_hash(new.occurred_at, new.direction, new.amount, new.counterparty_name, new.balance_after)
    end;
    new.created_by := coalesce(new.created_by, public.current_member_id());
    return new;
  end if;

  -- UPDATE: 해시·작성자는 최초 값 유지
  new.dedupe_hash := old.dedupe_hash;
  new.created_by := old.created_by;
  new.created_at := old.created_at;

  if public.is_date_locked(public.kst_date(old.occurred_at))
     or public.is_date_locked(public.kst_date(new.occurred_at)) then
    -- 탈퇴 회원 익명화는 예외(입금자명만 변경)
    if public._flag('app.anonymizing')
       and (to_jsonb(new) - anon_editable) is not distinct from (to_jsonb(old) - anon_editable) then
      return new;
    end if;
    raise exception '결산이 확정(또는 승인 대기)된 기간의 거래는 수정·삭제할 수 없습니다. 정정 거래를 등록하세요.'
      using errcode = 'P0001';
  end if;
  return new;
end
$$;

create trigger transactions_guard
  before insert or update on public.transactions
  for each row execute function public.transactions_guard();

-- ---------------------------------------------------------------------
-- 입금 배분: 수입 거래만, 거래 금액 초과 금지, 잠긴 기간 금지
-- ---------------------------------------------------------------------
create or replace function public.payment_allocations_guard()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  t public.transactions%rowtype;
  v_allocated bigint;
begin
  select * into t from public.transactions where id = new.transaction_id;
  if not found then
    raise exception '거래를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  if public.is_date_locked(public.kst_date(t.occurred_at)) then
    raise exception '결산이 확정(또는 승인 대기)된 기간의 입금은 배분을 바꿀 수 없습니다.' using errcode = 'P0001';
  end if;

  if new.deleted_at is not null then
    return new;  -- 배분 취소(보관 처리)는 금액 검사 불필요
  end if;

  if t.direction <> 'income' or t.deleted_at is not null then
    raise exception '유효한 수입(입금) 거래만 회비에 배분할 수 있습니다.' using errcode = 'P0001';
  end if;

  if exists (select 1 from public.dues_assessments a where a.id = new.assessment_id and a.deleted_at is not null) then
    raise exception '삭제된 회비 부과 건에는 배분할 수 없습니다.' using errcode = 'P0001';
  end if;

  select coalesce(sum(amount), 0) into v_allocated
    from public.payment_allocations
   where transaction_id = new.transaction_id
     and deleted_at is null
     and id <> new.id;

  if v_allocated + new.amount > t.amount then
    raise exception '배분 합계(%원)가 입금액(%원)을 넘을 수 없습니다.', v_allocated + new.amount, t.amount
      using errcode = 'P0001';
  end if;
  return new;
end
$$;

create trigger payment_allocations_guard
  before insert or update on public.payment_allocations
  for each row execute function public.payment_allocations_guard();

-- 배분이 바뀌면 부과 건의 납부액을 다시 계산
create or replace function public.refresh_assessment_paid_amount()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  update public.dues_assessments a
     set paid_amount = coalesce((
           select sum(p.amount) from public.payment_allocations p
            where p.assessment_id = a.id and p.deleted_at is null), 0)
   where a.id in (new.assessment_id, old.assessment_id);
  return null;
end
$$;

create trigger refresh_assessment_paid_amount
  after insert or update or delete on public.payment_allocations
  for each row execute function public.refresh_assessment_paid_amount();

-- ---------------------------------------------------------------------
-- 결산 기간: 상태 변경은 전용 함수로만, 확정 후에는 변경 불가
-- ---------------------------------------------------------------------
create or replace function public.fiscal_periods_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'open' and not public._flag('app.fiscal_rpc') then
      raise exception '결산 기간은 진행 중(open) 상태로만 만들 수 있습니다.' using errcode = 'P0001';
    end if;
    new.created_by := coalesce(new.created_by, public.current_member_id());
    return new;
  end if;

  if old.status = 'closed' then
    raise exception '확정된 결산 기간은 변경할 수 없습니다.' using errcode = 'P0001';
  end if;

  if public._flag('app.fiscal_rpc') then
    return new;
  end if;

  if old.status <> 'open' then
    raise exception '감사 승인 대기 중인 결산 기간은 변경할 수 없습니다. 먼저 결산 요청을 취소하세요.' using errcode = 'P0001';
  end if;

  if new.status is distinct from old.status
     or new.requested_by is distinct from old.requested_by
     or new.requested_at is distinct from old.requested_at
     or new.approved_by is distinct from old.approved_by
     or new.approved_at is distinct from old.approved_at then
    raise exception '결산 상태는 결산 요청/승인 기능으로만 바꿀 수 있습니다.' using errcode = 'P0001';
  end if;
  return new;
end
$$;

create trigger fiscal_periods_guard
  before insert or update on public.fiscal_periods
  for each row execute function public.fiscal_periods_guard();

-- ---------------------------------------------------------------------
-- 참석 신청: 마감 후에는 관리자만 변경
-- ---------------------------------------------------------------------
create or replace function public.event_attendees_guard()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  e public.events%rowtype;
  v_event_id uuid := coalesce(new.event_id, old.event_id);
begin
  select * into e from public.events where id = v_event_id;
  if public.is_admin() then
    return coalesce(new, old);
  end if;
  if e.deleted_at is not null then
    raise exception '삭제된 행사입니다.' using errcode = 'P0001';
  end if;
  if e.rsvp_deadline is not null and now() > e.rsvp_deadline then
    raise exception '참석 신청이 마감되었습니다.' using errcode = 'P0001';
  end if;
  return coalesce(new, old);
end
$$;

create trigger event_attendees_guard
  before insert or update or delete on public.event_attendees
  for each row execute function public.event_attendees_guard();

-- ---------------------------------------------------------------------
-- 투표: 기간 내에만, 선택지와 투표 일치, 단일 선택 투표는 1표
-- ---------------------------------------------------------------------
create or replace function public.poll_votes_guard()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  p public.polls%rowtype;
  v_poll_id uuid := coalesce(new.poll_id, old.poll_id);
begin
  select * into p from public.polls where id = v_poll_id;
  if not found or p.deleted_at is not null then
    raise exception '투표를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  if now() < p.starts_at or (p.ends_at is not null and now() > p.ends_at) then
    raise exception '투표 기간이 아닙니다.' using errcode = 'P0001';
  end if;

  if tg_op = 'INSERT' then
    if not exists (select 1 from public.poll_options o where o.id = new.option_id and o.poll_id = new.poll_id) then
      raise exception '이 투표의 선택지가 아닙니다.' using errcode = 'P0001';
    end if;
    if not p.allow_multiple and exists (
      select 1 from public.poll_votes v where v.poll_id = new.poll_id and v.member_id = new.member_id
    ) then
      raise exception '이미 투표했습니다. 기존 선택을 취소한 뒤 다시 투표하세요.' using errcode = 'P0001';
    end if;
  end if;
  return coalesce(new, old);
end
$$;

create trigger poll_votes_guard
  before insert or delete on public.poll_votes
  for each row execute function public.poll_votes_guard();

-- ---------------------------------------------------------------------
-- 작성자/등록자 자동 기록 (인자로 받은 컬럼이 비어 있으면 현재 회원 id 로 채움)
-- ---------------------------------------------------------------------
create or replace function public.set_actor_column()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if (to_jsonb(new) ->> tg_argv[0]) is null then
    new := jsonb_populate_record(new, jsonb_build_object(tg_argv[0], public.current_member_id()));
  end if;
  return new;
end
$$;

do $$
declare
  t text;
  pairs text[][] := array[
    ['member_aliases','created_by'], ['dues_types','created_by'], ['dues_policies','created_by'],
    ['dues_assessments','created_by'], ['events','created_by'], ['payment_allocations','created_by'],
    ['polls','created_by'], ['albums','created_by'], ['condolences','created_by'],
    ['notices','author_id'], ['suggestions','author_id'], ['photos','uploaded_by'],
    ['transaction_imports','uploaded_by']
  ];
  i int;
begin
  for i in 1 .. array_length(pairs, 1) loop
    execute format(
      'create trigger set_actor_column before insert on public.%I for each row execute function public.set_actor_column(%L)',
      pairs[i][1], pairs[i][2]);
  end loop;
end
$$;
