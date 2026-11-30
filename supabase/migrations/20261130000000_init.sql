-- =====================================================================
-- 웹소설 웹페이지 1차 스키마 + RLS (Supabase / PostgreSQL)
-- 기준: 체크리스트 시트·공유 문서 2026-11-30 확정 사항
-- =====================================================================
create extension if not exists citext;

-- ---------------------------------------------------------------------
-- 0. 공통 함수
-- ---------------------------------------------------------------------
-- 닉네임 형식: 2~12자, 영문·한글 완성형·숫자만 (특수문자·공백·자모 불가)
create or replace function public.nickname_format_ok(p text)
returns boolean language sql immutable as $$
  select p ~ '^[A-Za-z0-9가-힣]{2,12}$'
$$;

-- ---------------------------------------------------------------------
-- 1. 회원·닉네임·관리자
-- ---------------------------------------------------------------------
create table public.profiles (
  id                   uuid primary key references auth.users(id) on delete cascade,
  nickname             citext not null unique check (public.nickname_format_ok(nickname::text)),
  nickname_changed_at  timestamptz,                      -- 1주일 1회 변경 제한
  age_14_confirmed_at  timestamptz not null,             -- '[필수] 만 14세 이상입니다'
  created_at           timestamptz not null default now()
);
comment on table public.profiles is '실명 정보 없음. 카카오 회원번호는 auth.users/identities에만 존재';

-- 탈퇴 회원·변경 전 닉네임 (회원 정보와 연결하지 않음)
create table public.reserved_nicknames (
  nickname     citext primary key,
  reserved_at  timestamptz not null default now()
);

-- 랜덤 닉네임 단어, 비속어 사전 (함수에서만 사용)
create table public.nickname_words (
  kind  text not null check (kind in ('adj', 'noun')),
  word  text not null check (word ~ '^[가-힣]{1,6}$'),
  primary key (kind, word)
);
create table public.banned_words (
  word text primary key check (word = lower(word))
);

create table public.admins (
  user_id     uuid primary key references public.profiles(id) on delete cascade,
  granted_by  uuid references public.profiles(id) on delete set null,
  granted_at  timestamptz not null default now()
);

-- 관리자 여부: 역할 + MFA(aal2) 통과 세션일 때만 true
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins a where a.user_id = auth.uid())
     and coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
$$;

create or replace function public.is_member()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid())
$$;

create or replace function public.contains_banned(p text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.banned_words b where position(b.word in lower(p)) > 0)
$$;

create or replace function public.nickname_available(p text)
returns boolean language sql stable security definer set search_path = public as $$
  select public.nickname_format_ok(p)
     and not public.contains_banned(p)
     and not exists (select 1 from public.profiles where nickname = p::citext)
     and not exists (select 1 from public.reserved_nicknames where nickname = p::citext)
$$;

-- 화면 안내용 사유: ok | format | banned | taken
create or replace function public.nickname_check(p text)
returns text language sql stable security definer set search_path = public as $$
  select case
    when not public.nickname_format_ok(p) then 'format'
    when public.contains_banned(p) then 'banned'
    when exists (select 1 from public.profiles where nickname = p::citext)
      or exists (select 1 from public.reserved_nicknames where nickname = p::citext) then 'taken'
    else 'ok' end
$$;

-- (형용사)+(명사) 랜덤 닉네임. 사용 중·예약·비속어와 겹치면 다시 조합
create or replace function public.generate_nickname()
returns text language plpgsql volatile security definer set search_path = public as $$
declare candidate text;
begin
  for i in 1..30 loop
    select a.word || n.word into candidate
      from (select word from public.nickname_words where kind = 'adj'  order by random() limit 1) a,
           (select word from public.nickname_words where kind = 'noun' order by random() limit 1) n;
    if candidate is null then
      raise exception 'nickname_words is empty';
    end if;
    if public.nickname_available(candidate) then
      return candidate;
    end if;
  end loop;
  raise exception 'could not generate a free nickname; add more words';
end $$;

