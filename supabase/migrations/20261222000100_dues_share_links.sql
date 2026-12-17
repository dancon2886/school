-- =====================================================================
-- 업데이트: 링크로 내 회비 납부 현황 보기 (회원은 가입·로그인 없이)
-- ---------------------------------------------------------------------
-- 총무가 회원별 링크를 만들어 카톡 등으로 보내면, 그 회원은 링크만 눌러
-- 자기 회비 납부 현황을 본다.
--  · 링크 주소의 열쇠(토큰)는 추측할 수 없는 무작위 값이고, DB 에는
--    열쇠의 지문(SHA-256)만 저장한다(DB 를 봐도 링크를 만들 수 없음).
--  · 새로 만들면 예전 링크는 바로 끊긴다. 관리자가 언제든 끊을 수 있다.
--  · 1년이 지나면 저절로 끊긴다. 탈퇴하면 링크도 지워진다.
--  · 링크 화면에는 이름을 가려서(홍*동) 보여 주고, 계좌번호·연락처는 없다.
-- 20261220000100_monthly_dues_and_reports.sql 을 먼저 실행해야 한다.
-- 이 파일은 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'dues_types' and column_name = 'billing_cycle') then
    raise exception '먼저 20261220000100_monthly_dues_and_reports.sql(월회비·통계)을 실행한 뒤 이 파일을 실행하세요.';
  end if;
end
$$;

create table if not exists public.dues_share_links (
  id            uuid primary key default gen_random_uuid(),
  member_id     uuid not null references public.members (id) on delete cascade,
  token_hash    text not null unique,
  created_by    uuid references public.members (id),
  created_at    timestamptz not null default now(),
  expires_at    timestamptz not null default now() + interval '1 year',
  revoked_at    timestamptz,
  last_used_at  timestamptz,
  use_count     int not null default 0
);
comment on table public.dues_share_links is '회원별 "내 회비 납부 현황" 공유 링크. 토큰 원문은 저장하지 않고 SHA-256 지문만 저장';
create index if not exists dues_share_links_member_idx on public.dues_share_links (member_id) where revoked_at is null;

alter table public.dues_share_links enable row level security;

drop trigger if exists zz_audit on public.dues_share_links;
create trigger zz_audit after insert or update or delete on public.dues_share_links
  for each row execute function public.audit_row_change();

-- 조회: 관리자(전체)와 본인(자기 링크가 있는지). 만들기·끊기는 아래 함수로만
drop policy if exists dues_share_links_select on public.dues_share_links;
create policy dues_share_links_select on public.dues_share_links
  for select to authenticated
  using ((select public.is_admin()) or member_id = (select public.current_member_id()));

-- ---------------------------------------------------------------------
-- 링크 만들기: 관리자 또는 본인. 예전 링크는 끊고 새 열쇠를 한 번만 돌려준다
-- ---------------------------------------------------------------------
create or replace function public.create_dues_link(p_member_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_token text;
begin
  if not (public.is_admin() or (public.is_approved() and p_member_id = public.current_member_id())) then
    raise exception '관리자 또는 본인만 납부 현황 링크를 만들 수 있습니다.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.members
                  where id = p_member_id and status = 'approved' and deleted_at is null) then
    raise exception '승인된 회원에게만 링크를 만들 수 있습니다.' using errcode = 'P0001';
  end if;

  update public.dues_share_links set revoked_at = now()
   where member_id = p_member_id and revoked_at is null;

  -- 144비트 무작위 → 주소에 쓰기 좋은 24글자
  v_token := translate(encode(extensions.gen_random_bytes(18), 'base64'), '+/', '-_');
  insert into public.dues_share_links (member_id, token_hash, created_by)
  values (p_member_id, encode(extensions.digest(v_token, 'sha256'), 'hex'), public.current_member_id());
  return v_token;
end
$$;

