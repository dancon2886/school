-- =====================================================================
-- 회원 초대 링크
--
-- 관리자가 초대 링크(QR)를 만들어 단톡방·총회에 올린다.
--   https://(사이트)/join/초대코드  → 모임 이름이 보이는 가입 화면
-- · 「바로 승인」을 켠 링크로 가입하면 운영진 승인 없이 바로 회원이 된다(기본: 끔)
-- · 기한·최대 인원을 정할 수 있고, 언제든 「링크 끊기」로 막는다
-- · 링크가 끊겼거나 만료돼도 가입은 되며, 그때는 평소처럼 승인 대기로 들어간다
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.org_settings') is null then
    raise exception '먼저 20261221000100_org_settings.sql 을 실행하세요';
  end if;
end $$;

create table if not exists public.member_invites (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique check (code ~ '^[a-z0-9]{8,32}$'),
  label         text check (label is null or char_length(label) <= 50),
  auto_approve  boolean not null default false,
  expires_at    timestamptz,
  max_uses      integer check (max_uses is null or max_uses between 1 and 10000),
  use_count     integer not null default 0,
  created_by    uuid references public.members(id) on delete set null,
  created_at    timestamptz not null default now(),
  revoked_at    timestamptz
);
comment on table public.member_invites is '회원 초대 링크 — 코드는 관리자만 본다';

alter table public.member_invites enable row level security;
drop policy if exists member_invites_select on public.member_invites;
create policy member_invites_select on public.member_invites
  for select to authenticated using ((select public.is_admin()));
-- 쓰기 정책 없음: 아래 함수로만

drop trigger if exists zz_audit on public.member_invites;
create trigger zz_audit after insert or update or delete on public.member_invites
  for each row execute function public.audit_row_change();

alter table public.members
  add column if not exists joined_invite_id uuid references public.member_invites(id) on delete set null;
comment on column public.members.joined_invite_id is '가입할 때 쓴 초대 링크';

-- 링크를 지금 쓸 수 있나
create or replace function public._invite_usable(i public.member_invites)
returns boolean
language sql stable set search_path = ''
as $$ select i.revoked_at is null and (i.expires_at is null or i.expires_at > now()) and (i.max_uses is null or i.use_count < i.max_uses) $$;

-- 만들기 (관리자)
create or replace function public.create_member_invite(p_label text default null, p_auto_approve boolean default false,
                                                       p_days integer default 30, p_max_uses integer default null)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_code text := '';
  v_chars constant text := 'abcdefghjkmnpqrstuvwxyz23456789';
  v_bytes bytea;
begin
  if not public.is_admin() then
    raise exception '초대 링크는 관리자만 만들 수 있습니다.' using errcode = '42501';
  end if;
  if p_days is not null and (p_days < 1 or p_days > 365) then
    raise exception '기한은 1~365일로 정해 주세요.';
  end if;
  if p_max_uses is not null and (p_max_uses < 1 or p_max_uses > 10000) then
    raise exception '최대 인원이 올바르지 않습니다.';
  end if;
  v_bytes := extensions.gen_random_bytes(10);
  for k in 0..9 loop
    v_code := v_code || substr(v_chars, 1 + (get_byte(v_bytes, k) % length(v_chars)), 1);
  end loop;
  insert into public.member_invites (code, label, auto_approve, expires_at, max_uses, created_by)
  values (v_code, nullif(btrim(coalesce(p_label, '')), ''), coalesce(p_auto_approve, false),
          case when p_days is null then null else now() + make_interval(days => p_days) end,
          p_max_uses, public.current_member_id());
  return v_code;
end $$;

-- 끊기 (관리자)
create or replace function public.revoke_member_invite(p_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception '초대 링크는 관리자만 끊을 수 있습니다.' using errcode = '42501';
  end if;
  update public.member_invites set revoked_at = coalesce(revoked_at, now()) where id = p_id;
  if not found then raise exception '초대 링크를 찾을 수 없습니다.'; end if;
end $$;

-- 가입 화면용 (로그인 없이): 모임 이름과 링크 상태만
create or replace function public.get_member_invite(p_code text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  i public.member_invites;
  o public.org_settings;
begin
  select * into o from public.org_settings limit 1;
  select * into i from public.member_invites where code = lower(btrim(coalesce(p_code, '')));
  if i.id is null or not public._invite_usable(i) then
    return jsonb_build_object('valid', false, 'org_name', o.org_name);
  end if;
  return jsonb_build_object(
    'valid', true,
    'org_name', o.org_name,
    'org_type', o.org_type,
    'auto_approve', i.auto_approve,
    'expires_at', i.expires_at
  );
end $$;

-- 가입 직후(회원 행이 생긴 다음): 초대 코드가 맞으면 기록하고, 바로 승인 링크면 승인
create or replace function public.apply_member_invite()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_code text := lower(btrim(coalesce(new.raw_user_meta_data ->> 'invite_code', '')));
  v_member uuid;
  v_invite uuid;
  v_auto boolean;
  v_by uuid;
begin
  if v_code = '' then return new; end if;
  select id into v_member from public.members where user_id = new.id and status = 'pending' and deleted_at is null;
  if v_member is null then return new; end if;

  update public.member_invites i
     set use_count = i.use_count + 1
   where i.code = v_code and public._invite_usable(i)
  returning i.id, i.auto_approve, i.created_by into v_invite, v_auto, v_by;
  if v_invite is null then return new; end if;   -- 끊긴·만료 링크: 평소처럼 승인 대기

  perform set_config('app.member_rpc', 'on', true);
  update public.members
     set joined_invite_id = v_invite,
         status      = case when v_auto then 'approved' else status end,
         approved_at = case when v_auto then now() else approved_at end,
         approved_by = case when v_auto then v_by else approved_by end
   where id = v_member;
  perform set_config('app.member_rpc', 'off', true);

  if v_auto then
    insert into public.membership_roles (member_id, role, granted_by)
    values (v_member, 'member', v_by)
    on conflict (member_id) do nothing;
    insert into public.notifications (member_id, title, body, link)
    values (v_member, '가입을 환영합니다', '초대 링크로 가입되어 바로 모든 메뉴를 쓸 수 있습니다.', '/');
  end if;
  return new;
exception when others then
  -- 초대 처리에 문제가 있어도 가입 자체는 막지 않는다(승인 대기로 남음)
  return new;
end $$;

-- on_auth_user_created(회원 행 만들기) 다음에 돌도록 이름 순서를 맞춘다
drop trigger if exists on_auth_user_invite on auth.users;
create trigger on_auth_user_invite
  after insert on auth.users
  for each row execute function public.apply_member_invite();

revoke all on function public._invite_usable(public.member_invites) from public, anon, authenticated;
revoke all on function public.apply_member_invite() from public, anon, authenticated;
revoke all on function public.create_member_invite(text, boolean, integer, integer) from public, anon;
revoke all on function public.revoke_member_invite(uuid) from public, anon;
grant execute on function public.create_member_invite(text, boolean, integer, integer) to authenticated;
grant execute on function public.revoke_member_invite(uuid) to authenticated;
grant execute on function public.get_member_invite(text) to anon, authenticated;

select '회원 초대 링크 설치 완료' as result;
