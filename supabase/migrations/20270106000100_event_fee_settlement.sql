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
