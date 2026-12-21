#!/usr/bin/env bash
set -euo pipefail

BASE_URL="${BASE_URL:-http://localhost:8080}"
MAILPIT_URL="${MAILPIT_URL:-http://localhost:8025}"
COMPOSE_PROJECT="${COMPOSE_PROJECT_NAME:-krug-final}"
COMPOSE_FILE="$(cd "$(dirname "$0")/.." && pwd)/docker-compose.yml"
DB_CONTAINER="$(docker compose -p "$COMPOSE_PROJECT" -f "$COMPOSE_FILE" ps -q db)"
if [[ -z "$DB_CONTAINER" ]]; then
  echo "PostgreSQL container not found for Compose project '$COMPOSE_PROJECT'" >&2
  exit 1
fi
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

test_email="registration-test-$(date +%s)-$RANDOM@example.test"
cookie_jar="$(mktemp)"
mail_id=""
cleanup() {
  docker exec "$DB_CONTAINER" psql -U krug -d krug -v ON_ERROR_STOP=1 \
    -c "DELETE FROM participants WHERE email='${test_email}'" >/dev/null 2>&1 || true
  rm -f "$cookie_jar"
}
trap cleanup EXIT

csrf_from_page() {
  sed -n 's/.*name="_csrf" value="\([^"]*\)".*/\1/p' | head -1
}

register_page="$(curl -fsS -c "$cookie_jar" "$BASE_URL/register")"
csrf="$(csrf_from_page <<<"$register_page")"
test -n "$csrf"
register_http="$(curl -sS -b "$cookie_jar" -c "$cookie_jar" -o /dev/null -w '%{http_code}' \
  --data-urlencode "email=$test_email" --data-urlencode 'fullName=Тест регистрации' \
  --data-urlencode 'phone=' --data-urlencode 'password=krug-demo-password' \
  --data-urlencode 'passwordConfirmation=krug-demo-password' --data-urlencode "_csrf=$csrf" \
  "$BASE_URL/register")"
test "$register_http" = "302"

# The account must not authenticate before the email token is confirmed.
login_page="$(curl -fsS -c "$cookie_jar" "$BASE_URL/login")"
csrf="$(csrf_from_page <<<"$login_page")"
preactivation_redirect="$(curl -sS -b "$cookie_jar" -c "$cookie_jar" -o /dev/null -w '%{redirect_url}' \
  --data-urlencode "username=$test_email" --data-urlencode 'password=krug-demo-password' \
  --data-urlencode "_csrf=$csrf" "$BASE_URL/login")"
case "$preactivation_redirect" in *"/login?error") ;; *)
  echo "Unverified account authenticated unexpectedly" >&2; exit 1;; esac

for attempt in $(seq 1 15); do
  mail_id="$(curl -fsS "$MAILPIT_URL/api/v1/messages" \
    | jq -r --arg email "$test_email" '.messages[] | select(.To[0].Address==$email) | .ID' | head -1)"
  test -n "$mail_id" && break
  sleep 1
done
if [[ -z "$mail_id" ]]; then echo "Confirmation email did not reach Mailpit" >&2; exit 1; fi
mail_text="$(curl -fsS "$MAILPIT_URL/api/v1/message/$mail_id" | jq -r '.Text')"
verify_url="$(sed -n 's#^\(http://[^ ]*/verify?token=[a-f0-9]*\)$#\1#p' <<<"$mail_text" | head -1)"
test -n "$verify_url"

# Opening the link alone renders a page and does not consume the token.
verify_page="$(curl -fsS -c "$cookie_jar" "$verify_url")"
grep -q 'Подтвердите адрес' <<<"$verify_page"
csrf="$(csrf_from_page <<<"$verify_page")"
token="${verify_url##*token=}"
verify_http="$(curl -sS -b "$cookie_jar" -c "$cookie_jar" -o /dev/null -w '%{http_code}' \
  --data-urlencode "token=$token" --data-urlencode "_csrf=$csrf" "$BASE_URL/verify")"
test "$verify_http" = "302"

email_verified="$(docker exec "$DB_CONTAINER" psql -U krug -d krug -Atc \
  "SELECT email_verified FROM participants WHERE email='${test_email}'")"
test "$email_verified" = "t"
participant_account="$(docker exec "$DB_CONTAINER" psql -U krug -d krug -Atc \
  "SELECT EXISTS(SELECT 1 FROM accounts a JOIN participants p ON p.id=a.participant_id WHERE p.email='${test_email}' AND a.account_type='PARTICIPANT' AND a.balance=0)")"
test "$participant_account" = "t"
login_page="$(curl -fsS -c "$cookie_jar" "$BASE_URL/login")"
csrf="$(csrf_from_page <<<"$login_page")"
login_http="$(curl -sS -b "$cookie_jar" -c "$cookie_jar" -o /dev/null -w '%{http_code}' \
  --data-urlencode "username=$test_email" --data-urlencode 'password=krug-demo-password' \
  --data-urlencode "_csrf=$csrf" "$BASE_URL/login")"
test "$login_http" = "302"
dashboard="$(curl -fsS -b "$cookie_jar" "$BASE_URL/")"
grep -q 'КРУГ — рабочий стол' <<<"$dashboard"

echo "Registration smoke test passed: account creation, SMTP delivery, activation on explicit POST, and login after verification."
