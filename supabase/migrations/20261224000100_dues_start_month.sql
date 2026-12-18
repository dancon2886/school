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
