-- =====================================================================
-- 업데이트: 큰 글씨(어르신 모드) 기본값
-- ---------------------------------------------------------------------
-- 큰 글씨는 각자 휴대폰에서 고른다(서버에 저장하지 않음).
-- 이 설정은 "아직 고르지 않은 회원에게 처음부터 큰 글씨로 보여 줄지"만 정한다.
-- 먼저 20261221000100_org_settings.sql 을 실행해야 한다. 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.org_settings') is null then
    raise exception '먼저 20261221000100_org_settings.sql 을 실행하세요';
  end if;
end $$;

alter table public.org_settings
  add column if not exists big_text_default boolean not null default false;
comment on column public.org_settings.big_text_default is '아직 글씨 크기를 고르지 않은 회원에게 큰 글씨를 기본으로';

select '큰 글씨 기본값 설치 완료' as result;
