-- =====================================================================
-- 동창회 통합 운영 플랫폼 · 데이터베이스 전체 설치 스크립트
-- 자동 생성 파일입니다(npm run db:bundle). 직접 고치지 말고 supabase/migrations/ 를 고치세요.
-- 사용법: Supabase 대시보드 > SQL Editor > New query 에 전체를 붙여넣고 Run.
-- 전체가 하나의 트랜잭션으로 실행되므로, 중간에 오류가 나면 아무것도 적용되지 않습니다.
-- 포함 파일: 20261217000100_types_and_tables.sql, 20261217000200_helpers_and_triggers.sql, 20261217000300_rls_policies.sql, 20261217000400_auth_and_rpc.sql, 20261217000500_storage.sql, 20261217000600_seed.sql, 20261218000100_menu_visibility.sql, 20261219000100_dues_and_bank_import.sql, 20261220000100_monthly_dues_and_reports.sql, 20261221000100_org_settings.sql, 20261222000100_dues_share_links.sql, 20261223000100_big_text_default.sql, 20261224000100_dues_start_month.sql, 20261225000100_condolence_requests.sql, 20261226000100_kakao_login.sql, 20261227000100_transaction_receipts.sql, 20261228000100_id_login.sql, 20261229000100_birthday.sql, 20261230000100_year_settlement.sql, 20261231000100_unpaid_board.sql, 20270101000100_receipts_public.sql, 20270102000100_birthday_month.sql, 20270103000100_role_handover.sql, 20270104000100_bylaws.sql, 20270105000100_member_invites.sql, 20270106000100_event_fee_settlement.sql, 20270107000100_meetings.sql, 20270108000100_dues_account.sql, 20270109000100_backup.sql, 20270110000100_auto_monthly_dues.sql, 20270111000100_multi_tenant.sql, 20270112000100_delete_org.sql, 20270113000100_remove_fiscal_approval.sql, 20270114000100_plans_and_coupons.sql, 20270115000100_beta_free.sql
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
-- (이미 있으면 건너뜀. 여러 모임 설치 뒤 다시 실행해도 안전하도록 on conflict 대신 not exists)
insert into public.dues_types (code, name, description, is_recurring, sort_order)
select v.code, v.name, v.description, v.is_recurring, v.sort_order
  from (values
    ('annual',     '연회비',   '매년 정기적으로 내는 회비', true,  1),
    ('special',    '특별회비', '총회·행사 등 특별한 목적으로 걷는 회비', false, 2),
    ('condolence', '경조회비', '경조사 지원을 위한 적립 회비', true,  3)
  ) as v(code, name, description, is_recurring, sort_order)
 where not exists (select 1 from public.dues_types d where d.code = v.code);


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
    select 'monthly', '월회비', '매달 내는 회비', true, 0, 'monthly'
     where not exists (select 1 from public.dues_types where code = 'monthly');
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
select true, '동창회', 'alumni', '동문', '기수', true, '반'
 where not exists (select 1 from public.org_settings);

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
select true, '동창회', 'alumni', '동문', '기수', true, '반'
 where not exists (select 1 from public.org_settings);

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


-- >>>>>>>>>>>>>>>>>>>> 20270101000100_receipts_public.sql
-- =====================================================================
-- 영수증·증빙 회원 공개
--
-- 관리자 설정 → 모임 정보의 「영수증 사진을 회원 모두에게 보여 주기」(기본: 켬)
--   켬  : 「수입·지출」 메뉴를 볼 수 있는 승인 회원은 지출에 붙은 영수증 사진도 본다
--   끔  : 지금처럼 운영진(관리자·감사)만 본다
-- 올리기·금액 수정·지우기는 계속 관리자만 한다. 지운 영수증은 운영진만 본다.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.transaction_receipts') is null then
    raise exception '먼저 20261227000100_transaction_receipts.sql 을 실행하세요';
  end if;
  if to_regclass('public.org_settings') is null then
    raise exception '먼저 20261221000100_org_settings.sql 을 실행하세요';
  end if;
end $$;

alter table public.org_settings
  add column if not exists receipts_public boolean not null default true;
comment on column public.org_settings.receipts_public is '영수증 사진을 수입·지출 메뉴를 보는 회원 모두에게 공개';

-- 지금 이 사람이 (운영진이 아니어도) 영수증을 볼 수 있나
create or replace function public.can_view_receipts()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select public.can_view_all()
      or (public.is_approved()
          and public.can_view_menu('finance')
          and coalesce((select o.receipts_public from public.org_settings o limit 1), false))
$$;

-- 거래가 지워지지 않았는지(회원은 거래 표를 직접 못 읽으므로 함수로 확인)
create or replace function public.transaction_alive(p_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.transactions t where t.id = p_id and t.deleted_at is null) $$;

drop policy if exists transaction_receipts_select on public.transaction_receipts;
create policy transaction_receipts_select on public.transaction_receipts
  for select to authenticated
  using (
    (select public.can_view_all())
    or ((select public.can_view_receipts())
        and deleted_at is null
        and public.transaction_alive(transaction_id))
  );

-- 저장소: 지우지 않은 영수증 파일만 회원에게 열어 준다
create or replace function public.receipt_file_visible(p_name text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select public.can_view_receipts()
     and exists (select 1 from public.transaction_receipts r
                   join public.transactions t on t.id = r.transaction_id
                  where r.storage_path = p_name and r.deleted_at is null and t.deleted_at is null)
$$;

drop policy if exists "receipts: members read when public" on storage.objects;
create policy "receipts: members read when public" on storage.objects
  for select to authenticated
  using (bucket_id = 'receipts' and name like 'txn/%' and (select public.receipt_file_visible(name)));

select '영수증 공개 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270102000100_birthday_month.sql
-- =====================================================================
-- 이번 달 생일
--
-- 홈 화면에 이번 달 생일인 회원을 날짜순으로 보여 준다. 오늘이 생일이면 강조하고,
-- 본인 생일이면 축하 인사를 띄운다.
--   · 음력 생일은 그해 양력 날짜로 바꿔서 보여 준다(한국천문연구원 기준 음력표, 1999~2050년)
--     음력 30일이 없는 달(작은달)은 29일로, 양력 2월 29일은 평년에 28일로 본다.
--   · 회원에게는 이름과 월·일만 보인다(태어난 해는 보이지 않음)
--   · 회원은 내 정보에서 「내 생일 알리기」를 끌 수 있다(기본: 켬)
--   · 관리자는 모임 정보에서 홈 화면 표시를 끌 수 있다(기본: 켬). 운영진은 언제나 본다.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.org_settings') is null then
    raise exception '먼저 20261221000100_org_settings.sql 을 실행하세요';
  end if;
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'members' and column_name = 'birth_lunar') then
    raise exception '먼저 20261229000100_birthday.sql 을 실행하세요';
  end if;
end $$;

-- 음력 → 양력 표: 음력 해·달의 첫날(양력)과 그 달 날 수(윤달은 넣지 않음)
create table if not exists public.lunar_months (
  lunar_year  smallint not null,
  lunar_month smallint not null check (lunar_month between 1 and 12),
  solar_start date not null,
  days        smallint not null check (days in (29, 30)),
  primary key (lunar_year, lunar_month)
);
comment on table public.lunar_months is '음력 달의 첫날(양력)과 날 수. 한국천문연구원 기준. 생일 계산용';
alter table public.lunar_months enable row level security;  -- 함수 안에서만 쓴다(정책 없음)

