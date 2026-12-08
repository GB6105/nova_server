-- =====================================================================
-- 권한 정리 (20261130001600_permission_hardening.sql, 20261130001700_align_remote_grants.sql) pgTAP
-- 실행: cd nova_server && supabase test db
-- 트랜잭션으로 감싸 롤백한다. 테스트 사용자는 …e1·…e2(회원)·…e3(관리자) ID만 쓰고, 기본 권한 확인용 테이블 perm_probe를 만든다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(24);

-- 준비 (postgres) ------------------------------------------------------
insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000e1'), ('00000000-0000-0000-0000-0000000000e2'),
  ('00000000-0000-0000-0000-0000000000e3');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","aal":"aal1"}';
do $$ begin perform public.complete_onboarding('권한시험일', true, 't1', 'p1', true); end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","aal":"aal1"}';
do $$ begin perform public.complete_onboarding('권한시험이', true, 't1', 'p1', false); end $$;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e3","role":"authenticated","aal":"aal1"}';
do $$ begin perform public.complete_onboarding('권한시험삼', true, 't1', 'p1', false); end $$;
reset role;
insert into public.admins (user_id) values ('00000000-0000-0000-0000-0000000000e3');
-- 마이그레이션 뒤에 postgres가 만드는 테이블이 어떤 권한으로 생기는지 본다
create table public.perm_probe (id bigint generated always as identity primary key, note text);

-- P1~P4 기본으로 딸려 온 권한 ------------------------------------------
select is_empty(
  $$ select p.oid::regprocedure::text || ' ' || r
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       cross join unnest(array['anon', 'authenticated', 'service_role']) r
      where n.nspname = 'public' and p.prorettype = 'trigger'::regtype
        and has_function_privilege(r, p.oid, 'execute') $$,
  'P1 public 트리거 함수는 API 역할(anon·authenticated·service_role)이 실행할 수 없다');
select is_empty(
  $$ select c.relname || ' ' || r || ' ' || x
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
       cross join unnest(array['anon', 'authenticated', 'service_role']) r
       cross join unnest(array['TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN']) x
      where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
        and has_table_privilege(r, c.oid, x) $$,
  'P2 API 역할은 public 테이블·뷰에 TRUNCATE·REFERENCES·TRIGGER·MAINTAIN 권한이 없다');
select is_empty(
  $$ select r || ' ' || x
       from unnest(array['anon', 'authenticated', 'service_role']) r
       cross join unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN']) x
      where has_table_privilege(r, 'public.perm_probe', x) $$,
  'P3 새 테이블은 API 역할 권한 없이 생긴다 (마이그레이션에서 GRANT를 명시해야 한다)');
select is_empty(
  $$ select c.relname || ' ' || r || ' ' || x
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
       cross join unnest(array['anon', 'authenticated']) r
       cross join unnest(array['USAGE', 'SELECT', 'UPDATE']) x
      where n.nspname = 'public' and c.relkind = 'S'
        and has_sequence_privilege(r, c.oid, x) $$,
  'P4 anon·authenticated는 public 시퀀스(새 테이블 포함) 권한이 없다');

-- P5 service_role 권한 스냅샷 ------------------------------------------
-- 마이그레이션이 service_role 권한을 넓히거나 줄이면 여기서 실패한다.
select results_eq(
  $$ select privs collate "default", string_agg(relname, ',' order by relname collate "C") collate "default"
       from (select c.relname::text as relname,
                    coalesce(string_agg(x.priv, ',' order by x.priv), '-') as privs
               from pg_class c join pg_namespace n on n.oid = c.relnamespace
               left join unnest(array['DELETE', 'INSERT', 'SELECT', 'UPDATE']) as x(priv)
                 on has_table_privilege('service_role', c.oid, x.priv)
              where n.nspname = 'public' and c.relkind in ('r', 'p', 'v') and c.relname <> 'perm_probe'
              group by c.relname) t
      group by privs order by privs collate "C" $$,
  $$ values
     ('-', 'admin_account_overview,admin_comment_overview,admin_delete_guard,admin_feedback_overview,'
           'admin_member_overview,admin_work_overview,author_profile,my_work_progress,work_catalog'),
     ('DELETE,INSERT,SELECT,UPDATE', 'admins,banned_words,comment_likes,comments,'
           'episode_bodies,episode_notifications,episodes,feedbacks,'
           'nickname_words,notification_emails,profiles,ratings,reading_progress,reports,reserved_nicknames,'
           'works'),
     ('INSERT,SELECT', 'consents'),
     ('SELECT', 'admin_audit_logs,comment_feed,episode_rating_stats,marketing_consent_current,work_rating_stats') $$,
  'P5 service_role 권한: consents는 추가·조회만, 감사 로그는 조회만, 수정할 수 없는 뷰는 조회만, 관리자 뷰·작가 프로필·작품 개요 뷰·내부 보호 행은 권한 없음');

