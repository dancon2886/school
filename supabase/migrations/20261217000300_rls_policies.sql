-- =====================================================================
-- 3/6. 행 수준 보안(RLS) 정책
-- ---------------------------------------------------------------------
-- 원칙
--  * 모든 테이블에 RLS 를 켠다. 정책이 없으면 기본은 '전부 거부'.
--  * 로그인하지 않은 사용자(anon)에게는 어떤 정책도 주지 않는다.
--  * 승인 전(pending)/반려/탈퇴 회원은 본인 회원 행 외에는 아무것도 볼 수 없다.
--  * 등록·수정은 관리자(최고관리자·일반관리자). 감사는 전체 조회만.
--  * 실제 삭제(DELETE) 정책은 주지 않는다 → soft delete(deleted_at)만 가능.
--  * (select fn()) 형태는 Postgres 가 한 번만 계산하도록 하는 성능 최적화.
-- =====================================================================

do $$
declare t text;
begin
  for t in
    select tablename from pg_tables where schemaname = 'public'
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end
$$;

-- 로그인하지 않은 사용자는 어떤 테이블에도 접근 불가
revoke all on all tables in schema public from anon;

-- ---------------------------------------------------------------------
-- members
-- ---------------------------------------------------------------------
create policy members_select on public.members
  for select to authenticated
  using (user_id = (select auth.uid()) or (select public.can_view_all()));

create policy members_insert_admin on public.members
  for insert to authenticated
  with check ((select public.is_admin()));

-- 본인 행(연락처만, members_guard 트리거가 컬럼 제한) 또는 관리자
create policy members_update on public.members
  for update to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()))
  with check (user_id = (select auth.uid()) or (select public.is_admin()));

-- 일반회원이 다른 회원을 볼 때는 get_member_directory() 함수를 사용(연락처 비노출)

-- ---------------------------------------------------------------------
-- member_aliases (입금자명 별칭: 실명이 담기므로 관리자·감사만)
-- ---------------------------------------------------------------------
create policy member_aliases_select on public.member_aliases
  for select to authenticated using ((select public.can_view_all()));
create policy member_aliases_insert on public.member_aliases
  for insert to authenticated with check ((select public.is_admin()));
create policy member_aliases_update on public.member_aliases
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy member_aliases_delete on public.member_aliases
  for delete to authenticated using ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- membership_roles (변경은 set_member_role() 함수로만)
-- ---------------------------------------------------------------------
create policy membership_roles_select on public.membership_roles
  for select to authenticated
  using (member_id = (select public.current_member_id()) or (select public.can_view_all()));

-- ---------------------------------------------------------------------
-- 승인 회원 전체 조회 + 관리자 등록·수정 (공통 패턴)
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['dues_types','dues_policies','events','notices','polls','albums','photos','condolences'] loop
    execute format($f$
      create policy %1$s_select on public.%1$I
        for select to authenticated
        using (((select public.is_approved()) and deleted_at is null) or (select public.can_view_all()));
      create policy %1$s_insert on public.%1$I
        for insert to authenticated with check ((select public.is_admin()));
      create policy %1$s_update on public.%1$I
        for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
    $f$, t);
  end loop;
end
$$;

-- 투표 선택지(투표에 표가 없을 때만 실제 삭제 가능: FK 가 막아줌)
create policy poll_options_select on public.poll_options
  for select to authenticated using ((select public.is_approved()));
create policy poll_options_insert on public.poll_options
  for insert to authenticated with check ((select public.is_admin()));
create policy poll_options_update on public.poll_options
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy poll_options_delete on public.poll_options
  for delete to authenticated using ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 회비 부과: 본인 것만. 미납자 명단(다른 회원 부과 내역)은 관리자·감사만
-- ---------------------------------------------------------------------
create policy dues_assessments_select on public.dues_assessments
  for select to authenticated
  using (
    (select public.can_view_all())
    or ((select public.is_approved()) and deleted_at is null and member_id = (select public.current_member_id()))
  );
create policy dues_assessments_insert on public.dues_assessments
  for insert to authenticated with check ((select public.is_admin()));
create policy dues_assessments_update on public.dues_assessments
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 거래: 원본 테이블은 관리자·감사만.
-- 일반회원은 get_transactions_public() 함수로 마스킹된 내역만 조회
-- ---------------------------------------------------------------------
create policy transactions_select on public.transactions
  for select to authenticated using ((select public.can_view_all()));
create policy transactions_insert on public.transactions
  for insert to authenticated with check ((select public.is_admin()));
create policy transactions_update on public.transactions
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

create policy payment_allocations_select on public.payment_allocations
  for select to authenticated
  using (
    (select public.can_view_all())
    or (
      (select public.is_approved()) and deleted_at is null
      and exists (
        select 1 from public.dues_assessments a
        where a.id = assessment_id and a.member_id = (select public.current_member_id())
      )
    )
  );