insert into public.lunar_months (lunar_year, lunar_month, solar_start, days) values
  (1999,1,'1999-02-16',30), (1999,2,'1999-03-18',29), (1999,3,'1999-04-16',29), (1999,4,'1999-05-15',30), (1999,5,'1999-06-14',29), (1999,6,'1999-07-13',29), (1999,7,'1999-08-11',30), (1999,8,'1999-09-10',29), (1999,9,'1999-10-09',30), (1999,10,'1999-11-08',30), (1999,11,'1999-12-08',30), (1999,12,'2000-01-07',29),
  (2000,1,'2000-02-05',30), (2000,2,'2000-03-06',30), (2000,3,'2000-04-05',29), (2000,4,'2000-05-04',29), (2000,5,'2000-06-02',30), (2000,6,'2000-07-02',29), (2000,7,'2000-07-31',29), (2000,8,'2000-08-29',30), (2000,9,'2000-09-28',29), (2000,10,'2000-10-27',30), (2000,11,'2000-11-26',30), (2000,12,'2000-12-26',29),
  (2001,1,'2001-01-24',30), (2001,2,'2001-02-23',30), (2001,3,'2001-03-25',30), (2001,4,'2001-04-24',29), (2001,5,'2001-06-21',30), (2001,6,'2001-07-21',29), (2001,7,'2001-08-19',29), (2001,8,'2001-09-17',30), (2001,9,'2001-10-17',29), (2001,10,'2001-11-15',30), (2001,11,'2001-12-15',29), (2001,12,'2002-01-13',30),
  (2002,1,'2002-02-12',30), (2002,2,'2002-03-14',30), (2002,3,'2002-04-13',29), (2002,4,'2002-05-12',30), (2002,5,'2002-06-11',29), (2002,6,'2002-07-10',30), (2002,7,'2002-08-09',29), (2002,8,'2002-09-07',29), (2002,9,'2002-10-06',30), (2002,10,'2002-11-05',29), (2002,11,'2002-12-04',30), (2002,12,'2003-01-03',29),
  (2003,1,'2003-02-01',30), (2003,2,'2003-03-03',30), (2003,3,'2003-04-02',29), (2003,4,'2003-05-01',30), (2003,5,'2003-05-31',30), (2003,6,'2003-06-30',29), (2003,7,'2003-07-29',30), (2003,8,'2003-08-28',29), (2003,9,'2003-09-26',29), (2003,10,'2003-10-25',30), (2003,11,'2003-11-24',29), (2003,12,'2003-12-23',30),
  (2004,1,'2004-01-22',29), (2004,2,'2004-02-20',30), (2004,3,'2004-04-19',30), (2004,4,'2004-05-19',30), (2004,5,'2004-06-18',29), (2004,6,'2004-07-17',30), (2004,7,'2004-08-16',29), (2004,8,'2004-09-14',30), (2004,9,'2004-10-14',29), (2004,10,'2004-11-12',30), (2004,11,'2004-12-12',29), (2004,12,'2005-01-10',30),
  (2005,1,'2005-02-09',29), (2005,2,'2005-03-10',30), (2005,3,'2005-04-09',29), (2005,4,'2005-05-08',30), (2005,5,'2005-06-07',29), (2005,6,'2005-07-06',30), (2005,7,'2005-08-05',30), (2005,8,'2005-09-04',29), (2005,9,'2005-10-03',30), (2005,10,'2005-11-02',30), (2005,11,'2005-12-02',29), (2005,12,'2005-12-31',29),
  (2006,1,'2006-01-29',30), (2006,2,'2006-02-28',29), (2006,3,'2006-03-29',30), (2006,4,'2006-04-28',29), (2006,5,'2006-05-27',30), (2006,6,'2006-06-26',29), (2006,7,'2006-07-25',30), (2006,8,'2006-09-22',30), (2006,9,'2006-10-22',30), (2006,10,'2006-11-21',29), (2006,11,'2006-12-20',30), (2006,12,'2007-01-19',30),
  (2007,1,'2007-02-18',29), (2007,2,'2007-03-19',29), (2007,3,'2007-04-17',30), (2007,4,'2007-05-17',29), (2007,5,'2007-06-15',29), (2007,6,'2007-07-14',30), (2007,7,'2007-08-13',29), (2007,8,'2007-09-11',30), (2007,9,'2007-10-11',30), (2007,10,'2007-11-10',30), (2007,11,'2007-12-10',29), (2007,12,'2008-01-08',30),
  (2008,1,'2008-02-07',30), (2008,2,'2008-03-08',29), (2008,3,'2008-04-06',29), (2008,4,'2008-05-05',30), (2008,5,'2008-06-04',29), (2008,6,'2008-07-03',29), (2008,7,'2008-08-01',30), (2008,8,'2008-08-31',29), (2008,9,'2008-09-29',30), (2008,10,'2008-10-29',30), (2008,11,'2008-11-28',29), (2008,12,'2008-12-27',30),
  (2009,1,'2009-01-26',30), (2009,2,'2009-02-25',30), (2009,3,'2009-03-27',29), (2009,4,'2009-04-25',29), (2009,5,'2009-05-24',30), (2009,6,'2009-07-22',29), (2009,7,'2009-08-20',30), (2009,8,'2009-09-19',29), (2009,9,'2009-10-18',30), (2009,10,'2009-11-17',29), (2009,11,'2009-12-16',30), (2009,12,'2010-01-15',30),
  (2010,1,'2010-02-14',30), (2010,2,'2010-03-16',29), (2010,3,'2010-04-14',30), (2010,4,'2010-05-14',29), (2010,5,'2010-06-12',30), (2010,6,'2010-07-12',29), (2010,7,'2010-08-10',29), (2010,8,'2010-09-08',30), (2010,9,'2010-10-08',29), (2010,10,'2010-11-06',30), (2010,11,'2010-12-06',29), (2010,12,'2011-01-04',30),
  (2011,1,'2011-02-03',30), (2011,2,'2011-03-05',29), (2011,3,'2011-04-03',30), (2011,4,'2011-05-03',30), (2011,5,'2011-06-02',29), (2011,6,'2011-07-01',30), (2011,7,'2011-07-31',29), (2011,8,'2011-08-29',29), (2011,9,'2011-09-27',30), (2011,10,'2011-10-27',29), (2011,11,'2011-11-25',30), (2011,12,'2011-12-25',29),
  (2012,1,'2012-01-23',30), (2012,2,'2012-02-22',29), (2012,3,'2012-03-22',30), (2012,4,'2012-05-21',30), (2012,5,'2012-06-20',29), (2012,6,'2012-07-19',30), (2012,7,'2012-08-18',29), (2012,8,'2012-09-16',29), (2012,9,'2012-10-15',30), (2012,10,'2012-11-14',29), (2012,11,'2012-12-13',30), (2012,12,'2013-01-12',29),
  (2013,1,'2013-02-10',30), (2013,2,'2013-03-12',29), (2013,3,'2013-04-10',30), (2013,4,'2013-05-10',30), (2013,5,'2013-06-09',29), (2013,6,'2013-07-08',30), (2013,7,'2013-08-07',29), (2013,8,'2013-09-05',30), (2013,9,'2013-10-05',29), (2013,10,'2013-11-03',30), (2013,11,'2013-12-03',29), (2013,12,'2014-01-01',30),
  (2014,1,'2014-01-31',29), (2014,2,'2014-03-01',30), (2014,3,'2014-03-31',29), (2014,4,'2014-04-29',30), (2014,5,'2014-05-29',29), (2014,6,'2014-06-27',30), (2014,7,'2014-07-27',29), (2014,8,'2014-08-25',30), (2014,9,'2014-09-24',30), (2014,10,'2014-11-22',30), (2014,11,'2014-12-22',29), (2014,12,'2015-01-20',30),
  (2015,1,'2015-02-19',29), (2015,2,'2015-03-20',30), (2015,3,'2015-04-19',29), (2015,4,'2015-05-18',29), (2015,5,'2015-06-16',30), (2015,6,'2015-07-16',29), (2015,7,'2015-08-14',30), (2015,8,'2015-09-13',30), (2015,9,'2015-10-13',30), (2015,10,'2015-11-12',29), (2015,11,'2015-12-11',30), (2015,12,'2016-01-10',29),
  (2016,1,'2016-02-08',30), (2016,2,'2016-03-09',29), (2016,3,'2016-04-07',30), (2016,4,'2016-05-07',29), (2016,5,'2016-06-05',29), (2016,6,'2016-07-04',30), (2016,7,'2016-08-03',29), (2016,8,'2016-09-01',30), (2016,9,'2016-10-01',30), (2016,10,'2016-10-31',29), (2016,11,'2016-11-29',30), (2016,12,'2016-12-29',30),
  (2017,1,'2017-01-28',29), (2017,2,'2017-02-26',30), (2017,3,'2017-03-28',29), (2017,4,'2017-04-26',30), (2017,5,'2017-05-26',29), (2017,6,'2017-07-23',30), (2017,7,'2017-08-22',29), (2017,8,'2017-09-20',30), (2017,9,'2017-10-20',29), (2017,10,'2017-11-18',30), (2017,11,'2017-12-18',30), (2017,12,'2018-01-17',30),
  (2018,1,'2018-02-16',29), (2018,2,'2018-03-17',30), (2018,3,'2018-04-16',29), (2018,4,'2018-05-15',30), (2018,5,'2018-06-14',29), (2018,6,'2018-07-13',29), (2018,7,'2018-08-11',30), (2018,8,'2018-09-10',29), (2018,9,'2018-10-09',30), (2018,10,'2018-11-08',29), (2018,11,'2018-12-07',30), (2018,12,'2019-01-06',30),
  (2019,1,'2019-02-05',30), (2019,2,'2019-03-07',29), (2019,3,'2019-04-05',30), (2019,4,'2019-05-05',29), (2019,5,'2019-06-03',30), (2019,6,'2019-07-03',29), (2019,7,'2019-08-01',29), (2019,8,'2019-08-30',30), (2019,9,'2019-09-29',29), (2019,10,'2019-10-28',30), (2019,11,'2019-11-27',29), (2019,12,'2019-12-26',30),
  (2020,1,'2020-01-25',30), (2020,2,'2020-02-24',29), (2020,3,'2020-03-24',30), (2020,4,'2020-04-23',30), (2020,5,'2020-06-21',30), (2020,6,'2020-07-21',29), (2020,7,'2020-08-19',29), (2020,8,'2020-09-17',30), (2020,9,'2020-10-17',29), (2020,10,'2020-11-15',30), (2020,11,'2020-12-15',29), (2020,12,'2021-01-13',30),
  (2021,1,'2021-02-12',29), (2021,2,'2021-03-13',30), (2021,3,'2021-04-12',30), (2021,4,'2021-05-12',29), (2021,5,'2021-06-10',30), (2021,6,'2021-07-10',29), (2021,7,'2021-08-08',30), (2021,8,'2021-09-07',29), (2021,9,'2021-10-06',30), (2021,10,'2021-11-05',29), (2021,11,'2021-12-04',30), (2021,12,'2022-01-03',29),
  (2022,1,'2022-02-01',30), (2022,2,'2022-03-03',29), (2022,3,'2022-04-01',30), (2022,4,'2022-05-01',29), (2022,5,'2022-05-30',30), (2022,6,'2022-06-29',30), (2022,7,'2022-07-29',29), (2022,8,'2022-08-27',30), (2022,9,'2022-09-26',29), (2022,10,'2022-10-25',30), (2022,11,'2022-11-24',29), (2022,12,'2022-12-23',30),
  (2023,1,'2023-01-22',29), (2023,2,'2023-02-20',30), (2023,3,'2023-04-20',30), (2023,4,'2023-05-20',29), (2023,5,'2023-06-18',30), (2023,6,'2023-07-18',29), (2023,7,'2023-08-16',30), (2023,8,'2023-09-15',30), (2023,9,'2023-10-15',29), (2023,10,'2023-11-13',30), (2023,11,'2023-12-13',29), (2023,12,'2024-01-11',30),
  (2024,1,'2024-02-10',29), (2024,2,'2024-03-10',30), (2024,3,'2024-04-09',29), (2024,4,'2024-05-08',29), (2024,5,'2024-06-06',30), (2024,6,'2024-07-06',29), (2024,7,'2024-08-04',30), (2024,8,'2024-09-03',30), (2024,9,'2024-10-03',29), (2024,10,'2024-11-01',30), (2024,11,'2024-12-01',30), (2024,12,'2024-12-31',29),
  (2025,1,'2025-01-29',30), (2025,2,'2025-02-28',29), (2025,3,'2025-03-29',30), (2025,4,'2025-04-28',29), (2025,5,'2025-05-27',29), (2025,6,'2025-06-25',30), (2025,7,'2025-08-23',30), (2025,8,'2025-09-22',29), (2025,9,'2025-10-21',30), (2025,10,'2025-11-20',30), (2025,11,'2025-12-20',30), (2025,12,'2026-01-19',29),
  (2026,1,'2026-02-17',30), (2026,2,'2026-03-19',29), (2026,3,'2026-04-17',30), (2026,4,'2026-05-17',29), (2026,5,'2026-06-15',29), (2026,6,'2026-07-14',30), (2026,7,'2026-08-13',29), (2026,8,'2026-09-11',30), (2026,9,'2026-10-11',29), (2026,10,'2026-11-09',30), (2026,11,'2026-12-09',30), (2026,12,'2027-01-08',30),
  (2027,1,'2027-02-07',29), (2027,2,'2027-03-08',30), (2027,3,'2027-04-07',29), (2027,4,'2027-05-06',30), (2027,5,'2027-06-05',29), (2027,6,'2027-07-04',29), (2027,7,'2027-08-02',30), (2027,8,'2027-09-01',29), (2027,9,'2027-09-30',29), (2027,10,'2027-10-29',30), (2027,11,'2027-11-28',30), (2027,12,'2027-12-28',30),
  (2028,1,'2028-01-27',29), (2028,2,'2028-02-25',30), (2028,3,'2028-03-26',30), (2028,4,'2028-04-25',29), (2028,5,'2028-05-24',30), (2028,6,'2028-07-22',29), (2028,7,'2028-08-20',30), (2028,8,'2028-09-19',29), (2028,9,'2028-10-18',29), (2028,10,'2028-11-16',30), (2028,11,'2028-12-16',30), (2028,12,'2029-01-15',29),
  (2029,1,'2029-02-13',30), (2029,2,'2029-03-15',30), (2029,3,'2029-04-14',29), (2029,4,'2029-05-13',30), (2029,5,'2029-06-12',30), (2029,6,'2029-07-12',29), (2029,7,'2029-08-10',29), (2029,8,'2029-09-08',30), (2029,9,'2029-10-08',29), (2029,10,'2029-11-06',29), (2029,11,'2029-12-05',30), (2029,12,'2030-01-04',30),
  (2030,1,'2030-02-03',29), (2030,2,'2030-03-04',30), (2030,3,'2030-04-03',29), (2030,4,'2030-05-02',30), (2030,5,'2030-06-01',30), (2030,6,'2030-07-01',29), (2030,7,'2030-07-30',30), (2030,8,'2030-08-29',29), (2030,9,'2030-09-27',30), (2030,10,'2030-10-27',29), (2030,11,'2030-11-25',30), (2030,12,'2030-12-25',29),
  (2031,1,'2031-01-23',30), (2031,2,'2031-02-22',29), (2031,3,'2031-03-23',30), (2031,4,'2031-05-21',30), (2031,5,'2031-06-20',29), (2031,6,'2031-07-19',30), (2031,7,'2031-08-18',30), (2031,8,'2031-09-17',29), (2031,9,'2031-10-16',30), (2031,10,'2031-11-15',29), (2031,11,'2031-12-14',30), (2031,12,'2032-01-13',29),
  (2032,1,'2032-02-11',30), (2032,2,'2032-03-12',29), (2032,3,'2032-04-10',29), (2032,4,'2032-05-09',30), (2032,5,'2032-06-08',29), (2032,6,'2032-07-07',30), (2032,7,'2032-08-06',30), (2032,8,'2032-09-05',29), (2032,9,'2032-10-04',30), (2032,10,'2032-11-03',30), (2032,11,'2032-12-03',29), (2032,12,'2033-01-01',30),
  (2033,1,'2033-01-31',29), (2033,2,'2033-03-01',30), (2033,3,'2033-03-31',29), (2033,4,'2033-04-29',29), (2033,5,'2033-05-28',30), (2033,6,'2033-06-27',29), (2033,7,'2033-07-26',30), (2033,8,'2033-08-25',29), (2033,9,'2033-09-23',30), (2033,10,'2033-10-23',30), (2033,11,'2033-11-22',30), (2033,12,'2034-01-20',30),
  (2034,1,'2034-02-19',29), (2034,2,'2034-03-20',30), (2034,3,'2034-04-19',29), (2034,4,'2034-05-18',29), (2034,5,'2034-06-16',30), (2034,6,'2034-07-16',29), (2034,7,'2034-08-14',30), (2034,8,'2034-09-13',29), (2034,9,'2034-10-12',30), (2034,10,'2034-11-11',30), (2034,11,'2034-12-11',30), (2034,12,'2035-01-10',29),
  (2035,1,'2035-02-08',30), (2035,2,'2035-03-10',29), (2035,3,'2035-04-08',30), (2035,4,'2035-05-08',29), (2035,5,'2035-06-06',29), (2035,6,'2035-07-05',30), (2035,7,'2035-08-04',29), (2035,8,'2035-09-02',29), (2035,9,'2035-10-01',30), (2035,10,'2035-10-31',30), (2035,11,'2035-11-30',29), (2035,12,'2035-12-29',30),
  (2036,1,'2036-01-28',30), (2036,2,'2036-02-27',30), (2036,3,'2036-03-28',29), (2036,4,'2036-04-26',30), (2036,5,'2036-05-26',29), (2036,6,'2036-06-24',29), (2036,7,'2036-08-22',29), (2036,8,'2036-09-20',29), (2036,9,'2036-10-19',30), (2036,10,'2036-11-18',30), (2036,11,'2036-12-18',29), (2036,12,'2037-01-16',30),
  (2037,1,'2037-02-15',30), (2037,2,'2037-03-17',30), (2037,3,'2037-04-16',29), (2037,4,'2037-05-15',30), (2037,5,'2037-06-14',29), (2037,6,'2037-07-13',29), (2037,7,'2037-08-11',30), (2037,8,'2037-09-10',29), (2037,9,'2037-10-09',29), (2037,10,'2037-11-07',30), (2037,11,'2037-12-07',29), (2037,12,'2038-01-05',30),
  (2038,1,'2038-02-04',30), (2038,2,'2038-03-06',30), (2038,3,'2038-04-05',29), (2038,4,'2038-05-04',30), (2038,5,'2038-06-03',29), (2038,6,'2038-07-02',30), (2038,7,'2038-08-01',29), (2038,8,'2038-08-30',30), (2038,9,'2038-09-29',29), (2038,10,'2038-10-28',29), (2038,11,'2038-11-26',30), (2038,12,'2038-12-26',29),
  (2039,1,'2039-01-24',30), (2039,2,'2039-02-23',30), (2039,3,'2039-03-25',29), (2039,4,'2039-04-23',30), (2039,5,'2039-05-23',30), (2039,6,'2039-07-21',30), (2039,7,'2039-08-20',29), (2039,8,'2039-09-18',30), (2039,9,'2039-10-18',29), (2039,10,'2039-11-16',30), (2039,11,'2039-12-16',29), (2039,12,'2040-01-14',29),
  (2040,1,'2040-02-12',30), (2040,2,'2040-03-13',29), (2040,3,'2040-04-11',30), (2040,4,'2040-05-11',30), (2040,5,'2040-06-10',29), (2040,6,'2040-07-09',30), (2040,7,'2040-08-08',30), (2040,8,'2040-09-07',29), (2040,9,'2040-10-06',30), (2040,10,'2040-11-05',29), (2040,11,'2040-12-04',30), (2040,12,'2041-01-03',29),
  (2041,1,'2041-02-01',30), (2041,2,'2041-03-03',29), (2041,3,'2041-04-01',29), (2041,4,'2041-04-30',30), (2041,5,'2041-05-30',29), (2041,6,'2041-06-28',30), (2041,7,'2041-07-28',30), (2041,8,'2041-08-27',29), (2041,9,'2041-09-25',30), (2041,10,'2041-10-25',30), (2041,11,'2041-11-24',29), (2041,12,'2041-12-23',30),
  (2042,1,'2042-01-22',29), (2042,2,'2042-02-20',30), (2042,3,'2042-04-20',29), (2042,4,'2042-05-19',30), (2042,5,'2042-06-18',29), (2042,6,'2042-07-17',30), (2042,7,'2042-08-16',29), (2042,8,'2042-09-14',30), (2042,9,'2042-10-14',30), (2042,10,'2042-11-13',29), (2042,11,'2042-12-12',30), (2042,12,'2043-01-11',30),
  (2043,1,'2043-02-10',29), (2043,2,'2043-03-11',30), (2043,3,'2043-04-10',29), (2043,4,'2043-05-09',29), (2043,5,'2043-06-07',30), (2043,6,'2043-07-07',29), (2043,7,'2043-08-05',29), (2043,8,'2043-09-03',30), (2043,9,'2043-10-03',30), (2043,10,'2043-11-02',29), (2043,11,'2043-12-01',30), (2043,12,'2043-12-31',30),
  (2044,1,'2044-01-30',30), (2044,2,'2044-02-29',29), (2044,3,'2044-03-29',30), (2044,4,'2044-04-28',29), (2044,5,'2044-05-27',29), (2044,6,'2044-06-25',30), (2044,7,'2044-07-25',29), (2044,8,'2044-09-21',30), (2044,9,'2044-10-21',29), (2044,10,'2044-11-19',30), (2044,11,'2044-12-19',30), (2044,12,'2045-01-18',30),
  (2045,1,'2045-02-17',30), (2045,2,'2045-03-19',29), (2045,3,'2045-04-17',30), (2045,4,'2045-05-17',29), (2045,5,'2045-06-15',29), (2045,6,'2045-07-14',30), (2045,7,'2045-08-13',29), (2045,8,'2045-09-11',29), (2045,9,'2045-10-10',30), (2045,10,'2045-11-09',29), (2045,11,'2045-12-08',30), (2045,12,'2046-01-07',30),
  (2046,1,'2046-02-06',30), (2046,2,'2046-03-08',29), (2046,3,'2046-04-06',30), (2046,4,'2046-05-06',30), (2046,5,'2046-06-05',29), (2046,6,'2046-07-04',29), (2046,7,'2046-08-02',30), (2046,8,'2046-09-01',29), (2046,9,'2046-09-30',29), (2046,10,'2046-10-29',30), (2046,11,'2046-11-28',29), (2046,12,'2046-12-27',30),
  (2047,1,'2047-01-26',30), (2047,2,'2047-02-25',29), (2047,3,'2047-03-26',30), (2047,4,'2047-04-25',30), (2047,5,'2047-05-25',29), (2047,6,'2047-07-23',29), (2047,7,'2047-08-21',30), (2047,8,'2047-09-20',29), (2047,9,'2047-10-19',29), (2047,10,'2047-11-17',30), (2047,11,'2047-12-17',29), (2047,12,'2048-01-15',30),
  (2048,1,'2048-02-14',29), (2048,2,'2048-03-14',30), (2048,3,'2048-04-13',30), (2048,4,'2048-05-13',29), (2048,5,'2048-06-11',30), (2048,6,'2048-07-11',30), (2048,7,'2048-08-10',29), (2048,8,'2048-09-08',30), (2048,9,'2048-10-08',29), (2048,10,'2048-11-06',30), (2048,11,'2048-12-06',29), (2048,12,'2049-01-04',29),
  (2049,1,'2049-02-02',30), (2049,2,'2049-03-04',29), (2049,3,'2049-04-02',30), (2049,4,'2049-05-02',29), (2049,5,'2049-05-31',30), (2049,6,'2049-06-30',30), (2049,7,'2049-07-30',29), (2049,8,'2049-08-28',30), (2049,9,'2049-09-27',30), (2049,10,'2049-10-27',29), (2049,11,'2049-11-25',30), (2049,12,'2049-12-25',29),
  (2050,1,'2050-01-23',30), (2050,2,'2050-02-22',29), (2050,3,'2050-03-23',29), (2050,4,'2050-05-21',29), (2050,5,'2050-06-19',30), (2050,6,'2050-07-19',29), (2050,7,'2050-08-17',30), (2050,8,'2050-09-16',30), (2050,9,'2050-10-16',29), (2050,10,'2050-11-14',30)
