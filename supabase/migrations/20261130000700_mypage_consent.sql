-- =====================================================================
-- 마이페이지: 광고성 메일 수신 동의 변경 RPC (화면 5-E)
-- 지금까지 회원이 consents에 직접 insert해서 동의를 바꿨는데, 그러면 source·doc_version을 클라이언트가
-- 임의로 적을 수 있어 동의 증빙력이 떨어진다. 변경은 RPC로만 하게 하고 두 값은 서버가 정한다.
--  - source는 'mypage'로 고정한다.
--  - doc_version은 그 회원이 가장 최근에 동의한 개인정보처리방침 버전으로 정한다(가입 때 complete_onboarding이
--    marketing_email 행에 privacy 버전을 적는 것과 같은 규칙).
-- complete_onboarding은 security definer라서 아래에서 클라이언트 insert 권한을 회수해도 가입은 그대로 된다.
-- =====================================================================

create or replace function public.set_marketing_consent(p_agreed boolean)
returns boolean language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); cur boolean; ver text;
begin
  if uid is null then raise exception 'not signed in'; end if;
  if p_agreed is null then raise exception 'agreed required'; end if;
  -- 가입 완료 여부 확인과 동시에 같은 회원의 요청을 줄 세운다(동시에 눌러도 행이 중복으로 들어가지 않게)
  perform 1 from public.profiles where id = uid for update;
  if not found then raise exception 'not a member'; end if;

  select agreed into cur from public.marketing_consent_current where user_id = uid;
  if cur is not distinct from p_agreed then return p_agreed; end if;   -- 이미 같은 상태면 이력을 늘리지 않는다

  select doc_version into ver from public.consents
   where user_id = uid and kind = 'privacy' and agreed
   order by created_at desc, id desc limit 1;
  -- 같은 트랜잭션에서 시각이 겹치지 않도록 실제 시각을 적는다(now()는 트랜잭션 시작 시각)
  insert into public.consents (user_id, kind, agreed, doc_version, source, created_at)
  values (uid, 'marketing_email', p_agreed, ver, 'mypage', clock_timestamp());
  return p_agreed;
end $$;

revoke execute on function public.set_marketing_consent(boolean) from public, anon;
grant  execute on function public.set_marketing_consent(boolean) to authenticated;

-- 클라이언트가 동의 이력을 직접 넣는 경로를 닫는다: 정책과 컬럼 단위 insert 권한(20261130000200)을 함께 회수
drop policy consents_self_insert on public.consents;
revoke insert (user_id, kind, agreed, doc_version, source) on public.consents from authenticated;
