-- =====================================================================
-- 리뷰 LOW 후속 (progress.md '다음 할 일' 9·12)
--   1. 작가 프로필: 필명·소개의 공백 정리를 넓히고, 줄바꿈을 막고, 공백만 바뀐 저장은 감사 로그를 남기지 않는다
--   2. service_role: 감사 로그를 추가 전용으로, 수정할 수 없는 뷰 4개의 쓰기 권한 회수
-- =====================================================================

-- 1 ---------------------------------------------------------------------
-- 0500은 btrim()(공백 U+0020만 제거)으로 정리해서 탭·전각 공백(U+3000)·폭 없는 공백으로만 된 앞뒤 여백이 남았고,
-- 소개에는 줄바꿈이 들어갈 수 있었다. 앞뒤 정리 규칙을 author_text_clean() 한 곳에 정의하고 트리거·제약·기존 행 정리가
-- 모두 이 함수를 쓴다.
-- 정규식의 \s는 비ASCII 공백을 어디까지 잡는지 DB 로케일(ICU, libc C.UTF-8 등)에 따라 달라지므로 쓰지 않고, 제거할 문자를
-- 모두 코드 포인트로 적는다(로케일과 무관하게 같은 결과):
--   ASCII 공백류(탭·줄바꿈·VT·FF·CR·공백), U+0085(NEL), U+00A0(NBSP), U+00AD(소프트 하이픈), U+115F·U+1160(한글 채움),
--   U+1680, U+2000~U+200F(여러 폭의 공백 U+2007 포함, 폭 없는 공백 U+200B~U+200D, 방향 표시 U+200E·U+200F),
--   U+2028·U+2029(줄·문단 구분), U+202F, U+205F, U+2060(워드 조이너), U+3000(전각 공백), U+3164(한글 채움 문자),
--   U+FEFF, U+FFA0(반각 한글 채움).
-- 필명은 안쪽에도 줄바꿈·탭을 두지 않고, 소개는 줄바꿈을 두지 않는다(한 줄 소개):
--   줄바꿈류 = CR·LF·VT·FF·U+0085·U+2028·U+2029 (필명은 탭도).
-- 함수는 pure(immutable)이고 CHECK 제약이 쓰므로 제약을 평가하는 역할에 실행 권한이 있어야 한다(authenticated, service_role).
create or replace function public.author_text_clean(p text)
returns text language sql immutable parallel safe set search_path = '' as $$
  select regexp_replace(p, '^[\t\n\v\f\r \u0085 ­ᅟᅠ  -‏    ⁠　ㅤ﻿ﾠ]+|[\t\n\v\f\r \u0085 ­ᅟᅠ  -‏    ⁠　ㅤ﻿ﾠ]+$', '', 'g')
$$;
revoke execute on function public.author_text_clean(text) from public, anon;
grant  execute on function public.author_text_clean(text) to authenticated, service_role;

-- 기존 행 처리: 원격의 author_profile 행(관리자가 이미 고쳤을 수 있음)이 새 규칙을 어기면 제약을 추가하는 문장이 실패한다.
-- 제약을 not valid로 걸면 기존 행의 위반이 남은 채 이후 수정 때마다 오류가 나므로, 제약보다 먼저 행을 정리한다.
--   - 안쪽 줄바꿈류(필명은 탭도)는 공백 한 칸으로 바꾸고, 앞뒤 여백은 제거한다.
--   - 필명이 비게 되면(공백류뿐이던 행) 초기값 '작가'로 되돌린다. 정리는 길이를 늘리지 않으므로 20자·80자 제한은 그대로 지킨다.
--   - 정리는 트리거를 잠시 끄고 한다: 켜 둔 채 고치면 updated_by가 null로 바뀌고 감사 로그에 auth.uid()가 없는 변경이 남는다.
--     (바뀐 값은 마이그레이션 자체가 기록이다.)
alter table public.author_profile disable trigger author_profile_before_update;
update public.author_profile set
  pen_name = coalesce(nullif(public.author_text_clean(regexp_replace(pen_name, '[\t\n\v\f\r\u0085\u2028\u2029]+', ' ', 'g')), ''), '작가'),
  bio = public.author_text_clean(regexp_replace(bio, '[\n\v\f\r\u0085\u2028\u2029]+', ' ', 'g'));
alter table public.author_profile enable trigger author_profile_before_update;

alter table public.author_profile
  drop constraint author_profile_pen_name_check,
  drop constraint author_profile_bio_check;
alter table public.author_profile
  add constraint author_profile_pen_name_check check (
    char_length(pen_name) between 1 and 20
    and pen_name !~ '[\t\n\v\f\r\u0085\u2028\u2029]'
    and pen_name = public.author_text_clean(pen_name)),
  add constraint author_profile_bio_check check (
    char_length(bio) <= 80
    and bio !~ '[\n\v\f\r\u0085\u2028\u2029]'
    and bio = public.author_text_clean(bio));

-- 트리거: 값을 먼저 정리한 뒤 이전 값과 비교한다. 공백만 바뀐 저장은 정리 결과가 이전 값과 같아 감사 로그를 남기지 않는다.
-- (제약은 정리된 값을 검사하므로 공백류뿐인 입력은 정리돼 빈 필명이 되어 거부된다.)
create or replace function public.author_profile_before_update()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.pen_name := public.author_text_clean(new.pen_name);
  new.bio := public.author_text_clean(new.bio);
  -- 필명·소개가 그대로면(공백만 바뀐 저장, 관리자 탈퇴로 updated_by만 비워지는 경우 등) 손대지 않는다
  if new.pen_name is not distinct from old.pen_name and new.bio is not distinct from old.bio then
    return new;
  end if;
  new.id := true;
  new.updated_at := now();
  new.updated_by := auth.uid();
  insert into public.admin_audit_logs (admin_id, action, target, detail)
  values (auth.uid(), 'author_profile.update', 'author_profile',
          jsonb_build_object('before', jsonb_build_object('pen_name', old.pen_name, 'bio', old.bio),
                             'after',  jsonb_build_object('pen_name', new.pen_name, 'bio', new.bio)));
  return new;
end $$;

-- 2 ---------------------------------------------------------------------
-- 감사 로그는 추가 전용이다. service_role은 INSERT·SELECT만 남긴다.
-- 정당한 수정 경로는 영향이 없다: admin_id의 외래 키(on delete set null)에 따른 갱신은 참조하는 테이블(admin_audit_logs)의
-- 소유자 권한으로 실행되므로 탈퇴(auth 사용자 삭제 → profiles) 연쇄와 마지막 관리자 보호 트리거는 그대로 동작한다.
-- (소유자 postgres는 어차피 수정할 수 있으므로 트리거로 막지 않는다: 막으면 이 연쇄 갱신까지 막힌다.)
revoke update, delete on public.admin_audit_logs from service_role;

-- 수정할 수 없는 뷰(집계·DISTINCT 등)에 남은 service_role의 쓰기 권한 회수. 조회만 남긴다.
revoke insert, update, delete on
  public.comment_feed, public.episode_rating_stats, public.marketing_consent_current, public.work_rating_stats
from service_role;