on conflict (lunar_year, lunar_month) do nothing;

alter table public.members
  add column if not exists birthday_public boolean not null default true;
comment on column public.members.birthday_public is '이번 달 생일로 회원들에게 알리기(월·일만)';

alter table public.org_settings
  add column if not exists birthday_board boolean not null default true;
comment on column public.org_settings.birthday_board is '홈 화면에 이번 달 생일 보여 주기';

-- 본인이 고칠 수 있는 항목에 「내 생일 알리기」 추가 (20261229 의 내용 + birthday_public)
create or replace function public.members_guard()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  -- 본인이 직접 수정할 수 있는 컬럼
  self_editable text[] := array['phone', 'address', 'company', 'job_title', 'bank_name', 'bank_account',
                                'birth_year', 'birth_month', 'birth_day', 'birth_lunar', 'birthday_public', 'updated_at'];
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

-- 그해의 생일 날짜(양력). 계산할 수 없으면 null
create or replace function public.birthday_in_year(p_year int, p_month int, p_day int, p_lunar boolean)
returns date
language sql stable set search_path = ''
as $$
  select case
    when p_month is null or p_day is null then null
    when not p_lunar then
      case when p_month = 2 and p_day = 29
                and not (p_year % 4 = 0 and (p_year % 100 <> 0 or p_year % 400 = 0))
           then make_date(p_year, 2, 28)
           else make_date(p_year, p_month, p_day) end
    else (select l.solar_start + (least(p_day, l.days) - 1)
            from public.lunar_months l where l.lunar_year = p_year and l.lunar_month = p_month)
  end
$$;

create or replace function public.get_month_birthdays(p_year int, p_month int)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_staff boolean := public.can_view_all();
  v_me uuid := public.current_member_id();
  v_on boolean;
  v_from date;
  v_to date;
  v_today date := public.kst_date(now());
begin
  if not public.is_approved() then
    raise exception '승인된 회원만 볼 수 있습니다.' using errcode = '42501';
  end if;
  if p_year is null or p_year < 2000 or p_year > 2050 or p_month is null or p_month < 1 or p_month > 12 then
    raise exception '연월이 올바르지 않습니다.' using errcode = '22023';
  end if;
  select coalesce(o.birthday_board, true) into v_on from public.org_settings o limit 1;
  v_on := coalesce(v_on, true);
  if not v_on and not v_staff then
    return jsonb_build_object('enabled', false, 'items', '[]'::jsonb);
  end if;
  v_from := make_date(p_year, p_month, 1);
  v_to := (v_from + interval '1 month')::date - 1;

  return jsonb_build_object(
    'enabled', v_on,
    'today', v_today,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
               'name', x.name, 'cohort', x.cohort, 'date', x.d,
               'lunar', x.birth_lunar, 'birth_month', x.birth_month, 'birth_day', x.birth_day,
               'is_me', x.id = v_me, 'is_today', x.d = v_today, 'hidden', not x.birthday_public)
             order by x.d, x.name)
        from (
          select m.id, m.name, m.cohort, m.birth_month, m.birth_day, m.birth_lunar, m.birthday_public,
                 (select c from (values
                     (public.birthday_in_year(p_year - 1, m.birth_month, m.birth_day, m.birth_lunar)),
                     (public.birthday_in_year(p_year, m.birth_month, m.birth_day, m.birth_lunar))) v(c)
                   where c between v_from and v_to order by c limit 1) as d
            from public.members m
           where m.status = 'approved' and m.deleted_at is null
             and m.birth_month is not null and m.birth_day is not null
             and (m.birthday_public or v_staff or m.id = v_me)
        ) x
       where x.d is not null), '[]'::jsonb)
  );
end
$$;

revoke execute on function public.get_month_birthdays(int, int) from public, anon;
grant execute on function public.get_month_birthdays(int, int) to authenticated;

select '이번 달 생일 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270103000100_role_handover.sql
-- =====================================================================
-- 운영진 넘겨주기 (총무·감사·최고관리자 인수인계)
--
-- 1) 넘기는 사람(운영진)이 받을 회원을 고르고 인수인계 메모를 쓴다
--    → 그 순간의 장부 요약(통장 잔액, 올해 수입·지출, 미납, 승인 대기, 행사, 영수증 빠진 지출)이 함께 저장된다
--    → 받는 사람에게 알림이 간다
-- 2) 받는 사람이 인수인계서를 읽고 「인수 확인」을 누르면 역할이 넘어간다
--    · 넘기는 사람은 일반회원이 된다(최고관리자만 '나도 그대로 남기'를 고를 수 있음)
--    · 받는 사람이 거절하거나, 넘기는 사람이 취소할 수 있다
-- · 받는 사람은 승인된 일반회원이어야 한다(앱 계정이 있어야 함)
-- · 모든 변경은 감사 로그에 남는다
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.set_member_role(uuid,public.app_role)') is null then
    raise exception '먼저 앞의 설치 파일(20261217~)을 실행하세요.';
  end if;
  if to_regclass('public.transaction_receipts') is null then
    raise exception '먼저 20261227000100_transaction_receipts.sql 을 실행하세요';
  end if;
end $$;

create table if not exists public.role_handovers (
  id           uuid primary key default gen_random_uuid(),
  from_member  uuid not null references public.members (id),
  to_member    uuid not null references public.members (id),
  role         public.app_role not null check (role <> 'member'),
  step_down    boolean not null default true,
  note         text check (note is null or length(note) <= 5000),
  snapshot     jsonb,
  status       text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'cancelled')),
  decided_at   timestamptz,
  decided_note text check (decided_note is null or length(decided_note) <= 500),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint role_handovers_not_self check (from_member <> to_member)
);
comment on table public.role_handovers is '운영진 역할 넘겨주기(인수인계서)';
create unique index if not exists role_handovers_one_pending on public.role_handovers (from_member) where status = 'pending';
create index if not exists role_handovers_to_idx on public.role_handovers (to_member, created_at desc);

drop trigger if exists set_updated_at on public.role_handovers;
create trigger set_updated_at before update on public.role_handovers
  for each row execute function public.set_updated_at();
drop trigger if exists zz_audit on public.role_handovers;
create trigger zz_audit after insert or update or delete on public.role_handovers
  for each row execute function public.audit_row_change();

alter table public.role_handovers enable row level security;
drop policy if exists role_handovers_select on public.role_handovers;
create policy role_handovers_select on public.role_handovers
  for select to authenticated
  using (from_member = (select public.current_member_id())
         or to_member = (select public.current_member_id())
         or (select public.can_view_all()));
-- 쓰기는 아래 함수로만(정책 없음)

-- ---------------------------------------------------------------------
-- 지금 장부 요약(인수인계서에 붙는 숫자)
-- ---------------------------------------------------------------------
create or replace function public._handover_snapshot()
returns jsonb
language sql stable security definer set search_path = ''
as $$
  with today as (select public.kst_date(now()) as d),
  y as (select extract(year from d)::int as yy, extract(year from d)::int * 100 + extract(month from d)::int as ym from today),
  txn as (
    select t.* from public.transactions t, y
     where t.deleted_at is null and extract(year from public.kst_date(t.occurred_at))::int = y.yy
  ),
  due as (
    select a.member_id, a.amount - a.paid_amount as left_amt
      from public.dues_assessments a
      join public.members m on m.id = a.member_id and m.status = 'approved' and m.deleted_at is null, y
     where a.deleted_at is null and a.waived_at is null and a.paid_amount < a.amount
       and a.fiscal_year <= y.yy
       and (a.period_label !~ '^[0-9]{2}$' or a.fiscal_year * 100 + a.period_label::int <= y.ym)
  )
  select jsonb_build_object(
    'taken_at', now(),
    'year', (select yy from y),
    'balance', (select t.balance_after from public.transactions t
                 where t.deleted_at is null and t.balance_after is not null
                 order by t.occurred_at desc, t.created_at desc, t.id desc limit 1),
    'income', coalesce((select sum(amount) from txn where direction = 'income'), 0),
    'expense', coalesce((select sum(amount) from txn where direction = 'expense'), 0),
    'unpaid_members', (select count(distinct member_id) from due),
    'unpaid_total', coalesce((select sum(left_amt) from due), 0),
    'pending_members', (select count(*) from public.members where status = 'pending' and deleted_at is null),
    'upcoming_events', (select count(*) from public.events where deleted_at is null and starts_at > now()),
    'expenses_without_receipt', (select count(*) from txn where direction = 'expense'
                                   and not exists (select 1 from public.transaction_receipts r
                                                    where r.transaction_id = txn.id and r.deleted_at is null)),
    'approved_members', (select count(*) from public.members where status = 'approved' and deleted_at is null)
  )
$$;
revoke execute on function public._handover_snapshot() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 넘기기 시작
-- ---------------------------------------------------------------------
create or replace function public.start_handover(p_to uuid, p_note text default null, p_step_down boolean default true)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_me uuid := public.current_member_id();
  v_role public.app_role := public.current_app_role();
  v_to_role public.app_role;
  v_to_name text;
  v_me_name text;
  v_id uuid;
