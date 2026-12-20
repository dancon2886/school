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
