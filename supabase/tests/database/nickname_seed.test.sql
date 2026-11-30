-- =====================================================================
-- 닉네임 단어·금칙어 초기 데이터 (20261130000600_nickname_words_seed.sql) pgTAP
-- 실행: cd nova_server && supabase test db
-- 금칙어는 부분 문자열로 검사하고 닉네임·댓글·피드백 본문에 모두 쓰인다.
-- 단어를 추가·삭제하면 N2가 형용사+명사 조합 전체를, N5가 평범한 댓글 문장을 다시 확인한다.
-- N4·N5는 contains_banned()를 직접 불러서 개발 DB의 회원·예약 닉네임에 영향받지 않는다.
-- =====================================================================
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

select cmp_ok((select count(*)::int from public.nickname_words where kind = 'adj'), '>=', 100,
  'N1 형용사는 100개 이상');
select cmp_ok((select count(*)::int from public.nickname_words where kind = 'noun'), '>=', 100,
  'N1 명사는 100개 이상');
-- 형식 검사는 지금은 테이블 check 제약(한글 1~6자)으로 보장되지만, 제약이 바뀔 때를 대비해 함께 본다.
select is(
  (select count(*)::int
     from public.nickname_words a
     join public.nickname_words n on a.kind = 'adj' and n.kind = 'noun'
    where not public.nickname_format_ok(a.word || n.word) or public.contains_banned(a.word || n.word)),
  0,
  'N2 모든 형용사+명사 조합이 닉네임 형식에 맞고 금칙어에 걸리지 않는다');
select lives_ok($$ select public.generate_nickname() $$,
  'N3 랜덤 닉네임 생성이 실패하지 않는다 (단어가 비어 있지 않다)');
select is(
  (select array_agg(p order by p) from unnest(array[
     '나는씨발', 'Fuck123', 'TLQKF', '노란원숭이', '이 씹새야', '개새끼들'
   ]) p where not public.contains_banned(p)),
  null,
  'N4 대표 욕설·혐오 표현은 대소문자와 앞뒤 글자에 상관없이 막는다');
select is(
  (select array_agg(p order by p) from unnest(array[
     '다시 보지 않을 수 없다', '스포 보지 마세요', '한번 해보지 뭐', '돌보지 않았다',
     '여자지만 강하다', '혼자지만 괜찮아', '자지러지게 웃었어요', '곱씹어 보게 되네요',
     '9등신 미남', '등신대 굿즈 갖고 싶다', '구애자가 많아요', '엄마를 졸라서 샀어요',
     '염병이 돌던 시대', '새끼고양이', '병아리', '노란 우산'
   ]) p where public.contains_banned(p)),
  null,
  'N5 평범한 댓글 문장과 단어는 금칙어에 걸리지 않는다');

select * from finish();
rollback;
