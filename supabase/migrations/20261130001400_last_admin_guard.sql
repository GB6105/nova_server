-- =====================================================================
-- 마지막 관리자 보호를 DB 한곳으로 모은다
-- 지금까지 '마지막 관리자는 회수·탈퇴할 수 없다'는 규칙은 admin_remove_admin(회수)과 withdraw Edge Function(탈퇴)이
-- 각자 확인했고, 탈퇴 쪽은 잠금이 없어 두 관리자가 동시에 탈퇴하면 0명이 될 수 있었다.
-- admins의 DELETE를 문장 단위 트리거로 지킨다. admins 행은 회원 탈퇴(auth.users 삭제 → profiles cascade → admins cascade)와
-- admin_remove_admin 어느 경로로든 이 DELETE로 지워지므로 같은 잠금·같은 규칙이 적용된다.
--  - BEFORE: admins를 EXCLUSIVE 모드로 잠가 동시에 지우는 두 트랜잭션을 줄 세운다(기존 쓰기는 ROW EXCLUSIVE라 서로 막힌다).
--    읽기(SELECT)는 막지 않는다. 잠금은 삭제 전에 잡아야 한다(삭제 뒤에 잡으면 서로 기다리는 교착이 생긴다).
--  - AFTER: 이번 문장이 행을 지웠는데 관리자가 한 명도 남지 않으면 거부한다. 문장 단위라 한 문장이 여러 관리자를
--    한꺼번에 지우는 경우도 잡는다. 앞 트랜잭션이 끝난 뒤 새 스냅샷으로 세므로 동시 삭제도 잡힌다.
--  - 거부는 SQLSTATE P0001, 메시지 'last admin' (admin_remove_admin의 사전 검사와 같은 문구).
--  - 두 트리거 함수는 security definer다. 탈퇴 경로의 삭제는 GoTrue(supabase_auth_admin 역할)가 실행하는데, 이 역할에는
--    admins에 대한 LOCK·SELECT 권한이 없어 definer가 아니면 모든 회원 탈퇴가 실패한다(로컬 e2e에서 확인).
-- =====================================================================

create or replace function public.admins_lock_before_delete()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  lock table public.admins in exclusive mode;
  return null;
end $$;

create or replace function public.admins_keep_one_after_delete()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from deleted) and not exists (select 1 from public.admins) then
    raise exception 'last admin';
  end if;
  return null;
end $$;
revoke execute on function public.admins_lock_before_delete(), public.admins_keep_one_after_delete()
  from public, anon, authenticated;

create trigger admins_last_guard_before before delete on public.admins
for each statement execute function public.admins_lock_before_delete();
create trigger admins_last_guard_after after delete on public.admins
referencing old table as deleted
for each statement execute function public.admins_keep_one_after_delete();
