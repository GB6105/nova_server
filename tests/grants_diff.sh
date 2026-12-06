#!/usr/bin/env bash
# 로컬과 원격(supabase link로 연결한 프로젝트)의 API 역할 권한을 비교한다.
# 종료 코드: 0 일치, 1 불일치, 2 도구 실패(로컬·원격 조회 실패, 빈 결과)
# 실행 (nova_server/ 에서, 로컬 Supabase가 떠 있고 supabase link가 되어 있어야 한다):
#   bash tests/grants_diff.sh
# 원격에는 읽기 전용 트랜잭션의 쿼리(tests/grants_snapshot.sql)만 Management API로 보낸다.
# 대상: public 스키마의 테이블·컬럼·시퀀스·함수(postgres 소유) 권한, postgres의 기본 권한(public·전역).
# 원격 마이그레이션을 적용한 뒤 실행해, 플랫폼 기본값 차이로 원격에만 생긴 권한이 없는지 확인한다.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
SQL=tests/grants_snapshot.sql
LOCAL_DB=${LOCAL_DB:-postgresql://postgres:postgres@127.0.0.1:54322/postgres}
REF=$(cat supabase/.temp/project-ref 2>/dev/null || echo "(link 안 됨)")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "비교: 로컬($LOCAL_DB) ↔ 원격 프로젝트 $REF"

fail() { echo "도구 실패: $*" >&2; exit 2; }
psql -X -q -At -v ON_ERROR_STOP=1 "$LOCAL_DB" -f "$SQL" > "$tmp/local.raw" 2> "$tmp/local.err" \
  || { tail -3 "$tmp/local.err" >&2; fail "로컬 조회"; }
supabase db query --linked --output-format json -f "$SQL" < /dev/null > "$tmp/remote.json" 2> "$tmp/remote.err" \
  || { tail -3 "$tmp/remote.err" >&2; fail "원격 조회"; }
python3 - "$tmp/remote.json" > "$tmp/remote.raw" <<'PY' || fail "원격 응답 해석"
import json, sys
rows = json.load(open(sys.argv[1])).get("rows") or []
if not rows:
    sys.exit("원격 결과가 비어 있음")
print("\n".join(r["row"] for r in rows))
PY
[ -s "$tmp/local.raw" ] || fail "로컬 결과가 비어 있음"
sort "$tmp/local.raw" > "$tmp/local"
sort "$tmp/remote.raw" > "$tmp/remote"

nl=$(wc -l < "$tmp/local" | tr -d ' '); nr=$(wc -l < "$tmp/remote" | tr -d ' ')
if cmp -s "$tmp/local" "$tmp/remote"; then
  echo "권한 일치 ($nl건)"
  exit 0
fi
echo "권한 불일치 (local=$nl remote=$nr)"
echo "== 원격에만 있음"; comm -13 "$tmp/local" "$tmp/remote"
echo "== 로컬에만 있음"; comm -23 "$tmp/local" "$tmp/remote"
exit 1
