-- =====================================================================
-- 마이페이지 광고성 메일 수신 동의 변경 (20261130000700_mypage_consent.sql) pgTAP
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백한다. 테스트 사용자는 …c1(가입 완료)·…c2(가입 미완료) ID만 쓴다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

-- 준비 (postgres) ------------------------------------------------------
insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000c1'), ('00000000-0000-0000-0000-0000000000c2');

-- C1 비회원·가입 미완료 ---------------------------------------------------
select ok(not has_function_privilege('anon', 'public.set_marketing_consent(boolean)', 'execute')
      and has_function_privilege('authenticated', 'public.set_marketing_consent(boolean)', 'execute'),
  'C1 set_marketing_consent는 authenticated만 실행할 수 있다');
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select throws_ok($$ select public.set_marketing_consent(true) $$, '42501', null, 'C1 비회원 호출은 권한 오류');
reset role;

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c2","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select public.set_marketing_consent(true) $$, 'P0001', 'not a member',
  'C2 가입 미완료 회원은 동의를 바꿀 수 없다');

-- C3 가입 (메일 미동의) — 클라이언트 insert 권한이 없어도 complete_onboarding이 동의 행을 넣는다 ------------
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c1","role":"authenticated","aal":"aal1"}';
select is(public.complete_onboarding('동의시험', true, 't1', 'p1', false), '동의시험',
  'C3 클라이언트 insert 권한 회수 뒤에도 가입은 동작한다');
select is((select agreed from public.marketing_consent_current), false, 'C3 가입 직후 수신 상태는 미동의');
select throws_ok($$ select public.set_marketing_consent(null) $$, 'P0001', 'agreed required', 'C3 null은 거부');

-- C4 직접 insert 거부 -----------------------------------------------------
select throws_ok(
  $$ insert into public.consents (user_id, kind, agreed, doc_version, source)
     values (auth.uid(), 'marketing_email', true, 'forged', 'mypage') $$,
  '42501', null, 'C4 회원이 consents에 직접 insert하면 거부된다');

-- C5 같은 상태면 행이 늘지 않는다 ------------------------------------------
select is(public.set_marketing_consent(false), false, 'C5 같은 상태로 부르면 값을 그대로 돌려준다');
select is((select count(*)::int from public.consents where kind = 'marketing_email'), 1,
  'C5 같은 상태면 동의 이력이 늘지 않는다');

-- C6 상태 변경 ------------------------------------------------------------
select is(public.set_marketing_consent(true), true, 'C6 동의로 변경');
reset role;
-- 처리방침 버전이 바뀐 뒤 재동의한 상황: 가장 최근에 동의한 privacy 버전을 따라야 한다
insert into public.consents (user_id, kind, agreed, doc_version, source)
values ('00000000-0000-0000-0000-0000000000c1', 'privacy', true, 'p2', 'recheck');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c1","role":"authenticated","aal":"aal1"}';
select public.set_marketing_consent(false);
select results_eq(
  $$ select agreed, source, doc_version from public.consents
      where kind = 'marketing_email' order by id $$,
  $$ values (false, 'signup', 'p1'), (true, 'mypage', 'p1'), (false, 'mypage', 'p2') $$,
  'C6 변경마다 source=mypage, doc_version=그 시점의 최근 privacy 버전인 행이 하나씩 생긴다');
select is((select agreed from public.marketing_consent_current), false, 'C6 현재 상태 뷰가 새 상태를 보여 준다');
select is((select count(*)::int from public.consents where kind = 'marketing_email'), 3, 'C6 이력은 추가만 된다 (3건)');
reset role;

select * from finish();
rollback;
