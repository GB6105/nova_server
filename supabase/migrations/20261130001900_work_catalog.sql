-- =====================================================================
-- 작품 개요 뷰 (탐색 화면 리뷰 후속, progress.md '다음 할 일' 8·11)
-- 웹은 작품마다 회차 쿼리를 2개씩 보내고, 회원의 작품별 마지막 읽은 기록도 최근 200행 안에서만 찾았다(목록에는 1000행 제한).
-- 두 뷰가 이를 한 번씩의 조회로 줄인다.
--   work_catalog   : 작품마다 1행. 공개 회차 수·시작 회차·최근 공개 시각. 비회원도 읽는다.
--   my_work_progress: 호출한 회원의 작품마다 1행. 마지막으로 읽은 회차와 진행률. 회원만 읽는다.
-- 둘 다 security_invoker 뷰다(security definer RPC가 아니다). 이유:
--   - 호출자의 RLS가 그대로 적용된다. 읽기 기록은 progress_self 정책(본인 행만)이, 회차는 episodes 정책이 거른다.
--     definer RPC는 같은 조건을 함수 안에 다시 써야 하고, 빠뜨리면 다른 회원의 기록이나 공개 전 회차가 샌다.
--   - 비회원이 reading_progress를 읽을 권한은 없으므로(anon에 GRANT 없음) 읽기 기록은 로그인한 회원 전용 뷰로 분리했다.
--     한 뷰에 합치면 비회원 조회가 권한 오류가 난다.
-- 공개 조건은 episode_visible()(공개 시각이 지났고 성인 회차가 아님)로 통일한다. 관리자는 RLS상 초안·예약 회차도 보이므로
-- 정책에만 기대지 않고 두 뷰 모두 episode_visible(e.id)로 한 번 더 거른다. 공개 전 회차의 개수·시각·번호는 나오지 않는다.
-- =====================================================================

-- 공개 회차가 하나도 없는 작품은 목록에서 뺀다(웹의 기존 동작과 같다).
create or replace view public.work_catalog with (security_invoker = true) as
select w.id, w.slug, w.title, w.logline, w.genres, w.cover_path, w.status, w.created_at,
       s.published_count, s.last_published_at,
       s.start_episode_number, s.start_episode_is_prologue
from public.works w
join lateral (
  -- 시작 회차: 프롤로그가 있으면 프롤로그, 없으면 가장 앞 번호
  select count(*)::integer as published_count,
         max(e.publish_at) as last_published_at,
         (array_agg(e.number order by e.is_prologue desc, e.number))[1] as start_episode_number,
         (array_agg(e.is_prologue order by e.is_prologue desc, e.number))[1] as start_episode_is_prologue
    from public.episodes e
   where e.work_id = w.id and public.episode_visible(e.id)
) s on s.published_count > 0;

-- 마지막으로 읽은 회차 = 읽은 기록(updated_at)이 가장 최근인 공개 회차. 같은 시각이면 번호가 큰 회차.
create or replace view public.my_work_progress with (security_invoker = true) as
select distinct on (e.work_id)
       e.work_id, rp.episode_id, e.number as episode_number, e.is_prologue, rp.progress, rp.updated_at
  from public.reading_progress rp
  join public.episodes e on e.id = rp.episode_id
 where rp.user_id = auth.uid() and public.episode_visible(e.id)
 order by e.work_id, rp.updated_at desc, e.number desc;

revoke all on public.work_catalog, public.my_work_progress from public, anon, authenticated, service_role;
grant select on public.work_catalog to anon, authenticated;
grant select on public.my_work_progress to authenticated;

-- 공개 조건 일원화: 1200의 관리자 작품 목록은 공개 회차 수만 episode_visible()을 쓰고 최근 공개 시각은 조건을 따로 적었다.
-- 같은 기준으로 맞춘다(열 이름·타입은 그대로이므로 create or replace로 충분하고, security_invoker는 다시 적는다).
create or replace view public.admin_work_overview with (security_invoker = true) as
select w.id, w.slug, w.title, w.status, w.cover_path, w.updated_at,
       (select count(*)::integer from public.episodes e where e.work_id = w.id and public.episode_visible(e.id)) as published_count,
       (select count(*)::integer from public.episodes e where e.work_id = w.id) as episode_count,
       (select max(e.publish_at) from public.episodes e
         where e.work_id = w.id and public.episode_visible(e.id)) as last_published_at
from public.works w
where public.is_admin();
