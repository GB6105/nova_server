-- =====================================================================
-- 댓글: 숨긴 댓글 수정 차단, comment_feed에 liked_by_me·reply_count 추가, 인덱스
-- 1. comments_update_own은 deleted_at만 확인해서 관리자가 숨긴(hidden_at) 댓글도 작성자가 본문을 고칠 수 있었다.
--    신고·숨김 처리된 내용이 바뀌면 운영 판단의 근거가 사라지므로 보이는 상태(삭제·숨김 아님)에서만 수정할 수 있게 한다.
--    숨김·해제는 admin_set_comment_hidden(security definer)이 하므로 영향이 없다. 숨김이 풀리면 다시 수정할 수 있다.
-- 2. comment_feed 끝에 열을 추가한다(create or replace view는 기존 열의 이름·순서를 바꿀 수 없다).
--    뷰는 기존대로 소유자 권한(security_invoker 아님, security_barrier 없음)이고 GRANT도 그대로 유지된다.
--    - liked_by_me: 호출자 본인(auth.uid())의 좋아요 여부만 계산한다. 비회원은 auth.uid()가 null이라 false.
--      다른 회원의 좋아요 행은 뷰 결과에 나오지 않는다(소유자 권한으로 읽지만 user_id = auth.uid()로만 거른다).
--    - reply_count: 원댓글에 달린 답글 수, 답글 행은 0. 삭제·숨김 답글도 목록에 자리를 남기므로 모두 센다
--      (화면의 '답글 N개'가 펼쳤을 때 보이는 줄 수와 같다). 삭제·숨김 처리된 원댓글도 달린 답글 수를 그대로 보인다(답글은 유지).
-- 3. 인덱스: 회차별 원댓글 목록 최신순은 기존 (episode_id, parent_id, created_at)로 충분하다(parent_id is null 조건 + 역방향 스캔).
--    좋아요순은 뷰의 like_count가 숨김·삭제 때 0으로 바뀌는 식이라 열 인덱스를 못 쓰고 회차 단위로 정렬한다(회차당 댓글 수가 작다).
--    새로 필요한 것은 reply_count와 답글 목록이 쓰는 parent_id 조회(기존 인덱스는 episode_id가 앞이라 쓰지 못한다)이고,
--    comments.parent_id 외래 키(on delete restrict) 검사에도 쓰인다.
-- =====================================================================

-- 1 ---------------------------------------------------------------------
alter policy comments_update_own on public.comments
  using (author_id = auth.uid() and deleted_at is null and hidden_at is null)
  with check (author_id = auth.uid());

-- 2 ---------------------------------------------------------------------
create or replace view public.comment_feed as
select c.id, c.episode_id, c.parent_id,
       coalesce(p.nickname, c.author_nickname_snapshot)::text as nickname,
       c.is_admin_reply,
       case when c.deleted_at is not null then 'deleted'
            when c.hidden_at  is not null then 'hidden'
            else 'visible' end as state,
       case when c.deleted_at is null and c.hidden_at is null then c.body end as body,
       case when c.deleted_at is null and c.hidden_at is null then c.like_count else 0 end as like_count,
       (c.parent_id is null and c.deleted_at is null and c.hidden_at is null and c.like_count >= 10) as is_best,
       (c.author_id = auth.uid()) as is_mine,
       c.created_at, c.edited_at,
       exists (select 1 from public.comment_likes l
                where l.comment_id = c.id and l.user_id = auth.uid()) as liked_by_me,
       case when c.parent_id is null
            then (select count(*)::integer from public.comments r where r.parent_id = c.id)
            else 0 end as reply_count
from public.comments c
left join public.profiles p on p.id = c.author_id
where public.episode_visible(c.episode_id);

-- 3 ---------------------------------------------------------------------
create index comments_parent_id_idx on public.comments (parent_id) where parent_id is not null;
