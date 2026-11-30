-- =====================================================================
-- 닉네임 단어·금칙어 초기 데이터 (20261130000600_nickname_words_seed.sql) pgTAP
-- 실행: cd nova_server && supabase test db
-- 금칙어는 부분 문자열로 검사하므로, 단어를 추가·삭제하면 N2가 조합 전체를 다시 확인한다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

select cmp_ok((select count(*)::int from public.nickname_words where kind = 'adj'), '>=', 100,
  'N1 형용사는 100개 이상');
select cmp_ok((select count(*)::int from public.nickname_words where kind = 'noun'), '>=', 100,
  'N1 명사는 100개 이상');
select is(
  (select count(*)::int
     from public.nickname_words a
     join public.nickname_words n on a.kind = 'adj' and n.kind = 'noun'
    where not public.nickname_format_ok(a.word || n.word) or public.contains_banned(a.word || n.word)),
  0,
  'N2 모든 형용사+명사 조합이 닉네임 형식에 맞고 금칙어에 걸리지 않는다');
select is(public.nickname_check(public.generate_nickname()), 'ok',
  'N3 랜덤 닉네임은 바로 쓸 수 있는 닉네임이다');
select results_eq(
  $$ select p, public.nickname_check(p) from unnest(array['나는씨발', 'Fuck123', 'TLQKF', '새끼고양이', '병아리']) p $$,
  $$ values ('나는씨발', 'banned'), ('Fuck123', 'banned'), ('TLQKF', 'banned'), ('새끼고양이', 'ok'), ('병아리', 'ok') $$,
  'N4 금칙어는 대소문자와 앞뒤 글자에 상관없이 막고, 정상 단어는 막지 않는다');
select is((select count(*)::int from public.banned_words where word !~ '^[a-z0-9가-힣]+$'), 0,
  'N5 금칙어는 닉네임에 쓸 수 있는 글자로만 되어 있다 (그렇지 않으면 아무것도 막지 못한다)');

select * from finish();
rollback;
