-- =====================================================================
-- 업데이트: 카카오 로그인
-- ---------------------------------------------------------------------
-- 카카오로 처음 로그인하면 Supabase 가 auth.users 에 계정을 만든다.
-- 이때는 개인정보 동의·이름·기수 등을 받을 수 없으므로 회원 행을 바로 만들지 않고,
-- 앱의 「가입 마무리」 화면에서 동의를 받은 뒤 complete_social_signup 으로 '승인 대기' 회원을 만든다.
-- 이메일 가입은 지금처럼 동의가 없으면 거부한다.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_provider text := coalesce(new.raw_app_meta_data ->> 'provider', 'email');
begin
  if coalesce(meta ->> 'privacy_consent', '') <> 'true' then
    -- 카카오 등 소셜 로그인: 동의는 앱의 「가입 마무리」 화면에서 받는다(회원 행은 그때 만든다)
    if v_provider not in ('email', 'phone') then
      return new;
    end if;
    raise exception '개인정보 수집·이용 동의가 필요합니다.' using errcode = 'P0001';
  end if;

  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (user_id, name, email, phone, cohort, class_name, status, privacy_consent_at, privacy_consent_version)
  values (
    new.id,
    coalesce(nullif(btrim(meta ->> 'name'), ''), split_part(new.email, '@', 1)),
    new.email,
    nullif(btrim(meta ->> 'phone'), ''),
    nullif(btrim(meta ->> 'cohort'), ''),
    nullif(btrim(meta ->> 'class_name'), ''),
    'pending',
    now(),
    coalesce(nullif(meta ->> 'privacy_consent_version', ''), 'v1')
  );
  perform set_config('app.member_rpc', 'off', true);
  return new;
end
$$;

-- ---------------------------------------------------------------------
-- 소셜 로그인 후 가입 마무리: 동의 + 이름 등 → 승인 대기 회원
-- ---------------------------------------------------------------------
create or replace function public.complete_social_signup(
  p_name text,
  p_privacy_consent boolean,
  p_consent_version text default null,
  p_phone text default null,
  p_cohort text default null,
  p_class_name text default null
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_name text := btrim(coalesce(p_name, ''));
  v_id uuid;
begin
  if v_uid is null then
    raise exception '로그인이 필요합니다.' using errcode = '42501';
  end if;
  if p_privacy_consent is not true then
    raise exception '개인정보 수집·이용 동의가 필요합니다.' using errcode = 'P0001';
  end if;
  if length(v_name) not between 1 and 30 then
    raise exception '이름을 정확히 입력하세요.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.members where user_id = v_uid) then
    raise exception '이미 가입 신청을 했습니다.' using errcode = 'P0001';
  end if;

  select nullif(btrim(u.email), '') into v_email from auth.users u where u.id = v_uid;

  perform set_config('app.member_rpc', 'on', true);
  insert into public.members
    (user_id, name, email, phone, cohort, class_name, status, privacy_consent_at, privacy_consent_version)
  values (
    v_uid, v_name, v_email,
    nullif(btrim(left(p_phone, 30)), ''),
    nullif(btrim(left(p_cohort, 30)), ''),
    nullif(btrim(left(p_class_name, 30)), ''),
    'pending', now(),
    coalesce(nullif(left(p_consent_version, 40), ''), 'v1')
  )
  returning id into v_id;
  perform set_config('app.member_rpc', 'off', true);
  return v_id;
end
$$;

revoke execute on function public.complete_social_signup(text, boolean, text, text, text, text) from public, anon;
grant execute on function public.complete_social_signup(text, boolean, text, text, text, text) to authenticated;

select '카카오 로그인 설치 완료' as result;