-- P6 author_profile 공개 조회 ------------------------------------------
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select lives_ok($$ select id, pen_name, bio, updated_at from public.author_profile $$,
  'P6 비회원은 필명·소개·수정 시각을 읽을 수 있다');
select throws_ok($$ select updated_by from public.author_profile $$, '42501', null,
  'P6 비회원은 updated_by(관리자 ID)를 읽을 수 없다');
select throws_ok($$ select * from public.author_profile $$, '42501', null,
  'P6 select *는 권한 오류다 (컬럼을 지정해서 읽는다)');
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","aal":"aal1"}';
select throws_ok($$ select updated_by from public.author_profile $$, '42501', null,
  'P6 회원도 updated_by를 읽을 수 없다');
-- 웹 관리자 화면은 .update({ pen_name, bio }).eq("id", true).select("id")로 수정한다 (PostgREST: where id … returning id)
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000e3","role":"authenticated","aal":"aal2"}';
select results_eq(
  $$ with u as (update public.author_profile set pen_name = pen_name where id = true returning id) select id from u $$,
  $$ values (true) $$,
  'P6 aal2 관리자의 수정은 id를 돌려받는다 (웹의 .select("id"))');
select throws_ok(
  $$ update public.author_profile set pen_name = pen_name where id = true returning updated_by $$, '42501', null,
  'P6 관리자도 수정 결과로 updated_by를 돌려받을 수 없다');
reset role;

