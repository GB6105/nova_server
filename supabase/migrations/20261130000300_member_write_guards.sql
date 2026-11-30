-- =====================================================================
-- 회원 쓰기 보강 (코드 리뷰 반영)
-- 1. 피드백 10초 간격: 같은 회원의 동시 요청이 함께 통과하지 않게 잠그고, 시각은 서버 시각으로 고정
-- 2. 최신 회차 판정: 다음 회차도 episode_visible 기준으로 본다(공개 시각이 지난 성인 회차 때문에 마감되지 않게)
-- 3. 알림 메일 주소: 주소가 바뀌면 인증 상태를 초기화한다(확인 메일로 검증한 주소에만 발송)
-- 4. 평점 통계 뷰: 공개된 회차만 집계한다
-- =====================================================================

-- 1 ---------------------------------------------------------------------
create or replace function public.feedbacks_before_insert()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not public.is_latest_episode(new.episode_id) then
    raise exception 'feedback is closed for this episode';
  end if;
  if public.contains_banned(new.body) then raise exception 'banned word'; end if;
  -- 도배 방지: 같은 회원은 10초 간격 (하루 상한 없음).
  -- 회원별 잠금으로 동시 요청을 줄 세운 뒤 검사한다. 잠금은 트랜잭션이 끝나면 풀린다.
  perform pg_advisory_xact_lock(hashtextextended('feedbacks:' || coalesce(new.user_id::text, ''), 0));
  new.created_at := now();
  if exists (select 1 from public.feedbacks where user_id = new.user_id
             and created_at > now() - interval '10 seconds') then
    raise exception 'too fast';
  end if;
  return new;
end $$;

-- 2 ---------------------------------------------------------------------
-- 최신 회차 = 공개된 회차 중 같은 작품에서 가장 뒤 (예약·초안·성인 회차 제외)
create or replace function public.is_latest_episode(p_episode uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.episodes e
    where e.id = p_episode
      and public.episode_visible(e.id)
      and not exists (
        select 1 from public.episodes n
        where n.work_id = e.work_id and n.number > e.number
          and public.episode_visible(n.id)
      )
  )
$$;

-- 3 ---------------------------------------------------------------------
create or replace function public.notification_emails_before_update()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.email is distinct from old.email then
    new.verified_at := null;
    new.verify_token_hash := null;
    new.token_expires_at := null;
  end if;
  new.updated_at := now();
  return new;
end $$;
create trigger notification_emails_before_update before update on public.notification_emails
for each row execute function public.notification_emails_before_update();

-- 4 ---------------------------------------------------------------------
create or replace view public.episode_rating_stats as
select episode_id,
       count(*)::int as rating_count,
       case when count(*) >= 10 then round(avg(score)::numeric, 2) end as rating_avg
from public.ratings
where public.episode_visible(episode_id)
group by episode_id;

create or replace view public.work_rating_stats as
select e.work_id,
       count(r.*)::int as rating_count,
       case when count(r.*) >= 10 then round(avg(r.score)::numeric, 2) end as rating_avg
from public.ratings r join public.episodes e on e.id = r.episode_id
where public.episode_visible(e.id)
group by e.work_id;