begin
  if v_role is null or v_role = 'member' then
    raise exception '운영진만 역할을 넘겨줄 수 있습니다.' using errcode = '42501';
  end if;
  if p_to is null or p_to = v_me then
    raise exception '받을 사람을 골라 주세요.' using errcode = 'P0001';
  end if;
  select m.name, coalesce(r.role, 'member'::public.app_role) into v_to_name, v_to_role
    from public.members m left join public.membership_roles r on r.member_id = m.id
   where m.id = p_to and m.status = 'approved' and m.deleted_at is null and m.user_id is not null;
  if v_to_name is null then
    raise exception '앱에 가입해 승인된 회원에게만 넘겨줄 수 있습니다.' using errcode = 'P0001';
  end if;
  if v_to_role <> 'member' then
    raise exception '이미 운영진인 회원입니다. 일반회원에게 넘겨주세요.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.role_handovers where from_member = v_me and status = 'pending') then
    raise exception '이미 넘겨주기를 진행 중입니다. 먼저 취소하거나 상대가 확인할 때까지 기다려 주세요.' using errcode = 'P0001';
  end if;
  if length(coalesce(p_note, '')) > 5000 then
    raise exception '인수인계 메모는 5000자까지 쓸 수 있습니다.' using errcode = 'P0001';
  end if;

  insert into public.role_handovers (from_member, to_member, role, step_down, note, snapshot)
  values (v_me, p_to, v_role,
          case when v_role = 'super_admin' then coalesce(p_step_down, true) else true end,
          nullif(btrim(coalesce(p_note, '')), ''), public._handover_snapshot())
  returning id into v_id;

  select name into v_me_name from public.members where id = v_me;
  insert into public.notifications (member_id, title, body, link)
  values (p_to, '운영진 역할 인수 요청',
          v_me_name || ' 님이 「' || case v_role when 'super_admin' then '최고관리자' when 'admin' then '일반관리자(총무)' else '감사' end
            || '」 역할을 넘기려 합니다. 인수인계서를 확인해 주세요.',
          '/handover');
  return v_id;
end
$$;

