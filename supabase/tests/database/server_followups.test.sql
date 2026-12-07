-- =====================================================================
-- 리뷰 후속 정리 pgTAP (20261130001800 작가 프로필·감사 로그 권한, 20261130001900 작품 개요 뷰)
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백한다. 테스트 사용자: …b1 관리자, …b2·b3 일반 회원, …b4 두 번째 관리자(탈퇴 연쇄 확인용).
-- 작품: …c1(공개 회차 2개 + 예약·성인·초안 회차), …c2(초안 회차만 있어 목록에서 빠진다).
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(38);

insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000b1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000b3'), ('00000000-0000-0000-0000-0000000000b4');
insert into public.profiles (id, nickname, age_14_confirmed_at) values
  ('00000000-0000-0000-0000-0000000000b1', '후속관리일', now()), ('00000000-0000-0000-0000-0000000000b2', '후속회원이', now()),
  ('00000000-0000-0000-0000-0000000000b3', '후속회원삼', now()), ('00000000-0000-0000-0000-0000000000b4', '후속관리사', now());
-- 다른 작업이 로컬 DB에 만든 관리자가 있어도 흔들리지 않도록 이 트랜잭션 안에서만 비운다(롤백됨)
set local session_replication_role = replica;
delete from public.admins;
set local session_replication_role = origin;
insert into public.admins (user_id) values ('00000000-0000-0000-0000-0000000000b1'), ('00000000-0000-0000-0000-0000000000b4');

insert into public.works (id, slug, title) values
  ('f1000000-0000-0000-0000-0000000000c1', 'followup-work', '후속 작품'),
  ('f1000000-0000-0000-0000-0000000000c2', 'followup-empty', '빈 작품');
insert into public.episodes (id, work_id, number, title, is_prologue, is_adult, publish_at) values
  ('f2000000-0000-0000-0000-0000000000c0', 'f1000000-0000-0000-0000-0000000000c1', 0, '프롤로그', true,  false, now() - interval '2 day'),
  ('f2000000-0000-0000-0000-0000000000c1', 'f1000000-0000-0000-0000-0000000000c1', 1, '1화',     false, false, now() - interval '1 day'),
  ('f2000000-0000-0000-0000-0000000000c2', 'f1000000-0000-0000-0000-0000000000c1', 2, '2화 예약', false, false, now() + interval '3 day'),
  ('f2000000-0000-0000-0000-0000000000c3', 'f1000000-0000-0000-0000-0000000000c1', 3, '3화 성인', false, true,  now() - interval '1 hour'),
  ('f2000000-0000-0000-0000-0000000000c4', 'f1000000-0000-0000-0000-0000000000c1', 4, '4화 초안', false, false, null),
  ('f2000000-0000-0000-0000-0000000000d1', 'f1000000-0000-0000-0000-0000000000c2', 1, '초안만', false, false, null);
-- 읽은 기록: 트리거가 updated_at을 now()로 고정하므로 시각을 정해 넣으려고 트리거를 건너뛴다
set local session_replication_role = replica;
insert into public.reading_progress (user_id, episode_id, progress, updated_at) values
  ('00000000-0000-0000-0000-0000000000b2', 'f2000000-0000-0000-0000-0000000000c0', 0.5,  now() - interval '2 hour'),
  ('00000000-0000-0000-0000-0000000000b2', 'f2000000-0000-0000-0000-0000000000c1', 0.97, now() - interval '1 hour'),
  ('00000000-0000-0000-0000-0000000000b2', 'f2000000-0000-0000-0000-0000000000c2', 0.1,  now()),
  ('00000000-0000-0000-0000-0000000000b2', 'f2000000-0000-0000-0000-0000000000c3', 0.2,  now()),
  ('00000000-0000-0000-0000-0000000000b3', 'f2000000-0000-0000-0000-0000000000c0', 0.3,  now() - interval '3 hour');
set local session_replication_role = origin;
create temp table ap_before on commit drop as select pen_name, bio from public.author_profile;
-- 로컬 DB에 이미 있는 감사 로그와 구분하려고 시작 시점의 개수를 기억한다
create temp table audit_base on commit drop as select count(*)::int as n from public.admin_audit_logs where action = 'author_profile.update';

-- A 작가 프로필 -------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1","role":"authenticated","aal":"aal2"}';
select lives_ok($$ update public.author_profile set pen_name = E'\t　​새필명﻿ ', bio = E' 소개 글　‌' where id $$,
  'A1 탭·전각 공백·폭 없는 공백이 앞뒤에 섞인 입력도 저장된다');
select results_eq($$ select pen_name, bio from public.author_profile $$, $$ values ('새필명'::text, '소개 글'::text) $$,
  'A1 앞뒤 공백류는 제거된다');
select throws_ok($$ update public.author_profile set pen_name = E' \t　​ ' where id $$, '23514', null,
  'A2 공백류뿐인 필명은 거부된다');
select throws_ok($$ update public.author_profile set pen_name = E'가\n나' where id $$, '23514', null,
  'A3 필명 안쪽의 줄바꿈은 거부된다');
