"""Populate the current «КРУГ» schema using psql and optional database checks."""

import argparse
import csv
import shutil
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory


DIRECTORY = Path(__file__).resolve().parent
PROFILES = {
    'quick': dict(members=300, catalog_items=900, chains=90, audit_events=3_000, operations=450),
    'application': dict(members=3_000, catalog_items=12_000, chains=2_000,
                        audit_events=100_000, operations=12_000),
}

COUNTS = """
SELECT 'Участники' AS "Набор", count(*) AS "Записей" FROM participants
UNION ALL SELECT 'Вещи', count(*) FROM items
UNION ALL SELECT 'Желания', count(*) FROM wishes
UNION ALL SELECT 'Активные желания на вещь', count(*) FROM wishes WHERE status='ACTIVE' AND target_item_id IS NOT NULL
UNION ALL SELECT 'Активные желания по категории', count(*) FROM wishes WHERE status='ACTIVE' AND target_item_id IS NULL AND category_id IS NOT NULL
UNION ALL SELECT 'Открыты к предложениям', count(*) FROM wishes w WHERE status='ACTIVE' AND category_id IS NULL
  AND NOT EXISTS (SELECT 1 FROM wishes e WHERE e.item_id=w.item_id AND e.category_id IS NOT NULL AND e.status='ACTIVE')
UNION ALL SELECT 'Возможные звенья', count(*) FROM possible_links
UNION ALL SELECT 'Цепочки', count(*) FROM exchange_chains
UNION ALL SELECT 'Действующие резервы', count(*) FROM item_reservations
UNION ALL SELECT 'Передачи', count(*) FROM transfers
UNION ALL SELECT 'Акты приёмки', count(*) FROM link_intake_records
UNION ALL SELECT 'Споры и апелляции', count(*) FROM disputes
UNION ALL SELECT 'Проводки', count(*) FROM ledger_entries
UNION ALL SELECT 'Фотографии', count(*) FROM photos
UNION ALL SELECT 'Аудит', count(*) FROM audit_log;
SELECT status AS "Состояние цепочки", count(*) AS "Записей"
FROM exchange_chains GROUP BY status ORDER BY status;
"""

QUERIES = {
    'UC-01 · Подбор по категории и оценке': """
        SELECT id, exchange_value FROM items
        WHERE category_id=108 AND exchange_value BETWEEN 900 AND 1200
          AND moderation_status='APPROVED' AND availability_status='AVAILABLE'
        ORDER BY exchange_value,id LIMIT 25
    """,
    'UC-01 · Очередь желаний на контрольную вещь 102': """
        SELECT id,item_id,created_at FROM wishes
        WHERE status='ACTIVE' AND target_item_id=102
        ORDER BY created_at,id LIMIT 20
    """,
    'UC-02 · Очередь выдачи пункта': """
        SELECT id,item_id,recipient_id FROM transfers
        WHERE destination_pickup_point_id=4 AND delivery_status='READY_FOR_PICKUP'
        ORDER BY id LIMIT 25
    """,
    'UC-03 · Пакет предложений к контрольному сроку': """
        SELECT id FROM exchange_chains
        WHERE status='AWAITING_CONFIRMATION' AND confirmation_deadline<=now()+interval '3 hours'
        ORDER BY confirmation_deadline,id LIMIT 20 FOR UPDATE SKIP LOCKED
    """,
    'UC-03 · Очередь арбитра': """
        SELECT id,chain_id FROM disputes
        WHERE responsible_arbiter_id=9 AND status='IN_REVIEW'
        ORDER BY opened_at LIMIT 20
    """,
    'UC-04 · История счёта фонда': """
        SELECT id,amount FROM ledger_entries
        WHERE account_id=(SELECT id FROM accounts WHERE account_type='FUND')
        ORDER BY created_at DESC,id DESC LIMIT 20
    """,
    'UC-04 · История по карточке': """
        SELECT id, action_code FROM audit_log
        WHERE entity_type='items' AND entity_id=1009
        ORDER BY created_at DESC LIMIT 20
    """,
}


def print_plans(psql):
    for title, query in QUERIES.items():
        print(f'\n{title}', flush=True)
        subprocess.run(
            [*psql, '-c', f'EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) {query.strip()}'],
            check=True,
        )


def load_data(psql, profile, fake, avito=None, seed=42):
    command = [*psql]
    for key, value in profile.items():
        command.extend(('-v', f'{key}={value}'))
    load_file = DIRECTORY / '07_генерация_данных.sql'
    with TemporaryDirectory(prefix='krug-seed-') as temporary:
        directory = Path(temporary)
        if fake is not None:
            details_file = directory / 'details.sql'
            with details_file.open('w', encoding='utf-8', newline='') as stream:
                writer = csv.writer(stream, lineterminator='\n')
                stream.write('COPY seed_faker_participants (id, full_name, phone) FROM STDIN (FORMAT csv);\n')
                for participant_id in range(12, profile['members'] + 1):
                    writer.writerow((participant_id, fake.name(), fake.phone_number()))
                stream.write('\\.\n')
                stream.write('COPY seed_faker_pickup_points (id, address) FROM STDIN (FORMAT csv);\n')
                for point_id in range(1, 17):
                    writer.writerow((point_id, fake.street_address()))
                stream.write('\\.\n')
            command.extend(('-v', f'faker_details_file={details_file}'))
        if avito:
            from avito_seed import write_avito_seed
            avito_file = directory / 'avito.sql'
            write_avito_seed(avito_file, *avito, profile, seed)
            command.extend(('-v', f'avito_details_file={avito_file}'))
        subprocess.run([*command, '-f', load_file], check=True)