-- 넘기는 사람이 취소
create or replace function public.cancel_handover(p_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update public.role_handovers set status = 'cancelled', decided_at = now()
   where id = p_id and status = 'pending' and from_member = public.current_member_id();
  if not found then
    raise exception '취소할 수 있는 넘겨주기가 없습니다.' using errcode = 'P0001';
  end if;
end
$$;

-- 받는 사람이 거절
create or replace function public.decline_handover(p_id uuid, p_reason text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
declare h public.role_handovers%rowtype;
begin
  update public.role_handovers
     set status = 'declined', decided_at = now(), decided_note = left(nullif(btrim(coalesce(p_reason, '')), ''), 500)
   where id = p_id and status = 'pending' and to_member = public.current_member_id()
  returning * into h;
  if h.id is null then
    raise exception '거절할 수 있는 요청이 없습니다.' using errcode = 'P0001';
  end if;
  insert into public.notifications (member_id, title, body, link)
  values (h.from_member, '역할 인수를 거절했습니다',
          (select name from public.members where id = h.to_member) || ' 님이 거절했습니다.' || coalesce(' 사유: ' || h.decided_note, ''),
          '/handover');
end
$$;

-- 받는 사람이 인수 확인 → 역할 이동
-- 결과: 'accepted' 또는 'cancelled'(넘기는 사람의 역할이 그새 바뀌어 자동 취소)
create or replace function public.accept_handover(p_id uuid)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  h public.role_handovers%rowtype;
  v_me uuid := public.current_member_id();
  v_from_role public.app_role;
begin
  select * into h from public.role_handovers where id = p_id for update;
  if h.id is null or h.status <> 'pending' or h.to_member is distinct from v_me then
    raise exception '확인할 수 있는 요청이 없습니다.' using errcode = 'P0001';
  end if;
  if not public.is_approved() or coalesce(public.current_app_role(), 'member') <> 'member' then
    raise exception '승인된 일반회원만 역할을 받을 수 있습니다.' using errcode = 'P0001';
  end if;
  select coalesce(r.role, 'member'::public.app_role) into v_from_role
    from public.members m left join public.membership_roles r on r.member_id = m.id
   where m.id = h.from_member and m.status = 'approved' and m.deleted_at is null;
  if v_from_role is distinct from h.role then
    update public.role_handovers set status = 'cancelled', decided_at = now(),
           decided_note = '넘기는 사람의 역할이 바뀌어 자동 취소됨' where id = p_id;
    return 'cancelled';
  end if;

  -- 받는 사람 먼저 올리고(최고관리자 0명 방지), 넘기는 사람을 내린다
  insert into public.membership_roles (member_id, role, granted_by, granted_at)
  values (h.to_member, h.role, h.from_member, now())
  on conflict (member_id) do update set role = excluded.role, granted_by = excluded.granted_by, granted_at = excluded.granted_at;

  if h.step_down then
    insert into public.membership_roles (member_id, role, granted_by, granted_at)
    values (h.from_member, 'member', h.from_member, now())
    on conflict (member_id) do update set role = 'member', granted_by = excluded.granted_by, granted_at = excluded.granted_at;
  end if;

  update public.role_handovers set status = 'accepted', decided_at = now() where id = p_id;

  insert into public.notifications (member_id, title, body, link)
  values (h.from_member, '역할 인수인계가 끝났습니다',
          (select name from public.members where id = h.to_member) || ' 님이 인수를 확인했습니다.'
            || case when h.step_down then ' 이제 일반회원입니다. 그동안 수고 많으셨습니다.' else '' end,
          '/handover');
  return 'accepted';
end
$$;

revoke execute on function public.start_handover(uuid, text, boolean) from public, anon;
revoke execute on function public.cancel_handover(uuid) from public, anon;
revoke execute on function public.decline_handover(uuid, text) from public, anon;
revoke execute on function public.accept_handover(uuid) from public, anon;
grant execute on function public.start_handover(uuid, text, boolean) to authenticated;
grant execute on function public.cancel_handover(uuid) to authenticated;
grant execute on function public.decline_handover(uuid, text) to authenticated;
grant execute on function public.accept_handover(uuid) to authenticated;

select '운영진 넘겨주기 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270104000100_bylaws.sql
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


-- >>>>>>>>>>>>>>>>>>>> 20270105000100_member_invites.sql
-- =====================================================================
-- 회원 초대 링크
--
-- 관리자가 초대 링크(QR)를 만들어 단톡방·총회에 올린다.
--   https://(사이트)/join/초대코드  → 모임 이름이 보이는 가입 화면
-- · 「바로 승인」을 켠 링크로 가입하면 운영진 승인 없이 바로 회원이 된다(기본: 끔)
-- · 기한·최대 인원을 정할 수 있고, 언제든 「링크 끊기」로 막는다
-- · 링크가 끊겼거나 만료돼도 가입은 되며, 그때는 평소처럼 승인 대기로 들어간다
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.org_settings') is null then
    raise exception '먼저 20261221000100_org_settings.sql 을 실행하세요';
  end if;
end $$;

create table if not exists public.member_invites (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique check (code ~ '^[a-z0-9]{8,32}$'),
  label         text check (label is null or char_length(label) <= 50),
  auto_approve  boolean not null default false,
  expires_at    timestamptz,
  max_uses      integer check (max_uses is null or max_uses between 1 and 10000),
  use_count     integer not null default 0,
  created_by    uuid references public.members(id) on delete set null,
  created_at    timestamptz not null default now(),
  revoked_at    timestamptz
);
comment on table public.member_invites is '회원 초대 링크 — 코드는 관리자만 본다';

alter table public.member_invites enable row level security;
drop policy if exists member_invites_select on public.member_invites;
create policy member_invites_select on public.member_invites
  for select to authenticated using ((select public.is_admin()));
-- 쓰기 정책 없음: 아래 함수로만

drop trigger if exists zz_audit on public.member_invites;
create trigger zz_audit after insert or update or delete on public.member_invites
  for each row execute function public.audit_row_change();

alter table public.members
  add column if not exists joined_invite_id uuid references public.member_invites(id) on delete set null;
comment on column public.members.joined_invite_id is '가입할 때 쓴 초대 링크';

-- 링크를 지금 쓸 수 있나
create or replace function public._invite_usable(i public.member_invites)
returns boolean
language sql stable set search_path = ''
as $$ select i.revoked_at is null and (i.expires_at is null or i.expires_at > now()) and (i.max_uses is null or i.use_count < i.max_uses) $$;

-- 만들기 (관리자)
create or replace function public.create_member_invite(p_label text default null, p_auto_approve boolean default false,
                                                       p_days integer default 30, p_max_uses integer default null)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_code text := '';
  v_chars constant text := 'abcdefghjkmnpqrstuvwxyz23456789';
  v_bytes bytea;
begin
  if not public.is_admin() then
    raise exception '초대 링크는 관리자만 만들 수 있습니다.' using errcode = '42501';
  end if;
  if p_days is not null and (p_days < 1 or p_days > 365) then
    raise exception '기한은 1~365일로 정해 주세요.';
  end if;
  if p_max_uses is not null and (p_max_uses < 1 or p_max_uses > 10000) then
    raise exception '최대 인원이 올바르지 않습니다.';
  end if;
  v_bytes := extensions.gen_random_bytes(10);
  for k in 0..9 loop
    v_code := v_code || substr(v_chars, 1 + (get_byte(v_bytes, k) % length(v_chars)), 1);
  end loop;
  insert into public.member_invites (code, label, auto_approve, expires_at, max_uses, created_by)
  values (v_code, nullif(btrim(coalesce(p_label, '')), ''), coalesce(p_auto_approve, false),
          case when p_days is null then null else now() + make_interval(days => p_days) end,
          p_max_uses, public.current_member_id());
  return v_code;
end $$;

-- 끊기 (관리자)
create or replace function public.revoke_member_invite(p_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception '초대 링크는 관리자만 끊을 수 있습니다.' using errcode = '42501';
  end if;
  update public.member_invites set revoked_at = coalesce(revoked_at, now()) where id = p_id;
  if not found then raise exception '초대 링크를 찾을 수 없습니다.'; end if;
end $$;

-- 가입 화면용 (로그인 없이): 모임 이름과 링크 상태만
create or replace function public.get_member_invite(p_code text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  i public.member_invites;
  o public.org_settings;
begin
  select * into o from public.org_settings limit 1;
  select * into i from public.member_invites where code = lower(btrim(coalesce(p_code, '')));
  if i.id is null or not public._invite_usable(i) then
    return jsonb_build_object('valid', false, 'org_name', o.org_name);
  end if;
  return jsonb_build_object(
    'valid', true,
    'org_name', o.org_name,
    'org_type', o.org_type,
    'auto_approve', i.auto_approve,
    'expires_at', i.expires_at
  );
end $$;

-- 가입 직후(회원 행이 생긴 다음): 초대 코드가 맞으면 기록하고, 바로 승인 링크면 승인
create or replace function public.apply_member_invite()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_code text := lower(btrim(coalesce(new.raw_user_meta_data ->> 'invite_code', '')));
  v_member uuid;
  v_invite uuid;
  v_auto boolean;
  v_by uuid;
begin
  if v_code = '' then return new; end if;
  select id into v_member from public.members where user_id = new.id and status = 'pending' and deleted_at is null;
  if v_member is null then return new; end if;

  update public.member_invites i
     set use_count = i.use_count + 1
   where i.code = v_code and public._invite_usable(i)
  returning i.id, i.auto_approve, i.created_by into v_invite, v_auto, v_by;
  if v_invite is null then return new; end if;   -- 끊긴·만료 링크: 평소처럼 승인 대기

  perform set_config('app.member_rpc', 'on', true);
  update public.members
     set joined_invite_id = v_invite,
         status      = case when v_auto then 'approved' else status end,
         approved_at = case when v_auto then now() else approved_at end,
         approved_by = case when v_auto then v_by else approved_by end
   where id = v_member;
  perform set_config('app.member_rpc', 'off', true);

  if v_auto then
    insert into public.membership_roles (member_id, role, granted_by)
    values (v_member, 'member', v_by)
    on conflict (member_id) do nothing;
    insert into public.notifications (member_id, title, body, link)
    values (v_member, '가입을 환영합니다', '초대 링크로 가입되어 바로 모든 메뉴를 쓸 수 있습니다.', '/');
  end if;
  return new;
exception when others then
  -- 초대 처리에 문제가 있어도 가입 자체는 막지 않는다(승인 대기로 남음)
  return new;
end $$;

-- on_auth_user_created(회원 행 만들기) 다음에 돌도록 이름 순서를 맞춘다
drop trigger if exists on_auth_user_invite on auth.users;
create trigger on_auth_user_invite
  after insert on auth.users
  for each row execute function public.apply_member_invite();

revoke all on function public._invite_usable(public.member_invites) from public, anon, authenticated;
revoke all on function public.apply_member_invite() from public, anon, authenticated;
revoke all on function public.create_member_invite(text, boolean, integer, integer) from public, anon;
revoke all on function public.revoke_member_invite(uuid) from public, anon;
grant execute on function public.create_member_invite(text, boolean, integer, integer) to authenticated;
grant execute on function public.revoke_member_invite(uuid) to authenticated;
grant execute on function public.get_member_invite(text) to anon, authenticated;

select '회원 초대 링크 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270106000100_event_fee_settlement.sql
-- =====================================================================
-- 비정기 모임 참석비 자동 정산
--
-- 모임·행사 카드의 「💰 참석비 정산」
--   · 걷을 참가비 = 참가비 × 참석 인원(동반 포함)
--   · 누가 냈는지: 관리자가 사람마다 「받음」 표시 (본인과 운영진만 봄)
--   · 실제 지출(장부에서 이 행사에 연결한 지출)과 비교 → 남는 돈 / 모자란 돈, 1인당 얼마
--   · 참가비 없이 나중에 나누는 모임(N빵)은 지출 ÷ 인원으로 1인당 금액을 계산
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.can_view_menu(text)') is null then
    raise exception '먼저 20261218000100_menu_visibility.sql 을 실행하세요';
  end if;
end $$;

create table if not exists public.event_fee_payments (
  event_id   uuid not null references public.events(id),
  member_id  uuid not null references public.members(id),
  amount     bigint not null check (amount > 0 and amount <= 100000000),
  paid_at    timestamptz not null default now(),
  marked_by  uuid references public.members(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (event_id, member_id)
);
comment on table public.event_fee_payments is '행사 참가비 받음 표시 — 본인과 운영진만 본다';

alter table public.event_fee_payments enable row level security;
drop policy if exists event_fee_payments_select on public.event_fee_payments;
create policy event_fee_payments_select on public.event_fee_payments
  for select to authenticated
  using ((select public.can_view_all()) or member_id = (select public.current_member_id()));
-- 쓰기 정책 없음: set_event_fee_paid 로만

drop trigger if exists set_updated_at on public.event_fee_payments;
create trigger set_updated_at before update on public.event_fee_payments
  for each row execute function public.set_updated_at();
drop trigger if exists zz_audit on public.event_fee_payments;
create trigger zz_audit after insert or update or delete on public.event_fee_payments
  for each row execute function public.audit_row_change();

-- 받음 표시 (관리자). 금액 0 또는 null 이면 표시 지움
create or replace function public.set_event_fee_paid(p_event uuid, p_member uuid, p_amount bigint)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception '참가비 받음 표시는 관리자만 할 수 있습니다.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.events e where e.id = p_event and e.deleted_at is null) then
    raise exception '행사를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  if coalesce(p_amount, 0) <= 0 then
    delete from public.event_fee_payments where event_id = p_event and member_id = p_member;
    return;
  end if;
  if not exists (select 1 from public.members m where m.id = p_member and m.deleted_at is null) then
    raise exception '회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  insert into public.event_fee_payments (event_id, member_id, amount, marked_by)
  values (p_event, p_member, p_amount, public.current_member_id())
  on conflict (event_id, member_id) do update
    set amount = excluded.amount, paid_at = now(), marked_by = excluded.marked_by;
end $$;

-- 정산 한눈에
create or replace function public.get_event_settlement(p_event uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_staff boolean := public.can_view_all();
  v_me uuid := public.current_member_id();
  e public.events;
  v jsonb;
begin
  if not (public.is_approved() and public.can_view_menu('events') and (v_staff or public.can_view_menu('finance'))) then
    raise exception '정산을 볼 권한이 없습니다.' using errcode = '42501';
  end if;
  select * into e from public.events where id = p_event and deleted_at is null;
  if e.id is null then
    raise exception '행사를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  with a as (
    select ea.member_id, ea.guest_count, m.name, 1 + ea.guest_count as heads,
           (1 + ea.guest_count) * e.fee as due,
           coalesce(p.amount, 0) as paid
      from public.event_attendees ea
      join public.members m on m.id = ea.member_id
      left join public.event_fee_payments p on p.event_id = ea.event_id and p.member_id = ea.member_id
     where ea.event_id = e.id and ea.status = 'attending'
  ),
  extra as (   -- 참석을 취소했는데 받음 표시가 남은 사람
    select p.member_id, m.name, p.amount
      from public.event_fee_payments p
      join public.members m on m.id = p.member_id
     where p.event_id = e.id
       and not exists (select 1 from public.event_attendees ea
                        where ea.event_id = e.id and ea.member_id = p.member_id and ea.status = 'attending')
  ),
  t as (
    select coalesce(sum(x.amount) filter (where x.direction = 'income'), 0) as income,
           coalesce(sum(x.amount) filter (where x.direction = 'expense'), 0) as expense,
           count(*) filter (where x.direction = 'expense') as expense_count
      from public.transactions x
     where x.event_id = e.id and x.deleted_at is null
  )
  select jsonb_build_object(
    'event_id', e.id,
    'title', e.title,
    'fee', e.fee,
    'starts_at', e.starts_at,
    'members', (select count(*) from a),
    'headcount', (select coalesce(sum(heads), 0) from a),
    'due_total', (select coalesce(sum(due), 0) from a),
    'paid_total', (select coalesce(sum(paid), 0) from a) + (select coalesce(sum(amount), 0) from extra),
    'paid_members', (select count(*) from a where paid > 0),
    'unpaid_members', (select count(*) from a where paid < due),
    'unpaid_total', (select coalesce(sum(greatest(due - paid, 0)), 0) from a),
    'income', t.income,
    'expense', t.expense,
    'expense_count', t.expense_count,
    'people', case when v_staff then
        (select coalesce(jsonb_agg(jsonb_build_object('member_id', member_id, 'name', name, 'guests', guest_count,
                                                      'due', due, 'paid', paid) order by (paid >= due), name), '[]') from a)
      else '[]'::jsonb end,
    'not_attending_paid', case when v_staff then
        (select coalesce(jsonb_agg(jsonb_build_object('member_id', member_id, 'name', name, 'paid', amount)), '[]') from extra)
      else '[]'::jsonb end,
    'me', (select jsonb_build_object('guests', guest_count, 'due', due, 'paid', paid) from a where member_id = v_me),
    'staff', v_staff
  ) into v
  from t;
  return v;
end $$;

revoke all on function public.set_event_fee_paid(uuid, uuid, bigint) from public, anon;
revoke all on function public.get_event_settlement(uuid) from public, anon;
grant execute on function public.set_event_fee_paid(uuid, uuid, bigint) to authenticated;
grant execute on function public.get_event_settlement(uuid) to authenticated;

select '참석비 정산 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270107000100_meetings.sql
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


-- >>>>>>>>>>>>>>>>>>>> 20270108000100_dues_account.sql
-- =====================================================================
-- 회비 받는 계좌 (회비 안내 문구에 들어감)
--
-- 모임 이름 설정(org_settings)은 로그인 화면에서도 보이도록 누구나 읽을 수 있으므로,
-- 모임 통장 계좌는 따로 두고 「승인된 회원」만 읽게 한다. 바꾸기는 관리자만.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.is_approved()') is null then
    raise exception '먼저 setup.sql(기본 설치)을 실행하세요';
  end if;
end $$;

create table if not exists public.org_private_settings (
  id            boolean primary key default true check (id),
  dues_account  text check (dues_account is null or char_length(dues_account) <= 100),
  updated_by    uuid references public.members(id) on delete set null,
  updated_at    timestamptz not null default now()
);
comment on table public.org_private_settings is '승인 회원만 보는 모임 설정(회비 계좌 등)';
insert into public.org_private_settings (id) select true where not exists (select 1 from public.org_private_settings);

alter table public.org_private_settings enable row level security;
drop policy if exists org_private_settings_select on public.org_private_settings;
create policy org_private_settings_select on public.org_private_settings
  for select to authenticated using ((select public.is_approved()));
drop policy if exists org_private_settings_update on public.org_private_settings;
create policy org_private_settings_update on public.org_private_settings
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

create or replace function public.org_private_settings_stamp()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  new.updated_at := now();
  new.updated_by := public.current_member_id();
  return new;
end $$;
drop trigger if exists org_private_settings_stamp on public.org_private_settings;
create trigger org_private_settings_stamp before update on public.org_private_settings
  for each row execute function public.org_private_settings_stamp();
drop trigger if exists zz_audit on public.org_private_settings;
create trigger zz_audit after insert or update or delete on public.org_private_settings
  for each row execute function public.audit_row_change();

select '회비 계좌 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270109000100_backup.sql
-- =====================================================================
-- 전체 백업 기록
--
-- 관리자가 앱에서 「전체 백업 받기」를 누르면 그 시각과 사람을 남긴다.
-- (백업 파일은 관리자의 휴대폰·PC에 저장되고 서버에는 남지 않는다.)
-- 홈 화면이 「백업 받은 지 30일 지남」을 알려 줄 때 쓴다.
-- 누가 언제 전체 기록을 내려받았는지는 감사 로그에도 남는다.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.org_private_settings') is null then
    raise exception '먼저 20270108000100_dues_account.sql 을 실행하세요';
  end if;
end $$;

alter table public.org_private_settings add column if not exists last_backup_at timestamptz;
alter table public.org_private_settings add column if not exists last_backup_by uuid references public.members(id) on delete set null;

-- 관리자만. 시각과 사람은 서버가 정한다(앱이 임의 값을 넣지 못함).
create or replace function public.record_backup()
returns timestamptz
language plpgsql security definer set search_path = ''
as $$
declare
  v_at timestamptz := now();
begin
  if not public.is_admin() then
    raise exception '관리자만 백업 기록을 남길 수 있습니다' using errcode = '42501';
  end if;
  update public.org_private_settings
     set last_backup_at = v_at, last_backup_by = public.current_member_id()
   where id;
  return v_at;
end $$;
revoke all on function public.record_backup() from public, anon;
grant execute on function public.record_backup() to authenticated;

select '전체 백업 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270110000100_auto_monthly_dues.sql
-- =====================================================================
-- 월회비 매월 1일 자동 부과
--
-- 회비 규칙에서 월회비에 「매월 1일 자동 부과」를 켜 두면
--   - 매일 0시 5분(한국 시간)에 서버가 이번 달 회비가 빠진 회원에게 부과한다(1일에 부과됨).
--   - 서버 예약 기능(pg_cron)이 없는 경우에도, 누군가 앱을 열 때 같은 일을 한다.
--   - 새해에 그 해 금액이 아직 없으면 작년 금액을 그대로 이어서 쓰고, 관리자에게 알린다.
--   - 관리자가 지운 부과 건은 다시 만들지 않는다. 회비 시작 달(가입한 달) 전은 부과하지 않는다.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.generate_dues_assessments(uuid,integer,text,uuid[],integer[])') is null then
    raise exception '먼저 20261224000100_dues_start_month.sql 을 실행하세요';
  end if;
end $$;

alter table public.dues_types add column if not exists auto_monthly boolean not null default false;
comment on column public.dues_types.auto_monthly is '월회비를 매월 1일에 자동 부과';

-- 실제 부과(서버 예약 작업과 아래 ensure 함수만 부른다)
create or replace function public._run_auto_monthly_dues()
returns int
language plpgsql security definer set search_path = ''
as $$
declare
  v_today date := public.kst_date(now());
  v_year int := extract(year from v_today)::int;
  v_month int := extract(month from v_today)::int;
  v_label text := lpad(v_month::text, 2, '0');
  t public.dues_types%rowtype;
  pol public.dues_policies%rowtype;
  prev public.dues_policies%rowtype;
  v_n int;
  v_total int := 0;
begin
  for t in
    select * from public.dues_types
     where auto_monthly and billing_cycle = 'monthly' and is_active and deleted_at is null
  loop
    begin
      select * into pol from public.dues_policies
       where dues_type_id = t.id and fiscal_year = v_year and superseded_at is null and deleted_at is null;

      if not found then
        -- 새해: 가장 최근 해 금액을 그대로 이어서 쓴다
        select * into prev from public.dues_policies
         where dues_type_id = t.id and fiscal_year < v_year and superseded_at is null and deleted_at is null
         order by fiscal_year desc limit 1;
        if not found or prev.amount <= 0 then
          continue; -- 금액이 한 번도 정해지지 않음: 홈 화면 「총무 할 일」에 이미 나온다
        end if;
        insert into public.dues_policies (dues_type_id, fiscal_year, amount, due_day, note, change_reason)
        values (t.id, v_year, prev.amount, prev.due_day, prev.note, format('자동: %s년 금액을 그대로 이어서 씀', prev.fiscal_year))
        returning * into pol;

        insert into public.notifications (member_id, title, body, link)
        select r.member_id,
               format('%s년 %s 금액을 작년과 같게 정했어요', v_year, t.name),
               format('매월 %s원으로 자동 부과합니다. 금액을 바꾸려면 회비 규칙에서 바꿔 주세요.', to_char(pol.amount, 'FM999,999,999,999')),
               '/admin?tab=dues'
          from public.membership_roles r
          join public.members m on m.id = r.member_id and m.status = 'approved' and m.deleted_at is null
         where r.role in ('super_admin', 'admin');
      end if;

      if pol.amount <= 0 then
        continue;
      end if;

      insert into public.dues_assessments
        (member_id, dues_type_id, policy_id, fiscal_year, period_label, amount, due_date, created_by)
      select m.id, t.id, pol.id, v_year, v_label, pol.amount,
             case when pol.due_day is not null then
               make_date(v_year, v_month,
                 least(pol.due_day, extract(day from (make_date(v_year, v_month, 1) + interval '1 month - 1 day'))::int))
             end,
             null
        from public.members m
       where m.status = 'approved' and m.deleted_at is null
         and (m.dues_start_month is null or make_date(v_year, v_month, 1) >= m.dues_start_month)
         -- 지운 것(deleted_at 있음)도 있으면 다시 만들지 않는다
         and not exists (
           select 1 from public.dues_assessments a
            where a.member_id = m.id and a.dues_type_id = t.id
              and a.fiscal_year = v_year and a.period_label = v_label);
      get diagnostics v_n = row_count;
      v_total := v_total + v_n;
    exception when others then
      -- 한 종류가 실패해도 다른 종류는 계속
      raise warning '자동 부과 실패(%): %', t.name, sqlerrm;
    end;
  end loop;
  return v_total;
end
$$;
revoke all on function public._run_auto_monthly_dues() from public, anon, authenticated;

-- 앱에서 부르는 것(승인 회원 누구나). 관리자가 켜 둔 만큼만 부과하므로 안전하다
create or replace function public.ensure_auto_monthly_dues()
returns int
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_approved() then
    raise exception '승인된 회원만 쓸 수 있습니다' using errcode = '42501';
  end if;
  return public._run_auto_monthly_dues();
end
$$;
revoke all on function public.ensure_auto_monthly_dues() from public, anon;
grant execute on function public.ensure_auto_monthly_dues() to authenticated;

-- 서버 예약: 매일 0시 5분(한국 시간 = 전날 15시 5분 UTC). 1일에 그달 회비가 생긴다.
-- pg_cron 을 쓸 수 없으면 건너뛴다(앱을 열 때 부과됨).
do $$
begin
  begin
    create extension if not exists pg_cron;
  exception when others then
    raise notice '서버 예약 기능(pg_cron)을 켤 수 없어 앱을 열 때 자동 부과합니다: %', sqlerrm;
    return;
  end;
  begin
    perform cron.unschedule(jobid) from cron.job where jobname = 'auto-monthly-dues';
    perform cron.schedule('auto-monthly-dues', '5 15 * * *', 'select public._run_auto_monthly_dues()');
  exception when others then
    raise notice '서버 예약 등록 실패, 앱을 열 때 자동 부과합니다: %', sqlerrm;
  end;
end $$;

select '월회비 자동 부과 설치 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270111000100_multi_tenant.sql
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


-- >>>>>>>>>>>>>>>>>>>> 20270112000100_delete_org.sql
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


-- >>>>>>>>>>>>>>>>>>>> 20270113000100_remove_fiscal_approval.sql
-- =====================================================================
-- 장부 마감(관리자 결산 요청 → 감사 승인) 기능 삭제
-- ---------------------------------------------------------------------
-- · 결산 요청·승인·반려 함수를 지운다.
-- · 기간 잠금도 없앤다: 예전에 요청·확정한 기간이 있어도 그 기간 거래를 다시 고칠 수 있다.
-- · 예전 마감 기록(fiscal_periods 표)은 지우지 않고 남겨 둔다(백업에도 그대로 나옴).
-- · 감사 역할은 그대로: 전체 조회 + 감사 로그 열람(수정 불가).
-- =====================================================================

do $$
begin
  if to_regprocedure('public._apply_tenant_rules()') is null then
    raise exception '먼저 20270111000100_multi_tenant.sql 을 실행하세요';
  end if;
end $$;

drop function if exists public.request_fiscal_close(uuid);
drop function if exists public.approve_fiscal_close(uuid, text);
drop function if exists public.cancel_fiscal_close(uuid, text);

-- 거래 잠금 검사(입출금 트리거·통장 내역 올리기에서 부름): 이제 잠긴 날짜는 없다
create or replace function public.is_date_locked(p_date date)
returns boolean language sql stable set search_path = ''
as $$ select false $$;

select public._apply_tenant_rules();

select '장부 마감(감사 승인) 삭제 완료' as result;


-- >>>>>>>>>>>>>>>>>>>> 20270114000100_plans_and_coupons.sql
-- =====================================================================
-- 요금제(무료·기본·넉넉)와 쿠폰
--  · 모임마다 요금제: orgs.plan + plan_until(끝나는 때, 비어 있으면 무기한)
--  · 서버에서 막는 무료 요금제 제한: 승인 회원 수, 사진 용량, 유료 기능
--  · 새 모임은 처음 30일 동안 기본 요금제를 무료로 체험
--  · 쿠폰: billing 스키마(앱에서 직접 못 읽음). 지인용 무료 쿠폰 10개 + 할인 쿠폰
--    코드는 실행할 때 무작위로 만들어진다(공개 저장소에 코드가 남지 않게).
--    실행이 끝나면 맨 아래 결과에 쿠폰 목록이 나온다.
-- 먼저 20270111000100_multi_tenant.sql 이 실행되어 있어야 한다. 다시 실행해도 안전하다.
-- =====================================================================
do $$ begin
  if to_regprocedure('public._apply_tenant_rules()') is null then
    raise exception '먼저 20270111000100_multi_tenant.sql 을 실행하세요';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 1) 모임 요금제 칸
-- ---------------------------------------------------------------------
alter table public.orgs add column if not exists plan_until timestamptz;
alter table public.orgs add column if not exists plan_note text;          -- trial / coupon / paid / operator
alter table public.orgs add column if not exists discount_percent int;
alter table public.orgs add column if not exists discount_until timestamptz;
alter table public.orgs add column if not exists discount_code text;
update public.orgs set plan = 'free' where plan is null or plan not in ('free', 'basic', 'plus');
do $$ begin
  alter table public.orgs add constraint orgs_plan_check check (plan in ('free', 'basic', 'plus'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.orgs add constraint orgs_discount_check check (discount_percent is null or discount_percent between 1 and 90);
exception when duplicate_object then null; end $$;
comment on column public.orgs.plan is '요금제: free(무료) / basic(기본) / plus(넉넉)';
comment on column public.orgs.plan_until is '유료 요금제가 끝나는 때. 비어 있으면 무기한. 지나면 무료 요금제로 돌아간다(자료는 그대로)';

-- 처음부터 있던 모임(맨 처음 모임 = 운영자 모임)은 넉넉 요금제 무기한
update public.orgs set plan = 'plus', plan_until = null, plan_note = 'operator'
 where id = (select id from public.orgs order by created_at, id limit 1) and plan_note is null;

-- 새 모임(사람이 만든 것)은 첫 30일 기본 요금제 체험
create or replace function public._org_trial()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if new.created_by is not null and new.plan = 'free' and new.plan_note is null then
    new.plan := 'basic';
    new.plan_until := now() + interval '30 days';
    new.plan_note := 'trial';
  end if;
  return new;
end
$$;
revoke all on function public._org_trial() from public, anon, authenticated;
drop trigger if exists orgs_trial on public.orgs;
create trigger orgs_trial before insert on public.orgs for each row execute function public._org_trial();

-- ---------------------------------------------------------------------
-- 2) 요금제 표와 현재 요금제
-- ---------------------------------------------------------------------
create or replace function public.plan_limits(p_plan text)
returns table (max_members int, max_photo_mb int, paid boolean)
language sql immutable set search_path = ''
as $$
  select case p_plan when 'plus' then 300 when 'basic' then 100 else 30 end,
         case p_plan when 'plus' then 20480 when 'basic' then 5120 else 500 end,
         coalesce(p_plan in ('basic', 'plus'), false)
$$;

create or replace function public.plan_label(p_plan text)
returns text language sql immutable set search_path = ''
as $$ select case p_plan when 'plus' then '넉넉' when 'basic' then '기본' else '무료' end $$;

-- 모임의 지금 요금제(기간이 끝났으면 free)
create or replace function public.org_plan_of(p_org uuid)
returns text language sql stable security definer set search_path = ''
as $$
  select coalesce((
    select case when o.plan in ('basic', 'plus') and (o.plan_until is null or o.plan_until > now())
                then o.plan else 'free' end
      from public.orgs o where o.id = p_org), 'free')
$$;
comment on function public.org_plan_of(uuid) is 'tenant:bypass 모임의 지금 요금제(orgs 는 직접 못 읽으므로)';
revoke all on function public.org_plan_of(uuid) from public, anon, authenticated;

-- 유료 기능 확인: 무료 요금제면 막는다
create or replace function public._require_paid(p_feature text, p_org uuid default null)
returns void language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (select l.paid from public.plan_limits(public.org_plan_of(coalesce(p_org, public.current_org_id()))) l) then
    raise exception '유료 요금제(기본·넉넉) 기능입니다: %. 「요금제·쿠폰」에서 요금제를 올리거나 쿠폰을 등록해 주세요.', p_feature
      using errcode = 'P0402';
  end if;
end
$$;
revoke all on function public._require_paid(text, uuid) from public, anon, authenticated;

-- 사진 사용량(바이트): 사진첩 파일은 「앨범 id/파일」 경로
create or replace function public._org_photo_bytes(p_org uuid)
returns bigint language sql stable security definer set search_path = ''
as $$
  select coalesce(sum(coalesce((o.metadata ->> 'size')::bigint, 0)), 0)::bigint
    from public.albums a
    join storage.objects o on o.bucket_id = 'photos' and o.name like a.id::text || '/%'
   where a.org_id = p_org
$$;
comment on function public._org_photo_bytes(uuid) is 'tenant:bypass 모임의 사진 사용량(storage 를 읽는다)';
revoke all on function public._org_photo_bytes(uuid) from public, anon, authenticated;

-- 화면용: 지금 모임의 요금제·사용량(회원 누구나 볼 수 있다)
create or replace function public.org_plan()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid := public._uid();
  v_org uuid := public.current_org_id();
  o public.orgs%rowtype;
  v_plan text;
  l record;
  v_members int;
begin
  if v_uid is null or v_org is null then
    return null;
  end if;
  if not exists (select 1 from public.members m
                  where m.org_id = v_org and m.user_id = v_uid and m.deleted_at is null and m.status <> 'withdrawn') then
    return null;
  end if;
  select * into o from public.orgs where id = v_org;
  v_plan := public.org_plan_of(v_org);
  select * into l from public.plan_limits(v_plan);
  select count(*) into v_members from public.members m
   where m.org_id = v_org and m.status = 'approved' and m.deleted_at is null;
  return jsonb_build_object(
    'plan', v_plan,
    'stored_plan', o.plan,
    'plan_until', o.plan_until,
    'plan_note', o.plan_note,
    'paid', l.paid,
    'members', v_members,
    'max_members', l.max_members,
    'photo_bytes', public._org_photo_bytes(v_org),
    'max_photo_bytes', l.max_photo_mb::bigint * 1048576,
    'discount_percent', case when o.discount_until is null or o.discount_until > now() then o.discount_percent end,
    'discount_until', o.discount_until);
end
$$;
comment on function public.org_plan() is 'tenant:bypass 지금 모임의 요금제와 사용량';
revoke all on function public.org_plan() from public, anon;
grant execute on function public.org_plan() to authenticated;

-- ---------------------------------------------------------------------
-- 3) 서버에서 막는 제한
-- ---------------------------------------------------------------------
-- (가) 승인 회원 수. 본인 가입(초대 링크 자동 승인 등)은 막지 않고 「승인 대기」로 둔다.
--      관리자가 승인하거나 명부에 추가할 때 한도를 넘으면 막는다.
create or replace function public._member_limit_guard()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  v_plan text;
  v_max int;
  v_now int;
begin
  if new.status <> 'approved' or new.deleted_at is not null then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.status = 'approved' and old.deleted_at is null then
    return new;
  end if;
  v_plan := public.org_plan_of(new.org_id);
  select l.max_members into v_max from public.plan_limits(v_plan) l;
  select count(*) into v_now from public.members m
   where m.org_id = new.org_id and m.status = 'approved' and m.deleted_at is null and m.id <> new.id;
  if v_now < v_max then
    return new;
  end if;
  if public._uid() is null or new.user_id = public._uid() then
    new.status := 'pending';
    new.approved_at := null;
    new.approved_by := null;
    return new;
  end if;
  raise exception '% 요금제는 승인 회원 %명까지입니다(지금 %명). 「요금제·쿠폰」에서 요금제를 올리거나 쿠폰을 등록해 주세요.',
    public.plan_label(v_plan), v_max, v_now using errcode = 'P0402';
end
$$;
comment on function public._member_limit_guard() is 'tenant:bypass 요금제 회원 수 한도(모임 전체 수를 센다)';
revoke all on function public._member_limit_guard() from public, anon, authenticated;
drop trigger if exists members_plan_limit on public.members;
create trigger members_plan_limit before insert or update of status, deleted_at on public.members
  for each row execute function public._member_limit_guard();

-- (나) 사진 용량: 다 차면 새 사진을 못 올린다(이미 올린 사진은 그대로)
create or replace function public.photo_upload_ok(p_name text)
returns boolean language plpgsql stable security definer set search_path = ''
as $$
declare
  v_org uuid;
begin
  select a.org_id into v_org from public.albums a where a.id::text = split_part(p_name, '/', 1);
  if v_org is null then
    return true;   -- 경로가 이상하면 「같은 모임만」 정책이 막는다
  end if;
  return public._org_photo_bytes(v_org)
       < (select l.max_photo_mb from public.plan_limits(public.org_plan_of(v_org)) l)::bigint * 1048576;
end
$$;
comment on function public.photo_upload_ok(text) is 'tenant:bypass 사진 용량 확인(storage 를 읽는다)';
revoke all on function public.photo_upload_ok(text) from public, anon;
grant execute on function public.photo_upload_ok(text) to authenticated;

drop policy if exists "photos: plan storage limit" on storage.objects;
create policy "photos: plan storage limit" on storage.objects
  as restrictive for insert to public
  with check (bucket_id <> 'photos' or public.photo_upload_ok(name));

-- (다) 유료 기능: 통장 엑셀 자동 매칭, 회비 확인 링크
create or replace function public._paid_insert_guard()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  perform public._require_paid(tg_argv[0], new.org_id);
  return new;
end
$$;
revoke all on function public._paid_insert_guard() from public, anon, authenticated;
drop trigger if exists transaction_imports_paid on public.transaction_imports;
create trigger transaction_imports_paid before insert on public.transaction_imports
  for each row execute function public._paid_insert_guard('통장 엑셀 자동 매칭');
drop trigger if exists dues_share_links_paid on public.dues_share_links;
create trigger dues_share_links_paid before insert on public.dues_share_links
  for each row execute function public._paid_insert_guard('회비 확인 링크');

-- (라) 유료 기능: 미납 안내 알림, 결산 보고서 — 원래 함수 앞에 확인을 붙인다
do $$
begin
  if to_regprocedure('public._paid_send_dues_reminders(int, int)') is null then
    alter function public.send_dues_reminders(int, int) rename to _paid_send_dues_reminders;
  end if;
  if to_regprocedure('public._paid_get_year_settlement(int)') is null then
    alter function public.get_year_settlement(int) rename to _paid_get_year_settlement;
  end if;
end $$;
revoke all on function public._paid_send_dues_reminders(int, int) from public, anon, authenticated;
revoke all on function public._paid_get_year_settlement(int) from public, anon, authenticated;

create or replace function public.send_dues_reminders(p_year int, p_month int default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
begin
  perform public._require_paid('미납 안내');
  return public._paid_send_dues_reminders(p_year, p_month);
end
$$;
revoke all on function public.send_dues_reminders(int, int) from public, anon;
grant execute on function public.send_dues_reminders(int, int) to authenticated;

create or replace function public.get_year_settlement(p_year int)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
begin
  perform public._require_paid('결산 보고서');
  return public._paid_get_year_settlement(p_year);
end
$$;
revoke all on function public.get_year_settlement(int) from public, anon;
grant execute on function public.get_year_settlement(int) to authenticated;

-- (마) 유료 기능: 월회비 자동 부과(앱에서 부를 때와 서버 예약 모두)
create or replace function public.ensure_auto_monthly_dues()
returns int language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_approved() then
    raise exception '승인된 회원만 쓸 수 있습니다' using errcode = '42501';
  end if;
  perform public._require_paid('월회비 자동 부과');
  return public._run_auto_monthly_dues();
end
$$;
revoke all on function public.ensure_auto_monthly_dues() from public, anon;
grant execute on function public.ensure_auto_monthly_dues() to authenticated;

create or replace function public._run_auto_monthly_dues_all()
returns int language plpgsql security definer set search_path = ''
as $$
declare
  r record;
  v_total int := 0;
  v_n int;
begin
  for r in select id from public.orgs where deleted_at is null order by created_at loop
    if public.org_plan_of(r.id) = 'free' then
      continue;   -- 무료 요금제는 자동 부과하지 않는다(손으로 부과는 된다)
    end if;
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
revoke all on function public._run_auto_monthly_dues_all() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 4) 쿠폰 (billing 스키마: 앱·회원은 직접 못 읽는다. Supabase SQL Editor 에서만 본다)
-- ---------------------------------------------------------------------
create schema if not exists billing;
revoke all on schema billing from public;

create table if not exists billing.coupons (
  code         text primary key,                -- 보여 주는 모양(예: FREE-ABCD-EFGH)
  code_key     text not null unique,            -- 비교용(대문자 영문·숫자만)
  kind         text not null check (kind in ('free', 'discount')),
  plan         text check (plan in ('basic', 'plus')),        -- 무료 쿠폰: 주는 요금제
  days         int check (days > 0),                          -- 무료 쿠폰: 며칠
  percent      int check (percent between 1 and 90),          -- 할인 쿠폰: 몇 %
  months       int check (months > 0),                        -- 할인 쿠폰: 몇 달 동안(비면 계속)
  max_uses     int check (max_uses > 0),                      -- 몇 모임까지(비면 제한 없음)
  used_count   int not null default 0,
  valid_until  timestamptz,                                   -- 이때까지 등록할 수 있다
  batch        text,
  note         text,
  disabled     boolean not null default false,
  created_at   timestamptz not null default now(),
  check ((kind = 'free' and plan is not null and days is not null) or (kind = 'discount' and percent is not null))
);
comment on table billing.coupons is '쿠폰. 새 쿠폰은 billing.add_coupon(...) 으로 만든다';

create table if not exists billing.coupon_uses (
  id       bigint generated always as identity primary key,
  code     text not null references billing.coupons (code),
  org_id   uuid not null references public.orgs (id),
  user_id  uuid,
  used_at  timestamptz not null default now(),
  unique (code, org_id)
);

create table if not exists billing.coupon_attempts (
  user_id   uuid not null,
  tried_at  timestamptz not null default now()
);
create index if not exists coupon_attempts_user_idx on billing.coupon_attempts (user_id, tried_at);

-- 헷갈리는 글자(I, O, 0, 1)를 뺀 무작위 코드: 접두어-XXXX-XXXX
create or replace function billing.random_code(p_prefix text)
returns text language plpgsql volatile set search_path = ''
as $$
declare
  a text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  b bytea := public._x_random_bytes(8);
  s text := '';
  i int;
begin
  for i in 0..7 loop
    s := s || substr(a, (get_byte(b, i) % 32) + 1, 1);
    if i = 3 then
      s := s || '-';
    end if;
  end loop;
  return upper(p_prefix) || '-' || s;
end
$$;

-- 쿠폰 만들기. 예)
--   무료 쿠폰(넉넉 1년, 1개 모임용):  select billing.add_coupon('free');
--   기본 요금제 6개월 무료:           select billing.add_coupon('free', p_plan => 'basic', p_days => 180);
--   외우기 쉬운 할인 코드(20%, 첫 1년, 50개 모임까지):
--     select billing.add_coupon('discount', 'HELLO20', p_percent => 20, p_months => 12, p_max_uses => 50);
create or replace function billing.add_coupon(
  p_kind        text,
  p_code        text default null,
  p_plan        text default 'plus',
  p_days        int default 365,
  p_percent     int default null,
  p_months      int default null,
  p_max_uses    int default 1,
  p_valid_until timestamptz default null,
  p_note        text default null,
  p_batch       text default null
)
returns text language plpgsql set search_path = ''
as $$
declare
  v_code text;
  v_key text;
begin
  if p_kind not in ('free', 'discount') then
    raise exception '쿠폰 종류는 free(무료) 또는 discount(할인)입니다';
  end if;
  v_code := upper(coalesce(nullif(trim(p_code), ''),
                           billing.random_code(case p_kind when 'free' then 'FREE' else 'SALE' end)));
  v_key := regexp_replace(v_code, '[^A-Z0-9]', '', 'g');
  if length(v_key) < 4 or v_code !~ '^[A-Z0-9-]+$' then
    raise exception '쿠폰 코드는 영문 대문자·숫자·- 로 4자 이상이어야 합니다';
  end if;
  insert into billing.coupons (code, code_key, kind, plan, days, percent, months, max_uses, valid_until, note, batch)
  values (v_code, v_key, p_kind,
          case when p_kind = 'free' then p_plan end,
          case when p_kind = 'free' then p_days end,
          case when p_kind = 'discount' then p_percent end,
          case when p_kind = 'discount' then p_months end,
          p_max_uses, p_valid_until, p_note, p_batch);
  return v_code;
end
$$;

revoke all on all tables in schema billing from public;
revoke all on all functions in schema billing from public;
do $$ begin
  execute 'revoke all on all tables in schema billing from anon, authenticated';
  execute 'revoke all on all functions in schema billing from anon, authenticated';
exception when undefined_object then null; end $$;

-- 처음 쿠폰(한 번만 만든다)
do $$
declare
  i int;
begin
  if not exists (select 1 from billing.coupons where batch = 'friends-2027') then
    for i in 1..10 loop
      perform billing.add_coupon('free', null, 'plus', 365, null, null, 1,
        '2027-12-31 23:59:59+09', '지인용: 넉넉 요금제 1년 무료 (1개 모임)', 'friends-2027');
    end loop;
  end if;
  if not exists (select 1 from billing.coupons where batch = 'sale-2027') then
    perform billing.add_coupon('discount', billing.random_code('SALE'), null, null, 30, 12, 100,
      '2027-12-31 23:59:59+09', '홍보용: 첫 1년 30% 할인 (100개 모임까지)', 'sale-2027');
  end if;
  if not exists (select 1 from billing.coupons where batch = 'early-2027') then
    perform billing.add_coupon('discount', billing.random_code('EARLY'), null, null, 50, null, 20,
      '2027-06-30 23:59:59+09', '시범 모임용: 계속 50% 할인 (20개 모임까지)', 'early-2027');
  end if;
end $$;

-- 쿠폰 목록 보기: select * from billing.coupon_list;
create or replace view billing.coupon_list as
select c.code as "쿠폰 코드",
       case c.kind when 'free' then '무료' else '할인' end as "종류",
       c.note as "내용",
       coalesce(c.max_uses::text, '제한 없음') as "쓸 수 있는 모임 수",
       c.used_count as "쓴 모임 수",
       to_char(c.valid_until at time zone 'Asia/Seoul', 'YYYY-MM-DD') as "등록 마감",
       case when c.disabled then '사용 중지' else '' end as "상태"
  from billing.coupons c
 order by c.kind desc, c.batch, c.created_at, c.code;
revoke all on billing.coupon_list from public;

-- 쿠폰 등록(모임 관리자). 틀린 번호는 1시간에 10번까지
create or replace function public.redeem_coupon(p_code text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := public._uid();
  v_org uuid := public.current_org_id();
  v_key text;
  c billing.coupons%rowtype;
  o public.orgs%rowtype;
  v_plan text;
  v_until timestamptz;
  v_msg text;
begin
  if v_uid is null or v_org is null then
    raise exception '로그인이 필요합니다' using errcode = '42501';
  end if;
  if not public.is_admin() then
    raise exception '쿠폰 등록은 관리자(총무)만 할 수 있습니다' using errcode = '42501';
  end if;
  if (select count(*) from billing.coupon_attempts a
       where a.user_id = v_uid and a.tried_at > now() - interval '1 hour') >= 10 then
    return jsonb_build_object('ok', false, 'message', '쿠폰 번호를 너무 많이 틀렸습니다. 1시간 뒤에 다시 해 주세요.');
  end if;

  v_key := regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g');
  select * into c from billing.coupons where code_key = v_key for update;
  if not found or c.disabled or v_key = '' then
    insert into billing.coupon_attempts (user_id) values (v_uid);
    return jsonb_build_object('ok', false, 'message', '없는 쿠폰 번호입니다. 다시 확인해 주세요.');
  end if;
  if c.valid_until is not null and c.valid_until < now() then
    return jsonb_build_object('ok', false, 'message', '등록 기간이 끝난 쿠폰입니다.');
  end if;
  if exists (select 1 from billing.coupon_uses u where u.code = c.code and u.org_id = v_org) then
    return jsonb_build_object('ok', false, 'message', '이 모임에서 이미 쓴 쿠폰입니다.');
  end if;
  if c.max_uses is not null and c.used_count >= c.max_uses then
    return jsonb_build_object('ok', false, 'message', '이미 다 쓴 쿠폰입니다.');
  end if;

  select * into o from public.orgs where id = v_org for update;
  if c.kind = 'free' then
    v_plan := public.org_plan_of(v_org);
    if v_plan <> 'free' and o.plan_until is null then
      return jsonb_build_object('ok', false, 'message', '이 모임은 이미 기간 제한 없는 유료 요금제입니다.');
    end if;
    if v_plan = 'plus' and c.plan = 'basic' then
      return jsonb_build_object('ok', false, 'message', '지금 쓰는 넉넉 요금제가 이 쿠폰(기본 요금제)보다 높습니다.');
    end if;
    -- 같은 요금제면 남은 기간에 더하고(체험 기간은 빼고), 다르면 지금부터
    if v_plan = c.plan and o.plan_note is distinct from 'trial' then
      v_until := greatest(o.plan_until, now()) + make_interval(days => c.days);
    else
      v_until := now() + make_interval(days => c.days);
    end if;
    update public.orgs set plan = c.plan, plan_until = v_until, plan_note = 'coupon' where id = v_org;
    v_msg := format('%s 요금제가 %s까지 무료로 적용되었습니다.', public.plan_label(c.plan),
                    to_char(v_until at time zone 'Asia/Seoul', 'YYYY-MM-DD'));
  else
    if o.discount_percent is not null and (o.discount_until is null or o.discount_until > now())
       and o.discount_percent >= c.percent then
      return jsonb_build_object('ok', false, 'message', '이미 같거나 더 큰 할인이 적용되어 있습니다.');
    end if;
    v_until := case when c.months is null then null else now() + make_interval(months => c.months) end;
    update public.orgs set discount_percent = c.percent, discount_code = c.code, discount_until = v_until where id = v_org;
    v_msg := format('유료 요금제를 결제할 때 %s%% 할인됩니다(%s).', c.percent,
                    coalesce(to_char(v_until at time zone 'Asia/Seoul', 'YYYY-MM-DD') || '까지', '기간 제한 없음'));
  end if;

  update billing.coupons set used_count = used_count + 1 where code = c.code;
  insert into billing.coupon_uses (code, org_id, user_id) values (c.code, v_org, v_uid);
  insert into public.audit_logs (org_id, actor_user_id, actor_member_id, action, table_name, record_id, new_data)
  values (v_org, v_uid, public.current_member_id(), 'COUPON', 'orgs', v_org::text,
          jsonb_build_object('kind', c.kind, 'note', c.note));
  return jsonb_build_object('ok', true, 'kind', c.kind, 'message', v_msg);
end
$$;
comment on function public.redeem_coupon(text) is 'tenant:bypass 쿠폰 등록(billing 스키마와 orgs 를 쓴다. 관리자·모임 확인은 안에서)';
revoke all on function public.redeem_coupon(text) from public, anon;
grant execute on function public.redeem_coupon(text) to authenticated;

-- 격리 규칙 적용기: 설명(comment)이 'tenant:bypass' 인 함수도 건너뛰는 최신판으로(20270112 를 건너뛴 경우 대비)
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

-- 맨 아래 결과: 쿠폰 목록(다시 보려면 select * from billing.coupon_list;)
select * from billing.coupon_list;


-- >>>>>>>>>>>>>>>>>>>> 20270115000100_beta_free.sql
-- =====================================================================
-- 베타 기간 무료 + 베타 모임 혜택(베타가 끝난 뒤 첫 1년 50% 할인)
--  · 베타 종료일까지 모든 모임이 넉넉 요금제(모든 기능, 회원 300명, 사진 20GB)로 동작한다.
--    모임에 저장된 요금제는 그대로 두고, 「지금 요금제」를 계산할 때만 넉넉으로 본다.
--  · 베타 기간에 있던·만든 모임은 「베타 종료일 + 1년」까지 50% 할인(결제할 때 적용).
--  · 쿠폰의 기간(무료 1년, 할인 1년)은 베타가 끝난 다음 날부터 센다(베타 기간에 깎이지 않게).
--  · 베타 종료일 바꾸기(Supabase SQL Editor):
--      update billing.settings set beta_until = '2027-10-01 00:00+09';   -- 9월 30일까지
--    (값은 「이 시각이 되면 끝」. 베타를 바로 끝내려면 now())
-- 먼저 20270114000100_plans_and_coupons.sql 이 실행되어 있어야 한다. 다시 실행해도 안전하다.
-- =====================================================================
do $$ begin
  if to_regprocedure('public.redeem_coupon(text)') is null then
    raise exception '먼저 20270114000100_plans_and_coupons.sql 을 실행하세요';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 1) 베타 종료일(한 곳에서만 정한다)
-- ---------------------------------------------------------------------
create table if not exists billing.settings (
  id          boolean primary key default true check (id),
  beta_until  timestamptz                       -- 이 시각이 되면 베타 끝(비우면 베타 없음)
);
insert into billing.settings (id, beta_until) values (true, '2027-07-01 00:00+09')
on conflict (id) do nothing;
comment on table billing.settings is '서비스 설정(한 줄). beta_until: 베타 무료가 끝나는 시각';

create or replace function public._beta_until()
returns timestamptz language sql stable security definer set search_path = ''
as $$ select s.beta_until from billing.settings s where s.id $$;
comment on function public._beta_until() is 'tenant:bypass 베타 종료 시각(billing.settings)';
revoke all on function public._beta_until() from public, anon, authenticated;

create or replace function public._in_beta()
returns boolean language sql stable security definer set search_path = ''
as $$ select coalesce(public._beta_until() > now(), false) $$;
comment on function public._in_beta() is 'tenant:bypass 지금 베타 기간인가';
revoke all on function public._in_beta() from public, anon, authenticated;

-- 쿠폰 기간을 세기 시작하는 때: 베타 중이면 베타가 끝나는 때, 아니면 지금
create or replace function public._paid_start()
returns timestamptz language sql stable security definer set search_path = ''
as $$ select greatest(now(), coalesce(public._beta_until(), now())) $$;
comment on function public._paid_start() is 'tenant:bypass 쿠폰 기간 시작 시각';
revoke all on function public._paid_start() from public, anon, authenticated;

-- 누구나(로그인 전 소개 화면 포함) 볼 수 있는 베타 안내
create or replace function public.beta_info()
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'active', public._in_beta(),
    'beta_until', public._beta_until(),
    'last_day', to_char((public._beta_until() at time zone 'Asia/Seoul') - interval '1 second', 'YYYY-MM-DD'),
    'discount_percent', 50,
    'discount_months', 12)
$$;
comment on function public.beta_info() is 'tenant:bypass 베타 기간 안내(공개)';
revoke all on function public.beta_info() from public;
grant execute on function public.beta_info() to anon, authenticated;

-- ---------------------------------------------------------------------
-- 2) 지금 요금제: 베타 중이면 모두 넉넉
-- ---------------------------------------------------------------------
-- 저장된 요금제 기준(베타 무시) — 쿠폰 계산용
create or replace function public._org_stored_plan_of(p_org uuid)
returns text language sql stable security definer set search_path = ''
as $$
  select coalesce((
    select case when o.plan in ('basic', 'plus') and (o.plan_until is null or o.plan_until > now())
                then o.plan else 'free' end
      from public.orgs o where o.id = p_org), 'free')
$$;
comment on function public._org_stored_plan_of(uuid) is 'tenant:bypass 모임에 저장된 요금제(베타 무시)';
revoke all on function public._org_stored_plan_of(uuid) from public, anon, authenticated;

create or replace function public.org_plan_of(p_org uuid)
returns text language sql stable security definer set search_path = ''
as $$
  select case when public._in_beta() and exists (select 1 from public.orgs o where o.id = p_org)
              then 'plus' else public._org_stored_plan_of(p_org) end
$$;
comment on function public.org_plan_of(uuid) is 'tenant:bypass 모임의 지금 요금제(베타 중이면 넉넉)';
revoke all on function public.org_plan_of(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) 베타 모임 혜택: 베타 종료 + 1년까지 50% 할인
-- ---------------------------------------------------------------------
create or replace function public._beta_discount_better(p_percent int, p_until timestamptz)
returns boolean language sql stable security definer set search_path = ''
as $$
  -- 지금 할인보다 베타 혜택(50%, 베타 종료 + 1년)이 나은가
  select p_percent is null
      or (p_until is not null and p_until <= now())
      or p_percent < 50
      or (p_percent = 50 and p_until is not null and p_until < public._beta_until() + interval '1 year')
$$;
comment on function public._beta_discount_better(int, timestamptz) is 'tenant:bypass 베타 혜택이 지금 할인보다 나은가';
revoke all on function public._beta_discount_better(int, timestamptz) from public, anon, authenticated;

-- 이미 있는 모임(운영자 모임 빼고)
update public.orgs o
   set discount_percent = 50,
       discount_until = public._beta_until() + interval '1 year',
       discount_code = 'BETA'
 where public._in_beta()
   and o.plan_note is distinct from 'operator'
   and public._beta_discount_better(o.discount_percent, o.discount_until);

-- 새 모임: 30일 체험(그대로) + 베타 중이면 베타 혜택
create or replace function public._org_trial()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if new.created_by is not null and new.plan = 'free' and new.plan_note is null then
    new.plan := 'basic';
    new.plan_until := now() + interval '30 days';
    new.plan_note := 'trial';
  end if;
  if new.created_by is not null and public._in_beta()
     and public._beta_discount_better(new.discount_percent, new.discount_until) then
    new.discount_percent := 50;
    new.discount_until := public._beta_until() + interval '1 year';
    new.discount_code := 'BETA';
  end if;
  return new;
end
$$;
revoke all on function public._org_trial() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 4) 화면용 요금제 정보: 베타 정보를 더한다
-- ---------------------------------------------------------------------
create or replace function public.org_plan()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid := public._uid();
  v_org uuid := public.current_org_id();
  o public.orgs%rowtype;
  v_plan text;
  l record;
  v_members int;
