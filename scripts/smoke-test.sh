#!/usr/bin/env bash
set -euo pipefail

BASE_URL="${BASE_URL:-http://localhost:8080}"
COOKIE_JAR="$(mktemp)"
trap 'rm -f "$COOKIE_JAR"' EXIT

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

login_page="$(curl -fsS -c "$COOKIE_JAR" "$BASE_URL/login")"
csrf="$(sed -n 's/.*name="_csrf" value="\([^"]*\)".*/\1/p' <<<"$login_page")"
test -n "$csrf"
login_status="$(curl -sS -b "$COOKIE_JAR" -c "$COOKIE_JAR" -o /dev/null -w '%{http_code}' \
  -d "username=anna@example.test&password=krug-demo-password&_csrf=$csrf" "$BASE_URL/login")"
test "$login_status" = "302"

health="$(curl -fsS "$BASE_URL/actuator/health")"
grep -q '"status":"UP"' <<<"$health"

dashboard="$(curl -fsS -b "$COOKIE_JAR" "$BASE_URL/")"
grep -q 'КРУГ — рабочий стол' <<<"$dashboard"
grep -q 'Вещи участников' <<<"$dashboard"
grep -q 'Цепочки обмена' <<<"$dashboard"
grep -q 'Споры и апелляции' <<<"$dashboard"
grep -q 'Профиль и баллы' <<<"$dashboard"
grep -q 'Последние проводки' <<<"$dashboard"
if grep -q 'Пользователи и роли' <<<"$dashboard"; then
  echo "Participant unexpectedly sees admin controls" >&2
  exit 1
fi
if grep -q 'Связанные аккаунты' <<<"$dashboard"; then
  echo "Participant unexpectedly sees account-risk signals" >&2
  exit 1
fi

chain="$(curl -fsS -b "$COOKIE_JAR" "$BASE_URL/chains/1")"
grep -q 'Участники версии' <<<"$chain"
grep -q 'Звенья передачи' <<<"$chain"
csrf="$(sed -n 's/.*<meta name="csrf-token" content="\([^"]*\)".*/\1/p' <<<"$chain")"
test -n "$csrf"

forbidden_status="$(curl -sS -b "$COOKIE_JAR" -o /dev/null -w '%{http_code}' -X POST \
  -d "_csrf=$csrf" "$BASE_URL/chains/build")"
test "$forbidden_status" = "403"
role_change_status="$(curl -sS -b "$COOKIE_JAR" -o /dev/null -w '%{http_code}' -X POST \
  -d "roleCode=ADMINISTRATOR&_csrf=$csrf" "$BASE_URL/admin/participants/2/roles")"
test "$role_change_status" = "403"
appeal_vote_forbidden="$(curl -sS -b "$COOKIE_JAR" -o /dev/null -w '%{http_code}' -X POST \
  -d "decision=UPHOLD&_csrf=$csrf" "$BASE_URL/disputes/999999/vote")"
test "$appeal_vote_forbidden" = "403"

login_role() {
  local email="$1" jar="$2" page token status
  page="$(curl -fsS -c "$jar" "$BASE_URL/login")"
  token="$(sed -n 's/.*name="_csrf" value="\([^"]*\)".*/\1/p' <<<"$page")"
  test -n "$token"
  status="$(curl -sS -b "$jar" -c "$jar" -o /dev/null -w '%{http_code}' \
    -d "username=$email&password=krug-demo-password&_csrf=$token" "$BASE_URL/login")"
  test "$status" = "302"
  page="$(curl -fsS -b "$jar" "$BASE_URL/")"
  token="$(sed -n 's/.*<meta name="csrf-token" content="\([^"]*\)".*/\1/p' <<<"$page")"
  test -n "$token"
  printf '%s' "$token"
}

MOD_COOKIE="$(mktemp)"
ADMIN_COOKIE="$(mktemp)"
trap 'rm -f "$COOKIE_JAR" "$MOD_COOKIE" "$ADMIN_COOKIE"' EXIT
mod_csrf="$(login_role moderator@example.test "$MOD_COOKIE")"
operator_status="$(curl -sS -b "$MOD_COOKIE" -o /dev/null -w '%{http_code}' -X POST \
  -d "versionId=1&status=IN_TRANSIT&_csrf=$mod_csrf" "$BASE_URL/shipments/999999/status")"
test "$operator_status" = "302"
admin_csrf="$(login_role admin@example.test "$ADMIN_COOKIE")"
admin_dashboard="$(curl -fsS -b "$ADMIN_COOKIE" "$BASE_URL/")"
grep -q 'Пользователи и роли' <<<"$admin_dashboard"
grep -q 'Журнал действий' <<<"$admin_dashboard"
arbiter_status="$(curl -sS -b "$ADMIN_COOKIE" -o /dev/null -w '%{http_code}' -X POST \
  -d "decision=Тест&outcome=Тест&compensation=0&_csrf=$admin_csrf" \
  "$BASE_URL/disputes/999999/resolve")"
test "$arbiter_status" = "302"

LOCK_TEST_COOKIE="$(mktemp)"
trap 'rm -f "$COOKIE_JAR" "$MOD_COOKIE" "$ADMIN_COOKIE" "$LOCK_TEST_COOKIE"' EXIT
LOCK_TEST_EMAIL="smoke-lockout-$(date +%s)-$RANDOM@example.invalid"
lock_redirect=""
for attempt in 1 2 3 4 5; do
  lock_page="$(curl -fsS -c "$LOCK_TEST_COOKIE" "$BASE_URL/login")"
  lock_csrf="$(sed -n 's/.*name="_csrf" value="\([^"]*\)".*/\1/p' <<<"$lock_page")"
  test -n "$lock_csrf"
  lock_redirect="$(curl -sS -b "$LOCK_TEST_COOKIE" -c "$LOCK_TEST_COOKIE" -o /dev/null -w '%{redirect_url}' \
    -d "username=$LOCK_TEST_EMAIL&password=invalid&_csrf=$lock_csrf" "$BASE_URL/login")"
done
case "$lock_redirect" in
  *"/login?locked") ;;
  *) echo "Five failed login attempts did not activate the temporary lock" >&2; exit 1 ;;
esac
locked_page="$(curl -fsS -b "$LOCK_TEST_COOKIE" "$lock_redirect")"
grep -q 'Слишком много неудачных попыток' <<<"$locked_page"

echo "Smoke test passed: health, authenticated pages, profile/balance, chain detail, logistics, disputes/appeal UI, arbitration, role-based access control, and five-attempt login lockout."