def main():
    parser = argparse.ArgumentParser(description='Заполнение учебной PostgreSQL для «КРУГ».')
    parser.add_argument('database', help='База PostgreSQL. Подключение использует параметры PGHOST, PGPORT и PGUSER.')
    parser.add_argument('--schema', default='public', help='Существующая схема для объектов КРУГ, по умолчанию public.')
    parser.add_argument('--profile', choices=PROFILES, default='application', help='Размер набора, по умолчанию application.')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--init', action='store_true', help='Создать таблицы КРУГ и установить функции и процедуры в выбранной схеме.')
    mode.add_argument('--verify-only', action='store_true', help='Проверить уже загруженный профиль без повторного заполнения.')
    parser.add_argument('--plans', action='store_true', help='Показать реальные планы запросов для четырёх прецедентов.')
    parser.add_argument('--faker', action='store_true', help='Сгенерировать имена, телефоны и адреса через Faker.')
    parser.add_argument('--seed', type=int, help='Начальное значение для Faker и отбора Avito, по умолчанию 42.')
    parser.add_argument('--avito-csv', type=Path, help='Путь к train.csv или train.csv.zip.')
    parser.add_argument('--avito-images', type=Path, help='Путь к ZIP с фотографиями объявлений.')
    parser.add_argument('--catalog-count', type=int, help='Переопределить число карточек каталога в профиле (от 20).')
    args = parser.parse_args()

    if bool(args.avito_csv) != bool(args.avito_images):
        parser.error('Укажите оба файла: --avito-csv и --avito-images.')
    avito = (args.avito_csv, args.avito_images) if args.avito_csv else None
    if avito and not all(path.is_file() for path in avito):
        parser.error('Не удалось найти CSV или архив фотографий.')
    if args.verify_only and (avito or args.catalog_count is not None):
        parser.error('Параметры импорта и размера используются при загрузке.')
    if args.seed is not None and not (args.faker or avito):
        parser.error('--seed используется вместе с --faker или --avito-csv.')
    profile = PROFILES[args.profile].copy()
    if args.catalog_count is not None:
        if args.catalog_count < 20:
            parser.error('--catalog-count должен быть не меньше 20.')
        profile['catalog_items'] = args.catalog_count
    if args.verify_only and args.faker:
        parser.error('--faker используется при загрузке данных, без --verify-only.')
    fake = None
    if args.faker:
        try:
            from faker import Faker
        except ModuleNotFoundError as error:
            if error.name != 'faker':
                raise
            parser.exit(1, "Установите Faker: python3 -m pip install -r requirements-faker.txt\n")
        fake = Faker('ru_RU')
        fake.seed_instance(42 if args.seed is None else args.seed)

    executable = shutil.which('psql')
    if executable is None:
        parser.exit(1, 'Команда psql не найдена в PATH.\n')
    psql = [executable, '-X', '-v', 'ON_ERROR_STOP=1', '-P', 'pager=off', '-d', args.database]
    # Одно и то же значение search_path в каждой сессии psql.
    if not args.schema or args.schema.startswith('pg_') or args.schema == 'information_schema':
        parser.error('Укажите обычную схему PostgreSQL для таблиц КРУГ.')
    quoted_schema = '"' + args.schema.replace('"', '""') + '"'
    psql.extend(('-c', f'SET search_path TO {quoted_schema}'))
    try:
        privileges = subprocess.run(
            [*psql, '-qAt', '-c', "SELECT current_schema(), has_schema_privilege(current_schema(), 'CREATE')"],
            check=True, stdout=subprocess.PIPE, text=True,
        ).stdout.rstrip()
        active_schema, _, can_create = privileges.rpartition('|')
        if active_schema != args.schema:
            parser.error(f'Схема {args.schema} не существует или нет права USAGE.')
        if args.init and can_create != 't':
            parser.error(f'Для --init требуется право CREATE в схеме {args.schema}.')
        if args.init:
            subprocess.run([*psql, '-f', DIRECTORY / '01_schema.sql',
                            '-f', DIRECTORY / '03_функции_обмена.sql',
                            '-f', DIRECTORY / '09_процедуры_обмена.sql'], check=True)
        if not args.verify_only:
            print(f'\nЗагрузка профиля {args.profile}', flush=True)
            if args.faker:
                print('Имена, телефоны и адреса создаёт Faker (ru_RU)', flush=True)
            load_data(psql, profile, fake, avito, 42 if args.seed is None else args.seed)
        print('\nПроверка функций, процедур и целостности с откатом контрольных операций', flush=True)
        subprocess.run([*psql, '-f', DIRECTORY / '08_проверка_данных.sql'], check=True)
        subprocess.run([*psql, '-c', COUNTS], check=True)
        if args.plans:
            print_plans(psql)
    except (OSError, ValueError) as error:
        parser.exit(1, f'Генератор остановился: {error}\n')
    except subprocess.CalledProcessError as error:
        parser.exit(1, f'Генератор остановился. PostgreSQL вернул код {error.returncode}, сообщение приведено выше.\n')


if __name__ == '__main__':
    main()
