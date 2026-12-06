-- =====================================================================
-- 권한 정리 (리뷰 LOW 후속)
--   1. 트리거 함수 실행 권한 회수
--   2. API 역할의 TRUNCATE·REFERENCES·TRIGGER·MAINTAIN 회수 + 이후 테이블의 기본 권한 정리
--   3. 식별 열 시퀀스의 anon·authenticated 권한 회수
--   4. author_profile: 마지막 수정자(updated_by)를 공개 조회에서 제외
--   5. consents: 추가만 하는 이력을 DB가 강제 (탈퇴에 따른 연쇄 삭제만 허용)
--   6. 소유자 권한 뷰 3개에 이유를 주석으로 남김
-- =====================================================================

-- 1 ---------------------------------------------------------------------
-- 0000에서 만든 트리거 함수 4개에 PUBLIC 실행 권한이 남아 있었다. 다른 트리거 함수와 같이 소유자만 실행하게 한다.
-- 트리거는 함수 실행 권한을 검사하지 않고 발동하므로 동작은 바뀌지 않는다.
revoke execute on function public.comment_likes_sync() from public, anon, authenticated, service_role;
revoke execute on function public.comments_before_write() from public, anon, authenticated, service_role;
revoke execute on function public.feedbacks_before_insert() from public, anon, authenticated, service_role;
revoke execute on function public.notification_emails_before_update() from public, anon, authenticated, service_role;

-- 2 ---------------------------------------------------------------------
-- postgres의 기본 권한(pg_default_acl)이 새 테이블·뷰마다 anon·authenticated·service_role에
-- TRUNCATE·REFERENCES·TRIGGER·MAINTAIN을 준다. anon·authenticated는 마이그레이션마다 revoke all로 회수했지만
-- service_role에는 남아 있었다. TRUNCATE는 RLS와 행 트리거(마지막 관리자 보호 등)를 건너뛰므로 API 키 역할에 두지 않는다.
-- 기존 테이블에서 service_role의 SELECT·INSERT·UPDATE·DELETE는 그대로 둔다(consents는 5에서 따로 정한다).
-- 이후 테이블은 프로젝트마다 다를 수 있는 플랫폼 기본값과 무관하게, API 역할 권한 없이 만들어지고
-- 각 마이그레이션이 GRANT를 명시한다(CLAUDE.md 'DB 사용 요점').
revoke truncate, references, trigger, maintain on all tables in schema public from anon, authenticated, service_role;
alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated, service_role;

-- 3 ---------------------------------------------------------------------
-- 식별 열(generated ... as identity)은 시퀀스 권한 없이 다음 값을 받는다. 기본 권한으로 붙은
-- anon·authenticated의 시퀀스 권한(UPDATE는 setval, USAGE·SELECT는 nextval·last_value)은 쓰이지 않으므로 모두 회수한다.
-- service_role은 그대로 둔다.
revoke all on all sequences in schema public from anon, authenticated;
alter default privileges for role postgres in schema public
  revoke all on sequences from anon, authenticated;

-- 4 ---------------------------------------------------------------------
-- updated_by는 관리자 auth 사용자 ID다. 누가 고쳤는지는 admin_audit_logs에 남으므로 공개 조회에서 뺀다.
-- 컬럼 단위 권한이므로 select=*는 권한 오류가 난다. 필요한 컬럼을 지정해서 읽는다.
revoke select on public.author_profile from anon, authenticated;
grant select (id, pen_name, bio, updated_at) on public.author_profile to anon, authenticated;

-- 5 ---------------------------------------------------------------------
-- 동의·철회는 새 행으로만 남긴다(complete_onboarding·set_marketing_consent는 insert만 한다).
-- 행이 지워지는 경우는 탈퇴로 auth 사용자가 삭제되어 auth.users → profiles → consents 순서로 FK(on delete cascade)가 지울 때뿐이다.
-- auth 사용자를 남긴 채 profiles 행만 지우는 것은 탈퇴가 아니므로 막는다(재가입하면 이력이 새로 시작되어 증빙이 끊긴다).
-- FK 연쇄 삭제는 참조하는 테이블(consents) 소유자 권한으로 실행되므로, API 역할의 UPDATE·DELETE를 회수해도 탈퇴는 그대로 된다.
-- 트리거는 소유자(대시보드 SQL 편집기 등)의 실수로 인한 수정·삭제·TRUNCATE도 막는다. 다만 소유자는
-- disable trigger·session_replication_role로 우회할 수 있으므로, 보정이 필요하면 마이그레이션에서 이유를 남기고 한다.
revoke update, delete on public.consents from anon, authenticated, service_role;

-- security definer: 호출자의 RLS에 따라 행이 안 보여 '이미 탈퇴'로 오판하지 않도록 소유자 권한으로 확인한다.
create or replace function public.consents_append_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE'
     and not exists (select 1 from auth.users where id = old.user_id)
     and not exists (select 1 from public.profiles where id = old.user_id) then
    return old;   -- auth 사용자 삭제(탈퇴)에 따른 연쇄 삭제
  end if;
  raise exception 'consents is append-only';
end;
$$;
revoke execute on function public.consents_append_only() from public, anon, authenticated, service_role;

create trigger consents_append_only before update or delete on public.consents
for each row execute function public.consents_append_only();
create trigger consents_no_truncate before truncate on public.consents
for each statement execute function public.consents_append_only();

-- 6 ---------------------------------------------------------------------
-- Security Advisor의 security_definer_view 경고 대상. 의도한 설계이므로 이유를 객체에 남긴다.
comment on view public.comment_feed is
  '소유자 권한 뷰(의도): 비회원은 comments·profiles를 읽을 수 없지만 공개 댓글과 작성자 닉네임은 보여야 한다. '
  '공개 회차(episode_visible)만, 삭제·숨김 댓글은 본문을 가리고, 작성자 ID 대신 닉네임·is_mine만 노출한다.';
comment on view public.episode_rating_stats is
  '소유자 권한 뷰(의도): ratings RLS는 본인 평가만 보여 주므로 전체 평균은 소유자 권한으로 집계한다. '
  '공개 회차만, 평가 수와 평균(10개 이상일 때)만 노출하고 개별 평가·평가자는 노출하지 않는다.';
comment on view public.work_rating_stats is
  '소유자 권한 뷰(의도): episode_rating_stats와 같은 이유. 작품 단위로 공개 회차의 평가 수와 평균(10개 이상일 때)만 노출한다.';
