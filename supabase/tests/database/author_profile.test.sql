-- =====================================================================
-- 작가 프로필 (20261130000500_author_profile.sql, DV-97) pgTAP
-- 원본 시나리오: claude.ai '작가-프로필-0500.md' T1~T9 (로컬 Postgres 16 + auth 스텁에서 검증한 것을 실제 auth 스키마로 옮김)
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백한다. 테스트 사용자는 …a1(일반 회원)·…a2(관리자) ID만 쓴다.
-- 개발 중 관리자 화면에서 필명을 바꿔도 깨지지 않도록 초기값 대신 테스트 시작 시점의 값과 비교한다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(24);

-- 준비 (postgres) ------------------------------------------------------
insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000a2');
insert into public.profiles (id, nickname, age_14_confirmed_at) values
  ('00000000-0000-0000-0000-0000000000a1', '프로필회원', now()),
  ('00000000-0000-0000-0000-0000000000a2', '프로필작가', now());
insert into public.admins (user_id) values ('00000000-0000-0000-0000-0000000000a2');
create temp table ap_before on commit drop as select pen_name, bio from public.author_profile;

select ok(not has_function_privilege('authenticated', 'public.author_profile_before_update()', 'execute')
      and not has_function_privilege('anon', 'public.author_profile_before_update()', 'execute'),
  'G 트리거 함수는 클라이언트가 직접 실행할 수 없다');

-- T1–T2 비회원 ---------------------------------------------------------
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select is((select count(*)::int from public.author_profile where char_length(pen_name) > 0), 1,
  'T1 비회원도 작가 필명을 조회한다 (1행)');
select throws_ok($$ update public.author_profile set pen_name = '비회원' where id $$, '42501', null,
  'T2 비회원 수정은 권한 오류');
reset role;

-- T3–T4 권한 없는 세션의 수정은 0행 ------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1","role":"authenticated","aal":"aal2"}';
select results_eq(
  $$ with u as (update public.author_profile set pen_name = '회원필명' where id returning 1) select count(*)::int from u $$,
  $$ values (0) $$,
  'T3 일반 회원 수정은 0행 반영 (aal2여도 관리자가 아니면 안 됨)');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2","role":"authenticated","aal":"aal1"}';
select results_eq(
  $$ with u as (update public.author_profile set pen_name = '미인증' where id returning 1) select count(*)::int from u $$,
  $$ values (0) $$,
  'T4 관리자라도 MFA 미통과(aal1) 세션이면 0행 반영');
reset role;
select results_eq($$ select pen_name, bio from public.author_profile $$, $$ select pen_name, bio from ap_before $$,
  'T3–T4 필명·소개는 그대로');

-- T5 관리자 aal2 수정 ---------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2","role":"authenticated","aal":"aal2"}';
select results_eq(
  $$ with u as (update public.author_profile set pen_name = '  바다작가  ', bio = '바다를 쓰는 사람' where id returning 1)
     select count(*)::int from u $$,
  $$ values (1) $$,
  'T5 aal2 관리자는 수정할 수 있다');
reset role;
select results_eq(
  $$ select pen_name, bio, updated_by, updated_at = now() from public.author_profile $$,
  $$ values ('바다작가'::text, '바다를 쓰는 사람'::text, '00000000-0000-0000-0000-0000000000a2'::uuid, true) $$,
  'T5 필명 앞뒤 공백 제거, updated_by·updated_at은 트리거가 채운다');
select results_eq(
  $$ select admin_id, target, detail from public.admin_audit_logs
      where action = 'author_profile.update' and admin_id = '00000000-0000-0000-0000-0000000000a2' $$,
  $$ select '00000000-0000-0000-0000-0000000000a2'::uuid, 'author_profile'::text,
            jsonb_build_object('before', jsonb_build_object('pen_name', b.pen_name, 'bio', b.bio),
                               'after',  jsonb_build_object('pen_name', '바다작가', 'bio', '바다를 쓰는 사람'))
       from ap_before b $$,
  'T5 감사 로그 1건에 변경 전후 값이 남는다');

-- T6–T8 관리자라도 막히는 변경 ------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2","role":"authenticated","aal":"aal2"}';
select throws_ok($$ update public.author_profile set updated_by = null where id $$, '42501', null,
  'T6 updated_by 직접 수정은 권한 오류');
select throws_ok($$ update public.author_profile set updated_at = now() - interval '1 day' where id $$, '42501', null,
  'T6 updated_at 직접 수정도 권한 오류');
select throws_ok($$ insert into public.author_profile (id, pen_name) values (true, '둘째') $$, '42501', null,
  'T7 행 추가는 권한 오류');
select throws_ok($$ delete from public.author_profile $$, '42501', null,
  'T7 행 삭제는 권한 오류');
select throws_ok($$ update public.author_profile set pen_name = '   ' where id $$, '23514', null,
  'T8 빈 필명(공백만)은 거부');
select throws_ok($$ update public.author_profile set pen_name = repeat('가', 21) where id $$, '23514', null,
  'T8 21자 필명은 거부');
select throws_ok($$ update public.author_profile set bio = repeat('가', 81) where id $$, '23514', null,
  'T8 81자 소개는 거부');
select lives_ok($$ update public.author_profile set pen_name = repeat('가', 20), bio = repeat('나', 80) where id $$,
  'T8 20자 필명·80자 소개는 허용');
reset role;
select is((select count(*)::int from public.author_profile), 1, 'T7 행은 항상 1개');
select throws_ok($$ insert into public.author_profile (id, pen_name) values (false, '둘째') $$, '23514', null,
  'T7 소유자 권한으로도 id=false 행은 넣을 수 없다');
select throws_ok($$ insert into public.author_profile (id, pen_name) values (true, '둘째') $$, '23505', null,
  'T7 소유자 권한으로도 두 번째 행은 넣을 수 없다');

-- T9 마지막 수정자인 관리자의 탈퇴 --------------------------------------
-- 삭제 시점의 세션을 관리자 본인으로 둔다. 트리거가 필명·소개가 그대로인 갱신을 건너뛰지 않으면
-- updated_by·감사 로그에 지워지는 관리자 id를 다시 넣으려다 외래 키 오류로 탈퇴가 막힌다(원 문서의 1차 실패).
set local role service_role;
set local request.jwt.claims = '{"role":"service_role"}';
select lives_ok($$ select public.prepare_withdrawal('00000000-0000-0000-0000-0000000000a2') $$,
  'T9 탈퇴 준비 함수 실행');
reset role;
-- 마지막 관리자는 탈퇴할 수 없으므로(20261130001400) 다른 관리자를 한 명 더 둔다
insert into public.admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a2","role":"authenticated","aal":"aal2"}';
select lives_ok($$ delete from auth.users where id = '00000000-0000-0000-0000-0000000000a2' $$,
  'T9 마지막 수정자인 관리자가 탈퇴해도 auth 사용자 삭제가 막히지 않는다');
select results_eq(
  $$ select pen_name, bio, updated_by from public.author_profile $$,
  $$ values (repeat('가', 20), repeat('나', 80), null::uuid) $$,
  'T9 updated_by만 비워지고 필명·소개는 그대로');
select results_eq(
  $$ select count(*)::int, count(admin_id)::int from public.admin_audit_logs
      where action = 'author_profile.update' and created_at = now() $$,
  $$ values (2, 0) $$,
  'T9 탈퇴로 감사 로그가 새로 생기지 않고(T5·T8 2건 그대로), 기존 로그는 관리자 연결만 끊긴다');

select * from finish();
rollback;
