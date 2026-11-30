-- =====================================================================
-- 읽은 위치(reading_progress): 가장 멀리 읽은 값만 남기고, 시각은 서버가 정한다
-- 웹 뷰어가 upsert(onConflict user_id, episode_id)로 읽은 위치를 보내는데, 다른 탭·기기가 더 작은 값을 보내면
-- 0.98이 0.4로 덮어써져 '읽음'(0.95 이상) 표시가 풀렸다. updated_at도 클라이언트 시계로 들어갔다.
--  - UPDATE(upsert 충돌 포함)는 progress를 greatest(기존, 새 값)으로 정한다.
--  - INSERT·UPDATE 모두 updated_at은 서버의 now()로 고정한다(웹은 이 값으로 가장 최근에 읽은 회차를 고른다).
--  - UPDATE로 user_id·episode_id를 바꾸는 것은 막는다. progress_self 정책은 user_id를 본인으로만 제한할 뿐
--    episode_id 변경은 막지 않는다.
-- 트리거는 NEW만 바꾸고 다른 테이블을 읽지 않으므로 security invoker, search_path는 비운다.
-- 클라이언트가 updated_at을 쓰지 못하도록 컬럼 단위 GRANT로 좁힌다. PostgREST upsert는 보낸 컬럼 전부를
-- ON CONFLICT DO UPDATE SET에 넣으므로 update 권한은 user_id·episode_id도 포함해야 하고(값 변경은 트리거가 막는다),
-- select는 그대로라 충돌 검사에 문제가 없다.
-- =====================================================================

create or replace function public.reading_progress_before_write()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    if new.user_id is distinct from old.user_id or new.episode_id is distinct from old.episode_id then
      raise exception 'reading_progress key cannot change';
    end if;
    new.progress := greatest(old.progress, new.progress);
  end if;
  new.updated_at := now();
  return new;
end $$;
revoke execute on function public.reading_progress_before_write() from public, anon, authenticated;

create trigger reading_progress_before_write before insert or update on public.reading_progress
for each row execute function public.reading_progress_before_write();

revoke insert, update on public.reading_progress from authenticated;
grant insert (user_id, episode_id, progress) on public.reading_progress to authenticated;
grant update (user_id, episode_id, progress) on public.reading_progress to authenticated;
