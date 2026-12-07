-- =====================================================================
-- RLS·권한 시나리오 (pgTAP) — 실제 Supabase auth 스키마에서 스텁 없이 검증
-- tests/rls_test.sql·tests/strip_profile_test.sql의 T1~T28과 같은 시나리오 + Data API GRANT 확인(G1~G6) + 회원 쓰기 보강(W1~W7)
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백하므로 seed 데이터는 그대로 남는다. 테스트 데이터는 f*/0a~0f ID만 쓴다.
-- 사용자 전환은 PostgREST와 같은 방식(request.jwt.claims)으로 한다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(73);

-- 준비 (postgres) ------------------------------------------------------
insert into auth.users (id) values
  ('00000000-0000-0000-0000-00000000000a'), ('00000000-0000-0000-0000-00000000000b'),
  ('00000000-0000-0000-0000-0000000000ad'), ('00000000-0000-0000-0000-00000000000c');
insert into public.nickname_words values ('adj', '반짝이는'), ('adj', '졸린'), ('noun', '고양이'), ('noun', '여우')
  on conflict do nothing;
insert into public.banned_words values ('시발') on conflict do nothing;
insert into public.works (id, slug, title) values ('f1000000-0000-0000-0000-000000000001', 'rls-test-novel', '작품');
insert into public.episodes (id, work_id, number, title, is_prologue, publish_at) values
  ('f2000000-0000-0000-0000-000000000000', 'f1000000-0000-0000-0000-000000000001', 0, '프롤로그', true,  now() - interval '2 day'),
  ('f2000000-0000-0000-0000-000000000001', 'f1000000-0000-0000-0000-000000000001', 1, '1화',     false, now() - interval '1 day'),
  ('f2000000-0000-0000-0000-000000000002', 'f1000000-0000-0000-0000-000000000001', 2, '2화 예약', false, now() + interval '1 day');
insert into public.episode_bodies values
  ('f2000000-0000-0000-0000-000000000000', '프롤로그 본문'),
  ('f2000000-0000-0000-0000-000000000001', '1화 본문'),
  ('f2000000-0000-0000-0000-000000000002', '2화 본문');

-- G. Data API GRANT ----------------------------------------------------
select ok(has_table_privilege('anon', 'public.episode_bodies', 'select'),
  'G1 anon은 episode_bodies SELECT 권한이 있다 (행은 RLS가 거른다)');
select ok(not has_table_privilege('anon', 'public.profiles', 'select'),
  'G2 anon은 profiles SELECT 권한이 없다');
select ok(not has_function_privilege('anon', 'public.complete_onboarding(text,boolean,text,text,boolean)', 'execute'),
  'G3 anon은 complete_onboarding을 실행할 수 없다');
-- 권한 전체를 고정한다. 마이그레이션이 권한을 넓히거나 줄이면 여기서 실패한다.
select results_eq(
  $$ select grantee::text collate "default", table_name::text collate "default",
            string_agg(privilege_type::text, ',' order by privilege_type) collate "default"
       from information_schema.role_table_grants
      where table_schema = 'public' and grantee in ('anon', 'authenticated')
      group by grantee, table_name order by grantee, table_name $$,
  $$ values
     ('anon', 'comment_feed', 'SELECT'), ('anon', 'episode_bodies', 'SELECT'),
     ('anon', 'episode_rating_stats', 'SELECT'), ('anon', 'episodes', 'SELECT'),
     ('anon', 'work_catalog', 'SELECT'), ('anon', 'work_rating_stats', 'SELECT'), ('anon', 'works', 'SELECT'),
     ('authenticated', 'admin_account_overview', 'SELECT'), ('authenticated', 'admin_audit_logs', 'SELECT'),
     ('authenticated', 'admin_comment_overview', 'SELECT'), ('authenticated', 'admin_feedback_overview', 'SELECT'),
     ('authenticated', 'admin_member_overview', 'SELECT'), ('authenticated', 'admin_work_overview', 'SELECT'),
     ('authenticated', 'admins', 'SELECT'),
     ('authenticated', 'banned_words', 'DELETE,INSERT,SELECT,UPDATE'), ('authenticated', 'comment_feed', 'SELECT'),
     ('authenticated', 'comment_likes', 'DELETE,SELECT'), ('authenticated', 'comments', 'SELECT'),
     ('authenticated', 'consents', 'SELECT'), ('authenticated', 'episode_bodies', 'DELETE,INSERT,SELECT,UPDATE'),
     ('authenticated', 'episode_notifications', 'SELECT'), ('authenticated', 'episode_rating_stats', 'SELECT'),
     ('authenticated', 'episodes', 'DELETE,INSERT,SELECT,UPDATE'), ('authenticated', 'feedbacks', 'SELECT'),
     ('authenticated', 'marketing_consent_current', 'SELECT'), ('authenticated', 'my_work_progress', 'SELECT'),
     ('authenticated', 'nickname_words', 'DELETE,INSERT,SELECT,UPDATE'),
     ('authenticated', 'notification_emails', 'DELETE'), ('authenticated', 'profiles', 'SELECT'),
     ('authenticated', 'ratings', 'SELECT'), ('authenticated', 'reading_progress', 'DELETE,SELECT'),
     ('authenticated', 'reports', 'DELETE,SELECT'), ('authenticated', 'work_catalog', 'SELECT'), ('authenticated', 'work_rating_stats', 'SELECT'),
     ('authenticated', 'works', 'DELETE,INSERT,SELECT,UPDATE') $$,
  'G4 anon·authenticated 테이블 권한이 정책과 일치한다');