select throws_ok($$ update public.author_profile set bio = E'첫 줄\n둘째 줄' where id $$, '23514', null,
  'A4 소개의 줄바꿈은 거부된다');
reset role;
select is((select count(*)::int - (select n from audit_base) from public.admin_audit_logs where action = 'author_profile.update'), 1,
  'A1 감사 로그는 필명·소개가 실제로 바뀐 저장 한 번만 남았다');
create temp table ap_mid on commit drop as select updated_at, updated_by from public.author_profile;

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1","role":"authenticated","aal":"aal2"}';
update public.author_profile set pen_name = E' \t새필명　', bio = E'　소개 글 ' where id;
reset role;
select is((select count(*)::int - (select n from audit_base) from public.admin_audit_logs where action = 'author_profile.update'), 1,
  'A5 공백만 바뀐 저장은 감사 로그를 남기지 않는다');
select results_eq($$ select updated_at, updated_by from public.author_profile $$, $$ select updated_at, updated_by from ap_mid $$,
  'A5 공백만 바뀐 저장은 수정 시각·수정자도 바꾸지 않는다');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1","role":"authenticated","aal":"aal2"}';
update public.author_profile set bio = E'바뀐 소개　' where id;
reset role;
select results_eq(
  $$ select detail #>> '{before,bio}', detail #>> '{after,bio}' from public.admin_audit_logs
      where action = 'author_profile.update' order by id desc limit 1 $$,
  $$ values ('소개 글'::text, '바뀐 소개'::text) $$, 'A6 실제 변경은 정리된 값으로 감사 로그에 남는다');
select throws_ok($$ alter table public.author_profile disable trigger author_profile_before_update;
                    update public.author_profile set pen_name = E' 가 ' $$, '23514', null,
  'A7 트리거를 건너뛰어도 제약이 앞뒤 공백을 거부한다');

-- A8~A13 정리되지 않던 공백류·줄바꿈류 (리뷰 LOW)
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1","role":"authenticated","aal":"aal2"}';
select throws_ok($$ update public.author_profile set pen_name = U&'\3164' where id $$, '23514', null,
  'A8 한글 채움 문자(U+3164)만으로 된 필명은 거부된다');
select throws_ok($$ update public.author_profile set pen_name = U&'\2060\115F' where id $$, '23514', null,
  'A9 U+2060·U+115F로만 된 필명은 거부된다');
select throws_ok($$ update public.author_profile set pen_name = E'가\u000b나' where id $$, '23514', null,
  'A10 필명 안쪽의 세로 탭(VT)은 거부된다');
select throws_ok($$ update public.author_profile set bio = U&'앞\2028뒤' where id $$, '23514', null,
  'A11 소개 안쪽의 줄 구분자(U+2028)는 거부된다');
select throws_ok($$ update public.author_profile set bio = U&'앞\0085뒤' where id $$, '23514', null,
  'A11 소개 안쪽의 NEL(U+0085)은 거부된다');
select lives_ok($$ update public.author_profile set pen_name = U&'\00A0\2007\202F진짜\00AD\3164\FFA0', bio = '' where id $$,
  'A12 NBSP·U+2007·U+202F·소프트 하이픈·한글 채움이 앞뒤에 섞인 입력도 저장된다');
reset role;
select results_eq($$ select pen_name, bio from public.author_profile $$, $$ values ('진짜'::text, ''::text) $$,
  'A12 앞뒤 공백류가 모두 제거된다');
-- DB 로케일과 관계없이 모든 대상 문자가 정리되는지 코드 포인트로 직접 확인
select is((select bool_and(public.author_text_clean(chr(c) || '가' || chr(c)) = '가')
             from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 173, 4447, 4448, 5760, 8192, 8199, 8203, 8205, 8206, 8232, 8233,
                               8239, 8287, 8288, 12288, 12644, 65279, 65440]) c), true,
  'A13 대상 문자 26종이 모두 앞뒤에서 제거된다(로케일 무관)');
select is(public.author_text_clean('가' || chr(32) || '나 x'), '가 나 x', 'A13 안쪽 공백과 일반 문자는 건드리지 않는다');

-- S service_role 권한 ---------------------------------------------------------------
set local role service_role;
set local request.jwt.claims = '{"role":"service_role"}';
select throws_ok($$ update public.admin_audit_logs set action = 'x' $$, '42501', null, 'S1 service_role은 감사 로그를 수정할 수 없다');
select throws_ok($$ delete from public.admin_audit_logs $$, '42501', null, 'S1 service_role은 감사 로그를 지울 수 없다');
select lives_ok($$ select count(*) from public.admin_audit_logs $$, 'S1 조회는 된다');
reset role;
-- 뷰는 수정할 수 없어 SQL 오류가 권한 오류보다 먼저 나므로 권한을 직접 확인한다
select ok(not exists (
  select 1 from unnest(array['comment_feed', 'episode_rating_stats', 'marketing_consent_current', 'work_rating_stats']) v
    cross join unnest(array['INSERT', 'UPDATE', 'DELETE']) p
   where has_table_privilege('service_role', 'public.' || v, p))
  and has_table_privilege('service_role', 'public.comment_feed', 'SELECT'),
  'S2 service_role은 수정할 수 없는 뷰 4개에 쓰기 권한이 없고 조회만 한다');