-- ---------------------------------------------------------------------
-- 2. 동의 이력·알림 이메일
-- ---------------------------------------------------------------------
create table public.consents (
  id           bigint generated always as identity primary key,
  user_id      uuid not null references public.profiles(id) on delete cascade,
  kind         text not null check (kind in ('terms', 'privacy', 'age_14', 'marketing_email')),
  agreed       boolean not null,
  doc_version  text,                       -- 약관·처리방침 버전
  source       text not null,              -- 'signup' | 'mypage' | 'unsubscribe_link' | 'recheck' ...
  created_at   timestamptz not null default now()
);
create index on public.consents (user_id, kind, created_at desc);
comment on table public.consents is '추가만 하는 이력. 최신 행이 현재 상태. 2년 재확인·14일 처리결과 통지의 근거';

-- 광고성 메일 수신 현재 상태
create or replace view public.marketing_consent_current with (security_invoker = true) as
select distinct on (user_id) user_id, agreed, created_at as decided_at
from public.consents
where kind = 'marketing_email'
order by user_id, created_at desc;

create table public.notification_emails (
  user_id            uuid primary key references public.profiles(id) on delete cascade,
  email              citext not null,
  verified_at        timestamptz,
  verify_token_hash  text,
  token_expires_at   timestamptz,
  updated_at         timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- 3. 작품·회차 (메타데이터와 본문 분리)
-- ---------------------------------------------------------------------
create table public.works (
  id          uuid primary key default gen_random_uuid(),
  slug        text not null unique check (slug ~ '^[a-z0-9-]{2,60}$'),
  title       text not null,
  logline     text,
  synopsis    text,
  cover_path  text,                         -- Supabase Storage 경로
  genres      text[] not null default '{}',
  status      text not null default 'ongoing' check (status in ('ongoing', 'completed', 'hiatus')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table public.episodes (
  id           uuid primary key default gen_random_uuid(),
  work_id      uuid not null references public.works(id) on delete cascade,
  number       int  not null check (number >= 0),   -- 0 = 프롤로그 권장
  title        text not null,
  is_prologue  boolean not null default false,       -- 비회원 공개 범위
  is_adult     boolean not null default false,       -- 1차에는 공개 차단(2차 성인인증 후)
  publish_at   timestamptz,                          -- null = 비공개 초안, 미래 = 예약
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (work_id, number)
);
create index on public.episodes (work_id, publish_at);

-- 본문은 별도 테이블: 목록·메타는 공개, 본문은 권한 있을 때만
create table public.episode_bodies (
  episode_id  uuid primary key references public.episodes(id) on delete cascade,
  body        text not null
);

create or replace function public.episode_visible(p_episode uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.episodes e
    where e.id = p_episode
      and e.publish_at is not null and e.publish_at <= now()
      and not e.is_adult                     -- 1차: 성인 회차 비공개
  )
$$;

-- 최신 회차 = 공개된 회차 중 같은 작품에서 가장 뒤 (예약 회차 제외)
create or replace function public.is_latest_episode(p_episode uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.episodes e
    where e.id = p_episode
      and public.episode_visible(e.id)
      and not exists (
        select 1 from public.episodes n
        where n.work_id = e.work_id and n.number > e.number
          and n.publish_at is not null and n.publish_at <= now()
      )
  )
$$;

-- ---------------------------------------------------------------------
-- 4. 읽기 진행·평점
-- ---------------------------------------------------------------------
create table public.reading_progress (
  user_id     uuid not null references public.profiles(id) on delete cascade,
  episode_id  uuid not null references public.episodes(id) on delete cascade,
  progress    real not null check (progress between 0 and 1),
  updated_at  timestamptz not null default now(),
  primary key (user_id, episode_id)
);

create table public.ratings (
  id          bigint generated always as identity primary key,
  episode_id  uuid not null references public.episodes(id) on delete cascade,
  user_id     uuid references public.profiles(id) on delete set null,   -- 탈퇴 시 연결 끊고 평점은 유지
  score       smallint not null check (score between 1 and 5),
  created_at  timestamptz not null default now(),
  unique (episode_id, user_id)              -- 1인 1회 (null은 중복 허용 = 탈퇴 회원분)
);

-- 평균은 평가 10개 이상일 때만 노출
create or replace view public.episode_rating_stats as
select episode_id,
       count(*)::int as rating_count,
       case when count(*) >= 10 then round(avg(score)::numeric, 2) end as rating_avg
from public.ratings
group by episode_id;

create or replace view public.work_rating_stats as
select e.work_id,
       count(r.*)::int as rating_count,
       case when count(r.*) >= 10 then round(avg(r.score)::numeric, 2) end as rating_avg
from public.ratings r join public.episodes e on e.id = r.episode_id
group by e.work_id;

-- ---------------------------------------------------------------------
-- 5. 댓글·답글·좋아요
-- ---------------------------------------------------------------------
create table public.comments (
  id                        uuid primary key default gen_random_uuid(),
  episode_id                uuid not null references public.episodes(id) on delete cascade,
  parent_id                 uuid references public.comments(id) on delete restrict,  -- 답글은 1단계만
  author_id                 uuid references public.profiles(id) on delete set null,
  author_nickname_snapshot  citext,          -- 탈퇴 시점 닉네임 (탈퇴 회원 댓글 표시용)
  is_admin_reply            boolean not null default false,   -- 작가 배지
  body                      text not null,
  like_count                int  not null default 0,
  created_at                timestamptz not null default now(),
  edited_at                 timestamptz,
  deleted_at                timestamptz,     -- 소프트 삭제: '삭제된 댓글입니다'
  hidden_at                 timestamptz,     -- 관리자 숨김(신고 처리)
  check ((deleted_at is null and char_length(body) between 1 and 1000) or deleted_at is not null)
);
create index on public.comments (episode_id, parent_id, created_at);

create or replace function public.comments_before_write()
returns trigger language plpgsql security definer set search_path = public as $$
declare parent_row public.comments;
begin
  if tg_op = 'INSERT' then
    if new.parent_id is not null then
      select * into parent_row from public.comments where id = new.parent_id;
      if parent_row.parent_id is not null then
        raise exception 'replies are one level only; reply to the top-level comment with @nickname';
      end if;
      if parent_row.episode_id <> new.episode_id then
        raise exception 'reply must be on the same episode';
      end if;
    end if;
    if public.contains_banned(new.body) then raise exception 'banned word'; end if;
    new.is_admin_reply := public.is_admin();
    new.like_count := 0; new.edited_at := null; new.deleted_at := null; new.hidden_at := null;
    new.author_nickname_snapshot := null;
  elsif tg_op = 'UPDATE' and new.body is distinct from old.body and new.deleted_at is null then
    if old.deleted_at is not null then raise exception 'deleted comment cannot be edited'; end if;
    if public.contains_banned(new.body) then raise exception 'banned word'; end if;
    new.edited_at := now();
  end if;
  return new;
end $$;
create trigger comments_before_write before insert or update on public.comments
for each row execute function public.comments_before_write();

create table public.comment_likes (
  comment_id  uuid not null references public.comments(id) on delete cascade,
  user_id     uuid not null references public.profiles(id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (comment_id, user_id)          -- 1인 1회, 본인 댓글도 허용
);

create or replace function public.comment_likes_sync()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if exists (select 1 from public.comments where id = new.comment_id and deleted_at is not null) then
      raise exception 'cannot like a deleted comment';
    end if;
    update public.comments set like_count = like_count + 1 where id = new.comment_id;
    return new;
  else
    update public.comments set like_count = greatest(like_count - 1, 0) where id = old.comment_id;
    return old;
  end if;
end $$;
create trigger comment_likes_sync after insert or delete on public.comment_likes
for each row execute function public.comment_likes_sync();

-- 공개용 댓글 피드: 닉네임만 노출, 삭제·숨김은 본문 가림, 베스트 판정 포함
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
       c.created_at, c.edited_at
from public.comments c
left join public.profiles p on p.id = c.author_id
where public.episode_visible(c.episode_id);

-- 본인 댓글 소프트 삭제
create or replace function public.delete_my_comment(p_comment uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.comments
     set deleted_at = now(), body = ''
   where id = p_comment and author_id = auth.uid() and deleted_at is null;
  if not found then raise exception 'not found or not yours'; end if;
  delete from public.comment_likes where comment_id = p_comment;
end $$;

-- 관리자 숨김/해제 (신고 처리) + 감사 로그
create or replace function public.admin_set_comment_hidden(p_comment uuid, p_hidden boolean, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  update public.comments set hidden_at = case when p_hidden then now() end where id = p_comment;
  if not found then raise exception 'not found'; end if;
  insert into public.admin_audit_logs (admin_id, action, target, detail)
  values (auth.uid(), case when p_hidden then 'comment.hide' else 'comment.unhide' end,
          p_comment::text, jsonb_build_object('reason', p_reason));
end $$;

-- ---------------------------------------------------------------------
-- 6. 독자 피드백 (최신 회차, 여러 번 전송, 작가만 열람)
-- ---------------------------------------------------------------------
create table public.feedbacks (
  id          bigint generated always as identity primary key,
  episode_id  uuid not null references public.episodes(id) on delete cascade,
  user_id     uuid references public.profiles(id) on delete set null,
  body        text not null check (char_length(body) between 1 and 2000),
  created_at  timestamptz not null default now()
);
create index on public.feedbacks (episode_id, created_at);
create index on public.feedbacks (user_id, created_at);

create or replace function public.feedbacks_before_insert()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not public.is_latest_episode(new.episode_id) then
    raise exception 'feedback is closed for this episode';
  end if;
  if public.contains_banned(new.body) then raise exception 'banned word'; end if;
  -- 도배 방지: 같은 회원은 10초 간격 (하루 상한 없음)
  if exists (select 1 from public.feedbacks where user_id = new.user_id
             and created_at > now() - interval '10 seconds') then
    raise exception 'too fast';
  end if;
  return new;
end $$;
create trigger feedbacks_before_insert before insert on public.feedbacks
for each row execute function public.feedbacks_before_insert();

-- ---------------------------------------------------------------------
-- 7. 신고·발송 기록·관리자 감사 로그
-- ---------------------------------------------------------------------
create table public.reports (
  id           bigint generated always as identity primary key,
  target_type  text not null check (target_type in ('comment', 'feedback')),
  target_id    text not null,
  reporter_id  uuid references public.profiles(id) on delete set null,
  reason       text not null check (char_length(reason) between 1 and 500),
  created_at   timestamptz not null default now(),
  resolved_at  timestamptz,
  resolved_by  uuid references public.profiles(id) on delete set null
);

-- 신규 회차 알림 중복 발송 방지 (발송은 Edge Function, service_role)
create table public.episode_notifications (
  episode_id           uuid not null references public.episodes(id) on delete cascade,
  user_id              uuid not null references public.profiles(id) on delete cascade,
  sent_at              timestamptz not null default now(),
  provider_message_id  text,
  primary key (episode_id, user_id)
);

create table public.admin_audit_logs (
  id          bigint generated always as identity primary key,
  admin_id    uuid references public.profiles(id) on delete set null,
  action      text not null,
  target      text,
  detail      jsonb,
  created_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- 8. RPC: 가입 완료·닉네임 변경·탈퇴 준비
-- ---------------------------------------------------------------------
-- 가입 직후 화면의 '등록' 버튼. 닉네임 비우면 랜덤 닉네임으로 가입
create or replace function public.complete_onboarding(
  p_nickname         text,
  p_age_14           boolean,
  p_terms_version    text,
  p_privacy_version  text,
  p_marketing_email  boolean
) returns text language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); nick text;
begin
  if uid is null then raise exception 'not signed in'; end if;
  if exists (select 1 from public.profiles where id = uid) then raise exception 'already onboarded'; end if;
  if not coalesce(p_age_14, false) then raise exception 'age 14+ confirmation required'; end if;
  if p_terms_version is null or p_privacy_version is null then raise exception 'terms required'; end if;

  nick := nullif(btrim(coalesce(p_nickname, '')), '');
  if nick is null then
    nick := public.generate_nickname();
  elsif not public.nickname_available(nick) then
    raise exception 'nickname not available';
  end if;

  insert into public.profiles (id, nickname, age_14_confirmed_at) values (uid, nick, now());
  insert into public.consents (user_id, kind, agreed, doc_version, source) values
    (uid, 'age_14',  true, null,              'signup'),
    (uid, 'terms',   true, p_terms_version,   'signup'),
    (uid, 'privacy', true, p_privacy_version, 'signup'),
    (uid, 'marketing_email', coalesce(p_marketing_email, false), p_privacy_version, 'signup');
  return nick;
end $$;

create or replace function public.change_nickname(p_new text)
returns void language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); cur public.profiles;
begin
  select * into cur from public.profiles where id = uid for update;
  if cur.id is null then raise exception 'not a member'; end if;
  if cur.nickname_changed_at is not null and cur.nickname_changed_at > now() - interval '7 days' then
    raise exception 'nickname can be changed once a week';
  end if;
  if not public.nickname_available(p_new) then raise exception 'nickname not available'; end if;
  insert into public.reserved_nicknames (nickname) values (cur.nickname) on conflict do nothing;
  update public.profiles set nickname = p_new, nickname_changed_at = now() where id = uid;
end $$;

-- 탈퇴 Edge Function(service_role)이 auth 사용자 삭제 직전에 호출
create or replace function public.prepare_withdrawal(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
declare nick citext;
begin
  select nickname into nick from public.profiles where id = p_user;
  if nick is null then return; end if;
  update public.comments set author_nickname_snapshot = nick where author_id = p_user;
  insert into public.reserved_nicknames (nickname) values (nick) on conflict do nothing;
end $$;
-- 이후 auth.users 삭제 → profiles cascade → 댓글·평점·피드백은 연결만 끊김(set null), 좋아요·동의·이메일은 삭제

-- ---------------------------------------------------------------------
-- 9. RLS
-- ---------------------------------------------------------------------
alter table public.profiles             enable row level security;
alter table public.reserved_nicknames   enable row level security;
alter table public.nickname_words       enable row level security;
alter table public.banned_words         enable row level security;
alter table public.admins               enable row level security;
alter table public.consents             enable row level security;
alter table public.notification_emails  enable row level security;
alter table public.works                enable row level security;
alter table public.episodes             enable row level security;
alter table public.episode_bodies       enable row level security;
alter table public.reading_progress     enable row level security;
alter table public.ratings              enable row level security;
alter table public.comments             enable row level security;
alter table public.comment_likes        enable row level security;
alter table public.feedbacks            enable row level security;
alter table public.reports              enable row level security;
alter table public.episode_notifications enable row level security;
alter table public.admin_audit_logs     enable row level security;

-- profiles: 본인만 조회. 생성·변경은 RPC로만 (공개 닉네임은 comment_feed 뷰로)
create policy profiles_self_select on public.profiles for select using (id = auth.uid() or public.is_admin());

-- reserved_nicknames / nickname_words / banned_words: 정책 없음 = 클라이언트 접근 불가 (함수만 사용)
create policy banned_words_admin on public.banned_words for all using (public.is_admin()) with check (public.is_admin());
create policy nickname_words_admin on public.nickname_words for all using (public.is_admin()) with check (public.is_admin());

-- admins: 관리자끼리만 조회·추가·회수
create policy admins_admin on public.admins for all using (public.is_admin()) with check (public.is_admin());

-- consents: 본인 조회·추가(마이페이지 수신 동의 변경), 수정·삭제 불가
create policy consents_self_select on public.consents for select using (user_id = auth.uid() or public.is_admin());
create policy consents_self_insert on public.consents for insert
  with check (user_id = auth.uid() and kind = 'marketing_email');

-- notification_emails: 본인만
create policy notif_email_self on public.notification_emails for all
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- works / episodes: 누구나 공개분 조회, 관리자 전체
create policy works_public_select on public.works for select using (true);
create policy works_admin_write on public.works for all using (public.is_admin()) with check (public.is_admin());
create policy episodes_public_select on public.episodes for select
  using (public.episode_visible(id) or public.is_admin());
create policy episodes_admin_write on public.episodes for all using (public.is_admin()) with check (public.is_admin());

-- episode_bodies: 프롤로그는 누구나, 나머지는 가입 완료 회원만 (게이트를 서버에서 강제)
create policy bodies_select on public.episode_bodies for select using (
  public.is_admin()
  or (public.episode_visible(episode_id)
      and ((select is_prologue from public.episodes where id = episode_id) or public.is_member()))
);
create policy bodies_admin_write on public.episode_bodies for all using (public.is_admin()) with check (public.is_admin());

-- reading_progress: 본인만
create policy progress_self on public.reading_progress for all
  using (user_id = auth.uid()) with check (user_id = auth.uid() and public.episode_visible(episode_id));

-- ratings: 본인 행 조회, 등록만 (수정·삭제 정책 없음 = 수정 불가)
create policy ratings_self_select on public.ratings for select using (user_id = auth.uid() or public.is_admin());
create policy ratings_insert on public.ratings for insert
  with check (user_id = auth.uid() and public.is_member() and public.episode_visible(episode_id));

-- comments: 직접 조회는 본인·관리자 (공개 목록은 comment_feed), 본인 등록·본문 수정
create policy comments_self_select on public.comments for select using (author_id = auth.uid() or public.is_admin());
create policy comments_insert on public.comments for insert
  with check (author_id = auth.uid() and public.is_member() and public.episode_visible(episode_id));
create policy comments_update_own on public.comments for update
  using (author_id = auth.uid() and deleted_at is null) with check (author_id = auth.uid());
revoke update on public.comments from anon, authenticated;
grant  update (body) on public.comments to authenticated;   -- 사용자는 본문만 수정 가능

-- comment_likes: 본인 좋아요 추가·취소
create policy likes_self_select on public.comment_likes for select using (user_id = auth.uid());
create policy likes_insert on public.comment_likes for insert with check (user_id = auth.uid() and public.is_member());
create policy likes_delete on public.comment_likes for delete using (user_id = auth.uid());

-- feedbacks: 회원 등록, 작가(관리자)만 열람
create policy feedbacks_insert on public.feedbacks for insert with check (user_id = auth.uid() and public.is_member());
create policy feedbacks_admin_select on public.feedbacks for select using (public.is_admin());

-- reports: 회원 신고, 관리자 조회·처리
create policy reports_insert on public.reports for insert with check (reporter_id = auth.uid() and public.is_member());
create policy reports_admin on public.reports for all using (public.is_admin()) with check (public.is_admin());

-- episode_notifications: 쓰기는 service_role(Edge Function)만, 관리자 화면은 발송 이력 조회
create policy notifications_admin_select on public.episode_notifications for select using (public.is_admin());
-- admin_audit_logs: 관리자 조회만, 기록은 security definer 함수·service_role에서
create policy audit_admin_select on public.admin_audit_logs for select using (public.is_admin());

-- 함수 실행 권한 정리: Postgres는 함수 실행 권한을 PUBLIC에 기본 부여하므로 PUBLIC에서 회수
revoke execute on function public.prepare_withdrawal(uuid) from public, anon, authenticated;
grant  execute on function public.prepare_withdrawal(uuid) to service_role;
revoke execute on function public.generate_nickname() from public, anon;
revoke execute on function public.complete_onboarding(text, boolean, text, text, boolean) from public, anon;
revoke execute on function public.change_nickname(text) from public, anon;
revoke execute on function public.delete_my_comment(uuid) from public, anon;
revoke execute on function public.admin_set_comment_hidden(uuid, boolean, text) from public, anon;
grant  execute on function public.generate_nickname(), public.complete_onboarding(text, boolean, text, text, boolean),
  public.change_nickname(text), public.delete_my_comment(uuid),
  public.admin_set_comment_hidden(uuid, boolean, text) to authenticated;
