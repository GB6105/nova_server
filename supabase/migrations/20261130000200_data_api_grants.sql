-- =====================================================================
-- Data API 권한 (GRANT)
-- Supabase는 2026-10-30부터 public 스키마의 새 테이블을 anon·authenticated·service_role에
-- 자동으로 GRANT하지 않는다 (changelog 45329, 로컬 supabase db reset도 동일).
-- 20261130000000_init.sql은 예전 기본값(전체 GRANT + RLS 통제)을 전제로 작성됐으므로,
-- RLS 정책이 허용하는 명령만 역할별로 명시적으로 GRANT한다. 실제 행 단위 통제는 여전히 RLS가 한다.
-- 회원이 쓰는 테이블은 서버가 정해야 하는 컬럼(created_at, 처리·인증 상태)을 빼고 컬럼 단위로 GRANT한다.
-- 새 테이블을 추가할 때는 같은 마이그레이션에 RLS 정책과 GRANT를 함께 적는다.
-- =====================================================================

-- 예전 기본값(전체 GRANT)이 남아 있는 프로젝트에 적용해도 결과가 같도록 먼저 모두 회수한다.
-- (테이블 권한을 회수하면 init에서 준 comments.body 컬럼 권한도 함께 회수되므로 아래에서 다시 준다.)
revoke all on all tables in schema public from anon, authenticated;

-- ---------------------------------------------------------------------
-- anon (비회원): 공개 작품·회차 메타, 프롤로그 본문, 공개 댓글, 평점 통계만 읽기
-- ---------------------------------------------------------------------
grant select on
  public.works, public.episodes, public.episode_bodies,
  public.comment_feed, public.episode_rating_stats, public.work_rating_stats
to anon;

-- ---------------------------------------------------------------------
-- authenticated (로그인 사용자·회원·관리자): 정책이 있는 명령만
-- reserved_nicknames는 함수 전용이라 GRANT하지 않는다. profiles 생성·변경은 RPC로만.
-- ---------------------------------------------------------------------
grant select on
  public.works, public.episodes, public.episode_bodies,
  public.comment_feed, public.episode_rating_stats, public.work_rating_stats,
  public.profiles, public.consents, public.marketing_consent_current,
  public.reading_progress, public.ratings, public.comments, public.comment_likes,
  public.feedbacks, public.reports, public.episode_notifications, public.admin_audit_logs,
  public.admins, public.banned_words, public.nickname_words
to authenticated;

-- 회원 쓰기 (행 범위는 RLS, 쓸 수 있는 컬럼은 여기서 제한)
-- consents: 추가만 하는 이력. created_at을 정할 수 있으면 미래 시각 행이 '현재 상태'로 고정된다.
grant insert (user_id, kind, agreed, doc_version, source) on public.consents to authenticated;
-- notification_emails: 인증 상태(verified_at)와 토큰은 서버(Edge Function)만 쓴다. 토큰 해시는 읽지도 못한다.
grant select (user_id, email, verified_at, token_expires_at, updated_at) on public.notification_emails to authenticated;
grant insert (user_id, email) on public.notification_emails to authenticated;
grant update (email) on public.notification_emails to authenticated;
grant delete on public.notification_emails to authenticated;
grant insert, update, delete on public.reading_progress to authenticated;
grant insert (episode_id, user_id, score) on public.ratings to authenticated;
grant insert (id, episode_id, parent_id, author_id, body) on public.comments to authenticated;   -- id는 클라이언트가 정해도 된다(uuid)
grant update (body) on public.comments to authenticated;   -- 사용자는 본문만 수정 가능 (init과 같음)
grant insert (comment_id, user_id) on public.comment_likes to authenticated;
grant delete on public.comment_likes to authenticated;
-- feedbacks: created_at을 과거로 넣으면 10초 간격 검사를 피할 수 있으므로 뺀다.
grant insert (episode_id, user_id, body) on public.feedbacks to authenticated;
-- reports: 신고자는 신고 내용만, 처리 결과(resolved_*)는 관리자만 쓴다.
grant insert (target_type, target_id, reporter_id, reason) on public.reports to authenticated;
grant update (resolved_at, resolved_by) on public.reports to authenticated;
grant delete on public.reports to authenticated;

-- 관리자 쓰기 (RLS가 is_admin(), 즉 aal2 세션만 허용)
grant insert, update, delete on
  public.works, public.episodes, public.episode_bodies, public.banned_words, public.nickname_words
to authenticated;
grant insert, delete on public.admins to authenticated;

-- ---------------------------------------------------------------------
-- service_role: Edge Function(탈퇴·신규 회차 메일) 전용. RLS를 우회하므로 서버에서만 사용
-- ---------------------------------------------------------------------
grant select, insert, update, delete on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;

-- ---------------------------------------------------------------------
-- 함수 실행 권한: PUBLIC 기본 실행 권한에 기대지 않고 명시
-- ---------------------------------------------------------------------
-- RLS 정책이 비회원 요청에도 호출하는 판정 함수
grant execute on function
  public.is_admin(), public.is_member(), public.episode_visible(uuid)
to anon, authenticated, service_role;
-- 회원 쓰기·가입 화면에서만 쓰는 함수
grant execute on function
  public.is_latest_episode(uuid), public.contains_banned(text), public.nickname_format_ok(text),
  public.nickname_available(text), public.nickname_check(text)
to authenticated, service_role;
-- 금칙어·예약 닉네임을 비회원이 하나씩 넣어 보며 알아내지 못하게 한다.
revoke execute on function
  public.contains_banned(text), public.nickname_available(text), public.nickname_check(text)
from public, anon;
