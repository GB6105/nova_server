-- =====================================================================
-- 관리자 화면(5-H) 서버 기능 pgTAP (20261130001100 감사 트리거·회차 저장 RPC, 001200 목록 뷰·관리자 동작, 001300 covers 버킷)
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백한다. 테스트 사용자: …f1 관리자(aal2/aal1), …f3 일반 회원, …f4 관리자 후보 회원.
-- 회차는 seed의 첫 회차를 쓰고, 새 작품·회차는 테스트 안에서 만든다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(57);

insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000f1'), ('00000000-0000-0000-0000-0000000000f3'), ('00000000-0000-0000-0000-0000000000f4');
insert into public.profiles (id, nickname, age_14_confirmed_at) values
  ('00000000-0000-0000-0000-0000000000f1', '관리시험일', now()),
  ('00000000-0000-0000-0000-0000000000f3', '관리시험삼', now()),
  ('00000000-0000-0000-0000-0000000000f4', '관리후보', now());
-- 다른 작업이 로컬 DB에 만든 관리자가 있어도 결과가 흔들리지 않도록 이 트랜잭션 안에서만 비운다(롤백됨).
-- 마지막 관리자 보호 트리거(20261130001400)를 건너뛰려면 세션 복제 역할로 지운다.
set local session_replication_role = replica;
delete from public.admins;
set local session_replication_role = origin;
insert into public.admins (user_id) values ('00000000-0000-0000-0000-0000000000f1');

-- 사용자 전환용 claims 문자열
-- A2 = 관리자 aal2, A1 = 관리자 aal1, M = 일반 회원

