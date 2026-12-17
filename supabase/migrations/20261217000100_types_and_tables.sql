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
