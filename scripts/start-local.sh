#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
npm --prefix frontend ci --no-audit --no-fund
npm --prefix frontend run build
mvn -f app/pom.xml clean package
docker compose -p "${KRUG_PROJECT:-krug-current}" up -d --build --wait
printf 'КРУГ: http://localhost:%s/\nSwagger: http://localhost:%s/swagger-ui/index.html\n' "${KRUG_APP_PORT:-8080}" "${KRUG_APP_PORT:-8080}"
