#!/usr/bin/env bash
# 탈퇴 Edge Function(supabase/functions/withdraw) 로컬 E2E.
# 실행 (nova_server/ 에서, 로컬 Supabase가 떠 있어야 한다):
#   1) 함수 서버 기동. colima는 $TMPDIR(/var/folders/...)을 컨테이너에 마운트하지 않아 serve가
#      "failed to determine entrypoint"로 죽으므로 홈 아래 임시 폴더를 TMPDIR로 준다.
#        mkdir -p ~/.cache/nova-serve-tmp
#        echo 'AUTH_JWT_ISSUER=http://127.0.0.1:54321/auth/v1' > ~/.cache/nova-serve-tmp/fn.env
#        TMPDIR=~/.cache/nova-serve-tmp supabase functions serve --env-file ~/.cache/nova-serve-tmp/fn.env
#      (AUTH_JWT_ISSUER: 로컬 토큰의 iss는 127.0.0.1:54321인데 함수 안의 SUPABASE_URL은 http://kong:8000이라 필요하다.)
#   2) bash tests/withdraw_e2e.sh      # 종료 코드 0이면 전부 통과
# 로컬 이메일 로그인이 꺼져 있어 세션은 admin generate_link + /auth/v1/verify로 얻고, aal2는 TOTP를 등록·검증해서 얻는다.
# 한계: 서명이 유효한 만료 토큰은 만들 수 없어(로컬 서명 키는 비공개) 변조한 토큰(서명 불일치)으로만 401을 확인한다.
# 테스트 데이터(회원·댓글·예약 닉네임·관리자 행)는 종료할 때 스스로 지운다. 로컬에 관리자가 이미 있으면 중단한다.
set -u
PSQL=(psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -tAq -v ON_ERROR_STOP=1)
eval "$(supabase status -o env 2>/dev/null | grep -E '^(API_URL|PUBLISHABLE_KEY|SECRET_KEY)=')"
[ -n "${API_URL:-}" ] && [ -n "${SECRET_KEY:-}" ] || { echo "supabase status를 읽지 못했다. 로컬 Supabase를 먼저 띄운다."; exit 2; }
F="$API_URL/functions/v1/withdraw"
BODY=$(mktemp); PASS=0; FAIL=0; USERS=(); NICKS=(); COMMENTS=()

cleanup() {
  for c in "${COMMENTS[@]:-}"; do [ -n "$c" ] && "${PSQL[@]}" -c "delete from comments where id='$c'" >/dev/null; done
  # Disable and restore in one transaction: interrupted/failed cleanup rolls back the DDL too.
  {
    echo 'begin; alter table public.admins disable trigger admins_last_guard_after;'
    for u in "${USERS[@]:-}"; do
      [[ "$u" =~ ^[0-9a-fA-F-]{36}$ ]] && echo "delete from public.admins where user_id='$u'; delete from auth.users where id='$u';"
    done
    echo 'alter table public.admins enable trigger admins_last_guard_after; commit;'
  } | "${PSQL[@]}" >/dev/null
  for n in "${NICKS[@]:-}"; do [ -n "$n" ] && "${PSQL[@]}" -c "delete from reserved_nicknames where nickname='$n'" >/dev/null; done
}
trap 'cleanup; rm -f "$BODY"' EXIT

check() { # 이름 기대 실제
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL $1 (기대 $2, 실제 $3)"; fi
}
call() { # 토큰(빈 값이면 헤더 없음) → "상태코드 본문"
  local args=(-s -o $BODY -w '%{http_code}' -X POST "$F")
  [ -n "${1:-}" ] && args+=(-H "Authorization: Bearer $1")
  local code; code=$(curl "${args[@]}"); echo "$code $(cat $BODY)"
}
jget() { python3 -c "import sys,json;print(json.load(sys.stdin)$1)"; }

