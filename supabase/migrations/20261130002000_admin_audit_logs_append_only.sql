-- =====================================================================
-- 감사 로그 추가 전용 강제 (1800 후속)
-- 1800은 service_role의 UPDATE·DELETE만 회수했으므로, 소유자(postgres: SQL Editor·마이그레이션)는 여전히
-- 감사 로그를 고치거나 지울 수 있었다. consents(1600)와 같이 트리거로 막는다.
-- 1800 주석은 "막으면 연쇄 갱신까지 막힌다"며 트리거를 두지 않았는데, 연쇄 갱신은 아래 조건으로 구분해 허용한다.
-- 허용하는 변경은 하나다: 감사 로그가 남은 사용자(현재·전 관리자)의 탈퇴(auth 사용자 삭제 → profiles 연쇄 삭제)에
-- 따른 admin_id의 외래 키 동작(on delete set null). 행 삭제는 연쇄로도 일어나지 않으므로 허용하지 않는다.
-- 소유자는 트리거를 끄거나(disable trigger) session_replication_role = replica로 우회할 수 있다.
-- 보정이 꼭 필요하면 마이그레이션에서 이유를 남기고 한다.
-- 또한 service_role의 INSERT를 회수해, 기록은 관리자 RPC·트리거(security definer)만 남기게 한다.
-- =====================================================================

-- 1 ---------------------------------------------------------------------
create or replace function public.admin_audit_logs_append_only()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- admin_id만 null로 바뀌고, 그 사용자가 auth.users와 profiles 모두에서 사라졌을 때(탈퇴 연쇄)만 통과한다.
  -- auth 사용자를 남긴 채 프로필만 지우는 것은 탈퇴가 아니므로 막는다(consents와 같은 기준).
  if tg_op = 'UPDATE' then
    if old.admin_id is not null and new.admin_id is null
       and to_jsonb(new) - 'admin_id' = to_jsonb(old) - 'admin_id'
       and not exists (select 1 from auth.users where id = old.admin_id)
       and not exists (select 1 from public.profiles where id = old.admin_id) then
      return new;
    end if;
  end if;
  raise exception 'admin_audit_logs is append-only';
end $$;
revoke execute on function public.admin_audit_logs_append_only() from public, anon, authenticated, service_role;

create trigger admin_audit_logs_append_only
  before update or delete on public.admin_audit_logs
  for each row execute function public.admin_audit_logs_append_only();
create trigger admin_audit_logs_no_truncate
  before truncate on public.admin_audit_logs
  for each statement execute function public.admin_audit_logs_append_only();

-- 2 ---------------------------------------------------------------------
-- service_role은 admin_id·created_at을 마음대로 넣을 수 있어, 다른 관리자 명의나 과거 시각의 기록을 만들 수 있었다.
-- 이 INSERT를 쓰는 곳은 없다(withdraw 함수와 웹 모두 감사 로그를 직접 쓰지 않는다). 조회만 남긴다.
-- 서버 측 작업이 감사 기록을 남겨야 하면, 행위자와 시각을 함수가 정하는 security definer RPC를 만든다.
revoke insert on public.admin_audit_logs from service_role;
