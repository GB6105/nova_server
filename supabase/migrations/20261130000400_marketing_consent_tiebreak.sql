-- =====================================================================
-- 광고성 메일 수신 현재 상태: 같은 시각 행의 순서 고정 (재리뷰 MEDIUM 반영)
-- 20261130000200부터 consents.created_at은 클라이언트가 정할 수 없고 기본값 now()만 들어간다.
-- now()는 트랜잭션 시작 시각이라, 한 요청(배열 insert 등)으로 넣은 행은 created_at이 모두 같다.
-- 예전 정렬(created_at desc)로는 [동의, 철회]를 한 번에 넣었을 때 어느 행이 현재 상태가 될지
-- 보장되지 않았다(철회가 무시되면 광고성 메일이 발송될 수 있다).
-- 같은 시각이면 나중에 넣은 행(identity id가 큰 행)을 현재 상태로 본다.
-- 한 문장 insert에서 id가 배열 순서대로 붙는 것은 SQL 표준 보장이 아니라 PostgreSQL 구현상의 동작이다
-- (PostgREST 배열 insert 포함). pgTAP W7이 이 가정을 확인한다.
-- =====================================================================

-- create or replace view는 GRANT를 유지하지만 WITH 옵션은 새로 지정한 값으로 바뀌므로 security_invoker를 다시 적는다.
create or replace view public.marketing_consent_current with (security_invoker = true) as
select distinct on (user_id) user_id, agreed, created_at as decided_at
from public.consents
where kind = 'marketing_email'
order by user_id, created_at desc, id desc;