select results_eq(
  $$ select r.rolname::text collate "default", c.relname::text collate "default", x.privilege_type::text collate "default",
            string_agg(a.attname::text, ',' order by a.attnum) collate "default"
       from pg_attribute a
       join pg_class c on c.oid = a.attrelid
       join pg_namespace n on n.oid = c.relnamespace
       cross join lateral aclexplode(a.attacl) x
       join pg_roles r on r.oid = x.grantee
      where n.nspname = 'public' and a.attacl is not null and r.rolname in ('anon', 'authenticated')
      group by r.rolname, c.relname, x.privilege_type order by 1, 2, 3 $$,
  $$ values
     ('anon', 'author_profile', 'SELECT', 'id,pen_name,bio,updated_at'),
     ('authenticated', 'author_profile', 'SELECT', 'id,pen_name,bio,updated_at'),
     ('authenticated', 'author_profile', 'UPDATE', 'pen_name,bio'),
     ('authenticated', 'comment_likes', 'INSERT', 'comment_id,user_id'),
     ('authenticated', 'comments', 'INSERT', 'id,episode_id,parent_id,author_id,body'),
     ('authenticated', 'comments', 'UPDATE', 'body'),
     ('authenticated', 'feedbacks', 'INSERT', 'episode_id,user_id,body'),
     ('authenticated', 'notification_emails', 'INSERT', 'user_id,email'),
     ('authenticated', 'notification_emails', 'SELECT', 'user_id,email,verified_at,token_expires_at,updated_at'),
     ('authenticated', 'notification_emails', 'UPDATE', 'email'),
     ('authenticated', 'ratings', 'INSERT', 'episode_id,user_id,score'),
     ('authenticated', 'reading_progress', 'INSERT', 'user_id,episode_id,progress'),
     ('authenticated', 'reading_progress', 'UPDATE', 'user_id,episode_id,progress'),
     ('authenticated', 'reports', 'INSERT', 'target_type,target_id,reporter_id,reason'),
     ('authenticated', 'reports', 'UPDATE', 'resolved_at,resolved_by') $$,
  'G5 회원 쓰기는 서버가 정할 컬럼(created_at·처리·인증 상태)을 뺀 컬럼 단위 권한만 있다, author_profile 조회는 updated_by를 뺀다');
select ok(not has_function_privilege('anon', 'public.nickname_check(text)', 'execute')
      and not has_function_privilege('anon', 'public.contains_banned(text)', 'execute')
      and not has_function_privilege('anon', 'public.nickname_available(text)', 'execute'),
  'G6 비회원은 닉네임·금칙어 검사 함수를 실행할 수 없다');
select ok(has_function_privilege('authenticated', 'public.nickname_check(text)', 'execute'),
  'G6 로그인 사용자는 닉네임 검사를 실행할 수 있다');

