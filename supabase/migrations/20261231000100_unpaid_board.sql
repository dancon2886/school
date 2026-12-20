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
