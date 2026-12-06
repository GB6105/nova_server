-- =====================================================================
-- 관리자 화면(5-H) 쓰기 보강: 감사 로그 트리거, 회차+본문 원자 저장 RPC, updated_at 갱신
-- 작품·회차·본문은 지금도 관리자(is_admin(): 관리자 + aal2)가 테이블에 직접 쓸 수 있다(RLS·GRANT는 그대로).
-- 설계 문서의 남은 일(SC-10·SC-11): 관리자의 쓰기를 admin_audit_logs에 남긴다.
-- 웹이 테이블에 직접 쓰는 방식을 바꾸지 않도록 RPC로 감싸지 않고 트리거로 기록한다.
--  - 기록 대상: works, episodes, episode_bodies. 변경된 열 이름만 남기고 본문·줄거리 내용은 로그에 넣지 않는다
--    (본문은 글자 수만). admins·피드백 읽음·댓글 숨김은 각 RPC가 직접 기록한다(20261130001200).
--  - 관리자 세션(is_admin())의 쓰기만 기록한다. service_role·마이그레이션·seed의 쓰기는 기록하지 않는다.
-- =====================================================================

create or replace function public.admin_write_audit()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  o jsonb := case when tg_op = 'INSERT' then null else to_jsonb(old) end;
  n jsonb := case when tg_op = 'DELETE' then null else to_jsonb(new) end;
  r jsonb := coalesce(n, o);
  changed text[];
  det jsonb;
begin
  if not public.is_admin() then return null; end if;
  if tg_op = 'UPDATE' then
    changed := array(select k from jsonb_object_keys(n) k where n -> k is distinct from o -> k and k <> 'updated_at' order by k);
    if cardinality(changed) = 0 then return null; end if;
    det := jsonb_build_object('changed', to_jsonb(changed));
  else
    det := '{}'::jsonb;
  end if;
  if tg_table_name = 'episode_bodies' then
    det := det || jsonb_build_object('chars', char_length(r ->> 'body'));
  else
    det := det || jsonb_build_object('title', r ->> 'title');
  end if;
  insert into public.admin_audit_logs (admin_id, action, target, detail)
  values (auth.uid(), tg_table_name || '.' || lower(tg_op), coalesce(r ->> 'id', r ->> 'episode_id'), det);
  return null;
end $$;
revoke execute on function public.admin_write_audit() from public, anon, authenticated;

create trigger works_admin_audit after insert or update or delete on public.works
for each row execute function public.admin_write_audit();
create trigger episodes_admin_audit after insert or update or delete on public.episodes
for each row execute function public.admin_write_audit();
create trigger episode_bodies_admin_audit after insert or update or delete on public.episode_bodies
for each row execute function public.admin_write_audit();

-- works·episodes에는 updated_at을 갱신하는 곳이 없었다
create or replace function public.touch_updated_at()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;
revoke execute on function public.touch_updated_at() from public, anon, authenticated;
create trigger works_touch_updated_at before update on public.works
for each row execute function public.touch_updated_at();
create trigger episodes_touch_updated_at before update on public.episodes
for each row execute function public.touch_updated_at();

-- 회차 등록·수정 화면(H4)의 '저장': 회차와 본문을 한 트랜잭션으로 저장한다(회차만 생기고 본문이 없는 상태 방지).
--  - p_episode가 null이면 새 회차: 번호를 주지 않으면 그 작품의 마지막 번호 + 1(회차가 없으면 0). 같은 작품의 동시 등록은 잠금으로 줄 세운다.
--  - p_episode가 있으면 수정: 번호는 p_number를 줄 때만 바꾼다.
--  - p_publish_at: null = 비공개 초안, 미래 = 예약(공개 여부는 episode_visible()이 시각으로 판정하므로 별도 발행 작업이 필요 없다).
--  - security invoker라서 쓰기 권한은 RLS(is_admin())가 최종 판단하고, 아래 검사는 오류 문구를 분명히 하기 위한 것이다.
create or replace function public.admin_save_episode(
  p_work uuid, p_episode uuid, p_title text, p_body text,
  p_is_prologue boolean, p_publish_at timestamptz, p_number int default null
) returns uuid language plpgsql security invoker set search_path = '' as $$
declare ep uuid := p_episode; num int;
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  if nullif(btrim(coalesce(p_title, '')), '') is null then raise exception 'title required'; end if;
  if nullif(btrim(coalesce(p_body, '')), '') is null then raise exception 'body required'; end if;
  if p_number is not null and p_number < 0 then raise exception 'invalid number'; end if;

  if ep is null then
    perform pg_advisory_xact_lock(hashtextextended('episodes:' || p_work::text, 0));
    num := coalesce(p_number, (select coalesce(max(number), -1) + 1 from public.episodes where work_id = p_work));
    insert into public.episodes (work_id, number, title, is_prologue, publish_at)
    values (p_work, num, btrim(p_title), coalesce(p_is_prologue, false), p_publish_at)
    returning id into ep;
  else
    update public.episodes
       set title = btrim(p_title), is_prologue = coalesce(p_is_prologue, false), publish_at = p_publish_at,
           number = coalesce(p_number, number)
     where id = ep and work_id = p_work;
    if not found then raise exception 'episode not found'; end if;
  end if;

  insert into public.episode_bodies (episode_id, body) values (ep, p_body)
  on conflict (episode_id) do update set body = excluded.body;
  return ep;
end $$;
revoke execute on function public.admin_save_episode(uuid, uuid, text, text, boolean, timestamptz, int) from public, anon;
grant  execute on function public.admin_save_episode(uuid, uuid, text, text, boolean, timestamptz, int) to authenticated;