begin
  if v_uid is null or v_org is null then
    return null;
  end if;
  if not exists (select 1 from public.members m
                  where m.org_id = v_org and m.user_id = v_uid and m.deleted_at is null and m.status <> 'withdrawn') then
    return null;
  end if;
  select * into o from public.orgs where id = v_org;
  v_plan := public.org_plan_of(v_org);
  select * into l from public.plan_limits(v_plan);
  select count(*) into v_members from public.members m
   where m.org_id = v_org and m.status = 'approved' and m.deleted_at is null;
  return jsonb_build_object(
    'plan', v_plan,
    'stored_plan', o.plan,
    'plan_until', o.plan_until,
    'plan_note', o.plan_note,
    'paid', l.paid,
    'members', v_members,
    'max_members', l.max_members,
    'photo_bytes', public._org_photo_bytes(v_org),
    'max_photo_bytes', l.max_photo_mb::bigint * 1048576,
    'discount_percent', case when o.discount_until is null or o.discount_until > now() then o.discount_percent end,
    'discount_until', o.discount_until,
    'discount_code', case when o.discount_code = 'BETA' then 'BETA' end,
    'beta', public._in_beta(),
    'beta_until', case when public._in_beta() then public._beta_until() end,
    'after_beta_plan', public._org_stored_plan_of(v_org));
