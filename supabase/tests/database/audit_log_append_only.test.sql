-- =====================================================================
-- 감사 로그 추가 전용 pgTAP (20261130002000)
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백한다. 테스트 사용자: …a1·…a2 관리자, …a3 감사 로그가 남은 전 관리자(일반 회원).
-- 프로필을 직접 넣어 동의 이력이 없으므로, 막히는 이유는 감사 로그 트리거뿐이다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(16);

insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000a2'),
  ('00000000-0000-0000-0000-0000000000a3');
insert into public.profiles (id, nickname, age_14_confirmed_at) values
  ('00000000-0000-0000-0000-0000000000a1', '감사관리일', now()), ('00000000-0000-0000-0000-0000000000a2', '감사관리이', now()),
  ('00000000-0000-0000-0000-0000000000a3', '감사회원삼', now());
-- 다른 작업이 로컬 DB에 만든 관리자가 있어도 흔들리지 않도록 이 트랜잭션 안에서만 비운다(롤백됨)
set local session_replication_role = replica;
delete from public.admins;
set local session_replication_role = origin;
insert into public.admins (user_id) values ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000a2');
insert into public.admin_audit_logs (admin_id, action, target, detail) values
  ('00000000-0000-0000-0000-0000000000a1', 'aud.test', 'aud-t1', '{"k": 1}'),
  ('00000000-0000-0000-0000-0000000000a2', 'aud.test', 'aud-t2', null),
  ('00000000-0000-0000-0000-0000000000a3', 'aud.test', 'aud-t3', null);

-- A1~A3 소유자(postgres)도 수정·삭제·TRUNCATE를 할 수 없다 ---------------------
select throws_ok($$ update public.admin_audit_logs set action = 'x' where target = 'aud-t1' $$,
  'P0001', 'admin_audit_logs is append-only', 'A1 소유자도 감사 로그를 수정할 수 없다');
select throws_ok($$ delete from public.admin_audit_logs where target = 'aud-t1' $$,
  'P0001', 'admin_audit_logs is append-only', 'A2 소유자도 감사 로그를 지울 수 없다');
select throws_ok($$ truncate public.admin_audit_logs $$,
  'P0001', 'admin_audit_logs is append-only', 'A3 TRUNCATE도 막는다');

-- A4~A6 탈퇴 연쇄가 아니면 관리자 연결을 끊을 수 없다 -----------------------------
select throws_ok($$ update public.admin_audit_logs set admin_id = null where target = 'aud-t1' $$,
  'P0001', 'admin_audit_logs is append-only', 'A4 사용자가 남아 있으면 admin_id를 직접 비울 수 없다');
-- auth 사용자를 남긴 채 프로필만 지우는 것은 탈퇴가 아니다(외래 키의 set null도 막힌다)
select throws_ok($$ delete from public.profiles where id = '00000000-0000-0000-0000-0000000000a3' $$,
  'P0001', 'admin_audit_logs is append-only', 'A5 auth 사용자가 남아 있으면 프로필만 지워 감사 로그 연결을 끊을 수 없다');
select is((select admin_id from public.admin_audit_logs where target = 'aud-t3'), '00000000-0000-0000-0000-0000000000a3'::uuid,
  'A5 감사 로그의 관리자 연결이 그대로 남는다');
-- 같은 문장 안에서 탈퇴와 함께 고치려 해도, 그 시점에는 프로필이 남아 있어 막힌다
select throws_ok(
  $$ with d as (delete from auth.users where id = '00000000-0000-0000-0000-0000000000a1' returning id)
     update public.admin_audit_logs set admin_id = null, target = 'x' where admin_id in (select id from d) $$,
  'P0001', 'admin_audit_logs is append-only', 'A6 탈퇴하는 문장 안에서 감사 로그를 함께 고칠 수 없다');

-- A7~A12 탈퇴(auth 사용자 삭제)의 연쇄는 된다 ------------------------------------
select lives_ok($$ delete from auth.users where id = '00000000-0000-0000-0000-0000000000a1' $$,
  'A7 감사 로그가 있는 관리자가 탈퇴해도 막히지 않는다(관리자가 둘 이상일 때)');
select results_eq(
  $$ select action, target, detail, admin_id is null from public.admin_audit_logs where target = 'aud-t1' $$,
  $$ values ('aud.test', 'aud-t1', '{"k": 1}'::jsonb, true) $$,
  'A8 감사 로그는 남고 admin_id만 null이 된다');
select throws_ok($$ update public.admin_audit_logs set target = 'x' where target = 'aud-t1' $$,
  'P0001', 'admin_audit_logs is append-only', 'A9 연결이 끊긴 감사 로그도 수정할 수 없다');
select throws_ok($$ delete from public.admin_audit_logs where target = 'aud-t1' $$,
  'P0001', 'admin_audit_logs is append-only', 'A10 연결이 끊긴 감사 로그도 지울 수 없다');
select lives_ok($$ delete from auth.users where id = '00000000-0000-0000-0000-0000000000a3' $$,
  'A11 감사 로그가 남은 전 관리자(일반 회원)의 탈퇴도 막히지 않는다');
select ok((select admin_id is null from public.admin_audit_logs where target = 'aud-t3'),
  'A12 전 관리자의 감사 로그도 남고 연결만 끊긴다');

-- A13 마지막 관리자 보호는 감사 로그가 있어도 그대로 드러난다 ------------------------
select throws_ok($$ delete from auth.users where id = '00000000-0000-0000-0000-0000000000a2' $$,
  'P0001', 'last admin', 'A13 감사 로그가 있는 마지막 관리자의 탈퇴는 last admin으로 막힌다');

-- A14·A15 service_role은 조회만 한다 ---------------------------------------------
set local role service_role;
set local request.jwt.claims = '{"role":"service_role"}';
select throws_ok(
  $$ insert into public.admin_audit_logs (admin_id, action, target, created_at)
     values ('00000000-0000-0000-0000-0000000000a2', 'admin.grant', 'aud-t14', '2020-01-01') $$,
  '42501', null, 'A14 service_role은 감사 로그를 추가할 수 없다(다른 관리자 명의·과거 시각 위조 방지)');
select lives_ok($$ select count(*) from public.admin_audit_logs $$, 'A15 service_role의 조회는 된다');
reset role;

select * from finish();
rollback;