mk_user() { # → "uid token"
  local email="e2e-withdraw-$RANDOM$RANDOM@example.com" link th ses
  link=$(curl -s -X POST "$API_URL/auth/v1/admin/generate_link" -H "apikey: $SECRET_KEY" -H "Authorization: Bearer $SECRET_KEY" \
    -H "Content-Type: application/json" -d "{\"type\":\"magiclink\",\"email\":\"$email\"}")
  th=$(echo "$link" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["hashed_token"]+" "+d["verification_type"])')
  ses=$(curl -s -X POST "$API_URL/auth/v1/verify" -H "apikey: $PUBLISHABLE_KEY" -H "Content-Type: application/json" \
    -d "{\"type\":\"${th#* }\",\"token_hash\":\"${th% *}\"}")
  echo "$(echo "$ses" | jget '["user"]["id"]') $(echo "$ses" | jget '["access_token"]')"
}
onboard() { # 토큰 닉네임
  curl -s -o /dev/null -X POST "$API_URL/rest/v1/rpc/complete_onboarding" -H "apikey: $PUBLISHABLE_KEY" -H "Authorization: Bearer $1" \
    -H "Content-Type: application/json" -d "{\"p_nickname\":\"$2\",\"p_age_14\":true,\"p_terms_version\":\"t1\",\"p_privacy_version\":\"p1\",\"p_marketing_email\":true}"
}
to_aal2() { # 토큰 → aal2 토큰 (TOTP 등록·검증)
  local fac id secret chal code
  fac=$(curl -s -X POST "$API_URL/auth/v1/factors" -H "apikey: $PUBLISHABLE_KEY" -H "Authorization: Bearer $1" \
    -H "Content-Type: application/json" -d '{"factor_type":"totp","friendly_name":"e2e"}')
  id=$(echo "$fac" | jget '["id"]'); secret=$(echo "$fac" | jget '["totp"]["secret"]')
  chal=$(curl -s -X POST "$API_URL/auth/v1/factors/$id/challenge" -H "apikey: $PUBLISHABLE_KEY" -H "Authorization: Bearer $1" | jget '["id"]')
  code=$(python3 - "$secret" <<'PY'
import sys,hmac,hashlib,struct,time,base64
s=sys.argv[1].upper(); key=base64.b32decode(s+"="*(-len(s)%8))
h=hmac.new(key,struct.pack(">Q",int(time.time()//30)),hashlib.sha1).digest(); o=h[-1]&15
print("%06d"%((struct.unpack(">I",h[o:o+4])[0]&0x7fffffff)%10**6))
PY
)
  curl -s -X POST "$API_URL/auth/v1/factors/$id/verify" -H "apikey: $PUBLISHABLE_KEY" -H "Authorization: Bearer $1" \
    -H "Content-Type: application/json" -d "{\"challenge_id\":\"$chal\",\"code\":\"$code\"}" | jget '["access_token"]'
}
count() { "${PSQL[@]}" -c "$1"; }

# 사전 조건 -------------------------------------------------------------
[ "$(count 'select count(*) from admins')" = "0" ] || { echo "로컬에 관리자가 이미 있어 중단한다(마지막 관리자 검사가 흔들린다)."; exit 2; }
probe=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$F")
[ "$probe" = "401" ] || { echo "함수 서버가 응답하지 않는다(HTTP $probe). 머리 주석의 1)을 먼저 실행한다."; exit 2; }

# 1) 인증 실패 → 401 ------------------------------------------------------
read -r UID1 TOK1 <<<"$(mk_user)"; USERS+=("$UID1"); NICK1="e2e$RANDOM"; NICKS+=("$NICK1")
onboard "$TOK1" "$NICK1"
check "토큰 없음 401" 401 "$(call '' | cut -d' ' -f1)"
check "쓰레기 토큰 401" 401 "$(call 'abc.def.ghi' | cut -d' ' -f1)"
check "publishable 키를 Bearer로 401" 401 "$(call "$PUBLISHABLE_KEY" | cut -d' ' -f1)"
FORGED=$(python3 - "$TOK1" <<'PY'
import sys,base64,json
h,p,s=sys.argv[1].split(".")
d=json.loads(base64.urlsafe_b64decode(p+"="*(-len(p)%4))); d["aal"]="aal2"; d["exp"]=1
print(h+"."+base64.urlsafe_b64encode(json.dumps(d).encode()).rstrip(b"=").decode()+"."+s)
PY
)
check "변조(payload 수정·서명 유지) 401" 401 "$(call "$FORGED" | cut -d' ' -f1)"
check "401 뒤에도 회원이 남아 있다" 1 "$(count "select count(*) from auth.users where id='$UID1'")"

# 2) 정상 탈퇴 ------------------------------------------------------------
CID=$(python3 -c 'import uuid;print(uuid.uuid4())'); COMMENTS+=("$CID")
EP=$(count "select id from episodes order by number limit 1")
curl -s -o /dev/null -X POST "$API_URL/rest/v1/comments" -H "apikey: $PUBLISHABLE_KEY" -H "Authorization: Bearer $TOK1" \
  -H "Content-Type: application/json" -d "{\"id\":\"$CID\",\"episode_id\":\"$EP\",\"author_id\":\"$UID1\",\"body\":\"e2e 탈퇴 댓글\"}"
check "탈퇴 전 프로필·동의 있음" "1|4" "$(count "select (select count(*) from profiles where id='$UID1')||'|'||(select count(*) from consents where user_id='$UID1')")"
R=$(call "$TOK1"); check "정상 탈퇴 200" "200" "${R%% *}"
check "auth.users·profiles·consents 삭제" "0|0|0" "$(count "select (select count(*) from auth.users where id='$UID1')||'|'||(select count(*) from profiles where id='$UID1')||'|'||(select count(*) from consents where user_id='$UID1')")"
check "댓글 유지·연결 끊김·닉네임 스냅샷" "true|$NICK1" "$(count "select (author_id is null)||'|'||author_nickname_snapshot from comments where id='$CID'")"
check "닉네임 예약" 1 "$(count "select count(*) from reserved_nicknames where nickname='$NICK1'")"
R=$(call "$TOK1"); check "같은 토큰 재호출 410 already_withdrawn" "410 already_withdrawn" "${R%% *} $(echo "${R#* }" | jget '["error"]')"

# 3) 관리자 -----------------------------------------------------------------
read -r UIDA TOKA <<<"$(mk_user)"; USERS+=("$UIDA"); NICKA="e2e$RANDOM"; NICKS+=("$NICKA")
onboard "$TOKA" "$NICKA"; "${PSQL[@]}" -c "insert into admins (user_id) values ('$UIDA')" >/dev/null
R=$(call "$TOKA"); check "aal1 관리자 403 mfa_required" "403 mfa_required" "${R%% *} $(echo "${R#* }" | jget '["error"]')"
check "aal1 관리자는 그대로 남는다" 1 "$(count "select count(*) from auth.users where id='$UIDA'")"
TOKA2=$(to_aal2 "$TOKA")
R=$(call "$TOKA2"); check "마지막 관리자(aal2) 409 last_admin" "409 last_admin" "${R%% *} $(echo "${R#* }" | jget '["error"]')"
read -r UIDB TOKB <<<"$(mk_user)"; USERS+=("$UIDB"); NICKB="e2e$RANDOM"; NICKS+=("$NICKB")
onboard "$TOKB" "$NICKB"; "${PSQL[@]}" -c "insert into admins (user_id) values ('$UIDB')" >/dev/null
R=$(call "$TOKA2"); check "관리자가 둘이면 aal2 관리자 탈퇴 200" "200" "${R%% *}"
check "탈퇴한 관리자의 admins 행도 삭제" 0 "$(count "select count(*) from admins where user_id='$UIDA'")"

# 4) 경쟁: 다른 관리자의 회수가 아직 끝나지 않은 사이에 마지막 한 명이 되는 관리자의 탈퇴 → DB 트리거가 거부, 함수는 409
# (사전 검사는 관리자 두 명을 보고 통과하고, deleteUser가 admins 잠금에서 기다리다가 상대가 커밋한 뒤 거부된다)
read -r UIDC TOKC <<<"$(mk_user)"; USERS+=("$UIDC"); NICKC="e2e$RANDOM"; NICKS+=("$NICKC")
onboard "$TOKC" "$NICKC"; "${PSQL[@]}" -c "insert into admins (user_id) values ('$UIDC')" >/dev/null
TOKC2=$(to_aal2 "$TOKC")
"${PSQL[@]}" -c "begin; delete from admins where user_id='$UIDB'; select pg_sleep(4); commit;" >/dev/null &
HOLD=$!; sleep 1
R=$(call "$TOKC2"); wait "$HOLD"
check "동시 회수와 겹친 마지막 관리자 탈퇴 409 last_admin" "409 last_admin" "${R%% *} $(echo "${R#* }" | jget '["error"]')"
check "그 관리자는 그대로 남는다" "1|1" "$(count "select (select count(*) from auth.users where id='$UIDC')||'|'||(select count(*) from admins where user_id='$UIDC')")"

echo "---"; echo "통과 $PASS, 실패 $FAIL"
[ "$FAIL" -eq 0 ]