end
$$;
comment on function public.org_plan() is 'tenant:bypass 지금 모임의 요금제와 사용량';
revoke all on function public.org_plan() from public, anon;
grant execute on function public.org_plan() to authenticated;

-- ---------------------------------------------------------------------
-- 5) 쿠폰: 기간은 베타가 끝난 뒤부터 센다. 같은 %면 더 긴 할인으로 바꿀 수 있다
-- ---------------------------------------------------------------------
create or replace function public.redeem_coupon(p_code text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := public._uid();
  v_org uuid := public.current_org_id();
  v_key text;
  c billing.coupons%rowtype;
  o public.orgs%rowtype;
  v_plan text;
  v_start timestamptz := public._paid_start();
  v_until timestamptz;
  v_active boolean;
  v_msg text;
begin
  if v_uid is null or v_org is null then
    raise exception '로그인이 필요합니다' using errcode = '42501';
  end if;
  if not public.is_admin() then
    raise exception '쿠폰 등록은 관리자(총무)만 할 수 있습니다' using errcode = '42501';
  end if;
  if (select count(*) from billing.coupon_attempts a
       where a.user_id = v_uid and a.tried_at > now() - interval '1 hour') >= 10 then
    return jsonb_build_object('ok', false, 'message', '쿠폰 번호를 너무 많이 틀렸습니다. 1시간 뒤에 다시 해 주세요.');
  end if;

  v_key := regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g');
  select * into c from billing.coupons where code_key = v_key for update;
  if not found or c.disabled or v_key = '' then
    insert into billing.coupon_attempts (user_id) values (v_uid);
    return jsonb_build_object('ok', false, 'message', '없는 쿠폰 번호입니다. 다시 확인해 주세요.');
  end if;
  if c.valid_until is not null and c.valid_until < now() then
    return jsonb_build_object('ok', false, 'message', '등록 기간이 끝난 쿠폰입니다.');
  end if;
  if exists (select 1 from billing.coupon_uses u where u.code = c.code and u.org_id = v_org) then
    return jsonb_build_object('ok', false, 'message', '이 모임에서 이미 쓴 쿠폰입니다.');
  end if;
  if c.max_uses is not null and c.used_count >= c.max_uses then
    return jsonb_build_object('ok', false, 'message', '이미 다 쓴 쿠폰입니다.');
  end if;

  select * into o from public.orgs where id = v_org for update;
  if c.kind = 'free' then
    v_plan := public._org_stored_plan_of(v_org);
    if v_plan <> 'free' and o.plan_until is null then
      return jsonb_build_object('ok', false, 'message', '이 모임은 이미 기간 제한 없는 유료 요금제입니다.');
    end if;
    if v_plan = 'plus' and c.plan = 'basic' and o.plan_note is distinct from 'trial' then
      return jsonb_build_object('ok', false, 'message', '지금 쓰는 넉넉 요금제가 이 쿠폰(기본 요금제)보다 높습니다.');
    end if;
    -- 같은 요금제면 남은 기간에 더하고(체험 기간은 빼고), 다르면 시작 시각(베타 중이면 베타 종료)부터
    if v_plan = c.plan and o.plan_note is distinct from 'trial' then
      v_until := greatest(o.plan_until, v_start) + make_interval(days => c.days);
    else
      v_until := v_start + make_interval(days => c.days);
    end if;
    update public.orgs set plan = c.plan, plan_until = v_until, plan_note = 'coupon' where id = v_org;
    v_msg := format('%s 요금제가 %s까지 무료로 적용되었습니다.', public.plan_label(c.plan),
                    to_char(v_until at time zone 'Asia/Seoul', 'YYYY-MM-DD'));
    if public._in_beta() then
      v_msg := v_msg || ' (베타 기간이 끝난 다음 날부터 기간을 셉니다)';
    end if;
  else
    v_until := case when c.months is null then null else v_start + make_interval(months => c.months) end;
    v_active := o.discount_percent is not null and (o.discount_until is null or o.discount_until > now());
    if v_active and (o.discount_percent > c.percent
                     or (o.discount_percent = c.percent
                         and (o.discount_until is null or (v_until is not null and o.discount_until >= v_until)))) then
      return jsonb_build_object('ok', false, 'message', '이미 같거나 더 큰 할인이 적용되어 있습니다.');
    end if;
    update public.orgs set discount_percent = c.percent, discount_code = c.code, discount_until = v_until where id = v_org;
    v_msg := format('유료 요금제를 결제할 때 %s%% 할인됩니다(%s).', c.percent,
                    coalesce(to_char(v_until at time zone 'Asia/Seoul', 'YYYY-MM-DD') || '까지', '기간 제한 없음'));
  end if;

  update billing.coupons set used_count = used_count + 1 where code = c.code;
  insert into billing.coupon_uses (code, org_id, user_id) values (c.code, v_org, v_uid);
  insert into public.audit_logs (org_id, actor_user_id, actor_member_id, action, table_name, record_id, new_data)
  values (v_org, v_uid, public.current_member_id(), 'COUPON', 'orgs', v_org::text,
          jsonb_build_object('kind', c.kind, 'note', c.note));
  return jsonb_build_object('ok', true, 'kind', c.kind, 'message', v_msg);
end
$$;
comment on function public.redeem_coupon(text) is 'tenant:bypass 쿠폰 등록(billing 스키마와 orgs 를 쓴다. 관리자·모임 확인은 안에서)';
revoke all on function public.redeem_coupon(text) from public, anon;
grant execute on function public.redeem_coupon(text) to authenticated;

select public._apply_tenant_rules();

-- 결과: 베타 종료일과 혜택을 받은 모임 수
select to_char((s.beta_until at time zone 'Asia/Seoul') - interval '1 second', 'YYYY-MM-DD') as "베타 마지막 날",
       (select count(*) from public.orgs where discount_code = 'BETA') as "베타 혜택 모임 수"
  from billing.settings s;


commit;

select '설치 완료: 테이블 ' || count(*) || '개' as result from pg_tables where schemaname = 'public';
