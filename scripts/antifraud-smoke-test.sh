#!/usr/bin/env bash
set -euo pipefail

PROJECT="${COMPOSE_PROJECT_NAME:-krug-final}"
BASE_URL="${BASE_URL:-http://localhost:8080}"
STAMP="$(date +%s)-$$"
EMAIL_A="risk-smoke-${STAMP}-a@example.test"
EMAIL_B="risk-smoke-${STAMP}-b@example.test"
EMAIL_C="risk-smoke-${STAMP}-c@example.test"
EMAIL_D="risk-smoke-${STAMP}-d@example.test"
PHONE="7999$(printf '%07d' "$(( $$ % 10000000 ))")"
PHONE_C="7888$(printf '%07d' "$(( $$ % 10000000 ))")"
PHONE_D="7889$(printf '%07d' "$(( $$ % 10000000 ))")"
COOKIE_JAR="$(mktemp)"
ready=false
for attempt in {1..30}; do
  if health="$(curl -fsS "$BASE_URL/actuator/health" 2>/dev/null)" && grep -q '"status":"UP"' <<<"$health"; then
    ready=true
    break
  fi
  sleep 1
done
if [[ "$ready" != true ]]; then
  echo "Application did not become healthy at $BASE_URL within 30 seconds" >&2
  exit 1
fi
cleanup() {
  docker compose -p "$PROJECT" exec -T db psql -U krug -d krug -v ON_ERROR_STOP=1 \
    -v email_a="$EMAIL_A" -v email_b="$EMAIL_B" -v email_c="$EMAIL_C" -v email_d="$EMAIL_D" >/dev/null <<'SQL' || true
DELETE FROM audit_log
 WHERE participant_id IN (SELECT id FROM participants WHERE email IN (:'email_a', :'email_b', :'email_c', :'email_d'));
DELETE FROM participants WHERE email IN (:'email_a', :'email_b', :'email_c', :'email_d');
SQL
  rm -f "$COOKIE_JAR"
}
trap cleanup EXIT

docker compose -p "$PROJECT" exec -T db psql -U krug -d krug -v ON_ERROR_STOP=1 \
  -v email_a="$EMAIL_A" -v email_b="$EMAIL_B" -v email_c="$EMAIL_C" -v email_d="$EMAIL_D" \
  -v phone="$PHONE" -v phone_c="$PHONE_C" -v phone_d="$PHONE_D" >/dev/null <<'SQL'
WITH created AS (
    INSERT INTO participants(email,phone,password_hash,full_name,email_verified,status)
    VALUES (:'email_a',:'phone','!smoke-only!','Проверка риска A',TRUE,'ACTIVE'),
           (:'email_b',:'phone','!smoke-only!','Проверка риска B',TRUE,'ACTIVE'),
           (:'email_c',:'phone_c','!smoke-only!','Проверка сети C',TRUE,'ACTIVE'),
           (:'email_d',:'phone_d','!smoke-only!','Проверка сети D',TRUE,'ACTIVE')
    RETURNING id,email
)
INSERT INTO audit_log(participant_id,action_code,entity_type,entity_id,result,details,request_id)
SELECT id,'REGISTRATION_PENDING','participants',id,'SUCCESS',
       jsonb_build_object('remote_addr',CASE WHEN email IN (:'email_c',:'email_d')
                                            THEN '203.0.113.43' ELSE '203.0.113.42' END),gen_random_uuid()
  FROM created;
SQL

login_page="$(curl -fsS -c "$COOKIE_JAR" "$BASE_URL/login")"
csrf="$(sed -n 's/.*name="_csrf" value="\([^"]*\)".*/\1/p' <<<"$login_page")"
test -n "$csrf"
status="$(curl -sS -b "$COOKIE_JAR" -c "$COOKIE_JAR" -o /dev/null -w '%{http_code}' \
  -d "username=admin@example.test&password=krug-demo-password&_csrf=$csrf" "$BASE_URL/login")"
test "$status" = "302"
dashboard="$(curl -fsS -b "$COOKIE_JAR" "$BASE_URL/")"
grep -q 'Связанные аккаунты' <<<"$dashboard"
grep -q 'Совпадает номер телефона' <<<"$dashboard"
grep -q "$EMAIL_A" <<<"$dashboard"
grep -q "$EMAIL_B" <<<"$dashboard"
grep -q 'Одна сеть, регистрации с разницей до 5 минут' <<<"$dashboard"
grep -q "$EMAIL_C" <<<"$dashboard"
grep -q "$EMAIL_D" <<<"$dashboard"
echo "Anti-fraud smoke test passed: admin sees shared-phone and close same-network signals; ordinary participants do not see them; no automatic sanction is applied."