reset role;

-- C 작품 개요 뷰 ---------------------------------------------------------------------
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select results_eq(
  $$ select slug, published_count, start_episode_number, start_episode_is_prologue,
            last_published_at between now() - interval '25 hour' and now() - interval '23 hour'
       from public.work_catalog where id in ('f1000000-0000-0000-0000-0000000000c1', 'f1000000-0000-0000-0000-0000000000c2') $$,
  $$ values ('followup-work'::text, 2, 0, true, true) $$,
  'C1 비회원: 공개 회차만 센다(예약·성인·초안 제외), 시작은 프롤로그, 최근 공개는 1화의 시각, 공개 회차가 없는 작품은 빠진다');
select throws_ok($$ select * from public.my_work_progress $$, '42501', null, 'C2 비회원은 읽은 기록 뷰를 읽을 수 없다');
select is((select string_agg(column_name::text, ',' order by ordinal_position) from information_schema.columns
            where table_schema = 'public' and table_name = 'work_catalog'),
  'id,slug,title,logline,genres,cover_path,status,created_at,published_count,last_published_at,start_episode_number,start_episode_is_prologue',
  'C3 work_catalog 열');
reset role;

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b2","role":"authenticated","aal":"aal1"}';
select results_eq(
  $$ select work_id, episode_id, episode_number, is_prologue, progress from public.my_work_progress $$,
  $$ values ('f1000000-0000-0000-0000-0000000000c1'::uuid, 'f2000000-0000-0000-0000-0000000000c1'::uuid, 1, false, 0.97::real) $$,
  'C4 회원: 작품당 1행, 마지막으로 읽은 공개 회차(예약·성인 회차 기록은 무시)');
select is((select count(*)::int from public.work_catalog where id = 'f1000000-0000-0000-0000-0000000000c1' and published_count = 2), 1,
  'C5 회원에게도 공개 회차 수는 같다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b3","role":"authenticated","aal":"aal1"}';
select results_eq($$ select episode_number, progress from public.my_work_progress $$, $$ values (0, 0.3::real) $$,
  'C6 다른 회원의 읽은 기록은 보이지 않고 본인 기록만 나온다');
select is((select string_agg(column_name::text, ',' order by ordinal_position) from information_schema.columns
            where table_schema = 'public' and table_name = 'my_work_progress'),
  'work_id,episode_id,episode_number,is_prologue,progress,updated_at', 'C6 my_work_progress 열');

-- 관리자는 RLS상 초안·예약 회차도 보이지만 개요에는 공개 회차만 센다
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1","role":"authenticated","aal":"aal2"}';
select results_eq($$ select published_count, start_episode_number from public.work_catalog where id = 'f1000000-0000-0000-0000-0000000000c1' $$,
  $$ values (2, 0) $$, 'C7 관리자에게도 개요는 공개 회차 기준이다(초안·예약·성인 회차가 새지 않는다)');
select results_eq($$ select published_count, episode_count from public.admin_work_overview where id = 'f1000000-0000-0000-0000-0000000000c1' $$,
  $$ values (2, 5) $$, 'C8 관리자 작품 목록은 공개 회차 수와 전체 회차 수를 따로 준다');
select is((select o.last_published_at from public.admin_work_overview o where o.id = 'f1000000-0000-0000-0000-0000000000c1'),
  (select c.last_published_at from public.work_catalog c where c.id = 'f1000000-0000-0000-0000-0000000000c1'),
  'C8 최근 공개 시각은 두 뷰가 같은 기준(episode_visible)이다');
select ok(
  (select last_published_at from public.admin_work_overview where id = 'f1000000-0000-0000-0000-0000000000c1') < now(),
  'C8 성인·예약 회차의 시각은 최근 공개 시각이 되지 않는다');
reset role;

select ok(not has_table_privilege('service_role', 'public.work_catalog', 'select')
      and not has_table_privilege('service_role', 'public.my_work_progress', 'select')
      and not has_table_privilege('anon', 'public.my_work_progress', 'select')
      and has_table_privilege('anon', 'public.work_catalog', 'select'),
  'C9 권한: work_catalog는 비회원·회원, my_work_progress는 회원만, service_role은 둘 다 없다');

-- D 탈퇴 연쇄: 감사 로그를 service_role이 못 고쳐도 관리자 탈퇴의 연결 끊기는 그대로 된다 ---------------------------
select lives_ok($$ delete from auth.users where id = '00000000-0000-0000-0000-0000000000b1' $$,
  'D1 감사 로그가 있는 관리자가 탈퇴해도 막히지 않는다(둘 이상일 때)');
select is((select count(*)::int - (select n from audit_base) from public.admin_audit_logs where action = 'author_profile.update'), 3,
  'D1 그 관리자의 감사 로그는 지워지지 않고 남는다');
select is((select count(*)::int from public.admin_audit_logs where admin_id = '00000000-0000-0000-0000-0000000000b1'), 0,
  'D1 관리자 연결만 끊긴다(admin_id는 null)');

select * from finish();
rollback;
