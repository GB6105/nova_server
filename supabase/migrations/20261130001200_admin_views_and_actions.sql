-- =====================================================================
-- 관리자 화면(5-H) 목록 뷰와 관리자 전용 동작
-- 모든 뷰는 security_invoker(호출자의 RLS를 그대로 적용)이고 where is_admin()으로 한 번 더 거른다.
-- 즉 관리자이면서 aal2인 세션에만 행이 나온다. anon에는 GRANT하지 않는다.
-- 회원은 닉네임만 노출한다(실명 정보 미사용). 이메일·카카오 프로필·알림 메일 주소는 어떤 뷰에도 넣지 않는다.
-- =====================================================================

-- H1 작품 목록: 공개된 회차 수와 가장 최근 공개 시각, 초안·예약 포함 전체 회차 수
create or replace view public.admin_work_overview with (security_invoker = true) as
select w.id, w.slug, w.title, w.status, w.cover_path, w.updated_at,
       (select count(*)::integer from public.episodes e where e.work_id = w.id and public.episode_visible(e.id)) as published_count,
       (select count(*)::integer from public.episodes e where e.work_id = w.id) as episode_count,
       (select max(e.publish_at) from public.episodes e
         where e.work_id = w.id and e.publish_at <= now() and not e.is_adult) as last_published_at
from public.works w
where public.is_admin();

-- H5 독자 피드백: 탈퇴한 회원의 피드백은 nickname이 null이다(피드백은 남고 연결만 끊긴다)
alter table public.feedbacks
  add column read_at timestamptz,
  add column read_by uuid references public.profiles(id) on delete set null;

create or replace view public.admin_feedback_overview with (security_invoker = true) as
select f.id, f.episode_id, e.work_id, w.title as work_title, e.number as episode_number, e.title as episode_title,
       p.nickname::text as nickname, f.body, f.created_at, f.read_at
from public.feedbacks f
join public.episodes e on e.id = f.episode_id
join public.works w on w.id = e.work_id
left join public.profiles p on p.id = f.user_id
where public.is_admin();

-- H6 댓글: 숨김·삭제 상태와 신고 수(open_report_count = 아직 처리하지 않은 신고)
create or replace view public.admin_comment_overview with (security_invoker = true) as
select c.id, c.episode_id, e.work_id, e.number as episode_number, e.title as episode_title, c.parent_id,
       coalesce(p.nickname, c.author_nickname_snapshot)::text as nickname, c.is_admin_reply,
       case when c.deleted_at is not null then 'deleted' when c.hidden_at is not null then 'hidden' else 'visible' end as state,
       c.body, c.created_at, c.hidden_at, c.deleted_at,
       (select count(*)::integer from public.reports r
         where r.target_type = 'comment' and r.target_id = c.id::text) as report_count,
       (select count(*)::integer from public.reports r
         where r.target_type = 'comment' and r.target_id = c.id::text and r.resolved_at is null) as open_report_count
from public.comments c
join public.episodes e on e.id = c.episode_id
left join public.profiles p on p.id = c.author_id
where public.is_admin();

-- H7 회원: 닉네임·가입일·광고성 메일 수신 여부·삭제하지 않은 댓글 수
create or replace view public.admin_member_overview with (security_invoker = true) as
select p.id, p.nickname::text as nickname, p.created_at,
       coalesce(m.agreed, false) as marketing_email,
       (select count(*)::integer from public.comments c where c.author_id = p.id and c.deleted_at is null) as comment_count
from public.profiles p
left join public.marketing_consent_current m on m.user_id = p.id
where public.is_admin();

-- H9 관리자: 닉네임·등록 시각·등록한 관리자
create or replace view public.admin_account_overview with (security_invoker = true) as
select a.user_id, p.nickname::text as nickname, a.granted_at, g.nickname::text as granted_by_nickname
from public.admins a
join public.profiles p on p.id = a.user_id
left join public.profiles g on g.id = a.granted_by
where public.is_admin();

revoke all on public.admin_work_overview, public.admin_feedback_overview, public.admin_comment_overview,
  public.admin_member_overview, public.admin_account_overview from public, anon, authenticated;
grant select on public.admin_work_overview, public.admin_feedback_overview, public.admin_comment_overview,
  public.admin_member_overview, public.admin_account_overview to authenticated;

-- H5 '읽음 처리'(해제 포함). 이미 같은 상태면 아무것도 하지 않는다. 감사 로그에 남긴다.
create or replace function public.admin_set_feedback_read(p_feedback bigint, p_read boolean)
returns void language plpgsql security definer set search_path = public as $$
declare cur boolean;
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  select read_at is not null into cur from public.feedbacks where id = p_feedback for update;
  if not found then raise exception 'not found'; end if;
  if cur = coalesce(p_read, false) then return; end if;
  update public.feedbacks
     set read_at = case when p_read then now() end, read_by = case when p_read then auth.uid() end
   where id = p_feedback;
  insert into public.admin_audit_logs (admin_id, action, target)
  values (auth.uid(), case when p_read then 'feedback.read' else 'feedback.unread' end, p_feedback::text);
end $$;

-- H9 관리자 추가·회수. 대상은 가입을 마친 회원의 닉네임으로 지정한다(이메일은 다루지 않는다).
-- admins 테이블에 대한 직접 insert·delete 권한은 회수한다: 직접 쓰면 granted_by를 속일 수 있고 감사 로그와
-- 마지막 관리자 보호를 건너뛴다. 마지막 관리자 보호는 admins DELETE 트리거가 한다(20261130001400, 탈퇴 경로와 같은 규칙).
create or replace function public.admin_add_admin(p_nickname text)
returns uuid language plpgsql security definer set search_path = public as $$
declare uid uuid;
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  select id into uid from public.profiles where nickname operator(public.=) btrim(coalesce(p_nickname, ''))::public.citext;
  if uid is null then raise exception 'member not found'; end if;
  if exists (select 1 from public.admins where user_id = uid) then raise exception 'already admin'; end if;
  insert into public.admins (user_id, granted_by) values (uid, auth.uid());
  insert into public.admin_audit_logs (admin_id, action, target) values (auth.uid(), 'admin.grant', uid::text);
  return uid;
end $$;

create or replace function public.admin_remove_admin(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  if not exists (select 1 from public.admins where user_id = p_user) then raise exception 'not an admin'; end if;
  -- 사전 검사: 오류 문구를 분명히 하기 위한 것이고, 동시 실행까지 막는 것은 admins DELETE 트리거다
  if (select count(*) from public.admins) <= 1 then raise exception 'last admin'; end if;
  delete from public.admins where user_id = p_user;
  insert into public.admin_audit_logs (admin_id, action, target) values (auth.uid(), 'admin.revoke', p_user::text);
end $$;

revoke insert, delete on public.admins from authenticated;
revoke execute on function public.admin_set_feedback_read(bigint, boolean), public.admin_add_admin(text),
  public.admin_remove_admin(uuid) from public, anon;
grant  execute on function public.admin_set_feedback_read(bigint, boolean), public.admin_add_admin(text),
  public.admin_remove_admin(uuid) to authenticated;
