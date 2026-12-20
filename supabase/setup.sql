-- =====================================================================
-- 동창회 통합 운영 플랫폼 · 데이터베이스 전체 설치 스크립트
-- 자동 생성 파일입니다(npm run db:bundle). 직접 고치지 말고 supabase/migrations/ 를 고치세요.
-- 사용법: Supabase 대시보드 > SQL Editor > New query 에 전체를 붙여넣고 Run.
-- 전체가 하나의 트랜잭션으로 실행되므로, 중간에 오류가 나면 아무것도 적용되지 않습니다.
-- 포함 파일: 20261217000100_types_and_tables.sql, 20261217000200_helpers_and_triggers.sql, 20261217000300_rls_policies.sql, 20261217000400_auth_and_rpc.sql, 20261217000500_storage.sql, 20261217000600_seed.sql, 20261218000100_menu_visibility.sql, 20261219000100_dues_and_bank_import.sql, 20261220000100_monthly_dues_and_reports.sql, 20261221000100_org_settings.sql, 20261222000100_dues_share_links.sql, 20261223000100_big_text_default.sql, 20261224000100_dues_start_month.sql, 20261225000100_condolence_requests.sql, 20261226000100_kakao_login.sql, 20261227000100_transaction_receipts.sql, 20261228000100_id_login.sql, 20261229000100_birthday.sql, 20261230000100_year_settlement.sql, 20261231000100_unpaid_board.sql
-- =====================================================================

begin;

-- >>>>>>>>>>>>>>>>>>>> 20261217000100_types_and_tables.sql
-- =====================================================================
-- 1/6. 확장 기능, 열거형(enum), 테이블
-- ---------------------------------------------------------------------
-- 금액은 모두 '원' 단위 정수(bigint)로 저장합니다.
-- 중요 테이블은 행을 지우지 않고 deleted_at 에 시각을 기록(soft delete)합니다.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------
-- 열거형
-- ---------------------------------------------------------------------
create type public.member_status as enum ('pending', 'approved', 'rejected', 'withdrawn');
comment on type public.member_status is '회원 상태: 승인대기/승인/반려/탈퇴';

create type public.app_role as enum ('super_admin', 'admin', 'auditor', 'member');
comment on type public.app_role is '역할: 최고관리자/일반관리자/감사/일반회원';

create type public.txn_direction as enum ('income', 'expense');
create type public.txn_source as enum ('manual', 'csv', 'correction');
create type public.fiscal_status as enum ('open', 'pending_approval', 'closed');
create type public.import_status as enum ('uploaded', 'processing', 'completed', 'failed');
create type public.import_row_status as enum ('pending', 'inserted', 'duplicate', 'error', 'skipped');
create type public.attendance_status as enum ('attending', 'maybe', 'not_attending');
create type public.suggestion_status as enum ('received', 'reviewing', 'answered', 'closed');
create type public.condolence_kind as enum ('wedding', 'funeral', 'birth', 'hospital', 'other');

-- ---------------------------------------------------------------------
-- 회원
-- ---------------------------------------------------------------------
create table public.members (
  id                      uuid primary key default gen_random_uuid(),
  user_id                 uuid unique references auth.users (id) on delete set null,
  name                    text not null,
  email                   text,
  phone                   text,
  cohort                  text,            -- 기수 또는 졸업연도
  class_name              text,            -- 반
  address                 text,
  company                 text,
  job_title               text,
  bank_name               text,            -- 환급 등에 쓰는 본인 계좌(관리자·본인만 열람)
  bank_account            text,
  status                  public.member_status not null default 'pending',
  privacy_consent_at      timestamptz,
  privacy_consent_version text,
  approved_at             timestamptz,
  approved_by             uuid references public.members (id),
  rejected_at             timestamptz,
  rejected_reason         text,
  withdrawn_at            timestamptz,
  anonymized_at           timestamptz,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  deleted_at              timestamptz
);
comment on table public.members is '회원. 앱 계정(user_id)이 없는 오프라인 회원도 관리자가 등록할 수 있음';
create index members_status_idx on public.members (status) where deleted_at is null;
create index members_name_idx on public.members (name);

-- 입금자명 별칭(예: 홍길동 → "홍길동(3반)", "길동엄마"). 2단계 자동 매칭에 사용
create table public.member_aliases (
  id          uuid primary key default gen_random_uuid(),
  member_id   uuid not null references public.members (id),
  alias       text not null,
  note        text,
  created_by  uuid references public.members (id),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (member_id, alias)
);
create index member_aliases_alias_idx on public.member_aliases (alias);

