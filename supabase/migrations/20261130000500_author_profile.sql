-- =====================================================================
-- 작가 프로필 (필명·한 줄 소개) — DV-97
-- 단일 행. 읽기는 누구나, 쓰기는 관리자(MFA aal2)만. 변경은 감사 로그에 남긴다.
-- 원본: claude.ai 프로젝트 문서 '작가-프로필-0500.md' (로컬 Postgres 16 검증 T1~T9)
-- service_role에는 데이터 권한(select·insert·update·delete)을 주지 않는다: Edge Function(탈퇴·메일)이 읽거나 쓸 일이 없고,
-- 관리자 탈퇴 시 updated_by를 비우는 FK 연쇄 갱신은 테이블 소유자 권한으로 실행된다.
-- (Supabase 기본 권한 설정으로 service_role에 TRUNCATE·TRIGGER·REFERENCES·MAINTAIN은 남는다. 기존 테이블과 같다.)
-- =====================================================================
create table public.author_profile (
  id          boolean primary key default true check (id),   -- 항상 true → 행이 하나뿐
  pen_name    text not null check (char_length(btrim(pen_name)) between 1 and 20),
  bio         text not null default '' check (char_length(bio) <= 80),
  updated_at  timestamptz not null default now(),
  updated_by  uuid references public.profiles(id) on delete set null
);
comment on table public.author_profile is '홈 작가 소개·작품 상세 "글 필명"에 쓰는 단일 행. 관리자 화면에서 수정';

-- 초기 행 (임시 값, 관리자 화면에서 바꾼다)
insert into public.author_profile (pen_name, bio) values ('작가', '') on conflict do nothing;

create or replace function public.author_profile_before_update()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- 필명·소개가 그대로면(관리자 탈퇴로 updated_by만 비워지는 경우 등) 손대지 않는다
  if new.pen_name is not distinct from old.pen_name and new.bio is not distinct from old.bio then
    return new;
  end if;
  new.id := true;
  new.pen_name := btrim(new.pen_name);
  new.updated_at := now();
  new.updated_by := auth.uid();
  insert into public.admin_audit_logs (admin_id, action, target, detail)
  values (auth.uid(), 'author_profile.update', 'author_profile',
          jsonb_build_object('before', jsonb_build_object('pen_name', old.pen_name, 'bio', old.bio),
                             'after',  jsonb_build_object('pen_name', new.pen_name, 'bio', new.bio)));
  return new;
end $$;
create trigger author_profile_before_update before update on public.author_profile
for each row execute function public.author_profile_before_update();
revoke execute on function public.author_profile_before_update() from public, anon, authenticated;

alter table public.author_profile enable row level security;
create policy author_profile_public_select on public.author_profile for select using (true);
create policy author_profile_admin_update on public.author_profile for update
  using (public.is_admin()) with check (public.is_admin());
-- insert·delete 정책 없음 = 행 추가·삭제 불가

revoke all on public.author_profile from anon, authenticated;
grant select on public.author_profile to anon, authenticated;
grant update (pen_name, bio) on public.author_profile to authenticated;   -- 컬럼 제한
