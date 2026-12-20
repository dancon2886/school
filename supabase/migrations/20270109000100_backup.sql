-- =====================================================================
-- 전체 백업 기록
--
-- 관리자가 앱에서 「전체 백업 받기」를 누르면 그 시각과 사람을 남긴다.
-- (백업 파일은 관리자의 휴대폰·PC에 저장되고 서버에는 남지 않는다.)
-- 홈 화면이 「백업 받은 지 30일 지남」을 알려 줄 때 쓴다.
-- 누가 언제 전체 기록을 내려받았는지는 감사 로그에도 남는다.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.org_private_settings') is null then
    raise exception '먼저 20270108000100_dues_account.sql 을 실행하세요';
  end if;
end $$;

alter table public.org_private_settings add column if not exists last_backup_at timestamptz;
alter table public.org_private_settings add column if not exists last_backup_by uuid references public.members(id) on delete set null;

-- 관리자만. 시각과 사람은 서버가 정한다(앱이 임의 값을 넣지 못함).
create or replace function public.record_backup()
returns timestamptz
language plpgsql security definer set search_path = ''
as $$
declare
  v_at timestamptz := now();
begin
  if not public.is_admin() then
    raise exception '관리자만 백업 기록을 남길 수 있습니다' using errcode = '42501';
  end if;
  update public.org_private_settings
     set last_backup_at = v_at, last_backup_by = public.current_member_id()
   where id;
  return v_at;
end $$;
revoke all on function public.record_backup() from public, anon;
grant execute on function public.record_backup() to authenticated;

select '전체 백업 설치 완료' as result;