-- 역할(회원당 1개). members 와 분리해 본인이 자기 역할을 바꿀 수 없게 함
create table public.membership_roles (
  member_id   uuid primary key references public.members (id),
  role        public.app_role not null default 'member',
  granted_by  uuid references public.members (id),
  granted_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- 회비
-- ---------------------------------------------------------------------
create table public.dues_types (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique,       -- 예: annual, special, condolence
  name         text not null,              -- 예: 연회비
  description  text,
  is_recurring boolean not null default true,
  sort_order   int not null default 0,
  is_active    boolean not null default true,
  created_by   uuid references public.members (id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

-- 연도별 회비 기준. 금액을 바꿀 때는 기존 행을 덮어쓰지 않고 새 버전을 추가(변경 이력 보존)
create table public.dues_policies (
  id             uuid primary key default gen_random_uuid(),
  dues_type_id   uuid not null references public.dues_types (id),
  fiscal_year    int not null check (fiscal_year between 2000 and 2100),
  amount         bigint not null check (amount >= 0),
  due_date       date,
  note           text,
  change_reason  text,
  version        int not null default 1,
  superseded_at  timestamptz,
  superseded_by  uuid references public.dues_policies (id),
  created_by     uuid references public.members (id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz
);
create unique index dues_policies_current_uq
  on public.dues_policies (dues_type_id, fiscal_year)
  where superseded_at is null and deleted_at is null;

-- 회원별 부과 내역(이 회원은 2026년 연회비 50,000원을 내야 한다)
create table public.dues_assessments (
  id            uuid primary key default gen_random_uuid(),
  member_id     uuid not null references public.members (id),
  dues_type_id  uuid not null references public.dues_types (id),
  policy_id     uuid references public.dues_policies (id),
  fiscal_year   int not null check (fiscal_year between 2000 and 2100),
  period_label  text not null default '',  -- 같은 해 여러 번 걷는 회비 구분용(예: '상반기')
  amount        bigint not null check (amount >= 0),
  due_date      date,
  paid_amount   bigint not null default 0,  -- payment_allocations 합계(트리거가 자동 계산)
  waived_at     timestamptz,
  waived_reason text,
  status        text generated always as (
                  case
                    when waived_at is not null then 'waived'
                    when paid_amount >= amount then 'paid'
                    when paid_amount > 0 then 'partial'
                    else 'unpaid'
                  end
                ) stored,
  note          text,
  created_by    uuid references public.members (id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);
create unique index dues_assessments_uq
  on public.dues_assessments (member_id, dues_type_id, fiscal_year, period_label)
  where deleted_at is null;
create index dues_assessments_member_idx on public.dues_assessments (member_id);
create index dues_assessments_status_idx on public.dues_assessments (fiscal_year, status);

-- ---------------------------------------------------------------------
-- 모임·행사 (거래가 행사를 참조하므로 먼저 생성)
-- ---------------------------------------------------------------------
create table public.events (
  id             uuid primary key default gen_random_uuid(),
  title          text not null,
  description    text,
  category       text,                     -- 정기총회, 송년회, 산행 등
  starts_at      timestamptz not null,
  ends_at        timestamptz,
  location       text,
  fee            bigint not null default 0 check (fee >= 0),
  capacity       int check (capacity is null or capacity > 0),
  rsvp_deadline  timestamptz,
  created_by     uuid references public.members (id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz
);
create index events_starts_at_idx on public.events (starts_at desc);

create table public.event_attendees (
  event_id      uuid not null references public.events (id),
  member_id     uuid not null references public.members (id),
  status        public.attendance_status not null default 'attending',
  guest_count   int not null default 0 check (guest_count between 0 and 20),
  note          text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  primary key (event_id, member_id)
);

-- ---------------------------------------------------------------------
-- 수입·지출
-- ---------------------------------------------------------------------
create table public.transaction_imports (
  id              uuid primary key default gen_random_uuid(),
  file_name       text not null,
  file_sha256     text,
  bank_name       text,
  storage_path    text,
  status          public.import_status not null default 'uploaded',
  total_rows      int not null default 0,
  inserted_rows   int not null default 0,
  duplicate_rows  int not null default 0,
  error_rows      int not null default 0,
  uploaded_by     uuid references public.members (id),
  completed_at    timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  deleted_at      timestamptz
);

create table public.transactions (
  id                      uuid primary key default gen_random_uuid(),
  occurred_at             timestamptz not null,       -- 거래일시
  direction               public.txn_direction not null,
  amount                  bigint not null check (amount > 0),
  counterparty_name       text,                       -- 입금자명 / 거래처
  counterparty_account    text,                       -- 상대 계좌번호(관리자·감사만 열람)
  balance_after           bigint,                     -- 거래 후 잔액
  category                text,                       -- 회비, 행사비, 경조사비, 운영비, 이자, 기타
  description             text,
  memo                    text,                       -- 관리자 메모(일반회원 비노출)
  member_id               uuid references public.members (id),
  event_id                uuid references public.events (id),
  import_id               uuid references public.transaction_imports (id),
  source                  public.txn_source not null default 'manual',
  corrects_transaction_id uuid references public.transactions (id),
  dedupe_hash             text,                       -- CSV 중복 검사용(트리거가 자동 계산)
  receipt_path            text,                       -- Storage 'receipts' 버킷 경로
  created_by              uuid references public.members (id),
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  deleted_at              timestamptz,
  constraint transactions_dedupe_hash_key unique (dedupe_hash),
  constraint transactions_correction_ck
    check ((source = 'correction') = (corrects_transaction_id is not null))
);
comment on column public.transactions.dedupe_hash is
  'sha256(거래일시|부호있는금액|입금자명|거래후잔액). 거래후잔액이 있는 거래(은행 내역)만 계산. 등록 시 1회 계산되고 이후 바뀌지 않음';
create index transactions_occurred_at_idx on public.transactions (occurred_at desc);
create index transactions_member_idx on public.transactions (member_id);
create index transactions_counterparty_idx on public.transactions (counterparty_name);

-- 입금 1건을 여러 회비 부과 건에 나눠 배분
create table public.payment_allocations (
  id             uuid primary key default gen_random_uuid(),
  transaction_id uuid not null references public.transactions (id),
  assessment_id  uuid not null references public.dues_assessments (id),
  amount         bigint not null check (amount > 0),
  note           text,
  created_by     uuid references public.members (id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz
);
create unique index payment_allocations_uq
  on public.payment_allocations (transaction_id, assessment_id)
  where deleted_at is null;
create index payment_allocations_assessment_idx on public.payment_allocations (assessment_id);

create table public.transaction_import_rows (
  id                uuid primary key default gen_random_uuid(),
  import_id         uuid not null references public.transaction_imports (id) on delete cascade,
  row_no            int not null,
  raw               jsonb,
  occurred_at       timestamptz,
  direction         public.txn_direction,
  amount            bigint,
  counterparty_name text,
  balance_after     bigint,
  dedupe_hash       text,
  status            public.import_row_status not null default 'pending',
  error_message     text,
  transaction_id    uuid references public.transactions (id),
  created_at        timestamptz not null default now(),
  unique (import_id, row_no)
);

-- 결산 기간. status 가 pending_approval(감사 승인 대기) 또는 closed(확정)이면 해당 기간 거래가 잠김
create table public.fiscal_periods (
  id             uuid primary key default gen_random_uuid(),
  name           text not null,                 -- 예: 2026년 결산
  start_date     date not null,
  end_date       date not null,
  status         public.fiscal_status not null default 'open',
  summary        jsonb,                         -- 결산 요청 시점의 합계 스냅샷
  requested_by   uuid references public.members (id),
  requested_at   timestamptz,
  approved_by    uuid references public.members (id),
  approved_at    timestamptz,
  approval_note  text,
  created_by     uuid references public.members (id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint fiscal_periods_range_ck check (end_date >= start_date),
  constraint fiscal_periods_no_overlap
    exclude using gist (daterange(start_date, end_date, '[]') with &&)
);

-- ---------------------------------------------------------------------
-- 공지 / 건의 / 투표
-- ---------------------------------------------------------------------
create table public.notices (
  id            uuid primary key default gen_random_uuid(),
  title         text not null,
  body          text not null,
  is_pinned     boolean not null default false,
  author_id     uuid references public.members (id),
  published_at  timestamptz not null default now(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);
create index notices_published_idx on public.notices (is_pinned desc, published_at desc);

create table public.suggestions (
  id           uuid primary key default gen_random_uuid(),
  author_id    uuid not null references public.members (id),
  title        text not null,
  body         text not null,
  status       public.suggestion_status not null default 'received',
  answer       text,
  answered_by  uuid references public.members (id),
  answered_at  timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

create table public.polls (
  id             uuid primary key default gen_random_uuid(),
  title          text not null,
  description    text,
  starts_at      timestamptz not null default now(),
  ends_at        timestamptz,
  allow_multiple boolean not null default false,
  is_anonymous   boolean not null default true,   -- 익명 투표면 관리자도 누가 무엇을 골랐는지 볼 수 없음
  created_by     uuid references public.members (id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz,
  constraint polls_period_ck check (ends_at is null or ends_at > starts_at)
);

create table public.poll_options (
  id          uuid primary key default gen_random_uuid(),
  poll_id     uuid not null references public.polls (id),
  label       text not null,
  sort_order  int not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table public.poll_votes (
  id          uuid primary key default gen_random_uuid(),
  poll_id     uuid not null references public.polls (id),
  option_id   uuid not null references public.poll_options (id),
  member_id   uuid not null references public.members (id),
  created_at  timestamptz not null default now(),
  unique (option_id, member_id)
);
create index poll_votes_poll_member_idx on public.poll_votes (poll_id, member_id);

-- ---------------------------------------------------------------------
-- 사진첩 / 경조사 / 알림
-- ---------------------------------------------------------------------
create table public.albums (
  id           uuid primary key default gen_random_uuid(),
  title        text not null,
  description  text,
  event_id     uuid references public.events (id),
  taken_on     date,
  cover_photo_id uuid,
  created_by   uuid references public.members (id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

create table public.photos (
  id            uuid primary key default gen_random_uuid(),
  album_id      uuid not null references public.albums (id),
  storage_path  text not null,                 -- Storage 'photos' 버킷 경로
  caption       text,
  width         int,
  height        int,
  uploaded_by   uuid references public.members (id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);
alter table public.albums
  add constraint albums_cover_photo_fk foreign key (cover_photo_id) references public.photos (id);

create table public.condolences (
  id              uuid primary key default gen_random_uuid(),
  member_id       uuid references public.members (id),   -- 당사자 회원
  kind            public.condolence_kind not null,
  title           text not null,
  description     text,
  occurred_on     date,
  location        text,
  support_amount  bigint check (support_amount is null or support_amount >= 0),  -- 경조금
  transaction_id  uuid references public.transactions (id),  -- 경조금 지급 거래
  created_by      uuid references public.members (id),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  deleted_at      timestamptz
);

create table public.notifications (
  id          uuid primary key default gen_random_uuid(),
  member_id   uuid not null references public.members (id),
  title       text not null,
  body        text,
  link        text,
  read_at     timestamptz,
  created_at  timestamptz not null default now()
);
create index notifications_member_idx on public.notifications (member_id, created_at desc);

-- ---------------------------------------------------------------------
-- 감사 로그 (트리거만 기록, 누구도 수정·삭제 불가)
-- ---------------------------------------------------------------------
create table public.audit_logs (
  id               bigint generated always as identity primary key,
  occurred_at      timestamptz not null default now(),
  actor_user_id    uuid,
  actor_member_id  uuid,
  actor_role       public.app_role,
  action           text not null,          -- INSERT / UPDATE / DELETE / SOFT_DELETE / RESTORE
  table_name       text not null,
  record_id        text,
  old_data         jsonb,
  new_data         jsonb,
  changed_fields   text[]
);
create index audit_logs_table_record_idx on public.audit_logs (table_name, record_id);
create index audit_logs_occurred_idx on public.audit_logs (occurred_at desc);
create index audit_logs_actor_idx on public.audit_logs (actor_member_id);


-- >>>>>>>>>>>>>>>>>>>> 20261217000200_helpers_and_triggers.sql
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


-- >>>>>>>>>>>>>>>>>>>> 20261217000300_rls_policies.sql
-- =====================================================================
-- 3/6. 행 수준 보안(RLS) 정책
-- ---------------------------------------------------------------------
-- 원칙
--  * 모든 테이블에 RLS 를 켠다. 정책이 없으면 기본은 '전부 거부'.
--  * 로그인하지 않은 사용자(anon)에게는 어떤 정책도 주지 않는다.
--  * 승인 전(pending)/반려/탈퇴 회원은 본인 회원 행 외에는 아무것도 볼 수 없다.
--  * 등록·수정은 관리자(최고관리자·일반관리자). 감사는 전체 조회만.
--  * 실제 삭제(DELETE) 정책은 주지 않는다 → soft delete(deleted_at)만 가능.
--  * (select fn()) 형태는 Postgres 가 한 번만 계산하도록 하는 성능 최적화.
-- =====================================================================

do $$
declare t text;
begin
  for t in
    select tablename from pg_tables where schemaname = 'public'
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end
$$;

-- 로그인하지 않은 사용자는 어떤 테이블에도 접근 불가
revoke all on all tables in schema public from anon;

-- ---------------------------------------------------------------------
-- members
-- ---------------------------------------------------------------------
create policy members_select on public.members
  for select to authenticated
  using (user_id = (select auth.uid()) or (select public.can_view_all()));

create policy members_insert_admin on public.members
  for insert to authenticated
  with check ((select public.is_admin()));

-- 본인 행(연락처만, members_guard 트리거가 컬럼 제한) 또는 관리자
create policy members_update on public.members
  for update to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()))
  with check (user_id = (select auth.uid()) or (select public.is_admin()));

-- 일반회원이 다른 회원을 볼 때는 get_member_directory() 함수를 사용(연락처 비노출)

-- ---------------------------------------------------------------------
-- member_aliases (입금자명 별칭: 실명이 담기므로 관리자·감사만)
-- ---------------------------------------------------------------------
create policy member_aliases_select on public.member_aliases
  for select to authenticated using ((select public.can_view_all()));
create policy member_aliases_insert on public.member_aliases
  for insert to authenticated with check ((select public.is_admin()));
create policy member_aliases_update on public.member_aliases
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy member_aliases_delete on public.member_aliases
  for delete to authenticated using ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- membership_roles (변경은 set_member_role() 함수로만)
-- ---------------------------------------------------------------------
create policy membership_roles_select on public.membership_roles
  for select to authenticated
  using (member_id = (select public.current_member_id()) or (select public.can_view_all()));

-- ---------------------------------------------------------------------
-- 승인 회원 전체 조회 + 관리자 등록·수정 (공통 패턴)
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['dues_types','dues_policies','events','notices','polls','albums','photos','condolences'] loop
    execute format($f$
      create policy %1$s_select on public.%1$I
        for select to authenticated
        using (((select public.is_approved()) and deleted_at is null) or (select public.can_view_all()));
      create policy %1$s_insert on public.%1$I
        for insert to authenticated with check ((select public.is_admin()));
      create policy %1$s_update on public.%1$I
        for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
    $f$, t);
  end loop;
end
$$;

-- 투표 선택지(투표에 표가 없을 때만 실제 삭제 가능: FK 가 막아줌)
create policy poll_options_select on public.poll_options
  for select to authenticated using ((select public.is_approved()));
create policy poll_options_insert on public.poll_options
  for insert to authenticated with check ((select public.is_admin()));
create policy poll_options_update on public.poll_options
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy poll_options_delete on public.poll_options
  for delete to authenticated using ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 회비 부과: 본인 것만. 미납자 명단(다른 회원 부과 내역)은 관리자·감사만
-- ---------------------------------------------------------------------
create policy dues_assessments_select on public.dues_assessments
  for select to authenticated
  using (
    (select public.can_view_all())
    or ((select public.is_approved()) and deleted_at is null and member_id = (select public.current_member_id()))
  );
create policy dues_assessments_insert on public.dues_assessments
  for insert to authenticated with check ((select public.is_admin()));
create policy dues_assessments_update on public.dues_assessments
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 거래: 원본 테이블은 관리자·감사만.
-- 일반회원은 get_transactions_public() 함수로 마스킹된 내역만 조회
-- ---------------------------------------------------------------------
create policy transactions_select on public.transactions
  for select to authenticated using ((select public.can_view_all()));
create policy transactions_insert on public.transactions
  for insert to authenticated with check ((select public.is_admin()));
create policy transactions_update on public.transactions
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

create policy payment_allocations_select on public.payment_allocations
  for select to authenticated
  using (
    (select public.can_view_all())
    or (
      (select public.is_approved()) and deleted_at is null
      and exists (
        select 1 from public.dues_assessments a
        where a.id = assessment_id and a.member_id = (select public.current_member_id())
      )
    )
  );
create policy payment_allocations_insert on public.payment_allocations
  for insert to authenticated with check ((select public.is_admin()));
create policy payment_allocations_update on public.payment_allocations
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

create policy transaction_imports_select on public.transaction_imports
  for select to authenticated using ((select public.can_view_all()));
create policy transaction_imports_insert on public.transaction_imports
  for insert to authenticated with check ((select public.is_admin()));
create policy transaction_imports_update on public.transaction_imports
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

create policy transaction_import_rows_select on public.transaction_import_rows
  for select to authenticated using ((select public.can_view_all()));
create policy transaction_import_rows_insert on public.transaction_import_rows
  for insert to authenticated with check ((select public.is_admin()));
create policy transaction_import_rows_update on public.transaction_import_rows
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- 결산 기간: 승인 회원 조회, 관리자 생성·수정(상태 변경은 전용 함수)
create policy fiscal_periods_select on public.fiscal_periods
  for select to authenticated using ((select public.is_approved()));
create policy fiscal_periods_insert on public.fiscal_periods
  for insert to authenticated with check ((select public.is_admin()));
create policy fiscal_periods_update on public.fiscal_periods
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 참석 신청: 승인 회원은 본인 것만 신청·변경·취소, 관리자는 전체
-- ---------------------------------------------------------------------
create policy event_attendees_select on public.event_attendees
  for select to authenticated using ((select public.is_approved()));
create policy event_attendees_insert on public.event_attendees
  for insert to authenticated
  with check (
    (select public.is_admin())
    or ((select public.is_approved()) and member_id = (select public.current_member_id()))
  );
create policy event_attendees_update on public.event_attendees
  for update to authenticated
  using ((select public.is_admin()) or ((select public.is_approved()) and member_id = (select public.current_member_id())))
  with check ((select public.is_admin()) or ((select public.is_approved()) and member_id = (select public.current_member_id())));
create policy event_attendees_delete on public.event_attendees
  for delete to authenticated
  using ((select public.is_admin()) or ((select public.is_approved()) and member_id = (select public.current_member_id())));

-- ---------------------------------------------------------------------
-- 건의: 본인 건의 + 관리자·감사. 작성은 승인 회원, 답변은 관리자
-- ---------------------------------------------------------------------
create policy suggestions_select on public.suggestions
  for select to authenticated
  using (
    (select public.can_view_all())
    or ((select public.is_approved()) and deleted_at is null and author_id = (select public.current_member_id()))
  );
create policy suggestions_insert on public.suggestions
  for insert to authenticated
  with check (
    (select public.is_approved())
    and author_id = (select public.current_member_id())
    and status = 'received' and answer is null and answered_by is null and deleted_at is null
  );
create policy suggestions_update on public.suggestions
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 투표: 본인 표만 조회(기명 투표는 관리자·감사도 조회). 결과는 get_poll_results()
-- ---------------------------------------------------------------------
create policy poll_votes_select on public.poll_votes
  for select to authenticated
  using (
    member_id = (select public.current_member_id())
    or (
      (select public.can_view_all())
      and exists (select 1 from public.polls p where p.id = poll_id and not p.is_anonymous)
    )
  );
create policy poll_votes_insert on public.poll_votes
  for insert to authenticated
  with check ((select public.is_approved()) and member_id = (select public.current_member_id()));
create policy poll_votes_delete on public.poll_votes
  for delete to authenticated
  using ((select public.is_approved()) and member_id = (select public.current_member_id()));

-- ---------------------------------------------------------------------
-- 알림: 본인 것만. 읽음 처리는 mark_notification_read()
-- ---------------------------------------------------------------------
create policy notifications_select on public.notifications
  for select to authenticated using (member_id = (select public.current_member_id()));
create policy notifications_insert on public.notifications
  for insert to authenticated with check ((select public.is_admin()));
create policy notifications_delete on public.notifications
  for delete to authenticated using (member_id = (select public.current_member_id()));

-- ---------------------------------------------------------------------
-- 감사 로그: 최고관리자·감사만 조회. 쓰기는 트리거만
-- ---------------------------------------------------------------------
create policy audit_logs_select on public.audit_logs
  for select to authenticated using ((select public.has_role('super_admin', 'auditor')));
revoke insert, update, delete, truncate on public.audit_logs from authenticated;

-- ---------------------------------------------------------------------
-- 안전장치: RLS 가 꺼진 테이블이 하나라도 있으면 설치 실패
-- ---------------------------------------------------------------------
do $$
declare v_missing text;
begin
  select string_agg(c.relname, ', ') into v_missing
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity;
  if v_missing is not null then
    raise exception 'RLS 가 꺼진 테이블이 있습니다: %', v_missing;
  end if;
end
$$;


-- >>>>>>>>>>>>>>>>>>>> 20261217000400_auth_and_rpc.sql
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


-- >>>>>>>>>>>>>>>>>>>> 20261217000500_storage.sql
-- =====================================================================
-- 5/6. 파일 저장소(Storage) 버킷과 접근 정책
-- ---------------------------------------------------------------------
--  photos   : 사진첩 사진. 승인 회원 조회, 관리자 업로드·수정·삭제
--  receipts : 영수증·증빙. 관리자·감사 조회, 관리자 업로드
--  imports  : 은행 거래내역 CSV 원본. 관리자·감사 조회, 관리자 업로드
-- 모든 버킷은 비공개(public = false)이며, 앱은 서명된 URL 로만 파일을 보여줍니다.
-- =====================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values
  ('photos',   'photos',   false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','image/gif']),
  ('receipts', 'receipts', false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','application/pdf']),
  ('imports',  'imports',  false, 5242880,  array['text/csv','text/plain','application/vnd.ms-excel',
                                                   'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'])
on conflict (id) do nothing;

drop policy if exists "photos: approved members read" on storage.objects;
drop policy if exists "photos: admins insert" on storage.objects;
drop policy if exists "photos: admins update" on storage.objects;
drop policy if exists "photos: admins delete" on storage.objects;
drop policy if exists "finance files: staff read" on storage.objects;
drop policy if exists "finance files: admins insert" on storage.objects;
drop policy if exists "finance files: admins update" on storage.objects;

create policy "photos: approved members read" on storage.objects
  for select to authenticated
  using (bucket_id = 'photos' and (select public.is_approved()));

create policy "photos: admins insert" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'photos' and (select public.is_admin()));

create policy "photos: admins update" on storage.objects
  for update to authenticated
  using (bucket_id = 'photos' and (select public.is_admin()))
  with check (bucket_id = 'photos' and (select public.is_admin()));

create policy "photos: admins delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'photos' and (select public.is_admin()));

-- 영수증·CSV 원본은 회계 증빙이므로 삭제 정책을 두지 않음
create policy "finance files: staff read" on storage.objects
  for select to authenticated
  using (bucket_id in ('receipts', 'imports') and (select public.can_view_all()));

create policy "finance files: admins insert" on storage.objects
  for insert to authenticated
  with check (bucket_id in ('receipts', 'imports') and (select public.is_admin()));

create policy "finance files: admins update" on storage.objects
  for update to authenticated
  using (bucket_id in ('receipts', 'imports') and (select public.is_admin()))
  with check (bucket_id in ('receipts', 'imports') and (select public.is_admin()));


-- >>>>>>>>>>>>>>>>>>>> 20261217000600_seed.sql
-- =====================================================================
-- 6/6. 기본 데이터
-- =====================================================================

-- 기본 회비 종류 (앱의 회비 메뉴에서 수정·추가 가능)
insert into public.dues_types (code, name, description, is_recurring, sort_order)
values
  ('annual',     '연회비',   '매년 정기적으로 내는 회비', true,  1),
  ('special',    '특별회비', '총회·행사 등 특별한 목적으로 걷는 회비', false, 2),
  ('condolence', '경조회비', '경조사 지원을 위한 적립 회비', true,  3)
on conflict (code) do nothing;


-- >>>>>>>>>>>>>>>>>>>> 20261218000100_menu_visibility.sql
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

insert into public.menu_settings (menu_key, visibility) values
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
on conflict (menu_key) do nothing;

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


-- >>>>>>>>>>>>>>>>>>>> 20261219000100_dues_and_bank_import.sql
-- =====================================================================
-- 업데이트: 회비 부과 · 은행 거래내역 올리기 · 입금 매칭
-- ---------------------------------------------------------------------
-- 이미 setup.sql 을 실행한 경우 이 파일만 SQL Editor 에서 실행합니다.
-- 여러 번 실행해도 안전합니다(create or replace).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) 회비 부과: 현재 회비 기준(금액)으로 승인된 회원 전원에게 부과
--    이미 부과된 회원은 건너뛴다. p_member_ids 를 주면 그 회원들만
-- ---------------------------------------------------------------------
create or replace function public.generate_dues_assessments(
  p_dues_type_id uuid,
  p_fiscal_year int,
  p_period_label text default '',
  p_member_ids uuid[] default null
)
returns int
language plpgsql security definer set search_path = ''
as $$
declare
  pol public.dues_policies%rowtype;
  v_count int;
begin
  if not public.is_admin() then
    raise exception '관리자만 회비를 부과할 수 있습니다.' using errcode = '42501';
  end if;

  select * into pol from public.dues_policies
   where dues_type_id = p_dues_type_id and fiscal_year = p_fiscal_year
     and superseded_at is null and deleted_at is null;
  if not found then
    raise exception '%년 회비 금액이 아직 정해지지 않았습니다. 먼저 금액을 입력하세요.', p_fiscal_year
      using errcode = 'P0001';
  end if;
  if pol.amount <= 0 then
    raise exception '금액이 0원인 회비는 부과할 수 없습니다.' using errcode = 'P0001';
  end if;

  insert into public.dues_assessments
    (member_id, dues_type_id, policy_id, fiscal_year, period_label, amount, due_date, created_by)
  select m.id, p_dues_type_id, pol.id, p_fiscal_year, coalesce(p_period_label, ''), pol.amount, pol.due_date,
         public.current_member_id()
    from public.members m
   where m.status = 'approved' and m.deleted_at is null
     and (p_member_ids is null or m.id = any (p_member_ids))
     and not exists (
       select 1 from public.dues_assessments a
        where a.member_id = m.id and a.dues_type_id = p_dues_type_id
          and a.fiscal_year = p_fiscal_year and a.period_label = coalesce(p_period_label, '')
          and a.deleted_at is null);
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

-- ---------------------------------------------------------------------
-- 2) 은행 거래내역 올리기
--    p_rows: [{row_no, occurred_at, direction, amount, counterparty_name, balance_after, description, raw}]
--    - 중복 검사: 거래일시·금액·입금자명·거래후잔액 해시(트리거가 계산)가 같으면 건너뜀
--    - 잔액이 없는 행은 중복 검사를 할 수 없으므로 오류로 남김
--    - 결산이 잠긴 기간의 행은 오류로 남김(다른 행은 계속 처리)
-- ---------------------------------------------------------------------
create or replace function public.import_bank_transactions(
  p_file_name text,
  p_bank_name text,
  p_file_sha256 text,
  p_rows jsonb
)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_import_id uuid;
  r jsonb;
  v_row_no int := 0;
  v_txn_id uuid;
  v_status public.import_row_status;
  v_err text;
  v_occurred timestamptz;
  v_direction public.txn_direction;
  v_amount bigint;
  v_name text;
  v_balance bigint;
  v_hash text;
  n_ins int := 0;
  n_dup int := 0;
  n_err int := 0;
  v_ids uuid[] := '{}';
begin
  if not public.is_admin() then
    raise exception '관리자만 거래내역을 올릴 수 있습니다.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception '올릴 거래가 없습니다.' using errcode = 'P0001';
  end if;
  if jsonb_array_length(p_rows) > 5000 then
    raise exception '한 번에 5,000건까지 올릴 수 있습니다. 기간을 나눠 주세요.' using errcode = 'P0001';
  end if;

  insert into public.transaction_imports (file_name, file_sha256, bank_name, status, total_rows, uploaded_by)
  values (coalesce(nullif(btrim(p_file_name), ''), '거래내역'), p_file_sha256, p_bank_name, 'processing',
          jsonb_array_length(p_rows), public.current_member_id())
  returning id into v_import_id;

  for r in select * from jsonb_array_elements(p_rows) loop
    v_row_no := coalesce((r ->> 'row_no')::int, v_row_no + 1);
    v_txn_id := null;
    v_err := null;
    v_occurred := null; v_direction := null; v_amount := null; v_name := null; v_balance := null; v_hash := null;
    begin
      v_occurred := (r ->> 'occurred_at')::timestamptz;
      v_direction := (r ->> 'direction')::public.txn_direction;
      v_amount := (r ->> 'amount')::bigint;
      v_name := nullif(btrim(r ->> 'counterparty_name'), '');
      v_balance := (r ->> 'balance_after')::bigint;

      if v_occurred is null or v_direction is null or v_amount is null then
        raise exception '거래일시·입출금 구분·금액을 읽을 수 없습니다.';
      end if;
      if v_amount <= 0 then
        raise exception '금액이 0원 이하입니다.';
      end if;
      if v_balance is null then
        raise exception '거래 후 잔액이 없어 중복 검사를 할 수 없습니다.';
      end if;

      v_hash := public.compute_transaction_hash(v_occurred, v_direction, v_amount, v_name, v_balance);
      if exists (select 1 from public.transactions where dedupe_hash = v_hash) then
        v_status := 'duplicate';
        select id into v_txn_id from public.transactions where dedupe_hash = v_hash;
      else
        insert into public.transactions
          (occurred_at, direction, amount, counterparty_name, balance_after, description, import_id, source, created_by)
        values
          (v_occurred, v_direction, v_amount, v_name, v_balance,
           nullif(btrim(r ->> 'description'), ''), v_import_id, 'csv', public.current_member_id())
        returning id into v_txn_id;
        v_status := 'inserted';
        v_ids := v_ids || v_txn_id;
      end if;
    exception when others then
      v_status := 'error';
      v_err := sqlerrm;
      v_txn_id := null;
    end;

    insert into public.transaction_import_rows
      (import_id, row_no, raw, occurred_at, direction, amount, counterparty_name, balance_after,
       dedupe_hash, status, error_message, transaction_id)
    values
      (v_import_id, v_row_no, r -> 'raw', v_occurred, v_direction, v_amount, v_name, v_balance,
       v_hash, v_status, v_err, v_txn_id);

    case v_status
      when 'inserted' then n_ins := n_ins + 1;
      when 'duplicate' then n_dup := n_dup + 1;
      else n_err := n_err + 1;
    end case;
  end loop;

  update public.transaction_imports
     set status = 'completed', inserted_rows = n_ins, duplicate_rows = n_dup, error_rows = n_err,
         completed_at = now()
   where id = v_import_id;

  return jsonb_build_object(
    'import_id', v_import_id, 'inserted', n_ins, 'duplicates', n_dup, 'errors', n_err,
    'transaction_ids', to_jsonb(v_ids));
end
$$;

-- ---------------------------------------------------------------------
-- 3) 입금 매칭: 입금 1건을 회원의 회비 부과 건(여러 개 가능)에 배분
--    p_allocations: [{assessment_id, amount}]
--    거래에 회원·분류('회비')를 기록하고, 입금자명이 실명과 다르면 별칭으로 저장해
--    다음 업로드 때 자동으로 같은 회원을 추천한다.
-- ---------------------------------------------------------------------
create or replace function public.allocate_payment(
  p_transaction_id uuid,
  p_member_id uuid,
  p_allocations jsonb,
  p_save_alias boolean default true
)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  t public.transactions%rowtype;
  m public.members%rowtype;
  a jsonb;
  v_name text;
begin
  if not public.is_admin() then
    raise exception '관리자만 입금을 매칭할 수 있습니다.' using errcode = '42501';
  end if;

  select * into t from public.transactions where id = p_transaction_id and deleted_at is null;
  if not found then
    raise exception '거래를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  select * into m from public.members where id = p_member_id and deleted_at is null;
  if not found then
    raise exception '회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  for a in select * from jsonb_array_elements(coalesce(p_allocations, '[]'::jsonb)) loop
    if not exists (
      select 1 from public.dues_assessments d
       where d.id = (a ->> 'assessment_id')::uuid and d.member_id = p_member_id and d.deleted_at is null
    ) then
      raise exception '선택한 회원의 회비 부과 건이 아닙니다.' using errcode = 'P0001';
    end if;
    if coalesce((a ->> 'amount')::bigint, 0) <= 0 then
      continue;
    end if;
    -- 같은 입금·같은 부과 건에 이미 배분이 있으면 금액을 더한다
    if exists (select 1 from public.payment_allocations p
                where p.transaction_id = p_transaction_id
                  and p.assessment_id = (a ->> 'assessment_id')::uuid and p.deleted_at is null) then
      update public.payment_allocations p set amount = p.amount + (a ->> 'amount')::bigint
       where p.transaction_id = p_transaction_id
         and p.assessment_id = (a ->> 'assessment_id')::uuid and p.deleted_at is null;
    else
      insert into public.payment_allocations (transaction_id, assessment_id, amount, created_by)
      values (p_transaction_id, (a ->> 'assessment_id')::uuid, (a ->> 'amount')::bigint, public.current_member_id());
    end if;
  end loop;

  -- 거래에 회원·분류 기록(결산 잠긴 기간이면 위 배분 단계에서 이미 오류)
  if t.member_id is distinct from p_member_id or t.category is null then
    update public.transactions
       set member_id = p_member_id, category = coalesce(category, '회비')
     where id = p_transaction_id;
  end if;

  v_name := regexp_replace(btrim(coalesce(t.counterparty_name, '')), '\s+', ' ', 'g');
  if p_save_alias and v_name <> '' and v_name <> m.name then
    insert into public.member_aliases (member_id, alias, note, created_by)
    values (p_member_id, v_name, '입금 매칭에서 자동 저장', public.current_member_id())
    on conflict (member_id, alias) do nothing;
  end if;
end
$$;

-- ---------------------------------------------------------------------
-- 4) 현금 등 통장 밖 납부: 수입 거래를 만들고 바로 배분
-- ---------------------------------------------------------------------
create or replace function public.record_manual_payment(
  p_member_id uuid,
  p_amount bigint,
  p_occurred_at timestamptz,
  p_description text,
  p_allocations jsonb
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_name text;
begin
  if not public.is_admin() then
    raise exception '관리자만 납부를 기록할 수 있습니다.' using errcode = '42501';
  end if;
  if coalesce(p_amount, 0) <= 0 then
    raise exception '금액을 입력하세요.' using errcode = 'P0001';
  end if;
  select name into v_name from public.members where id = p_member_id and deleted_at is null;
  if v_name is null then
    raise exception '회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  insert into public.transactions
    (occurred_at, direction, amount, counterparty_name, category, description, member_id, source, created_by)
  values
    (coalesce(p_occurred_at, now()), 'income', p_amount, v_name, '회비',
     coalesce(nullif(btrim(p_description), ''), '현금 납부'), p_member_id, 'manual', public.current_member_id())
  returning id into v_id;

  perform public.allocate_payment(v_id, p_member_id, p_allocations, false);
  return v_id;
end
$$;

-- ---------------------------------------------------------------------
-- 권한
-- ---------------------------------------------------------------------
revoke execute on function public.generate_dues_assessments(uuid, int, text, uuid[]) from public, anon;
revoke execute on function public.import_bank_transactions(text, text, text, jsonb) from public, anon;
revoke execute on function public.allocate_payment(uuid, uuid, jsonb, boolean) from public, anon;
revoke execute on function public.record_manual_payment(uuid, bigint, timestamptz, text, jsonb) from public, anon;
grant execute on function public.generate_dues_assessments(uuid, int, text, uuid[]) to authenticated;
grant execute on function public.import_bank_transactions(text, text, text, jsonb) to authenticated;
grant execute on function public.allocate_payment(uuid, uuid, jsonb, boolean) to authenticated;
grant execute on function public.record_manual_payment(uuid, bigint, timestamptz, text, jsonb) to authenticated;

-- 월회비 업데이트(20261220…)를 먼저 실행한 경우: 새 버전(달 선택)만 남겨 이름이 겹치지 않게 한다
do $$
begin
  if to_regprocedure('public.generate_dues_assessments(uuid, integer, text, uuid[], integer[])') is not null then
    drop function if exists public.generate_dues_assessments(uuid, int, text, uuid[]);
  end if;
end
$$;

select '회비·거래내역 기능 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261220000100_monthly_dues_and_reports.sql
-- =====================================================================
-- 업데이트: 월회비(연·월 단위 부과) · 통계 요약
-- ---------------------------------------------------------------------
-- 이미 setup.sql 을 실행한 경우 이 파일만 SQL Editor 에서 실행합니다.
-- 여러 번 실행해도 안전합니다.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) 회비 주기: yearly(매년) / monthly(매월) / once(필요할 때)
-- ---------------------------------------------------------------------
alter table public.dues_types add column if not exists billing_cycle text not null default 'yearly';
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'dues_types_billing_cycle_ck') then
    alter table public.dues_types
      add constraint dues_types_billing_cycle_ck check (billing_cycle in ('yearly', 'monthly', 'once'));
  end if;
end
$$;
-- '필요할 때'로 만든 회비(반복 아님)는 '한 번만'으로
update public.dues_types set billing_cycle = 'once' where billing_cycle = 'yearly' and not is_recurring;

-- 월회비 기준: 매월 납부일(예: 25 → 매월 25일까지)
alter table public.dues_policies add column if not exists due_day smallint;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'dues_policies_due_day_ck') then
    alter table public.dues_policies
      add constraint dues_policies_due_day_ck check (due_day is null or due_day between 1 and 31);
  end if;
end
$$;

-- 기본 회비를 월회비로: 아직 쓰지 않은 '연회비'는 월회비로 바꾸고, 이미 쓰고 있으면 월회비를 새로 만든다
do $$
declare v_annual uuid;
begin
  if exists (select 1 from public.dues_types where billing_cycle = 'monthly') then
    return;
  end if;
  select id into v_annual from public.dues_types where code = 'annual';
  if v_annual is not null
     and not exists (select 1 from public.dues_policies where dues_type_id = v_annual)
     and not exists (select 1 from public.dues_assessments where dues_type_id = v_annual) then
    update public.dues_types
       set name = '월회비', description = '매달 내는 회비', billing_cycle = 'monthly', is_recurring = true, is_active = true
     where id = v_annual;
  else
    insert into public.dues_types (code, name, description, is_recurring, sort_order, billing_cycle)
    values ('monthly', '월회비', '매달 내는 회비', true, 0, 'monthly')
    on conflict (code) do nothing;
  end if;
end
$$;

-- ---------------------------------------------------------------------
-- 2) 회비 기준 변경(월회비 납부일 추가)
-- ---------------------------------------------------------------------
drop function if exists public.revise_dues_policy(uuid, int, bigint, date, text, text);
create or replace function public.revise_dues_policy(
  p_dues_type_id uuid,
  p_fiscal_year int,
  p_amount bigint,
  p_due_date date default null,
  p_change_reason text default null,
  p_note text default null,
  p_due_day int default null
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
  if p_amount is null or p_amount < 0 then
    raise exception '금액을 올바르게 입력하세요.' using errcode = 'P0001';
  end if;

  select * into v_old from public.dues_policies
   where dues_type_id = p_dues_type_id and fiscal_year = p_fiscal_year
     and superseded_at is null and deleted_at is null
   for update;

  if found then
    update public.dues_policies set superseded_at = now() where id = v_old.id;
  end if;

  insert into public.dues_policies
    (dues_type_id, fiscal_year, amount, due_date, due_day, change_reason, note, version, created_by)
  values
    (p_dues_type_id, p_fiscal_year, p_amount, p_due_date, p_due_day, p_change_reason, p_note,
     coalesce(v_old.version, 0) + 1, public.current_member_id())
  returning id into v_new_id;

  if v_old.id is not null then
    update public.dues_policies set superseded_by = v_new_id where id = v_old.id;
  end if;
  return v_new_id;
end
$$;

-- ---------------------------------------------------------------------
-- 3) 회비 부과: 월회비는 고른 달(p_months, 없으면 1~12월)마다 한 건씩
--    period_label 은 '01'~'12'
-- ---------------------------------------------------------------------
drop function if exists public.generate_dues_assessments(uuid, int, text, uuid[]);
create or replace function public.generate_dues_assessments(
  p_dues_type_id uuid,
  p_fiscal_year int,
  p_period_label text default '',
  p_member_ids uuid[] default null,
  p_months int[] default null
)
returns int
language plpgsql security definer set search_path = ''
as $$
declare
  pol public.dues_policies%rowtype;
  v_cycle text;
  v_periods text[];
  v_count int;
begin
  if not public.is_admin() then
    raise exception '관리자만 회비를 부과할 수 있습니다.' using errcode = '42501';
  end if;

  select billing_cycle into v_cycle from public.dues_types where id = p_dues_type_id and deleted_at is null;
  if v_cycle is null then
    raise exception '회비 종류를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  select * into pol from public.dues_policies
   where dues_type_id = p_dues_type_id and fiscal_year = p_fiscal_year
     and superseded_at is null and deleted_at is null;
  if not found then
    raise exception '%년 회비 금액이 아직 정해지지 않았습니다. 먼저 금액을 입력하세요.', p_fiscal_year
      using errcode = 'P0001';
  end if;
  if pol.amount <= 0 then
    raise exception '금액이 0원인 회비는 부과할 수 없습니다.' using errcode = 'P0001';
  end if;

  if v_cycle = 'monthly' then
    if p_months is not null and exists (select 1 from unnest(p_months) m where m not between 1 and 12) then
      raise exception '월은 1~12 사이여야 합니다.' using errcode = 'P0001';
    end if;
    select array_agg(lpad(m::text, 2, '0') order by m) into v_periods
      from unnest(coalesce(p_months, array[1,2,3,4,5,6,7,8,9,10,11,12])) as m;
  else
    v_periods := array[coalesce(p_period_label, '')];
  end if;

  insert into public.dues_assessments
    (member_id, dues_type_id, policy_id, fiscal_year, period_label, amount, due_date, created_by)
  select m.id, p_dues_type_id, pol.id, p_fiscal_year, per.label, pol.amount,
         case
           when v_cycle = 'monthly' and pol.due_day is not null then
             make_date(p_fiscal_year, per.label::int,
               least(pol.due_day, extract(day from (make_date(p_fiscal_year, per.label::int, 1) + interval '1 month - 1 day'))::int))
           when v_cycle = 'monthly' then null
           else pol.due_date
         end,
         public.current_member_id()
    from public.members m
   cross join unnest(v_periods) as per(label)
   where m.status = 'approved' and m.deleted_at is null
     and (p_member_ids is null or m.id = any (p_member_ids))
     and not exists (
       select 1 from public.dues_assessments a
        where a.member_id = m.id and a.dues_type_id = p_dues_type_id
          and a.fiscal_year = p_fiscal_year and a.period_label = per.label
          and a.deleted_at is null);
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

-- ---------------------------------------------------------------------
-- 4) 통계 요약(개인정보 없는 합계만). 통계·결산 메뉴 공개 범위를 따른다
-- ---------------------------------------------------------------------
create or replace function public.get_finance_summary(p_year int)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_from date := make_date(p_year, 1, 1);
  v_to date := make_date(p_year, 12, 31);
  v jsonb;
begin
  if not (public.is_approved() and (public.can_view_menu('reports') or public.can_view_all())) then
    raise exception '통계를 볼 권한이 없습니다.' using errcode = '42501';
  end if;

  with t as (
    select direction, amount, coalesce(category, '미분류') as category,
           extract(month from public.kst_date(occurred_at))::int as month
      from public.transactions
     where deleted_at is null and public.kst_date(occurred_at) between v_from and v_to
  )
  select jsonb_build_object(
    'year', p_year,
    'income', coalesce((select sum(amount) from t where direction = 'income'), 0),
    'expense', coalesce((select sum(amount) from t where direction = 'expense'), 0),
    'balance', (select balance_after from public.transactions
                 where deleted_at is null and balance_after is not null and public.kst_date(occurred_at) <= v_to
                 order by occurred_at desc, created_at desc, id desc limit 1),
    'months', (select coalesce(jsonb_agg(jsonb_build_object('month', mm,
                 'income', coalesce((select sum(amount) from t where month = mm and direction = 'income'), 0),
                 'expense', coalesce((select sum(amount) from t where month = mm and direction = 'expense'), 0))
                 order by mm), '[]') from generate_series(1, 12) mm),
    'categories', (select coalesce(jsonb_agg(c order by c ->> 'direction', (c ->> 'amount')::bigint desc), '[]') from (
                     select jsonb_build_object('direction', direction, 'category', category,
                                               'amount', sum(amount), 'count', count(*)) as c
                       from t group by direction, category) x),
    'dues', (select coalesce(jsonb_agg(d order by (d ->> 'sort_order')::int, d ->> 'period_label'), '[]') from (
               select jsonb_build_object(
                        'dues_type_id', dt.id, 'name', dt.name, 'billing_cycle', dt.billing_cycle,
                        'sort_order', dt.sort_order, 'period_label', a.period_label,
                        'assessed', count(*),
                        'paid', count(*) filter (where a.status = 'paid'),
                        'waived', count(*) filter (where a.status = 'waived'),
                        'amount_total', coalesce(sum(a.amount) filter (where a.status <> 'waived'), 0),
                        'paid_total', coalesce(sum(least(a.paid_amount, a.amount)) filter (where a.status <> 'waived'), 0)) as d
                 from public.dues_assessments a
                 join public.dues_types dt on dt.id = a.dues_type_id
                where a.deleted_at is null and a.fiscal_year = p_year
                group by dt.id, dt.name, dt.billing_cycle, dt.sort_order, a.period_label) y)
  ) into v;
  return v;
end
$$;

-- ---------------------------------------------------------------------
-- 권한
-- ---------------------------------------------------------------------
revoke execute on function public.revise_dues_policy(uuid, int, bigint, date, text, text, int) from public, anon;
revoke execute on function public.generate_dues_assessments(uuid, int, text, uuid[], int[]) from public, anon;
revoke execute on function public.get_finance_summary(int) from public, anon;
grant execute on function public.revise_dues_policy(uuid, int, bigint, date, text, text, int) to authenticated;
grant execute on function public.generate_dues_assessments(uuid, int, text, uuid[], int[]) to authenticated;
grant execute on function public.get_finance_summary(int) to authenticated;

-- ---------------------------------------------------------------------
-- 미납 회비 알림: 관리자가 누르면 미납 회원에게 앱 알림을 보낸다
--   p_month 가 있으면 그 달 월회비만, 없으면 그 해 미납 전체
--   같은 회원에게 12시간 안에 다시 보내지 않는다(연속 클릭·중복 방지)
-- ---------------------------------------------------------------------
drop function if exists public.send_dues_reminders(int, int);
create function public.send_dues_reminders(p_year int, p_month int default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_sent int := 0;
  v_skipped int := 0;
  v_title text;
begin
  if not public.is_admin() then
    raise exception '관리자만 미납 알림을 보낼 수 있습니다.' using errcode = '42501';
  end if;
  if p_month is not null and (p_month < 1 or p_month > 12) then
    raise exception '월은 1~12 사이여야 합니다.' using errcode = '22023';
  end if;
  v_title := '회비 미납 안내 (' || p_year || '년' || coalesce(' ' || p_month || '월', '') || ')';

  for r in
    select a.member_id,
           count(*) as cnt,
           sum(a.amount - a.paid_amount) as due,
           (array_agg(case when dt.billing_cycle = 'monthly' and a.period_label ~ '^[0-9]{2}$'
                           then ltrim(a.period_label, '0') || '월 ' || dt.name else dt.name end
                      order by dt.sort_order, a.period_label))[1] as sample
      from public.dues_assessments a
      join public.dues_types dt on dt.id = a.dues_type_id
      join public.members m on m.id = a.member_id
     where a.deleted_at is null
       and a.fiscal_year = p_year
       and a.status in ('unpaid', 'partial')
       and m.status = 'approved' and m.deleted_at is null
       -- 월회비는 이번 달까지 온 것만(미리 부과해 둔 다음 달 이후는 아직 낼 때가 아님)
       and (a.period_label !~ '^[0-9]{2}$'
            or a.fiscal_year * 100 + a.period_label::int
               <= to_char(now() at time zone 'Asia/Seoul', 'YYYYMM')::int)
       and (p_month is null
            or (dt.billing_cycle = 'monthly' and a.period_label = lpad(p_month::text, 2, '0')))
     group by a.member_id
  loop
    if exists (select 1 from public.notifications n
                where n.member_id = r.member_id and n.link = '/dues'
                  and n.title = v_title and n.created_at > now() - interval '12 hours') then
      v_skipped := v_skipped + 1;
      continue;
    end if;
    insert into public.notifications (member_id, title, body, link)
    values (r.member_id, v_title,
            case when r.cnt > 1 then r.sample || ' 등 ' || r.cnt || '건, ' else r.sample || ', ' end
              || to_char(r.due, 'FM999,999,999,990') || '원이 아직 납부되지 않았습니다. 이미 내셨다면 총무에게 알려 주세요.',
            '/dues');
    v_sent := v_sent + 1;
  end loop;
  return jsonb_build_object('sent', v_sent, 'skipped', v_skipped);
end
$$;
revoke execute on function public.send_dues_reminders(int, int) from public, anon;
grant execute on function public.send_dues_reminders(int, int) to authenticated;

select '월회비·통계 기능 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261221000100_org_settings.sql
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
values (true, '동창회', 'alumni', '동문', '기수', true, '반')
on conflict (id) do nothing;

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


-- >>>>>>>>>>>>>>>>>>>> 20261222000100_dues_share_links.sql
-- =====================================================================
-- 업데이트: 링크로 내 회비 납부 현황 보기 (회원은 가입·로그인 없이)
-- ---------------------------------------------------------------------
-- 총무가 회원별 링크를 만들어 카톡 등으로 보내면, 그 회원은 링크만 눌러
-- 자기 회비 납부 현황을 본다.
--  · 링크 주소의 열쇠(토큰)는 추측할 수 없는 무작위 값이고, DB 에는
--    열쇠의 지문(SHA-256)만 저장한다(DB 를 봐도 링크를 만들 수 없음).
--  · 새로 만들면 예전 링크는 바로 끊긴다. 관리자가 언제든 끊을 수 있다.
--  · 1년이 지나면 저절로 끊긴다. 탈퇴하면 링크도 지워진다.
--  · 링크 화면에는 이름을 가려서(홍*동) 보여 주고, 계좌번호·연락처는 없다.
-- 20261220000100_monthly_dues_and_reports.sql 을 먼저 실행해야 한다.
-- 이 파일은 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'dues_types' and column_name = 'billing_cycle') then
    raise exception '먼저 20261220000100_monthly_dues_and_reports.sql(월회비·통계)을 실행한 뒤 이 파일을 실행하세요.';
  end if;
end
$$;

create table if not exists public.dues_share_links (
  id            uuid primary key default gen_random_uuid(),
  member_id     uuid not null references public.members (id) on delete cascade,
  token_hash    text not null unique,
  created_by    uuid references public.members (id),
  created_at    timestamptz not null default now(),
  expires_at    timestamptz not null default now() + interval '1 year',
  revoked_at    timestamptz,
  last_used_at  timestamptz,
  use_count     int not null default 0
);
comment on table public.dues_share_links is '회원별 "내 회비 납부 현황" 공유 링크. 토큰 원문은 저장하지 않고 SHA-256 지문만 저장';
create index if not exists dues_share_links_member_idx on public.dues_share_links (member_id) where revoked_at is null;

alter table public.dues_share_links enable row level security;

drop trigger if exists zz_audit on public.dues_share_links;
create trigger zz_audit after insert or update or delete on public.dues_share_links
  for each row execute function public.audit_row_change();

-- 조회: 관리자(전체)와 본인(자기 링크가 있는지). 만들기·끊기는 아래 함수로만
drop policy if exists dues_share_links_select on public.dues_share_links;
create policy dues_share_links_select on public.dues_share_links
  for select to authenticated
  using ((select public.is_admin()) or member_id = (select public.current_member_id()));

-- ---------------------------------------------------------------------
-- 링크 만들기: 관리자 또는 본인. 예전 링크는 끊고 새 열쇠를 한 번만 돌려준다
-- ---------------------------------------------------------------------
create or replace function public.create_dues_link(p_member_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_token text;
begin
  if not (public.is_admin() or (public.is_approved() and p_member_id = public.current_member_id())) then
    raise exception '관리자 또는 본인만 납부 현황 링크를 만들 수 있습니다.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.members
                  where id = p_member_id and status = 'approved' and deleted_at is null) then
    raise exception '승인된 회원에게만 링크를 만들 수 있습니다.' using errcode = 'P0001';
  end if;

  update public.dues_share_links set revoked_at = now()
   where member_id = p_member_id and revoked_at is null;

  -- 144비트 무작위 → 주소에 쓰기 좋은 24글자
  v_token := translate(encode(extensions.gen_random_bytes(18), 'base64'), '+/', '-_');
  insert into public.dues_share_links (member_id, token_hash, created_by)
  values (p_member_id, encode(extensions.digest(v_token, 'sha256'), 'hex'), public.current_member_id());
  return v_token;
end
$$;

-- ---------------------------------------------------------------------
-- 링크 끊기: 관리자 또는 본인
-- ---------------------------------------------------------------------
create or replace function public.revoke_dues_link(p_member_id uuid)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare v_count int;
begin
  if not (public.is_admin() or (public.is_approved() and p_member_id = public.current_member_id())) then
    raise exception '관리자 또는 본인만 링크를 끊을 수 있습니다.' using errcode = '42501';
  end if;
  update public.dues_share_links set revoked_at = now()
   where member_id = p_member_id and revoked_at is null;
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

-- ---------------------------------------------------------------------
-- 링크로 보기(로그인 없이): 올해 회비 전체 + 지난해 미납만.
-- 잘못된·끊긴·만료된 링크는 모두 같은 오류(어느 쪽인지 알려 주지 않음)
-- ---------------------------------------------------------------------
create or replace function public.get_dues_by_link(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link public.dues_share_links%rowtype;
  v_member public.members%rowtype;
  v_year int := extract(year from now() at time zone 'Asia/Seoul')::int;
  v_org text := '우리 모임';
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
   where id = v_link.member_id and status = 'approved' and deleted_at is null;
  if not found then
    raise exception '링크가 올바르지 않거나 만료되었습니다. 총무에게 새 링크를 요청하세요.' using errcode = 'P0002';
  end if;

  update public.dues_share_links
     set last_used_at = now(), use_count = use_count + 1
   where id = v_link.id;

  if to_regclass('public.org_settings') is not null then
    execute 'select org_name from public.org_settings limit 1' into v_org;
  end if;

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

-- 탈퇴하면 링크도 지운다
create or replace function public.dues_share_links_on_withdraw()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.status = 'withdrawn' and old.status is distinct from 'withdrawn' then
    delete from public.dues_share_links where member_id = new.id;
  end if;
  return new;
end
$$;
drop trigger if exists dues_share_links_on_withdraw on public.members;
create trigger dues_share_links_on_withdraw after update of status on public.members
  for each row execute function public.dues_share_links_on_withdraw();

revoke execute on function public.create_dues_link(uuid) from public, anon;
revoke execute on function public.revoke_dues_link(uuid) from public, anon;
revoke execute on function public.get_dues_by_link(text) from public;
revoke execute on function public.dues_share_links_on_withdraw() from public, anon, authenticated;
grant execute on function public.create_dues_link(uuid) to authenticated;
grant execute on function public.revoke_dues_link(uuid) to authenticated;
grant execute on function public.get_dues_by_link(text) to anon, authenticated;

select '납부 현황 링크 기능 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261223000100_big_text_default.sql
-- =====================================================================
-- 업데이트: 큰 글씨(어르신 모드) 기본값
-- ---------------------------------------------------------------------
-- 큰 글씨는 각자 휴대폰에서 고른다(서버에 저장하지 않음).
-- 이 설정은 "아직 고르지 않은 회원에게 처음부터 큰 글씨로 보여 줄지"만 정한다.
-- 20261221(모임 정보 설정)이 빠져 있어도 이 파일이 함께 설치한다. 여러 번 실행해도 안전하다.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 모임 정보 설정(20261221)이 아직 없으면 여기서 함께 설치한다.
-- (아래는 20261221 파일과 같은 내용이며, 이미 있으면 아무것도 바뀌지 않는다)
-- ---------------------------------------------------------------------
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
values (true, '동창회', 'alumni', '동문', '기수', true, '반')
on conflict (id) do nothing;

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
-- ---------------------------------------------------------------------


alter table public.org_settings
  add column if not exists big_text_default boolean not null default false;
comment on column public.org_settings.big_text_default is '아직 글씨 크기를 고르지 않은 회원에게 큰 글씨를 기본으로';

select '큰 글씨 기본값 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261224000100_dues_start_month.sql
-- =====================================================================
-- 업데이트: 가입한 달부터 회비 (회비 시작 달)
-- ---------------------------------------------------------------------
-- members.dues_start_month: 이 회원이 회비를 내기 시작하는 달(그 달 1일).
--   비어 있으면 "처음부터 회원"으로 보고 지금까지처럼 모두 부과한다.
-- - 회비 부과(generate_dues_assessments)는 시작 달 이전 달을 건너뛴다.
--   (연회비·한 번 내는 회비는 시작한 해부터)
-- - set_member_dues_start: 관리자가 시작 달을 바꾸면, 시작 달 이전의
--   "한 푼도 안 낸" 부과 건은 지운다(삭제 표시, 기록은 남음). 낸 돈이 있는 건은 그대로 둔다.
-- 먼저 20261220000100_monthly_dues_and_reports.sql 을 실행해야 한다. 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'dues_types' and column_name = 'billing_cycle') then
    raise exception '먼저 20261220000100_monthly_dues_and_reports.sql 을 실행하세요';
  end if;
end $$;

alter table public.members add column if not exists dues_start_month date;
comment on column public.members.dues_start_month is '회비 시작 달(그 달 1일). 비어 있으면 처음부터 회원';
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'members_dues_start_month_ck') then
    alter table public.members add constraint members_dues_start_month_ck
      check (dues_start_month is null or extract(day from dues_start_month) = 1);
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 회비 부과: 회비 시작 달 이전은 건너뛴다
-- ---------------------------------------------------------------------
create or replace function public.generate_dues_assessments(
  p_dues_type_id uuid,
  p_fiscal_year int,
  p_period_label text default '',
  p_member_ids uuid[] default null,
  p_months int[] default null
)
returns int
language plpgsql security definer set search_path = ''
as $$
declare
  pol public.dues_policies%rowtype;
  v_cycle text;
  v_periods text[];
  v_count int;
begin
  if not public.is_admin() then
    raise exception '관리자만 회비를 부과할 수 있습니다.' using errcode = '42501';
  end if;

  select billing_cycle into v_cycle from public.dues_types where id = p_dues_type_id and deleted_at is null;
  if v_cycle is null then
    raise exception '회비 종류를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  select * into pol from public.dues_policies
   where dues_type_id = p_dues_type_id and fiscal_year = p_fiscal_year
     and superseded_at is null and deleted_at is null;
  if not found then
    raise exception '%년 회비 금액이 아직 정해지지 않았습니다. 먼저 금액을 입력하세요.', p_fiscal_year
      using errcode = 'P0001';
  end if;
  if pol.amount <= 0 then
    raise exception '금액이 0원인 회비는 부과할 수 없습니다.' using errcode = 'P0001';
  end if;

  if v_cycle = 'monthly' then
    if p_months is not null and exists (select 1 from unnest(p_months) m where m not between 1 and 12) then
      raise exception '월은 1~12 사이여야 합니다.' using errcode = 'P0001';
    end if;
    select array_agg(lpad(m::text, 2, '0') order by m) into v_periods
      from unnest(coalesce(p_months, array[1,2,3,4,5,6,7,8,9,10,11,12])) as m;
  else
    v_periods := array[coalesce(p_period_label, '')];
  end if;

  insert into public.dues_assessments
    (member_id, dues_type_id, policy_id, fiscal_year, period_label, amount, due_date, created_by)
  select m.id, p_dues_type_id, pol.id, p_fiscal_year, per.label, pol.amount,
         case
           when v_cycle = 'monthly' and pol.due_day is not null then
             make_date(p_fiscal_year, per.label::int,
               least(pol.due_day, extract(day from (make_date(p_fiscal_year, per.label::int, 1) + interval '1 month - 1 day'))::int))
           when v_cycle = 'monthly' then null
           else pol.due_date
         end,
         public.current_member_id()
    from public.members m
   cross join unnest(v_periods) as per(label)
   where m.status = 'approved' and m.deleted_at is null
     and (p_member_ids is null or m.id = any (p_member_ids))
     -- 회비 시작 달(가입한 달) 이전은 부과하지 않는다. 비어 있으면 처음부터 회원
     and (m.dues_start_month is null or (
           case when v_cycle = 'monthly'
                then make_date(p_fiscal_year, per.label::int, 1) >= m.dues_start_month
                else p_fiscal_year >= extract(year from m.dues_start_month)::int
           end))
     and not exists (
       select 1 from public.dues_assessments a
        where a.member_id = m.id and a.dues_type_id = p_dues_type_id
          and a.fiscal_year = p_fiscal_year and a.period_label = per.label
          and a.deleted_at is null);
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

-- ---------------------------------------------------------------------
-- 회비 시작 달 바꾸기(관리자). 반환: 지운 부과 건 수
-- ---------------------------------------------------------------------
create or replace function public.set_member_dues_start(p_member_id uuid, p_month date)
returns int
language plpgsql security definer set search_path = ''
as $$
declare
  v_start date := date_trunc('month', p_month)::date;
  v_count int := 0;
begin
  if not public.is_admin() then
    raise exception '관리자만 회비 시작 달을 바꿀 수 있습니다.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.members where id = p_member_id and status = 'approved' and deleted_at is null) then
    raise exception '승인된 회원이 아닙니다.' using errcode = 'P0001';
  end if;
  if v_start is not null and v_start > (now() at time zone 'Asia/Seoul')::date + interval '5 years' then
    raise exception '회비 시작 달이 너무 먼 미래입니다.' using errcode = 'P0001';
  end if;

  update public.members set dues_start_month = v_start where id = p_member_id;

  if v_start is not null then
    update public.dues_assessments a
       set deleted_at = now(),
           note = concat_ws(' / ', nullif(a.note, ''), '회비 시작 달(' || to_char(v_start, 'YYYY-MM') || ') 이전이라 지움')
      from public.dues_types t
     where t.id = a.dues_type_id
       and a.member_id = p_member_id and a.deleted_at is null
       and a.paid_amount = 0 and a.waived_at is null
       and not exists (select 1 from public.payment_allocations pa where pa.assessment_id = a.id and pa.deleted_at is null)
       and case when t.billing_cycle = 'monthly' and a.period_label ~ '^(0[1-9]|1[0-2])$'
                then make_date(a.fiscal_year, a.period_label::int, 1) < v_start
                else a.fiscal_year < extract(year from v_start)::int
           end;
    get diagnostics v_count = row_count;
  end if;
  return v_count;
end
$$;

revoke execute on function public.generate_dues_assessments(uuid, int, text, uuid[], int[]) from public, anon;
grant execute on function public.generate_dues_assessments(uuid, int, text, uuid[], int[]) to authenticated;
revoke execute on function public.set_member_dues_start(uuid, date) from public, anon;
grant execute on function public.set_member_dues_start(uuid, date) to authenticated;

select '가입 달부터 회비 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261225000100_condolence_requests.sql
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


-- >>>>>>>>>>>>>>>>>>>> 20261226000100_kakao_login.sql
-- =====================================================================
-- 업데이트: 카카오 로그인
-- ---------------------------------------------------------------------
-- 카카오로 처음 로그인하면 Supabase 가 auth.users 에 계정을 만든다.
-- 이때는 개인정보 동의·이름·기수 등을 받을 수 없으므로 회원 행을 바로 만들지 않고,
-- 앱의 「가입 마무리」 화면에서 동의를 받은 뒤 complete_social_signup 으로 '승인 대기' 회원을 만든다.
-- 이메일 가입은 지금처럼 동의가 없으면 거부한다.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_provider text := coalesce(new.raw_app_meta_data ->> 'provider', 'email');
begin
  if coalesce(meta ->> 'privacy_consent', '') <> 'true' then
    -- 카카오 등 소셜 로그인: 동의는 앱의 「가입 마무리」 화면에서 받는다(회원 행은 그때 만든다)
    if v_provider not in ('email', 'phone') then
      return new;
    end if;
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

-- ---------------------------------------------------------------------
-- 소셜 로그인 후 가입 마무리: 동의 + 이름 등 → 승인 대기 회원
-- ---------------------------------------------------------------------
create or replace function public.complete_social_signup(
  p_name text,
  p_privacy_consent boolean,
  p_consent_version text default null,
  p_phone text default null,
  p_cohort text default null,
  p_class_name text default null
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_name text := btrim(coalesce(p_name, ''));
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
  if exists (select 1 from public.members where user_id = v_uid) then
    raise exception '이미 가입 신청을 했습니다.' using errcode = 'P0001';
  end if;

  select nullif(btrim(u.email), '') into v_email from auth.users u where u.id = v_uid;

  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (user_id, name, email, phone, cohort, class_name, status, privacy_consent_at, privacy_consent_version)
  values (
    v_uid, v_name, v_email,
    nullif(btrim(left(p_phone, 30)), ''),
    nullif(btrim(left(p_cohort, 30)), ''),
    nullif(btrim(left(p_class_name, 30)), ''),
    'pending', now(),
    coalesce(nullif(left(p_consent_version, 40), ''), 'v1')
  )
  returning id into v_id;
  perform set_config('app.member_rpc', 'off', true);
  return v_id;
end
$$;

revoke execute on function public.complete_social_signup(text, boolean, text, text, text, text) from public, anon;
grant execute on function public.complete_social_signup(text, boolean, text, text, text, text) to authenticated;

select '카카오 로그인 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261227000100_transaction_receipts.sql
-- =====================================================================
-- 업데이트: 거래(주로 지출) 영수증·증빙 첨부
-- ---------------------------------------------------------------------
-- - 거래 하나에 영수증 사진·스크린샷·PDF 를 여러 장 붙이고, 장마다 금액을 적는다.
--   앱이 영수증 합계와 거래 금액을 비교해 "일치 / 차이 N원"을 보여 준다.
-- - 파일은 비공개 'receipts' 저장소(txn/<거래 id>/...)에 두고 운영진(관리자·감사)만 본다.
--   일반회원은 "🧾 증빙 N장"과 영수증 합계만 본다(get_transactions_public).
-- - 증빙은 지우지 않고 '삭제 표시'만 한다(파일은 남음). 모든 변경은 감사 로그에 남는다.
-- 먼저 20261218000100_menu_visibility.sql 을 실행해야 한다. 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.can_view_menu(text)') is null then
    raise exception '먼저 20261218000100_menu_visibility.sql 을 실행하세요';
  end if;
end $$;

-- 영수증 저장소(처음 설치 때 이미 있음. 없으면 만든다)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('receipts', 'receipts', false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','application/pdf'])
on conflict (id) do nothing;

create table if not exists public.transaction_receipts (
  id             uuid primary key default gen_random_uuid(),
  transaction_id uuid not null references public.transactions (id),
  storage_path   text not null unique,
  file_name      text,
  mime_type      text,
  amount         bigint check (amount is null or amount >= 0),  -- 이 영수증 금액(모르면 비움)
  vendor         text,                                          -- 가게·받는 곳
  paid_on        date,
  note           text,
  uploaded_by    uuid references public.members (id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz,
  constraint transaction_receipts_path_ck check (storage_path like 'txn/' || transaction_id::text || '/%'),
  constraint transaction_receipts_vendor_ck check (vendor is null or length(vendor) <= 100),
  constraint transaction_receipts_note_ck check (note is null or length(note) <= 500)
);
create index if not exists transaction_receipts_txn_idx on public.transaction_receipts (transaction_id) where deleted_at is null;
comment on table public.transaction_receipts is '거래 영수증·증빙. 파일은 receipts 저장소, 운영진만 열람';

alter table public.transaction_receipts enable row level security;

drop trigger if exists set_updated_at on public.transaction_receipts;
create trigger set_updated_at before update on public.transaction_receipts
  for each row execute function public.set_updated_at();
drop trigger if exists zz_audit on public.transaction_receipts;
create trigger zz_audit after insert or update or delete on public.transaction_receipts
  for each row execute function public.audit_row_change();
drop trigger if exists set_actor_column on public.transaction_receipts;
create trigger set_actor_column before insert on public.transaction_receipts
  for each row execute function public.set_actor_column('uploaded_by');

-- 파일 경로·거래는 바꿀 수 없다(다른 거래로 옮기기 방지)
create or replace function public.transaction_receipts_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if new.storage_path is distinct from old.storage_path or new.transaction_id is distinct from old.transaction_id
     or new.uploaded_by is distinct from old.uploaded_by or new.created_at is distinct from old.created_at then
    raise exception '영수증 파일과 거래는 바꿀 수 없습니다. 지우고 다시 올리세요.' using errcode = 'P0001';
  end if;
  if old.deleted_at is not null and new.deleted_at is null then
    raise exception '지운 영수증은 되살릴 수 없습니다. 다시 올리세요.' using errcode = 'P0001';
  end if;
  return new;
end
$$;
drop trigger if exists transaction_receipts_guard on public.transaction_receipts;
create trigger transaction_receipts_guard before update on public.transaction_receipts
  for each row execute function public.transaction_receipts_guard();

drop policy if exists transaction_receipts_select on public.transaction_receipts;
create policy transaction_receipts_select on public.transaction_receipts
  for select to authenticated using ((select public.can_view_all()));
drop policy if exists transaction_receipts_insert on public.transaction_receipts;
create policy transaction_receipts_insert on public.transaction_receipts
  for insert to authenticated
  with check ((select public.is_admin())
              and exists (select 1 from public.transactions t where t.id = transaction_id and t.deleted_at is null));
drop policy if exists transaction_receipts_update on public.transaction_receipts;
create policy transaction_receipts_update on public.transaction_receipts
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
-- 행 삭제 정책 없음: '삭제 표시'(deleted_at)만

-- ---------------------------------------------------------------------
-- 회원용 거래 목록: 증빙 장수·영수증 합계 추가(반환 칸이 바뀌므로 지우고 다시 만든다)
-- ---------------------------------------------------------------------
drop function if exists public.get_transactions_public(date, date);
create function public.get_transactions_public(p_from date default null, p_to date default null)
returns table (
  id uuid, occurred_at timestamptz, direction public.txn_direction, amount bigint, counterparty_name text,
  balance_after bigint, category text, description text, event_id uuid, source public.txn_source,
  corrects_transaction_id uuid, is_mine boolean, receipt_count int, receipt_total bigint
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
         coalesce(t.member_id = me.mid, false),
         coalesce(r.cnt, 0)::int, r.total
    from public.transactions t
    cross join me
    left join lateral (
      select count(*) as cnt, sum(x.amount) as total
        from public.transaction_receipts x
       where x.transaction_id = t.id and x.deleted_at is null
    ) r on true
   where me.approved
     and (me.menu_ok or me.staff)
     and t.deleted_at is null
     and (p_from is null or public.kst_date(t.occurred_at) >= p_from)
     and (p_to is null or public.kst_date(t.occurred_at) <= p_to)
   order by t.occurred_at desc
$$;
revoke execute on function public.get_transactions_public(date, date) from public, anon;
grant execute on function public.get_transactions_public(date, date) to authenticated;

select '영수증 첨부 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261228000100_id_login.sql
-- =====================================================================
-- 아이디로 가입 (이메일 없이)
--
-- 일반 회원은 이메일 대신 '아이디 + 비밀번호'로 가입할 수 있다.
-- 앱이 아이디를 '<아이디>@members.invalid' 꼴의 로그인용 주소로 바꿔
-- Supabase 로그인에 넘긴다. (.invalid 는 실제로 존재할 수 없는 주소라
-- 메일이 어디로도 가지 않는다.)
--
-- 이 방식에는 Supabase 설정 Authentication → Sign In / Providers → Email 의
-- "Confirm email" 을 꺼야 한다. (확인 메일을 보낼 곳이 없기 때문)
--
-- 아이디 회원은 비밀번호를 잊어도 메일로 찾을 수 없으므로
-- 관리자가 '임시 비밀번호'를 만들어 알려주는 기능을 둔다.
--   · 일반 회원 → 관리자 누구나 / 운영진 계정 → 최고관리자만
--   · 이메일로 가입한 계정은 대상이 아니다(로그인 화면의 '비밀번호 찾기' 사용)
--   · 본인 계정은 대상이 아니다(내 정보 → 비밀번호 바꾸기 사용)
--   · 누가 언제 했는지 감사 로그에 남긴다(비밀번호 자체는 남기지 않음)
-- =====================================================================

do $$
begin
  if to_regprocedure('public.handle_new_user()') is null then
    raise exception '먼저 앞의 설치 파일(20261217~)을 실행하세요.';
  end if;
end $$;

create or replace function public.is_id_login_email(p_email text)
returns boolean
language sql immutable set search_path = ''
as $$ select coalesce(lower(p_email) like '%@members.invalid', false) $$;

create or replace function public.admin_reset_password(p_member_id uuid)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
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
   where m.id = p_member_id and m.deleted_at is null;

  if v_user_id is null or v_status = 'withdrawn' then
    raise exception '로그인 계정이 있는 회원이 아닙니다.' using errcode = 'P0001';
  end if;
  if v_user_id = auth.uid() then
    raise exception '본인 비밀번호는 내 정보 → 비밀번호 바꾸기에서 바꾸세요.' using errcode = 'P0001';
  end if;
  if not public.is_id_login_email(v_email) then
    raise exception '이메일로 가입한 회원입니다. 로그인 화면의 「비밀번호 찾기」로 직접 바꿀 수 있습니다.' using errcode = 'P0001';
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
    (actor_user_id, actor_member_id, actor_role, action, table_name, record_id, new_data)
  values
    (auth.uid(), public.current_member_id(), public.current_app_role(),
     'PASSWORD_RESET', 'members', p_member_id::text, jsonb_build_object('note', '관리자가 임시 비밀번호 발급'));

  return v_pw;
end
$$;

revoke all on function public.admin_reset_password(uuid) from public, anon;
grant execute on function public.admin_reset_password(uuid) to authenticated;

select '아이디 가입 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261229000100_birthday.sql
-- =====================================================================
-- 생일 (양력/음력)
--
-- 가입할 때 생일을 넣을 수 있다(선택). 내 정보에서 본인이 고칠 수도 있다.
-- 음력에는 2월 30일 같은 날이 있어 날짜형 대신 년·월·일을 따로 저장한다.
--   · 년은 선택(월·일만 넣어도 됨)
--   · 볼 수 있는 사람: 본인과 운영진(회원 표의 기존 열람 규칙과 같음)
--   · 탈퇴하면 지운다(감사 로그에서도 지움)
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.handle_new_user()') is null or to_regprocedure('public.members_guard()') is null then
    raise exception '먼저 앞의 설치 파일(20261217~)을 실행하세요.';
  end if;
end $$;

alter table public.members
  add column if not exists birth_year  smallint,
  add column if not exists birth_month smallint,
  add column if not exists birth_day   smallint,
  add column if not exists birth_lunar boolean not null default false;

alter table public.members drop constraint if exists members_birth_ck;
alter table public.members add constraint members_birth_ck check (
  (birth_month is null and birth_day is null and birth_year is null)
  or (
    birth_month between 1 and 12
    and birth_day between 1
      and case
            when birth_lunar then 30
            when birth_month = 2 then 29
            when birth_month in (4, 6, 9, 11) then 30
            else 31
          end
    and (birth_year is null or birth_year between 1900 and 2100)
  )
);
comment on column public.members.birth_lunar is '생일이 음력이면 true';

-- 가입 정보(meta)의 숫자를 안전하게 읽기: 숫자가 아니면 null
create or replace function public._meta_smallint(p text)
returns smallint
language sql immutable set search_path = ''
as $$ select case when btrim(coalesce(p, '')) ~ '^[0-9]{1,4}$' then btrim(p)::smallint end $$;

-- ---------------------------------------------------------------------
-- 가입 시 생일도 저장 (20261226 의 내용 + 생일)
-- 생일 값이 규칙에 맞지 않으면 가입은 그대로 받고 생일만 비워 둔다.
-- ---------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_provider text := coalesce(new.raw_app_meta_data ->> 'provider', 'email');
  v_lunar boolean := coalesce(meta ->> 'birth_lunar', '') = 'true';
  v_y smallint := public._meta_smallint(meta ->> 'birth_year');
  v_m smallint := public._meta_smallint(meta ->> 'birth_month');
  v_d smallint := public._meta_smallint(meta ->> 'birth_day');
begin
  if coalesce(meta ->> 'privacy_consent', '') <> 'true' then
    -- 카카오 등 소셜 로그인: 동의는 앱의 「가입 마무리」 화면에서 받는다(회원 행은 그때 만든다)
    if v_provider not in ('email', 'phone') then
      return new;
    end if;
    raise exception '개인정보 수집·이용 동의가 필요합니다.' using errcode = 'P0001';
  end if;

  if not (
    v_m between 1 and 12
    and v_d between 1 and case when v_lunar then 30 when v_m = 2 then 29 when v_m in (4, 6, 9, 11) then 30 else 31 end
    and (v_y is null or v_y between 1900 and 2100)
  ) or v_m is null or v_d is null then
    v_y := null; v_m := null; v_d := null; v_lunar := false;
  end if;

  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (user_id, name, email, phone, cohort, class_name, status, privacy_consent_at, privacy_consent_version,
     birth_year, birth_month, birth_day, birth_lunar)
  values (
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
  );
  perform set_config('app.member_rpc', 'off', true);
  return new;
end
$$;

-- ---------------------------------------------------------------------
-- 본인이 고칠 수 있는 항목에 생일 추가 (20261217 의 내용 + 생일)
-- ---------------------------------------------------------------------
create or replace function public.members_guard()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  -- 본인이 직접 수정할 수 있는 컬럼
  self_editable text[] := array['phone', 'address', 'company', 'job_title', 'bank_name', 'bank_account',
                                'birth_year', 'birth_month', 'birth_day', 'birth_lunar', 'updated_at'];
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
    raise exception '본인 정보는 연락처(전화번호·주소·직장·계좌)와 생일만 수정할 수 있습니다.' using errcode = '42501';
  end if;
  return new;
end
$$;

-- ---------------------------------------------------------------------
-- 탈퇴: 생일도 지운다
-- ---------------------------------------------------------------------
create or replace function public.members_wipe_birth()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if new.status = 'withdrawn' then
    new.birth_year := null;
    new.birth_month := null;
    new.birth_day := null;
    new.birth_lunar := false;
  end if;
  return new;
end
$$;

drop trigger if exists members_wipe_birth on public.members;
create trigger members_wipe_birth
  before update on public.members
  for each row execute function public.members_wipe_birth();

-- 감사 로그에서 지우는 개인정보 항목에 생일 추가 (20261217 의 내용 + 생일)
create or replace function public._redact_personal(p jsonb)
returns jsonb
language sql immutable set search_path = ''
as $$
  select case when p is null then null
    else (p - array['name','email','phone','address','company','job_title','bank_name','bank_account',
                    'counterparty_name','counterparty_account','alias','raw','rejected_reason',
                    'birth_year','birth_month','birth_day','birth_lunar'])
         || jsonb_build_object('redacted', true)
  end
$$;

select '생일 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261230000100_year_settlement.sql
-- =====================================================================
-- 올해 결산: 한 해의 수입·지출을 총회 보고용으로 자동 정리
--
-- 「올해 결산 정리하기」를 누르면 아래를 한 번에 돌려준다.
--   · 전년도 이월금 → 수입 → 지출 → 차기 이월금, 그리고 통장 잔액과 맞는지
--   · 수입·지출 분류별 합계, 행사별 수입·지출, 큰 지출 5건
--   · 회비 부과·납부·미납, 지출 증빙(영수증) 있는/없는 건수
--   · 장부 마감(잠금) 상태
-- 보는 권한은 「통계」 메뉴와 같다. 다른 회원 이름은 운영진이 아니면 가린다(홍*동).
-- 아무것도 바꾸지 않는 조회 전용 함수다. 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.get_finance_summary(integer)') is null then
    raise exception '먼저 20261220000100_monthly_dues_and_reports.sql 을 실행하세요';
  end if;
  if to_regclass('public.transaction_receipts') is null then
    raise exception '먼저 20261227000100_transaction_receipts.sql 을 실행하세요';
  end if;
end $$;

create or replace function public.get_year_settlement(p_year int)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_from date;
  v_to date;
  v_today date := public.kst_date(now());
  v_staff boolean := public.can_view_all();
  v_me uuid := public.current_member_id();
  v_opening bigint;
  v jsonb;
begin
  if not (public.is_approved() and (public.can_view_menu('reports') or v_staff)) then
    raise exception '결산을 볼 권한이 없습니다.' using errcode = '42501';
  end if;
  if p_year is null or p_year < 2000 or p_year > 2100 then
    raise exception '연도가 올바르지 않습니다.' using errcode = '22023';
  end if;
  v_from := make_date(p_year, 1, 1);
  v_to := make_date(p_year, 12, 31);

  -- 전년도 이월금: 그 해 첫날 전 마지막 잔액. 없으면 그 해 첫 거래의 잔액에서 거꾸로 계산
  select t.balance_after into v_opening
    from public.transactions t
   where t.deleted_at is null and t.balance_after is not null and public.kst_date(t.occurred_at) < v_from
   order by t.occurred_at desc, t.created_at desc, t.id desc limit 1;
  if v_opening is null then
    select t.balance_after - case when t.direction = 'income' then t.amount else -t.amount end into v_opening
      from public.transactions t
     where t.deleted_at is null and t.balance_after is not null
       and public.kst_date(t.occurred_at) between v_from and v_to
     order by t.occurred_at, t.created_at, t.id limit 1;
  end if;

  with t as (
    select x.*, coalesce(nullif(btrim(x.category), ''), '미분류') as cat
      from public.transactions x
     where x.deleted_at is null and public.kst_date(x.occurred_at) between v_from and v_to
  ),
  a as (
    select da.* from public.dues_assessments da
     where da.deleted_at is null and da.fiscal_year = p_year
  )
  select jsonb_build_object(
    'year', p_year,
    'from', v_from,
    'to', v_to,
    'as_of', least(v_to, v_today),
    'in_progress', v_today between v_from and v_to - 1,
    'opening_balance', v_opening,
    'bank_balance', (select x.balance_after from public.transactions x
                      where x.deleted_at is null and x.balance_after is not null and public.kst_date(x.occurred_at) <= v_to
                      order by x.occurred_at desc, x.created_at desc, x.id desc limit 1),
    'income', coalesce((select sum(amount) from t where direction = 'income'), 0),
    'expense', coalesce((select sum(amount) from t where direction = 'expense'), 0),
    'income_count', (select count(*) from t where direction = 'income'),
    'expense_count', (select count(*) from t where direction = 'expense'),
    'categories', (select coalesce(jsonb_agg(c order by c ->> 'direction' desc, (c ->> 'amount')::bigint desc), '[]') from (
                     select jsonb_build_object('direction', direction, 'category', cat, 'amount', sum(amount), 'count', count(*)) as c
                       from t group by direction, cat) q),
    'events', (select coalesce(jsonb_agg(e order by e ->> 'starts_at'), '[]') from (
                 select jsonb_build_object(
                          'title', ev.title, 'starts_at', ev.starts_at,
                          'income', coalesce(sum(t.amount) filter (where t.direction = 'income'), 0),
                          'expense', coalesce(sum(t.amount) filter (where t.direction = 'expense'), 0)) as e
                   from t join public.events ev on ev.id = t.event_id
                  group by ev.id, ev.title, ev.starts_at) q),
    'top_expenses', (select coalesce(jsonb_agg(e order by (e ->> 'amount')::bigint desc, e ->> 'occurred_at'), '[]') from (
                       select jsonb_build_object(
                                'occurred_at', t.occurred_at, 'amount', t.amount, 'category', t.cat, 'description', t.description,
                                'counterparty', case when v_staff or t.member_id is null or t.member_id = v_me then t.counterparty_name
                                                     else public.mask_name(t.counterparty_name) end,
                                'has_receipt', exists (select 1 from public.transaction_receipts r
                                                        where r.transaction_id = t.id and r.deleted_at is null)) as e
                         from t where t.direction = 'expense'
                        order by t.amount desc, t.occurred_at limit 5) q),
    'receipts', (select jsonb_build_object(
                          'expense_count', count(*),
                          'with_receipt', count(*) filter (where exists (select 1 from public.transaction_receipts r
                                                                          where r.transaction_id = t.id and r.deleted_at is null)))
                   from t where t.direction = 'expense'),
    'dues', (select jsonb_build_object(
                      'assessed_total', coalesce(sum(amount) filter (where status <> 'waived'), 0),
                      'paid_total', coalesce(sum(least(paid_amount, amount)) filter (where status <> 'waived'), 0),
                      'unpaid_total', coalesce(sum(greatest(amount - paid_amount, 0)) filter (where status <> 'waived'), 0),
                      'members', count(distinct member_id),
                      'unpaid_members', count(distinct member_id) filter (where status <> 'waived' and paid_amount < amount))
               from a),
    'lock', (select jsonb_build_object('name', f.name, 'status', f.status, 'start_date', f.start_date, 'end_date', f.end_date)
               from public.fiscal_periods f
              where f.start_date <= v_to and f.end_date >= v_from
              order by f.start_date limit 1),
    'generated_at', now()
  ) into v;
  return v;
end
$$;

revoke execute on function public.get_year_settlement(int) from public, anon;
grant execute on function public.get_year_settlement(int) to authenticated;

select '올해 결산 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20261231000100_unpaid_board.sql
-- =====================================================================
-- 메인 화면 '회비 미납 현황' (전체 회원)
--
-- 관리자가 [관리자 설정 → 모임 정보]에서 켜고 끈다. 처음에는 꺼져 있다.
--   off    : 보여주지 않음 (기본)
--   masked : 이름을 가려서 (홍*동). 본인 이름은 그대로
--   full   : 이름 그대로
-- 운영진(관리자·감사)은 켜져 있으면 언제나 이름 그대로 본다.
-- 일반회원은 켜져 있고 「회비」 메뉴를 볼 수 있을 때만 본다.
-- 미납 = 지금까지 낼 때가 된 회비 중 덜 낸 금액
--   (월회비는 이번 달까지, 미리 부과해 둔 다음 달 이후는 빼고 / 면제는 빼고)
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.org_settings') is null then
    raise exception '먼저 20261221000100_org_settings.sql 을 실행하세요';
  end if;
  if to_regprocedure('public.can_view_menu(text)') is null then
    raise exception '먼저 20261218000100_menu_visibility.sql 을 실행하세요';
  end if;
end $$;

alter table public.org_settings
  add column if not exists unpaid_board text not null default 'off';
alter table public.org_settings drop constraint if exists org_settings_unpaid_board_ck;
alter table public.org_settings add constraint org_settings_unpaid_board_ck check (unpaid_board in ('off', 'masked', 'full'));
comment on column public.org_settings.unpaid_board is '메인 화면 전체 미납 현황: off(끔) / masked(이름 가림) / full(이름 그대로)';

create or replace function public.get_unpaid_board()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_mode text;
  v_staff boolean := public.can_view_all();
  v_me uuid := public.current_member_id();
  v_today date := public.kst_date(now());
  v_ym int;
  v jsonb;
begin
  if not public.is_approved() then
    raise exception '승인된 회원만 볼 수 있습니다.' using errcode = '42501';
  end if;
  select o.unpaid_board into v_mode from public.org_settings o limit 1;
  v_mode := coalesce(v_mode, 'off');
  if v_mode = 'off' or not (v_staff or public.can_view_menu('dues')) then
    return jsonb_build_object('mode', 'off');
  end if;
  v_ym := extract(year from v_today)::int * 100 + extract(month from v_today)::int;

  with due as (
    select a.member_id, sum(a.amount - a.paid_amount) as amount, count(*) as cnt
      from public.dues_assessments a
     where a.deleted_at is null
       and a.waived_at is null
       and a.paid_amount < a.amount
       and a.fiscal_year <= extract(year from v_today)::int
       and (a.period_label !~ '^[0-9]{2}$' or a.fiscal_year * 100 + a.period_label::int <= v_ym)
     group by a.member_id
  ),
  rows as (
    select m.id, m.name, m.cohort, d.amount, d.cnt
      from due d
      join public.members m on m.id = d.member_id
     where m.status = 'approved' and m.deleted_at is null
  )
  select jsonb_build_object(
    'mode', v_mode,
    'names_shown', v_staff or v_mode = 'full',
    'total', coalesce((select sum(amount) from rows), 0),
    'count', (select count(*) from rows),
    'items', coalesce((select jsonb_agg(jsonb_build_object(
                'name', case when v_staff or v_mode = 'full' or r.id = v_me then r.name else public.mask_name(r.name) end,
                'cohort', case when v_staff or v_mode = 'full' or r.id = v_me then r.cohort end,
                'amount', r.amount,
                'count', r.cnt,
                'is_me', r.id = v_me) order by r.amount desc, r.name)
              from rows r), '[]')
  ) into v;
  return v;
end
$$;

revoke execute on function public.get_unpaid_board() from public, anon;
grant execute on function public.get_unpaid_board() to authenticated;

select '미납 현황 설치 완료' as result;


commit;

select '설치 완료: 테이블 ' || count(*) || '개' as result from pg_tables where schemaname = 'public';
