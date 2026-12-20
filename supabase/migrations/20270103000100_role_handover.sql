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
