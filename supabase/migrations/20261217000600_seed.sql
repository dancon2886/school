-- =====================================================================
-- 6/6. 기본 데이터
-- =====================================================================

-- 기본 회비 종류 (앱의 회비 메뉴에서 수정·추가 가능)
-- (이미 있으면 건너뜀. 여러 모임 설치 뒤 다시 실행해도 안전하도록 on conflict 대신 not exists)
insert into public.dues_types (code, name, description, is_recurring, sort_order)
select v.code, v.name, v.description, v.is_recurring, v.sort_order
  from (values
    ('annual',     '연회비',   '매년 정기적으로 내는 회비', true,  1),
    ('special',    '특별회비', '총회·행사 등 특별한 목적으로 걷는 회비', false, 2),
    ('condolence', '경조회비', '경조사 지원을 위한 적립 회비', true,  3)
  ) as v(code, name, description, is_recurring, sort_order)
 where not exists (select 1 from public.dues_types d where d.code = v.code);
