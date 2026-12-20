-- =====================================================================
-- 장부 마감(관리자 결산 요청 → 감사 승인) 기능 삭제
-- ---------------------------------------------------------------------
-- · 결산 요청·승인·반려 함수를 지운다.
-- · 기간 잠금도 없앤다: 예전에 요청·확정한 기간이 있어도 그 기간 거래를 다시 고칠 수 있다.
-- · 예전 마감 기록(fiscal_periods 표)은 지우지 않고 남겨 둔다(백업에도 그대로 나옴).
-- · 감사 역할은 그대로: 전체 조회 + 감사 로그 열람(수정 불가).
-- =====================================================================

do $$
begin
  if to_regprocedure('public._apply_tenant_rules()') is null then
    raise exception '먼저 20270111000100_multi_tenant.sql 을 실행하세요';
  end if;
end $$;

drop function if exists public.request_fiscal_close(uuid);
drop function if exists public.approve_fiscal_close(uuid, text);
drop function if exists public.cancel_fiscal_close(uuid, text);

-- 거래 잠금 검사(입출금 트리거·통장 내역 올리기에서 부름): 이제 잠긴 날짜는 없다
create or replace function public.is_date_locked(p_date date)
returns boolean language sql stable set search_path = ''
as $$ select false $$;

select public._apply_tenant_rules();

select '장부 마감(감사 승인) 삭제 완료' as result;