-- 권한: 비회원·회원·aal1 관리자는 쓸 수 없다 -----------------------------------------
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select throws_ok($$ insert into public.works (slug, title) values ('anon-work', 'x') $$, '42501', null, 'W1 비회원은 작품을 만들 수 없다');
select throws_ok($$ select * from public.admin_work_overview $$, '42501', null, 'V0 비회원은 관리자 뷰를 읽을 수 없다');
select throws_ok($$ select public.admin_add_admin('관리후보') $$, '42501', null, 'R0 비회원은 관리자 추가를 호출할 수 없다');
reset role;

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f3","role":"authenticated","aal":"aal1"}';
select throws_ok($$ insert into public.works (slug, title) values ('member-work', 'x') $$, '42501', null, 'W1 일반 회원은 작품을 만들 수 없다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal1"}';
select throws_ok($$ insert into public.works (slug, title) values ('aal1-work', 'x') $$, '42501', null, 'W1 aal1 관리자는 작품을 만들 수 없다');
reset role;

-- W2~W5 aal2 관리자: 작품·회차 쓰기와 감사 로그 --------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal2"}';
select lives_ok($$ insert into public.works (id, slug, title, synopsis) values
  ('f1000000-0000-0000-0000-0000000000f1', 'admin-test-work', '관리시험 작품', '줄거리 내용') $$, 'W2 aal2 관리자는 작품을 만든다');
select lives_ok($$ update public.works set title = '관리시험 작품2', synopsis = '바뀐 줄거리' where id = 'f1000000-0000-0000-0000-0000000000f1' $$,
  'W3 작품 수정');
reset role;
select results_eq(
  $$ select action, detail from public.admin_audit_logs where target = 'f1000000-0000-0000-0000-0000000000f1' order by id $$,
  $$ values ('works.insert'::text, '{"title": "관리시험 작품"}'::jsonb),
            ('works.update', '{"changed": ["synopsis", "title"], "title": "관리시험 작품2"}'::jsonb) $$,
  'W4 작품 쓰기가 감사 로그에 남고 줄거리 내용은 들어가지 않는다');
update public.works set updated_at = '2000-01-01' where id = 'f1000000-0000-0000-0000-0000000000f1';
select is((select updated_at = now() from public.works where id = 'f1000000-0000-0000-0000-0000000000f1'), true,
  'W5 works.updated_at은 서버가 갱신한다');

-- E 회차 저장 RPC ---------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f3","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.admin_save_episode('f1000000-0000-0000-0000-0000000000f1', null, '제목', '본문', false, null) $$,
  'P0001', 'admin only', 'E1 일반 회원은 회차를 저장할 수 없다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.admin_save_episode('f1000000-0000-0000-0000-0000000000f1', null, '제목', '본문', false, null) $$,
  'P0001', 'admin only', 'E1 aal1 관리자는 회차를 저장할 수 없다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal2"}';
select throws_ok($$ select public.admin_save_episode('f1000000-0000-0000-0000-0000000000f1', null, '  ', '본문', false, null) $$,
  'P0001', 'title required', 'E2 제목이 비면 거부');
select throws_ok($$ select public.admin_save_episode('f1000000-0000-0000-0000-0000000000f1', null, '제목', '', false, null) $$,
  'P0001', 'body required', 'E2 본문이 비면 거부');
create temp table saved (n int, id uuid) on commit drop;
grant all on saved to authenticated;
insert into saved select 1, public.admin_save_episode('f1000000-0000-0000-0000-0000000000f1', null, '프롤로그', '비밀 본문 내용', true, now() - interval '1 day');
insert into saved select 2, public.admin_save_episode('f1000000-0000-0000-0000-0000000000f1', null, '1화 예약', '두 번째 본문', false, now() + interval '1 day');
select results_eq(
  $$ select e.number, e.title, e.is_prologue, b.body from public.episodes e join public.episode_bodies b on b.episode_id = e.id
      where e.work_id = 'f1000000-0000-0000-0000-0000000000f1' order by e.number $$,
  $$ values (0, '프롤로그'::text, true, '비밀 본문 내용'::text), (1, '1화 예약', false, '두 번째 본문') $$,
  'E3 회차와 본문이 함께 저장되고 번호는 0부터 자동 부여된다');
select lives_ok($$ select public.admin_save_episode('f1000000-0000-0000-0000-0000000000f1', (select id from saved where n = 2),
  '1화 공개', '고친 본문', false, now() - interval '1 hour') $$, 'E4 회차 수정');
select results_eq(
  $$ select e.number, e.title, b.body, e.publish_at <= now() from public.episodes e join public.episode_bodies b on b.episode_id = e.id
      where e.id = (select id from saved where n = 2) $$,
  $$ values (1, '1화 공개'::text, '고친 본문'::text, true) $$, 'E4 수정은 번호를 유지하고 본문을 갱신한다');
select throws_ok($$ select public.admin_save_episode('f1000000-0000-0000-0000-0000000000f1', 'f2000000-0000-0000-0000-0000000000ff', '제목', '본문', false, null) $$,
  'P0001', 'episode not found', 'E5 없는 회차 수정은 거부');
reset role;
select results_eq(
  $$ select action, count(*)::int from public.admin_audit_logs
      where action in ('episodes.insert', 'episode_bodies.insert') group by action order by action $$,
  $$ values ('episode_bodies.insert'::text, 2), ('episodes.insert', 2) $$,
  'E6 회차·본문 등록이 감사 로그에 남는다');
select is((select count(*)::int from public.admin_audit_logs where detail::text like '%비밀 본문%' or detail::text like '%고친 본문%'), 0,
  'E6 감사 로그에는 본문 내용이 들어가지 않는다 (글자 수만)');

-- V 목록 뷰 ----------------------------------------------------------------------
-- 준비: 피드백(트리거 우회), 댓글, 신고, 동의
set local session_replication_role = replica;
insert into public.feedbacks (id, episode_id, user_id, body) overriding system value
values (900001, (select id from saved where n = 2), '00000000-0000-0000-0000-0000000000f3', '피드백 내용');
set local session_replication_role = origin;
insert into public.comments (id, episode_id, author_id, body) values
  ('f3000000-0000-0000-0000-0000000000f1', (select id from saved where n = 2), '00000000-0000-0000-0000-0000000000f3', '댓글 내용');
insert into public.reports (target_type, target_id, reporter_id, reason)
values ('comment', 'f3000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000f4', '신고');
insert into public.consents (user_id, kind, agreed, source) values ('00000000-0000-0000-0000-0000000000f4', 'marketing_email', true, 'signup');

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal1"}';
select is((select (select count(*) from public.admin_work_overview) + (select count(*) from public.admin_feedback_overview)
                + (select count(*) from public.admin_comment_overview) + (select count(*) from public.admin_member_overview)
                + (select count(*) from public.admin_account_overview))::int, 0, 'V1 aal1 관리자에게는 모든 관리자 뷰가 비어 있다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f3","role":"authenticated","aal":"aal1"}';
select is((select (select count(*) from public.admin_work_overview) + (select count(*) from public.admin_feedback_overview)
                + (select count(*) from public.admin_comment_overview) + (select count(*) from public.admin_member_overview)
                + (select count(*) from public.admin_account_overview))::int, 0, 'V1 일반 회원에게도 모든 관리자 뷰가 비어 있다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal2"}';
select results_eq(
  $$ select published_count, episode_count, last_published_at is not null from public.admin_work_overview
      where id = 'f1000000-0000-0000-0000-0000000000f1' $$,
  $$ values (2, 2, true) $$, 'V2 작품 목록: 공개 회차 수·전체 회차 수·최근 공개 시각');
select results_eq(
  $$ select nickname, body, episode_number, read_at is null from public.admin_feedback_overview where id = 900001 $$,
  $$ values ('관리시험삼'::text, '피드백 내용'::text, 1, true) $$, 'V3 피드백 목록: 닉네임·내용·회차·읽음 여부');
select results_eq(
  $$ select nickname, state, body, report_count, open_report_count from public.admin_comment_overview
      where id = 'f3000000-0000-0000-0000-0000000000f1' $$,
  $$ values ('관리시험삼'::text, 'visible'::text, '댓글 내용'::text, 1, 1) $$, 'V4 댓글 목록: 닉네임·상태·신고 수');
select results_eq(
  $$ select nickname, marketing_email, comment_count from public.admin_member_overview
      where id in ('00000000-0000-0000-0000-0000000000f3', '00000000-0000-0000-0000-0000000000f4') order by nickname $$,
  $$ values ('관리시험삼'::text, false, 1), ('관리후보'::text, true, 0) $$, 'V5 회원 목록: 닉네임·메일 수신 여부·댓글 수');
select is((select string_agg(column_name::text, ',' order by ordinal_position) from information_schema.columns
            where table_schema = 'public' and table_name = 'admin_member_overview'),
  'id,nickname,created_at,marketing_email,comment_count', 'V5 회원 뷰에는 닉네임 외 개인 식별 열이 없다');
select results_eq($$ select nickname, granted_by_nickname from public.admin_account_overview $$,
  $$ values ('관리시험일'::text, null::text) $$, 'V6 관리자 목록');

-- F 피드백 읽음 처리 ----------------------------------------------------------------
select lives_ok($$ select public.admin_set_feedback_read(900001, true) $$, 'F1 읽음 처리');
select lives_ok($$ select public.admin_set_feedback_read(900001, true) $$, 'F1 같은 상태로 다시 불러도 오류가 없다');
select results_eq($$ select read_at is not null from public.admin_feedback_overview where id = 900001 $$, $$ values (true) $$, 'F1 읽음 상태가 보인다');
select throws_ok($$ select public.admin_set_feedback_read(999999, true) $$, 'P0001', 'not found', 'F2 없는 피드백');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f3","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.admin_set_feedback_read(900001, false) $$, 'P0001', 'admin only', 'F3 일반 회원은 읽음 처리를 못 한다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.admin_set_feedback_read(900001, false) $$, 'P0001', 'admin only', 'F3 aal1 관리자도 읽음 처리를 못 한다');
reset role;
select is((select count(*)::int from public.admin_audit_logs where action = 'feedback.read' and target = '900001'), 1,
  'F4 읽음 처리는 감사 로그에 한 번만 남는다');

-- R 관리자 추가·회수 ------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f3","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.admin_add_admin('관리후보') $$, 'P0001', 'admin only', 'R1 일반 회원은 관리자를 추가할 수 없다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.admin_add_admin('관리후보') $$, 'P0001', 'admin only', 'R1 aal1 관리자는 관리자를 추가할 수 없다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal2"}';
select throws_ok($$ insert into public.admins (user_id, granted_by) values ('00000000-0000-0000-0000-0000000000f4', null) $$,
  '42501', null, 'R2 admins에 직접 insert할 수 없다 (RPC만)');
select throws_ok($$ select public.admin_add_admin('없는닉네임') $$, 'P0001', 'member not found', 'R3 없는 회원');
select throws_ok($$ select public.admin_remove_admin('00000000-0000-0000-0000-0000000000f1') $$, 'P0001', 'last admin', 'R4 마지막 관리자는 회수할 수 없다');
select is(public.admin_add_admin('관리후보'), '00000000-0000-0000-0000-0000000000f4'::uuid, 'R5 닉네임으로 관리자 추가');
select throws_ok($$ select public.admin_add_admin('관리후보') $$, 'P0001', 'already admin', 'R5 이미 관리자');
select results_eq($$ select nickname, granted_by_nickname from public.admin_account_overview order by nickname $$,
  $$ values ('관리시험일'::text, null::text), ('관리후보', '관리시험일') $$, 'R5 관리자 목록에 등록한 관리자가 보인다');
select lives_ok($$ select public.admin_remove_admin('00000000-0000-0000-0000-0000000000f4') $$, 'R6 관리자 회수');
select throws_ok($$ select public.admin_remove_admin('00000000-0000-0000-0000-0000000000f4') $$, 'P0001', 'not an admin', 'R6 관리자가 아닌 회원');
reset role;
select is((select string_agg(action, ',' order by id) from public.admin_audit_logs where action like 'admin.%'), 'admin.grant,admin.revoke',
  'R7 추가·회수가 감사 로그에 남는다');

-- R8 영문 닉네임은 대소문자와 상관없이 찾는다 (nickname은 citext)
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000f5');
insert into public.profiles (id, nickname, age_14_confirmed_at) values ('00000000-0000-0000-0000-0000000000f5', 'TargetCase', now());
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal2"}';
select is(public.admin_add_admin('targetcase'), '00000000-0000-0000-0000-0000000000f5'::uuid, 'R8 대소문자가 달라도 닉네임으로 관리자를 추가한다');
reset role;
delete from public.admins where user_id = '00000000-0000-0000-0000-0000000000f5';

-- L 마지막 관리자 보호 (20261130001400): 회수·탈퇴 두 경로가 같은 트리거를 거친다 -------------------------------
select throws_ok($$ delete from public.admins $$, 'P0001', 'last admin', 'L1 마지막 관리자 행은 지울 수 없다');
select throws_ok($$ delete from auth.users where id = '00000000-0000-0000-0000-0000000000f1' $$, 'P0001', 'last admin',
  'L2 탈퇴(auth.users 삭제 → profiles → admins cascade) 경로도 마지막 관리자면 거부된다');
insert into public.admins (user_id) values ('00000000-0000-0000-0000-0000000000f4');
select throws_ok($$ delete from public.admins $$, 'P0001', 'last admin', 'L3 한 문장이 관리자를 모두 지우는 것도 거부된다');
select lives_ok($$ delete from auth.users where id = '00000000-0000-0000-0000-0000000000f4' $$, 'L4 관리자가 둘이면 한 명의 탈퇴는 허용된다');
select is((select count(*)::int from public.admins), 1, 'L4 한 명이 남는다');
select ok((select prosrc from pg_proc where proname = 'admins_lock_before_delete') like '%update public.admin_delete_guard%'
      and (select count(*) from pg_trigger where tgrelid = 'public.admins'::regclass
            and tgname in ('admins_last_guard_before', 'admins_last_guard_after')) = 2
      and (select tgtype & 1 from pg_trigger where tgrelid = 'public.admins'::regclass and tgname = 'admins_last_guard_before') = 1,
  'L5 실제 관리자 행 삭제만 직렬화하고 문장 뒤 마지막 관리자를 확인한다');

-- B covers 버킷 --------------------------------------------------------------------
select results_eq($$ select public, file_size_limit, allowed_mime_types from storage.buckets where id = 'covers' $$,
  $$ values (true, 2097152::bigint, array['image/jpeg', 'image/png', 'image/webp']) $$, 'B1 covers는 공개 버킷이고 2 MiB·이미지 MIME으로 제한된다');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f3","role":"authenticated","aal":"aal1"}';
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('covers', 'w/member.png') $$, '42501', null, 'B2 일반 회원은 표지를 올릴 수 없다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal1"}';
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('covers', 'w/aal1.png') $$, '42501', null, 'B2 aal1 관리자는 표지를 올릴 수 없다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","aal":"aal2"}';
select lives_ok($$ insert into storage.objects (bucket_id, name) values ('covers', 'w/admin.png') $$, 'B3 aal2 관리자는 표지를 올릴 수 있다');
-- storage.objects는 SQL로 직접 지울 수 없고(storage.protect_delete) Storage API로 지운다. API가 평가할 정책이 있는지만 확인한다.
select is((select count(*)::int from pg_policies where schemaname = 'storage' and tablename = 'objects'
            and policyname in ('covers_admin_select', 'covers_admin_insert', 'covers_admin_update', 'covers_admin_delete')), 4,
  'B4 covers의 읽기 목록·등록·수정·삭제 정책이 모두 있다');
reset role;

select * from finish();
rollback;
