-- =====================================================================
-- 카카오 프로필(닉네임·사진·이름) 즉시 삭제
-- Supabase 카카오 provider는 account_email·profile_nickname·profile_image를 항상 요청하고
-- 받은 값을 auth.users.raw_user_meta_data와 auth.identities.identity_data에 저장한다.
-- 실명 정보 미사용 원칙에 따라 저장·갱신 시점에 식별용 키만 남기고 나머지를 지운다.
-- =====================================================================
create or replace function public.strip_kakao_profile(p jsonb)
returns jsonb language sql immutable as $$
  select coalesce(
    (select jsonb_object_agg(key, value) from jsonb_each(coalesce(p, '{}'::jsonb))
      where key in ('iss', 'sub', 'provider_id', 'email', 'email_verified', 'phone_verified')),
    '{}'::jsonb)
$$;

create or replace function public.auth_users_strip_profile()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.raw_user_meta_data := public.strip_kakao_profile(new.raw_user_meta_data);
  return new;
end $$;

create or replace function public.auth_identities_strip_profile()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.provider = 'kakao' then
    new.identity_data := public.strip_kakao_profile(new.identity_data);
  end if;
  return new;
end $$;

drop trigger if exists strip_profile on auth.users;
create trigger strip_profile before insert or update of raw_user_meta_data on auth.users
for each row execute function public.auth_users_strip_profile();

drop trigger if exists strip_profile on auth.identities;
create trigger strip_profile before insert or update of identity_data on auth.identities
for each row execute function public.auth_identities_strip_profile();

revoke execute on function public.auth_users_strip_profile(), public.auth_identities_strip_profile() from public, anon, authenticated;
