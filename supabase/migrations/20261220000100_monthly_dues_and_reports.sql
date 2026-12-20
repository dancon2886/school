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