-- T1–T2 비회원 ---------------------------------------------------------
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select results_eq(
  $$ select episode_id from public.episode_bodies
     where episode_id in ('f2000000-0000-0000-0000-000000000000', 'f2000000-0000-0000-0000-000000000001',
                          'f2000000-0000-0000-0000-000000000002') $$,
  $$ values ('f2000000-0000-0000-0000-000000000000'::uuid) $$,
  'T1 비회원: 프롤로그 본문만 보인다');
select results_eq(
  $$ select number from public.episodes where work_id = 'f1000000-0000-0000-0000-000000000001' order by 1 $$,
  $$ values (0), (1) $$,
  'T2 비회원: 예약 회차는 목록에서 숨겨진다');
reset role;

-- T3–T7 A 가입 ---------------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000a","role":"authenticated","aal":"aal1"}';
select is(
  (select count(*)::int from public.episode_bodies
    where episode_id in ('f2000000-0000-0000-0000-000000000000', 'f2000000-0000-0000-0000-000000000001',
                         'f2000000-0000-0000-0000-000000000002')),
  1, 'T3 로그인만 하고 가입 전이면 1화 본문이 안 보인다');
select throws_ok($$ select public.complete_onboarding('독자A', false, 't1', 'p1', false) $$,
  'P0001', 'age 14+ confirmation required', 'T4 만 14세 미동의 가입은 거부된다');
select throws_ok($$ select public.complete_onboarding('독자 A', true, 't1', 'p1', false) $$,
  'P0001', 'nickname not available', 'T5 공백 닉네임 거부');
select throws_ok($$ select public.complete_onboarding('독자!', true, 't1', 'p1', false) $$,
  'P0001', 'nickname not available', 'T5 특수문자 닉네임 거부');
select throws_ok($$ select public.complete_onboarding('시발놈', true, 't1', 'p1', false) $$,
  'P0001', 'nickname not available', 'T5 비속어 닉네임 거부');
select is(public.complete_onboarding('독자A', true, 't1', 'p1', true), '독자A', 'T6 정상 가입');
select is(
  (select count(*)::int from public.episode_bodies
    where episode_id in ('f2000000-0000-0000-0000-000000000000', 'f2000000-0000-0000-0000-000000000001',
                         'f2000000-0000-0000-0000-000000000002')),
  2, 'T7 가입 후 본문 2건이 보인다 (예약 회차 제외)');

-- T8–T11 B 가입·평점 ---------------------------------------------------
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000b","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.complete_onboarding('독자a', true, 't1', 'p1', false) $$,
  'P0001', 'nickname not available', 'T8 대소문자만 다른 닉네임은 중복');
select throws_ok($$ select public.complete_onboarding('독자A'::text, true, 't1', 'p1', false) $$,
  'P0001', 'nickname not available', 'T8 같은 닉네임은 중복');
select ok(public.complete_onboarding('', true, 't1', 'p1', false) is not null, 'T8 빈 값이면 랜덤 닉네임으로 가입');
select is((select count(*)::int from public.profiles where id <> auth.uid()), 0, 'T9 다른 회원 프로필은 안 보인다');
select is((select count(*)::int from public.consents), 4, 'T9 동의 이력은 본인 것 4건만 보인다');
select lives_ok(
  $$ insert into public.ratings (episode_id, user_id, score) values ('f2000000-0000-0000-0000-000000000001', auth.uid(), 5) $$,
  'T10 평점 등록');
select throws_ok(
  $$ insert into public.ratings (episode_id, user_id, score) values ('f2000000-0000-0000-0000-000000000001', auth.uid(), 1) $$,
  '23505', null, 'T10 같은 회차 재등록 불가');
select throws_ok($$ update public.ratings set score = 1 $$, '42501', null, 'T10 평점 수정 불가 (UPDATE 권한 없음)');
select is(
  (select score from public.ratings where episode_id = 'f2000000-0000-0000-0000-000000000001' and user_id = auth.uid()),
  5::smallint, 'T10 점수는 처음 값 그대로');
select results_eq(
  $$ select rating_count, rating_avg from public.episode_rating_stats where episode_id = 'f2000000-0000-0000-0000-000000000001' $$,
  $$ values (1, null::numeric) $$,
  'T11 평가 10개 미만이면 평균은 null');

