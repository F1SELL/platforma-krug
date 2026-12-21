#!/bin/sh
set -eu

seed_dir=/opt/krug-stage2
case "${KRUG_SEED_PROFILE:-application}" in
    application) set -- -v members=3000 -v catalog_items=12000 -v chains=2000 -v audit_events=100000 -v operations=12000 ;;
    quick) set -- -v members=300 -v catalog_items=900 -v chains=90 -v audit_events=3000 -v operations=450 ;;
    *) echo 'Допустимые профили данных: application и quick' >&2; exit 1 ;;
esac
psql -X -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" "$@"     -f "$seed_dir/01_schema.sql"     -f "$seed_dir/03_функции_обмена.sql"     -f "$seed_dir/09_процедуры_обмена.sql"     -f "$seed_dir/07_генерация_данных.sql"     -f "$seed_dir/08_проверка_данных.sql"
