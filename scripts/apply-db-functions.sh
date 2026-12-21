#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
cat 'step 2/sql/08_route_as_graph.sql' 'step 2/sql/09_link_intake.sql' \
    'step 2/sql/10_intake_records.sql' 'step 2/sql/04_functions_and_procedures.sql' |
  docker compose -p "${KRUG_COMPOSE_PROJECT:-krug-final}" exec -T db \
    psql -U krug -d krug -v ON_ERROR_STOP=1 --single-transaction -f -
echo 'Схема маршрутов, приёмка и функции PostgreSQL обновлены в существующей базе данных.'
