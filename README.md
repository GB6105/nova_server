# nova_server (Supabase)

- `supabase/migrations/` — DB 스키마·RLS. 첫 파일 `20261130000000_init.sql`은 순수 Postgres 16에서 검증을 마친 1차 스키마입니다.
- `supabase/functions/` — Edge Function (탈퇴 처리, 신규 회차 알림 메일 예정)
- `tests/local_auth_stub.sql` — Supabase 없이 순수 Postgres에서 테스트할 때만 쓰는 auth 스텁. **Supabase에는 절대 적용하지 않습니다.**
- `tests/rls_test.sql` — 권한 시나리오 테스트

설계 설명: `../docs/schema-design.md`