-- T12–T16 댓글·답글·좋아요 ---------------------------------------------
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000a","role":"authenticated","aal":"aal1"}';
select lives_ok(
  $$ insert into public.comments (id, episode_id, author_id, body)
     values ('f3000000-0000-0000-0000-000000000001', 'f2000000-0000-0000-0000-000000000001', auth.uid(), '첫 댓글') $$,
  'T12 A 댓글 등록');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000b","role":"authenticated","aal":"aal1"}';
select lives_ok(
  $$ insert into public.comments (id, episode_id, parent_id, author_id, body)
     values ('f3000000-0000-0000-0000-000000000002', 'f2000000-0000-0000-0000-000000000001',
             'f3000000-0000-0000-0000-000000000001', auth.uid(), '답글') $$,
  'T12 B 답글 등록');
select throws_ok(
  $$ insert into public.comments (episode_id, parent_id, author_id, body)
     values ('f2000000-0000-0000-0000-000000000001', 'f3000000-0000-0000-0000-000000000002', auth.uid(), '답글의 답글') $$,
  'P0001', 'replies are one level only; reply to the top-level comment with @nickname', 'T12 답글의 답글은 거부');
select is_empty(
  $$ update public.comments set body = '해킹' where id = 'f3000000-0000-0000-0000-000000000001' returning id $$,
  'T13 B는 A 댓글을 수정할 수 없다 (0행)');
select throws_ok(
  $$ update public.comments set like_count = 999 where id = 'f3000000-0000-0000-0000-000000000002' $$,
  '42501', 'permission denied for table comments', 'T13 like_count 직접 수정은 권한 오류');
select lives_ok(
  $$ insert into public.comment_likes (comment_id, user_id) values ('f3000000-0000-0000-0000-000000000001', auth.uid()) $$,
  'T14 B가 A 댓글에 좋아요');
select throws_ok(
  $$ insert into public.comment_likes (comment_id, user_id) values ('f3000000-0000-0000-0000-000000000001', auth.uid()) $$,
  '23505', null, 'T14 좋아요 중복 불가');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000a","role":"authenticated","aal":"aal1"}';
select lives_ok(
  $$ insert into public.comment_likes (comment_id, user_id) values ('f3000000-0000-0000-0000-000000000001', auth.uid()) $$,
  'T14 본인 댓글에도 좋아요 가능');
select lives_ok($$ delete from public.comment_likes where user_id = auth.uid() $$, 'T14 좋아요 취소');
select is((select like_count from public.comment_feed where id = 'f3000000-0000-0000-0000-000000000001'), 1,
  'T14 취소 후 좋아요 수는 1');
select lives_ok($$ update public.comments set body = '첫 댓글(수정)' where id = 'f3000000-0000-0000-0000-000000000001' $$,
  'T15 본인 댓글 수정');
select results_eq(
  $$ select nickname, body, like_count, edited_at is not null from public.comment_feed
     where id = 'f3000000-0000-0000-0000-000000000001' $$,
  $$ values ('독자A'::text, '첫 댓글(수정)'::text, 1, true) $$,
  'T15 수정 후 본문 반영, 수정 표시(edited_at)');
select lives_ok($$ select public.delete_my_comment('f3000000-0000-0000-0000-000000000001') $$, 'T16 본인 댓글 삭제');
select results_eq(
  $$ select id, state, body, like_count from public.comment_feed
     where id in ('f3000000-0000-0000-0000-000000000001', 'f3000000-0000-0000-0000-000000000002') order by id $$,
  $$ values ('f3000000-0000-0000-0000-000000000001'::uuid, 'deleted'::text, null::text, 0),
            ('f3000000-0000-0000-0000-000000000002'::uuid, 'visible'::text, '답글'::text, 0) $$,
  'T16 삭제 댓글은 자리만 남고 본문을 가리며, 답글은 유지된다');

-- T17–T21 피드백·닉네임·탈퇴 함수 ---------------------------------------
select lives_ok(
  $$ insert into public.feedbacks (episode_id, user_id, body) values ('f2000000-0000-0000-0000-000000000001', auth.uid(), '다음엔 이랬으면') $$,
  'T17 최신 공개 회차(1화) 피드백 등록');