-- P7 service_role은 동의 이력을 추가만 한다 ----------------------------------
select ok((select count(distinct user_id) from public.consents
            where user_id in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2')) = 2,
  'P7 준비: 두 회원 모두 가입 때 동의 이력이 생겼다');
set local role service_role;
select throws_ok(
  $$ update public.consents set agreed = not agreed where user_id = '00000000-0000-0000-0000-0000000000e1' $$,
  '42501', null, 'P7 service_role은 동의 이력을 수정할 수 없다');
select throws_ok(
  $$ delete from public.consents where user_id = '00000000-0000-0000-0000-0000000000e1' $$,
  '42501', null, 'P7 service_role은 동의 이력을 삭제할 수 없다');
select lives_ok(
  $$ insert into public.consents (user_id, kind, agreed, source)
     values ('00000000-0000-0000-0000-0000000000e1', 'marketing_email', false, 'mypage') $$,
  'P7 service_role의 추가는 그대로 된다');
reset role;

-- P8 소유자(postgres)도 수정·삭제·TRUNCATE를 할 수 없다 ---------------------
select throws_ok(
  $$ update public.consents set agreed = not agreed where user_id = '00000000-0000-0000-0000-0000000000e1' $$,
  'P0001', 'consents is append-only', 'P8 소유자도 동의 이력을 수정할 수 없다');
select throws_ok(
  $$ delete from public.consents where user_id = '00000000-0000-0000-0000-0000000000e1' $$,
  'P0001', 'consents is append-only', 'P8 회원이 남아 있는 동안에는 소유자도 삭제할 수 없다');
select throws_ok($$ truncate public.consents $$, 'P0001', 'consents is append-only',
  'P8 TRUNCATE도 막는다');

-- P9·P10 탈퇴에 따른 연쇄 삭제는 된다 -------------------------------------
select lives_ok($$ delete from auth.users where id = '00000000-0000-0000-0000-0000000000e1' $$,
  'P9 auth 사용자를 지우면 (auth.users → profiles → consents 연쇄 삭제) 막히지 않는다');
select is((select count(*)::int from public.consents where user_id = '00000000-0000-0000-0000-0000000000e1'), 0,
  'P9 탈퇴한 회원의 동의 이력은 함께 지워진다');
-- auth 사용자를 남긴 채 프로필만 지우는 것은 탈퇴가 아니다 (재가입하면 이력이 새로 시작된다)
set local role service_role;
select throws_ok($$ delete from public.profiles where id = '00000000-0000-0000-0000-0000000000e2' $$,
  'P0001', 'consents is append-only',
  'P10 auth 사용자가 남아 있으면 프로필만 지워 동의 이력을 없앨 수 없다');
reset role;
select ok((select count(*) from public.consents where user_id = '00000000-0000-0000-0000-0000000000e2') > 0
      and exists (select 1 from public.profiles where id = '00000000-0000-0000-0000-0000000000e2'),
  'P10 프로필과 동의 이력이 그대로 남는다');

-- P11 새 함수의 실행 권한 (20261130001700) ------------------------------------
-- 기본 권한에 역할별 EXECUTE가 없으므로, 전역 기본값인 PUBLIC만 회수하면 원격과 로컬 모두 닫힌다.
create function public.perm_probe_fn() returns int language sql as 'select 1';
revoke execute on function public.perm_probe_fn() from public;
select is_empty(
  $$ select r from unnest(array['anon', 'authenticated', 'service_role']) r
      where has_function_privilege(r, 'public.perm_probe_fn()', 'execute') $$,
  'P11 새 함수는 revoke ... from public 하나로 API 역할 실행 권한이 모두 닫힌다');

-- P12 함수 실행 권한 허용 목록 -------------------------------------------------
-- 새 함수의 PUBLIC 회수를 빠뜨리거나 역할 GRANT가 바뀌면 여기서 실패한다(P11의 시험용 함수는 제외).
-- 비회원 실행은 RLS 보조·부작용 없는 함수 6개뿐이다.
select results_eq(
  $$ select p.oid::regprocedure::text collate "default",
            string_agg(r, ',' order by r) collate "default"
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       cross join unnest(array['anon', 'authenticated', 'service_role']) r
      where n.nspname = 'public' and pg_get_userbyid(p.proowner) = 'postgres' and p.proname <> 'perm_probe_fn'
        and has_function_privilege(r, p.oid, 'execute')
      group by p.oid order by p.oid::regprocedure::text collate "C" $$,
  $$ values
     ('admin_add_admin(text)', 'authenticated'),
     ('admin_remove_admin(uuid)', 'authenticated'),
     ('admin_save_episode(uuid,uuid,text,text,boolean,timestamp with time zone,integer)', 'authenticated'),
     ('admin_set_comment_hidden(uuid,boolean,text)', 'authenticated'),
     ('admin_set_feedback_read(bigint,boolean)', 'authenticated'),
     ('author_text_clean(text)', 'authenticated,service_role'),
     ('change_nickname(text)', 'authenticated'),
     ('complete_onboarding(text,boolean,text,text,boolean)', 'authenticated'),
     ('contains_banned(text)', 'authenticated,service_role'),
     ('delete_my_comment(uuid)', 'authenticated'),
     ('episode_visible(uuid)', 'anon,authenticated,service_role'),
     ('generate_nickname()', 'authenticated'),
     ('is_admin()', 'anon,authenticated,service_role'),
     ('is_latest_episode(uuid)', 'anon,authenticated,service_role'),
     ('is_member()', 'anon,authenticated,service_role'),
     ('nickname_available(text)', 'authenticated,service_role'),
     ('nickname_check(text)', 'authenticated,service_role'),
     ('nickname_format_ok(text)', 'anon,authenticated,service_role'),
     ('prepare_withdrawal(uuid)', 'service_role'),
     ('set_marketing_consent(boolean)', 'authenticated'),
     ('strip_kakao_profile(jsonb)', 'anon,authenticated,service_role') $$,
  'P12 API 역할의 함수 실행 권한이 허용 목록과 일치한다');

select * from finish();
rollback;