-- ---------------------------------------------------------------------
-- 링크 끊기: 관리자 또는 본인
-- ---------------------------------------------------------------------
create or replace function public.revoke_dues_link(p_member_id uuid)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare v_count int;
begin
  if not (public.is_admin() or (public.is_approved() and p_member_id = public.current_member_id())) then
    raise exception '관리자 또는 본인만 링크를 끊을 수 있습니다.' using errcode = '42501';
  end if;
  update public.dues_share_links set revoked_at = now()
   where member_id = p_member_id and revoked_at is null;
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

-- ---------------------------------------------------------------------
-- 링크로 보기(로그인 없이): 올해 회비 전체 + 지난해 미납만.
-- 잘못된·끊긴·만료된 링크는 모두 같은 오류(어느 쪽인지 알려 주지 않음)
-- ---------------------------------------------------------------------
create or replace function public.get_dues_by_link(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link public.dues_share_links%rowtype;
  v_member public.members%rowtype;
  v_year int := extract(year from now() at time zone 'Asia/Seoul')::int;
  v_org text := '우리 모임';
  v_items jsonb;
begin
  if p_token is null or length(p_token) < 20 or length(p_token) > 64 then
    raise exception '링크가 올바르지 않거나 만료되었습니다. 총무에게 새 링크를 요청하세요.' using errcode = 'P0002';
  end if;

  select * into v_link from public.dues_share_links
   where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
     and revoked_at is null and expires_at > now();
  if not found then
    raise exception '링크가 올바르지 않거나 만료되었습니다. 총무에게 새 링크를 요청하세요.' using errcode = 'P0002';
  end if;

  select * into v_member from public.members
   where id = v_link.member_id and status = 'approved' and deleted_at is null;
  if not found then
    raise exception '링크가 올바르지 않거나 만료되었습니다. 총무에게 새 링크를 요청하세요.' using errcode = 'P0002';
  end if;

  update public.dues_share_links
     set last_used_at = now(), use_count = use_count + 1
   where id = v_link.id;

  if to_regclass('public.org_settings') is not null then
    execute 'select org_name from public.org_settings limit 1' into v_org;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'type_name', dt.name, 'billing_cycle', dt.billing_cycle, 'sort_order', dt.sort_order,
           'fiscal_year', a.fiscal_year, 'period_label', a.period_label,
           'amount', a.amount, 'paid_amount', a.paid_amount, 'status', a.status, 'due_date', a.due_date)
         order by a.fiscal_year, dt.sort_order, a.period_label), '[]')
    into v_items
    from public.dues_assessments a
    join public.dues_types dt on dt.id = a.dues_type_id
   where a.member_id = v_member.id and a.deleted_at is null
     and (a.fiscal_year = v_year or (a.fiscal_year < v_year and a.status in ('unpaid', 'partial')));

  return jsonb_build_object(
    'org_name', coalesce(v_org, '우리 모임'),
    'member_name', public.mask_name(v_member.name),
    'year', v_year,
    'items', v_items,
    'expires_at', v_link.expires_at,
    'generated_at', now());
end
$$;

-- 탈퇴하면 링크도 지운다
create or replace function public.dues_share_links_on_withdraw()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.status = 'withdrawn' and old.status is distinct from 'withdrawn' then
    delete from public.dues_share_links where member_id = new.id;
  end if;
  return new;
end
$$;
drop trigger if exists dues_share_links_on_withdraw on public.members;
create trigger dues_share_links_on_withdraw after update of status on public.members
  for each row execute function public.dues_share_links_on_withdraw();

revoke execute on function public.create_dues_link(uuid) from public, anon;
revoke execute on function public.revoke_dues_link(uuid) from public, anon;
revoke execute on function public.get_dues_by_link(text) from public;
revoke execute on function public.dues_share_links_on_withdraw() from public, anon, authenticated;
grant execute on function public.create_dues_link(uuid) to authenticated;
grant execute on function public.revoke_dues_link(uuid) to authenticated;
grant execute on function public.get_dues_by_link(text) to anon, authenticated;

select '납부 현황 링크 기능 설치 완료' as result;
