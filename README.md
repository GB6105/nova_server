# nova_server (Supabase)

- `supabase/migrations/` — DB 스키마·RLS. 첫 파일 `20261130000000_init.sql`은 순수 Postgres 16에서 검증을 마친 1차 스키마입니다. `20261130000200_data_api_grants.sql`은 Data API용 역할별·컬럼 단위 GRANT, `20261130000300_member_write_guards.sql`은 코드 리뷰를 반영한 회원 쓰기 보강(피드백 간격 잠금, 최신 회차 판정, 알림 메일 인증 초기화, 평점 통계 뷰), `20261130000400_marketing_consent_tiebreak.sql`은 같은 시각 동의 행의 현재 상태 판정입니다. `20261130001600_permission_hardening.sql`은 기본 권한으로 딸려 온 API 역할 권한(TRUNCATE 등, 시퀀스 UPDATE, 트리거 함수 실행)을 회수하고, `consents`를 추가만 하는 이력으로 강제합니다(행 삭제는 탈퇴에 따른 연쇄 삭제만 허용). `author_profile`은 컬럼 단위 SELECT라 `select=*` 대신 컬럼을 지정해서 읽습니다. `20261130001700_align_remote_grants.sql`은 원격 플랫폼 기본값 때문에 원격에만 붙은 service_role 권한과 함수·시퀀스 기본 권한을 회수해 로컬과 맞춥니다(로컬에서는 변화 없음). `20261130002000_admin_audit_logs_append_only.sql`은 `admin_audit_logs`도 `consents`처럼 추가만 하는 기록으로 강제합니다(탈퇴에 따른 `admin_id` null만 허용, service_role은 조회만).
- `supabase/config.toml` — 로컬 Supabase 설정 (카카오 provider, 이메일 가입 끔, TOTP MFA, analytics 끔)
- `supabase/seed.sql` — 로컬 전용 시드 (샘플 작품). 원격 DB에는 적용되지 않습니다. 운영에도 필요한 닉네임 단어·금칙어는 마이그레이션 `20261130000600_nickname_words_seed.sql`에 있습니다.
- `supabase/tests/database/` — pgTAP 권한 시나리오 (`supabase test db`)
- `supabase/functions/` — Edge Function (탈퇴 처리, 신규 회차 알림 메일 예정)
- `tests/local_auth_stub.sql` — Supabase 없이 순수 Postgres에서 테스트할 때만 쓰는 auth 스텁. **Supabase에는 절대 적용하지 않습니다.**
- `tests/rls_test.sql` — 순수 Postgres용 권한 시나리오 원본
- `tests/grants_diff.sh` — 로컬과 원격(linked)의 API 역할 권한 비교 (`tests/grants_snapshot.sql`, 원격에는 읽기 전용 쿼리만). 원격 마이그레이션 적용 뒤 실행하고, 종료 코드 0이면 일치

## 로컬 실행
| 상황 | 명령 |
|---|---|
| 시작 | `supabase start` |
| 마이그레이션·시드 다시 적용 | `supabase db reset` |
| 권한 시나리오 검증 | `supabase test db` |
| 웹 타입 갱신 | `supabase gen types typescript --local --schema public > ../nova_web/src/lib/supabase/database.types.ts` |

- 카카오 로그인을 로컬에서 쓰려면 `supabase/.env.example`을 `supabase/.env`로 복사하고 키를 채웁니다. `supabase/.env`는 커밋하지 않습니다.
- analytics를 끈 이유: colima 환경에서 vector 컨테이너가 Docker 소켓을 마운트하지 못해 `supabase start`가 실패합니다.

설계 설명: `../docs/schema-design.md`
