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

# Reject inconsistent passwords before creating an account and show the error on the form.
mismatch_page="$(curl -fsS -b "$cookie_jar" -c "$cookie_jar" \
  --data-urlencode "email=$test_email" --data-urlencode 'fullName=Тест регистрации' \
  --data-urlencode 'phone=' --data-urlencode 'password=other-demo-password' \
  --data-urlencode 'passwordConfirmation=krug-demo-password' --data-urlencode "_csrf=$csrf" \
  "$BASE_URL/register")"
grep -q 'Пароли не совпадают' <<<"$mismatch_page"
if grep -qE 'other-demo-password|krug-demo-password' <<<"$mismatch_page"; then
  echo "Registration form exposed the submitted password" >&2
  exit 1
fi
csrf="$(csrf_from_page <<<"$mismatch_page")"
test -n "$csrf"
register_redirect="$(curl -sS -b "$cookie_jar" -c "$cookie_jar" -o /dev/null -w '%{redirect_url}' \
  --data-urlencode "email=$test_email" --data-urlencode 'fullName=Тест регистрации' \
  --data-urlencode 'phone=' --data-urlencode 'password=krug-demo-password' \
  --data-urlencode 'passwordConfirmation=krug-demo-password' --data-urlencode "_csrf=$csrf" \
  "$BASE_URL/register")"
case "$register_redirect" in *"/login?registered") ;; *)
  echo "Unexpected redirect after registration" >&2; exit 1;; esac
registered_page="$(curl -fsS -b "$cookie_jar" -c "$cookie_jar" "$register_redirect")"
grep -q 'Запрос на регистрацию принят' <<<"$registered_page"

# Invalid addresses return an inline error; unknown and recently registered addresses get the same response.
csrf="$(csrf_from_page <<<"$registered_page")"
invalid_resend_page="$(curl -fsS -b "$cookie_jar" -c "$cookie_jar" \
  --data-urlencode 'email=invalid-address' --data-urlencode "_csrf=$csrf" \
  "$BASE_URL/register/resend")"
grep -q 'Укажите корректный адрес электронной почты' <<<"$invalid_resend_page"
csrf="$(csrf_from_page <<<"$invalid_resend_page")"
for email in "$test_email" "unknown-$test_email"; do
  resend_redirect="$(curl -sS -b "$cookie_jar" -c "$cookie_jar" -o /dev/null -w '%{redirect_url}' \
    --data-urlencode "email=$email" --data-urlencode "_csrf=$csrf" "$BASE_URL/register/resend")"
  case "$resend_redirect" in *"/login?sent") ;; *)
    echo "Unexpected redirect after requesting a verification email" >&2; exit 1;; esac
done
sent_page="$(curl -fsS -b "$cookie_jar" -c "$cookie_jar" "$BASE_URL/login?sent")"
grep -q 'Запрос на повторную отправку принят' <<<"$sent_page"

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
verify_redirect="$(curl -sS -b "$cookie_jar" -c "$cookie_jar" -o /dev/null -w '%{redirect_url}' \
  --data-urlencode "token=$token" --data-urlencode "_csrf=$csrf" "$BASE_URL/verify")"
case "$verify_redirect" in *"/login?verified") ;; *)
  echo "Unexpected redirect after verification" >&2; exit 1;; esac
verified_page="$(curl -fsS -b "$cookie_jar" -c "$cookie_jar" "$verify_redirect")"
grep -q 'Электронная почта подтверждена' <<<"$verified_page"

# A missing or consumed token should lead to a recovery action instead of an HTTP 400.
invalid_verify_page="$(curl -fsS -b "$cookie_jar" -c "$cookie_jar" "$BASE_URL/verify")"
grep -q 'Ссылка недействительна' <<<"$invalid_verify_page"
grep -q 'Запросить новое письмо' <<<"$invalid_verify_page"
consumed_verify_page="$(curl -fsS -b "$cookie_jar" -c "$cookie_jar" "$verify_url")"
grep -q 'Ссылка недействительна' <<<"$consumed_verify_page"
csrf="$(csrf_from_page <<<"$verified_page")"
test -n "$csrf"
consumed_redirect="$(curl -sS -b "$cookie_jar" -c "$cookie_jar" -o /dev/null -w '%{redirect_url}' \
  --data-urlencode "token=$token" --data-urlencode "_csrf=$csrf" "$BASE_URL/verify")"
case "$consumed_redirect" in *"/login?invalidToken") ;; *)
  echo "Unexpected redirect after reusing a verification token" >&2; exit 1;; esac
invalid_login_page="$(curl -fsS -b "$cookie_jar" -c "$cookie_jar" "$consumed_redirect")"
grep -q 'Ссылка подтверждения недействительна или устарела' <<<"$invalid_login_page"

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