select throws_ok(
  $$ insert into public.feedbacks (episode_id, user_id, body) values ('f2000000-0000-0000-0000-000000000000', auth.uid(), '프롤로그') $$,
  'P0001', 'feedback is closed for this episode', 'T17 최신이 아닌 회차 피드백은 거부');
select throws_ok(
  $$ insert into public.feedbacks (episode_id, user_id, body) values ('f2000000-0000-0000-0000-000000000001', auth.uid(), '또') $$,
  'P0001', 'too fast', 'T17 10초 안에 연속 전송은 거부');
select is(
  (select count(*)::int from public.feedbacks
    where episode_id in ('f2000000-0000-0000-0000-000000000000', 'f2000000-0000-0000-0000-000000000001')),
  0, 'T18 회원은 피드백을 열람할 수 없다');
select lives_ok($$ select public.change_nickname('독자에이') $$, 'T19 닉네임 변경');
select throws_ok($$ select public.change_nickname('독자비') $$,
  'P0001', 'nickname can be changed once a week', 'T19 1주일 안에 다시 변경은 거부');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000c","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.complete_onboarding('독자A', true, 't1', 'p1', false) $$,
  'P0001', 'nickname not available', 'T20 변경 전 닉네임은 다른 사람이 쓸 수 없다');
select results_eq(
  $$ select public.nickname_check('독자 A'), public.nickname_check('시발놈'),
            public.nickname_check('독자에이'), public.nickname_check('새독자') $$,
  $$ values ('format'::text, 'banned'::text, 'taken'::text, 'ok'::text) $$,
  'T20b 닉네임 검사 사유 코드');
select throws_ok($$ select public.prepare_withdrawal('00000000-0000-0000-0000-00000000000a') $$,
  '42501', 'permission denied for function prepare_withdrawal', 'T21 회원은 탈퇴 함수를 직접 호출할 수 없다');
reset role;

select ok(
  exists (select 1 from public.profiles p
           join public.nickname_words a on a.kind = 'adj'
           join public.nickname_words n on n.kind = 'noun'
          where p.id = '00000000-0000-0000-0000-00000000000b' and p.nickname::text = a.word || n.word),
  'T8 랜덤 닉네임은 (형용사)+(명사) 조합이다');

-- W. 회원 쓰기 보강 (컬럼 단위 GRANT·트리거, 20261130000200·300) ------------
insert into public.notification_emails (user_id, email, verified_at, verify_token_hash, token_expires_at)
  values ('00000000-0000-0000-0000-00000000000b', 'old@example.com', now(), 'hash', now() + interval '1 day');
insert into public.episode_notifications (episode_id, user_id)
  values ('f2000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000000b');
insert into public.episodes (id, work_id, number, title, is_prologue, is_adult, publish_at) values
  ('f2000000-0000-0000-0000-000000000003', 'f1000000-0000-0000-0000-000000000001', 3, '3화 성인', false, true, now() - interval '1 hour');
select ok(public.is_latest_episode('f2000000-0000-0000-0000-000000000001'),
  'W1 공개 시각이 지난 성인 회차가 뒤에 있어도 1화가 최신 공개 회차다');
delete from public.episodes where id = 'f2000000-0000-0000-0000-000000000003';

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000b","role":"authenticated","aal":"aal1"}';
select throws_ok(
  $$ insert into public.feedbacks (episode_id, user_id, body, created_at)
     values ('f2000000-0000-0000-0000-000000000001', auth.uid(), '과거 시각', '2000-01-01') $$,
  '42501', null, 'W2 피드백 created_at은 정할 수 없다 (10초 간격 우회 차단)');
select throws_ok(
  $$ insert into public.consents (user_id, kind, agreed, source, created_at)
     values (auth.uid(), 'marketing_email', true, 'mypage', '2099-01-01') $$,
  '42501', null, 'W3 동의 이력은 직접 넣을 수 없다 (20261130000700: 변경은 set_marketing_consent RPC로만)');
