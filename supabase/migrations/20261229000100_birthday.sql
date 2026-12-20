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
