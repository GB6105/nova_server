-- =====================================================================
-- 숨긴 댓글 수정 차단·comment_feed 추가 열 (20261130001000_comment_feed_extras.sql) pgTAP
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백한다. 테스트 사용자는 …e1·…e2 ID만 쓴다. 회차는 seed의 첫 회차(프롤로그)를 쓴다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(15);

insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000e1'), ('00000000-0000-0000-0000-0000000000e2');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","aal":"aal1"}';
select public.complete_onboarding('피드시험일', true, 't1', 'p1', false);
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","aal":"aal1"}';
select public.complete_onboarding('피드시험이', true, 't1', 'p1', false);
reset role;

-- 준비: e1의 원댓글 P, 보이는 댓글 V, 숨긴 댓글 H / P의 답글 3개(보임·숨김·삭제) -------------------------
create temp table ep on commit drop as select id from public.episodes order by number, id limit 1;
grant select on ep to authenticated, anon;
insert into public.comments (id, episode_id, parent_id, author_id, body)
select x.id::uuid, (select id from ep), x.parent::uuid, '00000000-0000-0000-0000-0000000000e1', x.body
  from (values
    ('f3000000-0000-0000-0000-0000000000e1', null, '원댓글 P'),
    ('f3000000-0000-0000-0000-0000000000e2', null, '보이는 댓글 V'),
    ('f3000000-0000-0000-0000-0000000000e3', null, '숨긴 댓글 H'),
    ('f3000000-0000-0000-0000-0000000000e4', 'f3000000-0000-0000-0000-0000000000e1', '답글 1'),
    ('f3000000-0000-0000-0000-0000000000e5', 'f3000000-0000-0000-0000-0000000000e1', '답글 2 숨김'),
    ('f3000000-0000-0000-0000-0000000000e6', 'f3000000-0000-0000-0000-0000000000e1', '답글 3 삭제')
  ) as x(id, parent, body);
update public.comments set hidden_at = now() where id in
  ('f3000000-0000-0000-0000-0000000000e3', 'f3000000-0000-0000-0000-0000000000e5');
update public.comments set deleted_at = now(), body = '' where id = 'f3000000-0000-0000-0000-0000000000e6';

-- E1~E3 본문 수정 ------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","aal":"aal1"}';
select results_eq(
  $$ with u as (update public.comments set body = '고침' where id = 'f3000000-0000-0000-0000-0000000000e3' returning 1)
     select count(*)::int from u $$, $$ values (0) $$, 'E1 작성자라도 숨긴 댓글은 수정할 수 없다');
select results_eq(
  $$ with u as (update public.comments set body = '고침' where id = 'f3000000-0000-0000-0000-0000000000e6' returning 1)
     select count(*)::int from u $$, $$ values (0) $$, 'E2 삭제한 댓글도 수정할 수 없다');
select results_eq(
  $$ with u as (update public.comments set body = '고침' where id = 'f3000000-0000-0000-0000-0000000000e2' returning 1)
     select count(*)::int from u $$, $$ values (1) $$, 'E3 보이는 댓글은 수정할 수 있다');
reset role;
select is((select body from public.comments where id = 'f3000000-0000-0000-0000-0000000000e3'), '숨긴 댓글 H',
  'E1 숨긴 댓글의 본문은 그대로다');
select is((select count(*)::int from pg_policies where tablename = 'comments' and policyname = 'comments_update_own'
            and qual like '%hidden_at IS NULL%'), 1, 'E4 수정 정책이 hidden_at을 확인한다');

-- 숨김 해제 뒤에는 다시 수정할 수 있다 (관리자 경로 admin_set_comment_hidden은 정책과 무관)
update public.comments set hidden_at = null where id = 'f3000000-0000-0000-0000-0000000000e3';
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","aal":"aal1"}';
select results_eq(
  $$ with u as (update public.comments set body = '다시 고침' where id = 'f3000000-0000-0000-0000-0000000000e3' returning 1)
     select count(*)::int from u $$, $$ values (1) $$, 'E5 숨김이 풀리면 다시 수정할 수 있다');

-- F1~F4 liked_by_me: e1이 P에 좋아요, e2는 좋아요 없음 ------------------------------------------
select lives_ok($$ insert into public.comment_likes (comment_id, user_id)
  values ('f3000000-0000-0000-0000-0000000000e1', auth.uid()) $$, 'F0 좋아요 등록');
select is((select liked_by_me from public.comment_feed where id = 'f3000000-0000-0000-0000-0000000000e1'), true,
  'F1 좋아요한 본인에게는 true');
select is((select count(*)::int from public.comment_feed where liked_by_me), 1, 'F1 본인이 누른 댓글만 true다');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","aal":"aal1"}';
select is((select liked_by_me from public.comment_feed where id = 'f3000000-0000-0000-0000-0000000000e1'), false,
  'F2 다른 회원의 좋아요는 false');
reset role;
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select is((select liked_by_me from public.comment_feed where id = 'f3000000-0000-0000-0000-0000000000e1'), false,
  'F3 비회원은 false');

-- G reply_count: 삭제·숨김 답글도 센다, 답글 행은 0 ----------------------------------------------
select results_eq(
  $$ select id, reply_count from public.comment_feed
      where id in ('f3000000-0000-0000-0000-0000000000e1', 'f3000000-0000-0000-0000-0000000000e2',
                   'f3000000-0000-0000-0000-0000000000e4') order by id $$,
  $$ values ('f3000000-0000-0000-0000-0000000000e1'::uuid, 3), ('f3000000-0000-0000-0000-0000000000e2'::uuid, 0),
            ('f3000000-0000-0000-0000-0000000000e4'::uuid, 0) $$,
  'G1 원댓글은 답글 3개(숨김·삭제 포함), 답글 행과 답글 없는 댓글은 0');
reset role;

-- I 비공개(공개 시각이 미래인) 회차의 댓글은 새 열을 포함해 어느 역할에도 보이지 않는다 -----------------
insert into public.episodes (id, work_id, number, title, is_prologue, publish_at)
select 'f2000000-0000-0000-0000-0000000000e9', work_id, 9998, '예약 회차', false, now() + interval '1 day'
  from public.episodes order by number, id limit 1;
insert into public.comments (id, episode_id, author_id, body)
values ('f3000000-0000-0000-0000-0000000000e9', 'f2000000-0000-0000-0000-0000000000e9',
        '00000000-0000-0000-0000-0000000000e1', '비공개 회차 댓글');
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select is((select count(*)::int from (select id, liked_by_me, reply_count from public.comment_feed
            where episode_id = 'f2000000-0000-0000-0000-0000000000e9') t), 0, 'I1 비회원에게 비공개 회차의 댓글은 0행');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","aal":"aal1"}';
select is((select count(*)::int from (select id, liked_by_me, reply_count from public.comment_feed
            where episode_id = 'f2000000-0000-0000-0000-0000000000e9') t), 0,
  'I2 작성자 본인에게도 비공개 회차의 댓글은 0행');
reset role;

-- H 열 순서: 기존 열 뒤에 추가 -----------------------------------------------------------------
select is((select string_agg(column_name::text, ',' order by ordinal_position) from information_schema.columns
            where table_schema = 'public' and table_name = 'comment_feed'),
  'id,episode_id,parent_id,nickname,is_admin_reply,state,body,like_count,is_best,is_mine,created_at,edited_at,liked_by_me,reply_count',
  'H1 기존 열의 순서·이름은 그대로고 새 열은 끝에 있다');

select * from finish();
rollback;