select throws_ok(
  $$ insert into public.reports (target_type, target_id, reporter_id, reason, resolved_at)
     values ('comment', 'f3000000-0000-0000-0000-000000000001', auth.uid(), '신고', now()) $$,
  '42501', null, 'W4 신고자는 처리 결과를 쓸 수 없다');
select throws_ok($$ update public.notification_emails set verified_at = now() $$,
  '42501', null, 'W5 알림 메일 인증 상태는 직접 바꿀 수 없다');
select throws_ok($$ select verify_token_hash from public.notification_emails $$,
  '42501', null, 'W5 인증 토큰 해시는 읽을 수 없다');
select lives_ok($$ update public.notification_emails set email = 'new@example.com' $$, 'W6 알림 메일 주소 변경');
reset role;
select results_eq(
  $$ select email::text, verified_at, verify_token_hash, token_expires_at from public.notification_emails
      where user_id = '00000000-0000-0000-0000-00000000000b' $$,
  $$ values ('new@example.com'::text, null::timestamptz, null::text, null::timestamptz) $$,
  'W6 주소가 바뀌면 인증 상태가 초기화된다');

-- W7. 한 요청에 넣은 동의 행은 created_at이 같다 → 나중에 넣은 행이 현재 상태 (20261130000400)
-- 이 테스트는 한 트랜잭션이라 가입 때 넣은 동의 행도 created_at이 같다.
-- 클라이언트의 직접 insert는 20261130000700에서 막혔으므로 행은 postgres로 넣고, 현재 상태는 회원 권한으로 조회한다.
insert into public.consents (user_id, kind, agreed, source) values
  ('00000000-0000-0000-0000-00000000000b', 'marketing_email', true, 'mypage'),
  ('00000000-0000-0000-0000-00000000000b', 'marketing_email', false, 'mypage');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000b","role":"authenticated","aal":"aal1"}';
select is((select agreed from public.marketing_consent_current where user_id = auth.uid()), false,
  'W7 같은 시각의 [동의, 철회]는 철회가 현재 상태다');
reset role;
insert into public.consents (user_id, kind, agreed, source) values
  ('00000000-0000-0000-0000-00000000000b', 'marketing_email', false, 'mypage'),
  ('00000000-0000-0000-0000-00000000000b', 'marketing_email', true, 'mypage');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-00000000000b","role":"authenticated","aal":"aal1"}';
select is((select agreed from public.marketing_consent_current where user_id = auth.uid()), true,
  'W7 같은 시각의 [철회, 동의]는 동의가 현재 상태다');
reset role;

