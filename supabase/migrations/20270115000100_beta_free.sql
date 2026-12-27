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
