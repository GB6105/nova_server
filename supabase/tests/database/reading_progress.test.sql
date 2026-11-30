-- =====================================================================
-- 읽은 위치 (20261130000900_reading_progress_max.sql) pgTAP
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백한다. 테스트 사용자는 …d1·…d2 ID만 쓴다. 회차는 seed의 첫 회차(프롤로그)를 쓴다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000d1'), ('00000000-0000-0000-0000-0000000000d2');

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated","aal":"aal1"}';
select public.complete_onboarding('진행시험일', true, 't1', 'p1', false);
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d2","role":"authenticated","aal":"aal1"}';
select public.complete_onboarding('진행시험이', true, 't1', 'p1', false);

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated","aal":"aal1"}';
select ok(not has_function_privilege('authenticated', 'public.reading_progress_before_write()', 'execute')
      and not has_function_privilege('anon', 'public.reading_progress_before_write()', 'execute'),
  'R1 트리거 함수는 클라이언트가 실행할 수 없다');
select throws_ok(
  $$ insert into public.reading_progress (user_id, episode_id, progress, updated_at)
     values (auth.uid(), (select id from public.episodes order by number, id limit 1), 0.5, '2000-01-01') $$,
  '42501', null, 'R2 클라이언트는 updated_at을 쓸 수 없다');

-- 웹 upsert와 같은 문장 (PostgREST는 보낸 컬럼 전부를 SET에 넣는다)
prepare up(real) as
  insert into public.reading_progress (user_id, episode_id, progress)
  values (auth.uid(), (select id from public.episodes order by number, id limit 1), $1)
  on conflict (user_id, episode_id) do update
    set user_id = excluded.user_id, episode_id = excluded.episode_id, progress = excluded.progress;
select lives_ok($$ execute up(0.98) $$, 'R3 처음 읽은 위치 저장');
select lives_ok($$ execute up(0.4) $$, 'R3 더 작은 값 upsert도 오류 없이 처리');
select is((select progress from public.reading_progress where user_id = auth.uid()), 0.98::real,
  'R3 작은 값을 보내도 가장 멀리 읽은 값이 유지된다');
select lives_ok($$ execute up(0.99) $$, 'R4 더 큰 값 upsert');
select is((select progress from public.reading_progress where user_id = auth.uid()), 0.99::real,
  'R4 더 큰 값으로 갱신된다');

-- R5 다른 회원 행 쓰기 거부
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d2","role":"authenticated","aal":"aal1"}';
select throws_ok(
  $$ insert into public.reading_progress (user_id, episode_id, progress)
     values ('00000000-0000-0000-0000-0000000000d1', (select id from public.episodes order by number, id limit 1), 0.1) $$,
  '42501', null, 'R5 다른 회원의 읽은 위치는 쓸 수 없다');
reset role;

-- R6 시각은 서버가 정하고, 키 변경은 막는다 (postgres로 시도해도 트리거가 적용된다)
update public.reading_progress set updated_at = '2000-01-01' where user_id = '00000000-0000-0000-0000-0000000000d1';
select is((select updated_at = now() from public.reading_progress where user_id = '00000000-0000-0000-0000-0000000000d1'), true,
  'R6 보낸 updated_at은 무시되고 서버 시각이 들어간다');
select throws_ok(
  $$ update public.reading_progress set episode_id = (select id from public.episodes order by number desc, id limit 1)
      where user_id = '00000000-0000-0000-0000-0000000000d1' $$,
  'P0001', 'reading_progress key cannot change', 'R6 회차를 바꾸는 UPDATE는 막힌다');

-- R7~R9 회원 권한으로 다시 확인
insert into public.episodes (id, work_id, number, title, is_prologue, publish_at)
select 'f2000000-0000-0000-0000-0000000000d9', work_id, 9999, '예약 회차', false, now() + interval '1 day'
  from public.episodes order by number, id limit 1;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated","aal":"aal1"}';
select throws_ok(
  $$ update public.reading_progress set updated_at = '2000-01-01' where user_id = auth.uid() $$,
  '42501', null, 'R7 회원이 UPDATE로 updated_at을 보내면 거부된다');
select throws_ok(
  $$ update public.reading_progress set episode_id = (select id from public.episodes order by number desc, id limit 1)
      where user_id = auth.uid() $$,
  'P0001', 'reading_progress key cannot change', 'R8 회원이 회차를 바꾸는 UPDATE는 거부된다');
select throws_ok(
  $$ insert into public.reading_progress (user_id, episode_id, progress)
     values (auth.uid(), 'f2000000-0000-0000-0000-0000000000d9', 0.1) $$,
  '42501', null, 'R9 공개 시각이 미래인 회차에는 쓸 수 없다');
reset role;

select * from finish();
rollback;
