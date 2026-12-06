-- =====================================================================
-- 원격 권한을 로컬과 맞춤 (1600 원격 적용 확인 후속)
-- 원격(Supabase 플랫폼) public 스키마의 postgres 기본 권한이 로컬 CLI와 달라서, 같은 마이그레이션을 적용해도
-- 원격에만 service_role 권한이 더 붙었다(함수 실행 20건, 관리자 뷰 5개·author_profile의 DML).
-- anon·authenticated의 테이블·컬럼·시퀀스·함수 권한은 두 환경이 이미 같다(tests/grants_diff.sh로 비교).
-- 로컬에서는 이 파일이 권한을 바꾸지 않는다.
-- =====================================================================

-- 1 ---------------------------------------------------------------------
-- 함수 기본 권한: 원격은 새 함수에 anon·authenticated·service_role EXECUTE를 명시적으로 준다(로컬은 소유자만).
-- 두 환경 모두 전역 기본값으로 PUBLIC EXECUTE가 붙으므로, 회수하면 새 함수는 'revoke ... from public' 하나로
-- 두 환경에서 똑같이 닫힌다. 회수를 빠뜨리면 로컬 pgTAP에서도 드러난다.
alter default privileges for role postgres in schema public
  revoke execute on functions from anon, authenticated, service_role;

-- 시퀀스 기본 권한: 원격 service_role=rwU, 로컬 service_role=w. 식별 열은 시퀀스 권한이 필요 없으므로 로컬에 맞춘다.
alter default privileges for role postgres in schema public
  revoke usage, select on sequences from service_role;

-- 2 ---------------------------------------------------------------------
-- 원격에만 붙은 service_role 함수 실행 권한. service_role이 쓸 일이 없다: 트리거 함수는 직접 호출할 수 없고,
-- 회원·관리자 RPC는 회원 JWT로 부르며, withdraw 함수는 auth.admin.deleteUser와 admins 조회만 쓴다
-- (prepare_withdrawal의 service_role 권한은 0800에서 호환용으로 남긴 것이라 그대로 둔다).
-- 특히 withdraw_reserve_and_snapshot은 auth.uid()를 쓰지 않으므로 열려 있으면 임의 닉네임 예약·댓글 스냅샷 덮어쓰기가 된다.
revoke execute on function
  public.admin_add_admin(text),
  public.admin_remove_admin(uuid),
  public.admin_save_episode(uuid, uuid, text, text, boolean, timestamp with time zone, integer),
  public.admin_set_comment_hidden(uuid, boolean, text),
  public.admin_set_feedback_read(bigint, boolean),
  public.change_nickname(text),
  public.complete_onboarding(text, boolean, text, text, boolean),
  public.delete_my_comment(uuid),
  public.generate_nickname(),
  public.set_marketing_consent(boolean),
  public.withdraw_reserve_and_snapshot(uuid, citext),
  public.admin_write_audit(),
  public.admins_keep_one_after_delete(),
  public.admins_lock_before_delete(),
  public.auth_identities_strip_profile(),
  public.auth_users_strip_profile(),
  public.author_profile_before_update(),
  public.profiles_before_delete(),
  public.reading_progress_before_write(),
  public.touch_updated_at()
from service_role;

-- 3 ---------------------------------------------------------------------
-- 원격에만 붙은 service_role의 관리자 뷰·작가 프로필 권한. 관리자 뷰는 is_admin()(aal2 관리자)으로 거르는
-- security_invoker 뷰이고, 작가 프로필은 관리자 화면(authenticated)에서만 수정한다.
revoke all on
  public.admin_account_overview, public.admin_comment_overview, public.admin_feedback_overview,
  public.admin_member_overview, public.admin_work_overview, public.author_profile
from service_role;
