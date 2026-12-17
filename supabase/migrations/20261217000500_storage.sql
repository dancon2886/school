-- =====================================================================
-- 5/6. 파일 저장소(Storage) 버킷과 접근 정책
-- ---------------------------------------------------------------------
--  photos   : 사진첩 사진. 승인 회원 조회, 관리자 업로드·수정·삭제
--  receipts : 영수증·증빙. 관리자·감사 조회, 관리자 업로드
--  imports  : 은행 거래내역 CSV 원본. 관리자·감사 조회, 관리자 업로드
-- 모든 버킷은 비공개(public = false)이며, 앱은 서명된 URL 로만 파일을 보여줍니다.
-- =====================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values
  ('photos',   'photos',   false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','image/gif']),
  ('receipts', 'receipts', false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','application/pdf']),
  ('imports',  'imports',  false, 5242880,  array['text/csv','text/plain','application/vnd.ms-excel',
                                                   'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'])
on conflict (id) do nothing;

drop policy if exists "photos: approved members read" on storage.objects;
drop policy if exists "photos: admins insert" on storage.objects;
drop policy if exists "photos: admins update" on storage.objects;
drop policy if exists "photos: admins delete" on storage.objects;
drop policy if exists "finance files: staff read" on storage.objects;
drop policy if exists "finance files: admins insert" on storage.objects;
drop policy if exists "finance files: admins update" on storage.objects;

create policy "photos: approved members read" on storage.objects
  for select to authenticated
  using (bucket_id = 'photos' and (select public.is_approved()));

create policy "photos: admins insert" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'photos' and (select public.is_admin()));

create policy "photos: admins update" on storage.objects
  for update to authenticated
  using (bucket_id = 'photos' and (select public.is_admin()))
  with check (bucket_id = 'photos' and (select public.is_admin()));

create policy "photos: admins delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'photos' and (select public.is_admin()));

-- 영수증·CSV 원본은 회계 증빙이므로 삭제 정책을 두지 않음
create policy "finance files: staff read" on storage.objects
  for select to authenticated
  using (bucket_id in ('receipts', 'imports') and (select public.can_view_all()));

create policy "finance files: admins insert" on storage.objects
  for insert to authenticated
  with check (bucket_id in ('receipts', 'imports') and (select public.is_admin()));

create policy "finance files: admins update" on storage.objects
  for update to authenticated
  using (bucket_id in ('receipts', 'imports') and (select public.is_admin()))
  with check (bucket_id in ('receipts', 'imports') and (select public.is_admin()));
