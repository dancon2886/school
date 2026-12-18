-- =====================================================================
-- 업데이트: 거래(주로 지출) 영수증·증빙 첨부
-- ---------------------------------------------------------------------
-- - 거래 하나에 영수증 사진·스크린샷·PDF 를 여러 장 붙이고, 장마다 금액을 적는다.
--   앱이 영수증 합계와 거래 금액을 비교해 "일치 / 차이 N원"을 보여 준다.
-- - 파일은 비공개 'receipts' 저장소(txn/<거래 id>/...)에 두고 운영진(관리자·감사)만 본다.
--   일반회원은 "🧾 증빙 N장"과 영수증 합계만 본다(get_transactions_public).
-- - 증빙은 지우지 않고 '삭제 표시'만 한다(파일은 남음). 모든 변경은 감사 로그에 남는다.
-- 먼저 20261218000100_menu_visibility.sql 을 실행해야 한다. 여러 번 실행해도 안전하다.
-- =====================================================================

do $$
begin
  if to_regprocedure('public.can_view_menu(text)') is null then
    raise exception '먼저 20261218000100_menu_visibility.sql 을 실행하세요';
  end if;
end $$;

-- 영수증 저장소(처음 설치 때 이미 있음. 없으면 만든다)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('receipts', 'receipts', false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','application/pdf'])
on conflict (id) do nothing;

create table if not exists public.transaction_receipts (
  id             uuid primary key default gen_random_uuid(),
  transaction_id uuid not null references public.transactions (id),
  storage_path   text not null unique,
  file_name      text,
  mime_type      text,
  amount         bigint check (amount is null or amount >= 0),  -- 이 영수증 금액(모르면 비움)
  vendor         text,                                          -- 가게·받는 곳
  paid_on        date,
  note           text,
  uploaded_by    uuid references public.members (id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz,
  constraint transaction_receipts_path_ck check (storage_path like 'txn/' || transaction_id::text || '/%'),
  constraint transaction_receipts_vendor_ck check (vendor is null or length(vendor) <= 100),
  constraint transaction_receipts_note_ck check (note is null or length(note) <= 500)
);
create index if not exists transaction_receipts_txn_idx on public.transaction_receipts (transaction_id) where deleted_at is null;
comment on table public.transaction_receipts is '거래 영수증·증빙. 파일은 receipts 저장소, 운영진만 열람';

alter table public.transaction_receipts enable row level security;

drop trigger if exists set_updated_at on public.transaction_receipts;
create trigger set_updated_at before update on public.transaction_receipts
  for each row execute function public.set_updated_at();
drop trigger if exists zz_audit on public.transaction_receipts;
create trigger zz_audit after insert or update or delete on public.transaction_receipts
  for each row execute function public.audit_row_change();
drop trigger if exists set_actor_column on public.transaction_receipts;
create trigger set_actor_column before insert on public.transaction_receipts
  for each row execute function public.set_actor_column('uploaded_by');

-- 파일 경로·거래는 바꿀 수 없다(다른 거래로 옮기기 방지)
create or replace function public.transaction_receipts_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if new.storage_path is distinct from old.storage_path or new.transaction_id is distinct from old.transaction_id
     or new.uploaded_by is distinct from old.uploaded_by or new.created_at is distinct from old.created_at then
    raise exception '영수증 파일과 거래는 바꿀 수 없습니다. 지우고 다시 올리세요.' using errcode = 'P0001';
  end if;
  if old.deleted_at is not null and new.deleted_at is null then
    raise exception '지운 영수증은 되살릴 수 없습니다. 다시 올리세요.' using errcode = 'P0001';
  end if;
  return new;
end
$$;
drop trigger if exists transaction_receipts_guard on public.transaction_receipts;
create trigger transaction_receipts_guard before update on public.transaction_receipts
  for each row execute function public.transaction_receipts_guard();

drop policy if exists transaction_receipts_select on public.transaction_receipts;
create policy transaction_receipts_select on public.transaction_receipts
  for select to authenticated using ((select public.can_view_all()));
drop policy if exists transaction_receipts_insert on public.transaction_receipts;
create policy transaction_receipts_insert on public.transaction_receipts
  for insert to authenticated
  with check ((select public.is_admin())
              and exists (select 1 from public.transactions t where t.id = transaction_id and t.deleted_at is null));
drop policy if exists transaction_receipts_update on public.transaction_receipts;
create policy transaction_receipts_update on public.transaction_receipts
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
-- 행 삭제 정책 없음: '삭제 표시'(deleted_at)만

-- ---------------------------------------------------------------------
-- 회원용 거래 목록: 증빙 장수·영수증 합계 추가(반환 칸이 바뀌므로 지우고 다시 만든다)
-- ---------------------------------------------------------------------
drop function if exists public.get_transactions_public(date, date);
create function public.get_transactions_public(p_from date default null, p_to date default null)
returns table (
  id uuid, occurred_at timestamptz, direction public.txn_direction, amount bigint, counterparty_name text,
  balance_after bigint, category text, description text, event_id uuid, source public.txn_source,
  corrects_transaction_id uuid, is_mine boolean, receipt_count int, receipt_total bigint
)
language sql stable security definer set search_path = ''
as $$
  with me as (
    select public.is_approved() as approved, public.can_view_all() as staff, public.current_member_id() as mid,
           public.can_view_menu('finance') as menu_ok
  )
  select t.id, t.occurred_at, t.direction, t.amount,
         case when me.staff or t.member_id = me.mid then t.counterparty_name
              else public.mask_name(t.counterparty_name) end,
         t.balance_after, t.category, t.description, t.event_id, t.source, t.corrects_transaction_id,
         coalesce(t.member_id = me.mid, false),
         coalesce(r.cnt, 0)::int, r.total
    from public.transactions t
    cross join me
    left join lateral (
      select count(*) as cnt, sum(x.amount) as total
        from public.transaction_receipts x
       where x.transaction_id = t.id and x.deleted_at is null
    ) r on true
   where me.approved
     and (me.menu_ok or me.staff)
     and t.deleted_at is null
     and (p_from is null or public.kst_date(t.occurred_at) >= p_from)
     and (p_to is null or public.kst_date(t.occurred_at) <= p_to)
   order by t.occurred_at desc
$$;
revoke execute on function public.get_transactions_public(date, date) from public, anon;
grant execute on function public.get_transactions_public(date, date) to authenticated;

select '영수증 첨부 설치 완료' as result;