create policy payment_allocations_insert on public.payment_allocations
  for insert to authenticated with check ((select public.is_admin()));
create policy payment_allocations_update on public.payment_allocations
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

create policy transaction_imports_select on public.transaction_imports
  for select to authenticated using ((select public.can_view_all()));
create policy transaction_imports_insert on public.transaction_imports
  for insert to authenticated with check ((select public.is_admin()));
create policy transaction_imports_update on public.transaction_imports
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

create policy transaction_import_rows_select on public.transaction_import_rows
  for select to authenticated using ((select public.can_view_all()));
create policy transaction_import_rows_insert on public.transaction_import_rows
  for insert to authenticated with check ((select public.is_admin()));
create policy transaction_import_rows_update on public.transaction_import_rows
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- 결산 기간: 승인 회원 조회, 관리자 생성·수정(상태 변경은 전용 함수)
create policy fiscal_periods_select on public.fiscal_periods
  for select to authenticated using ((select public.is_approved()));
create policy fiscal_periods_insert on public.fiscal_periods
  for insert to authenticated with check ((select public.is_admin()));
create policy fiscal_periods_update on public.fiscal_periods
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 참석 신청: 승인 회원은 본인 것만 신청·변경·취소, 관리자는 전체
-- ---------------------------------------------------------------------
create policy event_attendees_select on public.event_attendees
  for select to authenticated using ((select public.is_approved()));
create policy event_attendees_insert on public.event_attendees
  for insert to authenticated
  with check (
    (select public.is_admin())
    or ((select public.is_approved()) and member_id = (select public.current_member_id()))
  );
create policy event_attendees_update on public.event_attendees
  for update to authenticated
  using ((select public.is_admin()) or ((select public.is_approved()) and member_id = (select public.current_member_id())))
  with check ((select public.is_admin()) or ((select public.is_approved()) and member_id = (select public.current_member_id())));
create policy event_attendees_delete on public.event_attendees
  for delete to authenticated
  using ((select public.is_admin()) or ((select public.is_approved()) and member_id = (select public.current_member_id())));

-- ---------------------------------------------------------------------
-- 건의: 본인 건의 + 관리자·감사. 작성은 승인 회원, 답변은 관리자
-- ---------------------------------------------------------------------
create policy suggestions_select on public.suggestions
  for select to authenticated
  using (
    (select public.can_view_all())
    or ((select public.is_approved()) and deleted_at is null and author_id = (select public.current_member_id()))
  );
create policy suggestions_insert on public.suggestions
  for insert to authenticated
  with check (
    (select public.is_approved())
    and author_id = (select public.current_member_id())
    and status = 'received' and answer is null and answered_by is null and deleted_at is null
  );
create policy suggestions_update on public.suggestions
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- 투표: 본인 표만 조회(기명 투표는 관리자·감사도 조회). 결과는 get_poll_results()
-- ---------------------------------------------------------------------
create policy poll_votes_select on public.poll_votes
  for select to authenticated
  using (
    member_id = (select public.current_member_id())
    or (
      (select public.can_view_all())
      and exists (select 1 from public.polls p where p.id = poll_id and not p.is_anonymous)
    )
  );
create policy poll_votes_insert on public.poll_votes
  for insert to authenticated
  with check ((select public.is_approved()) and member_id = (select public.current_member_id()));
create policy poll_votes_delete on public.poll_votes
  for delete to authenticated
  using ((select public.is_approved()) and member_id = (select public.current_member_id()));

-- ---------------------------------------------------------------------
-- 알림: 본인 것만. 읽음 처리는 mark_notification_read()
-- ---------------------------------------------------------------------
create policy notifications_select on public.notifications
  for select to authenticated using (member_id = (select public.current_member_id()));
create policy notifications_insert on public.notifications
  for insert to authenticated with check ((select public.is_admin()));
create policy notifications_delete on public.notifications
  for delete to authenticated using (member_id = (select public.current_member_id()));

-- ---------------------------------------------------------------------
-- 감사 로그: 최고관리자·감사만 조회. 쓰기는 트리거만
-- ---------------------------------------------------------------------
create policy audit_logs_select on public.audit_logs
  for select to authenticated using ((select public.has_role('super_admin', 'auditor')));
revoke insert, update, delete, truncate on public.audit_logs from authenticated;

-- ---------------------------------------------------------------------
-- 안전장치: RLS 가 꺼진 테이블이 하나라도 있으면 설치 실패
-- ---------------------------------------------------------------------
do $$
declare v_missing text;
begin
  select string_agg(c.relname, ', ') into v_missing
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity;
  if v_missing is not null then
    raise exception 'RLS 가 꺼진 테이블이 있습니다: %', v_missing;
  end if;
end
$$;
