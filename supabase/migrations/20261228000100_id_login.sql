-- =====================================================================
-- 아이디로 가입 (이메일 없이)
--
-- 일반 회원은 이메일 대신 '아이디 + 비밀번호'로 가입할 수 있다.
-- 앱이 아이디를 '<아이디>@members.invalid' 꼴의 로그인용 주소로 바꿔
-- Supabase 로그인에 넘긴다. (.invalid 는 실제로 존재할 수 없는 주소라
-- 메일이 어디로도 가지 않는다.)
--
-- 이 방식에는 Supabase 설정 Authentication → Sign In / Providers → Email 의
-- "Confirm email" 을 꺼야 한다. (확인 메일을 보낼 곳이 없기 때문)
--
-- 아이디 회원은 비밀번호를 잊어도 메일로 찾을 수 없으므로
-- 관리자가 '임시 비밀번호'를 만들어 알려주는 기능을 둔다.
--   · 일반 회원 → 관리자 누구나 / 운영진 계정 → 최고관리자만
--   · 이메일로 가입한 계정은 대상이 아니다(로그인 화면의 '비밀번호 찾기' 사용)
--   · 본인 계정은 대상이 아니다(내 정보 → 비밀번호 바꾸기 사용)
--   · 누가 언제 했는지 감사 로그에 남긴다(비밀번호 자체는 남기지 않음)
-- =====================================================================

do $$
begin
  if to_regprocedure('public.handle_new_user()') is null then
    raise exception '먼저 앞의 설치 파일(20261217~)을 실행하세요.';
  end if;
end $$;

create or replace function public.is_id_login_email(p_email text)
returns boolean
language sql immutable set search_path = ''
as $$ select coalesce(lower(p_email) like '%@members.invalid', false) $$;

create or replace function public.admin_reset_password(p_member_id uuid)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_user_id uuid;
  v_status text;
  v_email text;
  v_role public.app_role;
  v_chars constant text := 'abcdefghjkmnpqrstuvwxyz23456789';  -- 헷갈리는 i l o 0 1 제외
  v_bytes bytea := extensions.gen_random_bytes(8);
  v_pw text := '';
  i int;
begin
  if not public.is_admin() then
    raise exception '관리자만 비밀번호를 초기화할 수 있습니다.' using errcode = '42501';
  end if;

  select m.user_id, m.status::text, u.email, coalesce(r.role, 'member'::public.app_role)
    into v_user_id, v_status, v_email, v_role
    from public.members m
    join auth.users u on u.id = m.user_id
    left join public.membership_roles r on r.member_id = m.id
   where m.id = p_member_id and m.deleted_at is null;

  if v_user_id is null or v_status = 'withdrawn' then
    raise exception '로그인 계정이 있는 회원이 아닙니다.' using errcode = 'P0001';
  end if;
  if v_user_id = auth.uid() then
    raise exception '본인 비밀번호는 내 정보 → 비밀번호 바꾸기에서 바꾸세요.' using errcode = 'P0001';
  end if;
  if not public.is_id_login_email(v_email) then
    raise exception '이메일로 가입한 회원입니다. 로그인 화면의 「비밀번호 찾기」로 직접 바꿀 수 있습니다.' using errcode = 'P0001';
  end if;
  if v_role <> 'member' and not public.is_super_admin() then
    raise exception '운영진 계정의 비밀번호는 최고관리자만 초기화할 수 있습니다.' using errcode = '42501';
  end if;

  for i in 0..7 loop
    v_pw := v_pw || substr(v_chars, 1 + (get_byte(v_bytes, i) % length(v_chars)), 1);
  end loop;

  update auth.users
     set encrypted_password = extensions.crypt(v_pw, extensions.gen_salt('bf')),
         updated_at = now()
   where id = v_user_id;

  insert into public.audit_logs
    (actor_user_id, actor_member_id, actor_role, action, table_name, record_id, new_data)
  values
    (auth.uid(), public.current_member_id(), public.current_app_role(),
     'PASSWORD_RESET', 'members', p_member_id::text, jsonb_build_object('note', '관리자가 임시 비밀번호 발급'));

  return v_pw;
end
$$;

revoke all on function public.admin_reset_password(uuid) from public, anon;
grant execute on function public.admin_reset_password(uuid) to authenticated;

select '아이디 가입 설치 완료' as result;