-- T22–T23 관리자 (MFA) -------------------------------------------------
insert into public.profiles (id, nickname, age_14_confirmed_at) values ('00000000-0000-0000-0000-0000000000ad', '작가', now());
insert into public.admins (user_id) values ('00000000-0000-0000-0000-0000000000ad');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000ad","role":"authenticated","aal":"aal1"}';
select is((select count(*)::int from public.feedbacks where episode_id = 'f2000000-0000-0000-0000-000000000001'), 0,
  'T22 관리자라도 aal1 세션이면 피드백을 못 본다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000ad","role":"authenticated","aal":"aal2"}';
select is((select count(*)::int from public.feedbacks where episode_id = 'f2000000-0000-0000-0000-000000000001'), 1,
  'T22 aal2 관리자는 피드백을 본다');
select is((select count(*)::int from public.episode_notifications), 1, 'T22b 관리자는 메일 발송 이력을 조회할 수 있다');
select lives_ok(
  $$ insert into public.comments (id, episode_id, parent_id, author_id, body)
     values ('f3000000-0000-0000-0000-000000000003', 'f2000000-0000-0000-0000-000000000001',
             'f3000000-0000-0000-0000-000000000001', auth.uid(), '작가입니다') $$,
  'T23 관리자 답글 등록');
select lives_ok($$ select public.admin_set_comment_hidden('f3000000-0000-0000-0000-000000000002', true, '스포일러') $$,
  'T23 관리자 댓글 숨김');
select is((select count(*)::int from public.admin_audit_logs where target = 'f3000000-0000-0000-0000-000000000002'), 1,
  'T23 숨김 처리는 감사 로그에 남는다');
reset role;

-- T24–T26 탈퇴 ---------------------------------------------------------
set local role service_role;
set local request.jwt.claims = '{"role":"service_role"}';
select lives_ok($$ select public.prepare_withdrawal('00000000-0000-0000-0000-00000000000a') $$,
  'T24 service_role은 탈퇴 준비 함수를 호출할 수 있다');
reset role;
delete from auth.users where id = '00000000-0000-0000-0000-00000000000a';
select results_eq(
  $$ select (select count(*)::int from public.profiles where id = '00000000-0000-0000-0000-00000000000a'),
            (select count(*)::int from public.consents where user_id = '00000000-0000-0000-0000-00000000000a'),
            (select count(*)::int from public.feedbacks
              where user_id is null and episode_id = 'f2000000-0000-0000-0000-000000000001'),
            (select count(*)::int from public.reserved_nicknames where nickname = '독자에이') $$,
  $$ values (0, 0, 1, 1) $$,
  'T24 탈퇴 시 프로필·동의는 삭제, 피드백은 연결만 끊겨 유지, 닉네임은 예약');

set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select results_eq(
  $$ select id, case when id = 'f3000000-0000-0000-0000-000000000002' then '(B)' else nickname end,
            state, body, is_admin_reply
     from public.comment_feed where episode_id = 'f2000000-0000-0000-0000-000000000001' order by id $$,
  $$ values ('f3000000-0000-0000-0000-000000000001'::uuid, '독자에이'::text, 'deleted'::text, null::text, false),
            ('f3000000-0000-0000-0000-000000000002'::uuid, '(B)'::text,     'hidden'::text,  null::text, false),
            ('f3000000-0000-0000-0000-000000000003'::uuid, '작가'::text,     'visible'::text, '작가입니다'::text, true) $$,
  'T25 탈퇴 회원 댓글은 스냅샷 닉네임, 숨김 댓글은 본문 가림, 관리자 답글은 작가 배지');
select throws_ok($$ select count(*) from public.marketing_consent_current $$, '42501', null,
  'T26 비회원은 동의 현황 뷰를 조회할 수 없다');
reset role;

-- T27–T28 카카오 프로필 삭제 트리거 (실제 auth.users·auth.identities) -----
insert into auth.users (id, email, raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000ee', 'a@kakao.com',
  '{"iss":"https://kauth.kakao.com","sub":"123","provider_id":"123","email":"a@kakao.com","email_verified":true,"name":"홍길동","full_name":"홍길동","nickname":"길동","avatar_url":"http://x","picture":"http://x","preferred_username":"길동","user_name":"길동"}');
insert into auth.identities (user_id, provider, provider_id, identity_data) values ('00000000-0000-0000-0000-0000000000ee', 'kakao', '123',
  '{"sub":"123","name":"홍길동","nickname":"길동","avatar_url":"http://x","email":"a@kakao.com"}');
update auth.users set raw_user_meta_data = raw_user_meta_data || '{"nickname":"다시","avatar_url":"y"}'
 where id = '00000000-0000-0000-0000-0000000000ee';
update auth.identities set identity_data = identity_data || '{"name":"홍길동"}'
 where user_id = '00000000-0000-0000-0000-0000000000ee';
select is((select raw_user_meta_data from auth.users where id = '00000000-0000-0000-0000-0000000000ee'),
  '{"iss":"https://kauth.kakao.com","sub":"123","provider_id":"123","email":"a@kakao.com","email_verified":true}'::jsonb,
  'T27 auth.users: 가입·재로그인 모두 닉네임·사진·이름 삭제, 식별 키·이메일 유지');
select is((select identity_data from auth.identities where user_id = '00000000-0000-0000-0000-0000000000ee'),
  '{"sub":"123","email":"a@kakao.com"}'::jsonb,
  'T27 auth.identities: 가입·재로그인 모두 프로필 삭제');
insert into auth.users (id, raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000ef', '{"sub":"456","nickname":"익명"}');
select results_eq(
  $$ select email, raw_user_meta_data from auth.users where id = '00000000-0000-0000-0000-0000000000ef' $$,
  $$ values (null::varchar, '{"sub":"456"}'::jsonb) $$,
  'T28 이메일 없는 계정도 가입되고 프로필은 삭제된다');

select * from finish();
rollback;
