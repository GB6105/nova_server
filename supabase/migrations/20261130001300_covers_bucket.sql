-- =====================================================================
-- 작품 표지 이미지 버킷 covers (works.cover_path = 이 버킷 안의 경로)
-- 근거: https://supabase.com/docs/guides/storage/buckets/creating-buckets (버킷 생성·크기/MIME 제한)
--       https://supabase.com/docs/guides/storage/security/access-control (storage.objects RLS 정책)
--       https://supabase.com/docs/guides/storage/uploads/file-limits (파일 이름 제한, 버킷 한도는 전역 한도 이하)
-- - public 버킷: 공개 URL 읽기는 정책 검사를 건너뛰므로 비회원도 표지를 본다. 읽기용 정책은 만들지 않는다.
-- - 쓰기(insert·update·delete)와 목록(select)은 관리자(is_admin(): 관리자 + aal2)만 허용한다. 덮어쓰기(upsert)는
--   select·update 정책이 함께 있어야 한다.
-- - 크기 2 MiB: 표지는 카드·상세 머리에 쓰는 작은 이미지다. 전역 한도(무료 50 MB)보다 훨씬 작게 둔다.
-- - MIME: jpeg·png·webp만. SVG는 스크립트를 담을 수 있어 제외한다.
-- - 파일 이름에는 한글·공백이 안 되므로 웹은 '<작품 id>/<uuid>.<확장자>' 같은 영문 경로로 올린다.
-- =====================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('covers', 'covers', true, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = excluded.public, file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

create policy covers_admin_select on storage.objects for select to authenticated
  using (bucket_id = 'covers' and public.is_admin());
create policy covers_admin_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'covers' and public.is_admin());
create policy covers_admin_update on storage.objects for update to authenticated
  using (bucket_id = 'covers' and public.is_admin())
  with check (bucket_id = 'covers' and public.is_admin());
create policy covers_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'covers' and public.is_admin());
