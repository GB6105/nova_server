-- =====================================================================
-- 탈퇴 처리를 profiles 삭제와 같은 트랜잭션으로 묶는다
-- 지금까지는 Edge Function이 prepare_withdrawal(닉네임 예약·댓글 닉네임 스냅샷)을 부른 뒤 auth 사용자를 따로 지웠다.
-- 두 호출 사이에 실패하면 계정은 남은 채 예약 닉네임과 스냅샷만 남는다.
-- auth.users 삭제 → profiles cascade 삭제 때 BEFORE DELETE 트리거가 같은 일을 하면, 삭제가 롤백될 때 함께 롤백된다.
-- Edge Function은 deleteUser만 부른다.
--
-- init(20261130000000)의 주석 "탈퇴 Edge Function이 auth 사용자 삭제 직전에 호출"과 달라지는 점:
--  - prepare_withdrawal은 기존 호출자 호환을 위해 그대로 둔다. 트리거와 같은 동작이며 여러 번 불려도 결과가 같다
--    (스냅샷은 같은 값으로 다시 쓰고, 예약은 on conflict do nothing).
--  - 같은 본문을 두 곳에 두지 않도록 prepare_withdrawal이 트리거 함수가 쓰는 내부 함수를 부르게 바꾼다.
-- =====================================================================

create or replace function public.withdraw_reserve_and_snapshot(p_user uuid, p_nickname citext)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.comments set author_nickname_snapshot = p_nickname where author_id = p_user;
  insert into public.reserved_nicknames (nickname) values (p_nickname) on conflict do nothing;
end $$;
revoke execute on function public.withdraw_reserve_and_snapshot(uuid, citext) from public, anon, authenticated;

create or replace function public.prepare_withdrawal(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
declare nick citext;
begin
  select nickname into nick from public.profiles where id = p_user;
  if nick is null then return; end if;
  perform public.withdraw_reserve_and_snapshot(p_user, nick);
end $$;
-- 권한은 create or replace로 유지된다(service_role만 실행). 아래는 같은 상태를 명시한다.
revoke execute on function public.prepare_withdrawal(uuid) from public, anon, authenticated;
grant  execute on function public.prepare_withdrawal(uuid) to service_role;

create or replace function public.profiles_before_delete()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.withdraw_reserve_and_snapshot(old.id, old.nickname);
  return old;
end $$;
revoke execute on function public.profiles_before_delete() from public, anon, authenticated;

create trigger profiles_before_delete before delete on public.profiles
for each row execute function public.profiles_before_delete();
