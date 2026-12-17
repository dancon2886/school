-- =====================================================================
-- 6/6. 기본 데이터
-- =====================================================================

-- 기본 회비 종류 (앱의 회비 메뉴에서 수정·추가 가능)
insert into public.dues_types (code, name, description, is_recurring, sort_order)
values
  ('annual',     '연회비',   '매년 정기적으로 내는 회비', true,  1),
  ('special',    '특별회비', '총회·행사 등 특별한 목적으로 걷는 회비', false, 2),
  ('condolence', '경조회비', '경조사 지원을 위한 적립 회비', true,  3)
on conflict (code) do nothing;
