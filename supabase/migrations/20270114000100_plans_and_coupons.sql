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
