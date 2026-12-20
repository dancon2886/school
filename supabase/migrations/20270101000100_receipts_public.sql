-- =====================================================================
-- 영수증·증빙 회원 공개
--
-- 관리자 설정 → 모임 정보의 「영수증 사진을 회원 모두에게 보여 주기」(기본: 켬)
--   켬  : 「수입·지출」 메뉴를 볼 수 있는 승인 회원은 지출에 붙은 영수증 사진도 본다
--   끔  : 지금처럼 운영진(관리자·감사)만 본다
-- 올리기·금액 수정·지우기는 계속 관리자만 한다. 지운 영수증은 운영진만 본다.
-- 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regclass('public.transaction_receipts') is null then
    raise exception '먼저 20261227000100_transaction_receipts.sql 을 실행하세요';
  end if;
  if to_regclass('public.org_settings') is null then
    raise exception '먼저 20261221000100_org_settings.sql 을 실행하세요';
  end if;
end $$;

alter table public.org_settings
  add column if not exists receipts_public boolean not null default true;
comment on column public.org_settings.receipts_public is '영수증 사진을 수입·지출 메뉴를 보는 회원 모두에게 공개';

-- 지금 이 사람이 (운영진이 아니어도) 영수증을 볼 수 있나
create or replace function public.can_view_receipts()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select public.can_view_all()
      or (public.is_approved()
          and public.can_view_menu('finance')
          and coalesce((select o.receipts_public from public.org_settings o limit 1), false))
$$;

-- 거래가 지워지지 않았는지(회원은 거래 표를 직접 못 읽으므로 함수로 확인)
create or replace function public.transaction_alive(p_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.transactions t where t.id = p_id and t.deleted_at is null) $$;

drop policy if exists transaction_receipts_select on public.transaction_receipts;
create policy transaction_receipts_select on public.transaction_receipts
  for select to authenticated
  using (
    (select public.can_view_all())
    or ((select public.can_view_receipts())
        and deleted_at is null
        and public.transaction_alive(transaction_id))
  );

-- 저장소: 지우지 않은 영수증 파일만 회원에게 열어 준다
create or replace function public.receipt_file_visible(p_name text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select public.can_view_receipts()
     and exists (select 1 from public.transaction_receipts r
                   join public.transactions t on t.id = r.transaction_id
                  where r.storage_path = p_name and r.deleted_at is null and t.deleted_at is null)
$$;

drop policy if exists "receipts: members read when public" on storage.objects;
create policy "receipts: members read when public" on storage.objects
  for select to authenticated
  using (bucket_id = 'receipts' and name like 'txn/%' and (select public.receipt_file_visible(name)));

select '영수증 공개 설치 완료' as result;
