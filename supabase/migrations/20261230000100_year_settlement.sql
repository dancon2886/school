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
