# КРУГ

Платформа обмена вещами. Участники создают карточки и желания, система находит замкнутые обмены, а оператор оформляет приёмку и выдачу. Есть личный кабинет, модерация, перевозки, претензии, апелляции и учёт баллов.

## Запуск локально

Нужны Docker с Compose, Java 17, Maven и Node.js 22. Запуск из корня проекта:

```bash
./scripts/start-local.sh
```

| Сервис | Адрес |
| --- | --- |
| Приложение | [localhost:8080](http://localhost:8080/) |
| Swagger | [Swagger UI](http://localhost:8080/swagger-ui/index.html) |
| OpenAPI | [Описание API](http://localhost:8080/v3/api-docs) |
| Проверка доступности | [Health](http://localhost:8080/actuator/health) |
| Письма регистрации | [Mailpit](http://localhost:8025/) |

Compose использует отдельный локальный проект `krug-current`. При первом запуске создаёт данные профиля `application` на основе принятой модели второго этапа. Для пустого нового тома можно выбрать меньший набор через `KRUG_SEED_PROFILE=quick`. Контейнеры доступны только через loopback.

Демонстрационные аккаунты используют пароль `Krug-demo-2026!`. Его можно изменить при первом запуске через `KRUG_DEMO_PASSWORD`.

| Роль | Почта |
| --- | --- |
| Участники кругового обмена | `demo-4@example.test` — `demo-7@example.test` |
| Оператор | `demo-8@example.test` |
| Арбитры | `demo-9@example.test`, `demo-11@example.test` |
| Администратор | `demo-10@example.test` |

## Демонстрационные данные

Полный профиль создаёт 17 999 карточек вещей с 327 типовыми названиями из 32 товарных категорий и семи контрольных примеров. Описания учитывают состояние вещи. Демонстрационные фотографии восьми типовых вещей созданы генеративно, помечаются в интерфейсе как «Демо-фото» и хранятся в PostgreSQL. Связи обменов, резервы, идентификаторы и оценки сохраняют исходную логику генерации.

Для обновления старого локального набора можно выполнить:

```bash
docker compose -p krug-current exec -T db psql -X -U krug -d krug \
  -v ON_ERROR_STOP=1 --single-transaction \
  -f /opt/krug-stage2/12_реалистичные_карточки.sql \
  -f /opt/krug-stage2/13_демо_фотографии.sql
```

Команда изменяет известные шаблонные записи генератора и заменяет технические изображения выбранных демонстрационных карточек. При заполнении пустой базы обе операции выполняются автоматически.

### Каталог из датасета Avito

Генератор второго этапа поддерживает реальный каталог из файлов Avito Demand Prediction
`train.csv.zip` (или распакованного `train.csv`) и `train_jpg_0.zip`.
Архивы читаются напрямую и остаются вне проекта. Из объявлений берутся название,
описание с маскированием типовых контактных данных, категория, положительная исходная
цена и JPEG по идентификатору изображения. Фотографии сохраняются в `photos.content`
(`BYTEA`) с контрольной суммой SHA-256. Условия обмена, участники (Faker), желания,
статусы, даты, логистика и балловые операции моделируются для учебной системы.
Состояние импортированных вещей условное: «новое», если это указано в начале
заголовка, иначе «б/у». Изображение у каждой импортированной карточки одно.
Для исторических цепочек выбираются различные объявления в диапазоне цен
до 20 единиц. Семь фиксированных контрольных карточек сохраняются для SQL-тестов.

Запуск импорта в отдельную локальную базу (из корня проекта, при установленном `psql`):

```bash
export KRUG_DB_PORT=55433 KRUG_APP_PORT=18080 KRUG_MAIL_PORT=18025
docker compose -p krug-check up -d --wait db mailpit
docker compose -p krug-check exec -T db createdb -U krug krug_avito_check

cd 'step 2/Даталогическая модель — цепочки без версий'
python3 -m pip install -r requirements-faker.txt
PGHOST=127.0.0.1 PGPORT=55433 PGUSER=krug PGPASSWORD=krug \
  python3 'Заполнить базу.py' krug_avito_check --init \
  --profile application --catalog-count 3000 --faker --seed 42 \
  --avito-csv "$HOME/Downloads/train.csv.zip" \
  --avito-images "$HOME/Downloads/train_jpg_0.zip"
cd ../..

KRUG_DATABASE=krug_avito_check KRUG_MAINTENANCE_ENABLED=false \
  docker compose -p krug-check up -d --wait app
```

Приложение с импортом открывается по адресу [localhost:18080](http://localhost:18080/).
Для отдельной демонстрационной базы повторите импорт с именем
`krug_avito_demo` вместо `krug_avito_check`. После успешных SQL-проверок
можно убрать семь контрольных вещей из доступного каталога:

```bash
docker compose -p krug-check exec -T db psql -X -U krug -d krug_avito_demo -v ON_ERROR_STOP=1 \
  -c "BEGIN; UPDATE wishes SET status='CANCELLED' WHERE item_id BETWEEN 101 AND 107; UPDATE items SET availability_status='ARCHIVED' WHERE id BETWEEN 101 AND 107; COMMIT;"
KRUG_DATABASE=krug_avito_demo KRUG_MAINTENANCE_ENABLED=false \
  docker compose -p krug-check up -d --wait app
```

Сквозные API-тесты следует запускать на `krug_avito_check` — они создают собственные
карточки и выполняют операции обмена.
Для варианта выше создаются 3 000 карточек каталога, 5 992 карточки исторических
цепочек и семь контрольных вещей. Без `--catalog-count` профиль application создаёт
12 000 карточек каталога. Генератор требует пустой набор таблиц КРУГ и отказывается
заполнять уже существующие записи. Для повторного импорта можно создать новую
базу с другим именем. Профиль без Avito остаётся доступен для воспроизводимых
синтетических проверок. Использовать импортированные объявления следует в рамках
условий исходного датасета.

## Демонстрация круговых обменов с Avito

[Руководство по двум подготовленным независимым сценариям](reports/Демонстрация%20обмена%20Avito.md) — обмен четырёх вещей при выборе конкретного экземпляра и пяти вещей при выборе категории. Доступны реальные аккаунты владельцев. Пароль локального демо `Krug-demo-2026!`.

[Протокол сквозной проверки](reports/Проверка%20бизнес-процессов%20Avito.md) включает 60 операций REST, три полных браузерных сценария и проверку планировщика. Демонстрационная база `krug_avito_demo` работает по адресу [localhost:18080](http://localhost:18080/), подробные результаты API и браузерных действий хранятся в отдельной базе `krug_avito_fullcheck_verified` с приложением [localhost:18081](http://localhost:18081/).

Сценарии `scripts/test-avito-exchanges.py` и `scripts/test-avito-browser.mjs` запускаются только на выделенной тестовой копии. Для нового прогона создайте пустую базу с именем, начинающимся на `krug_avito_fullcheck`, перенесите в неё данные через `pg_dump -Fc` и `pg_restore`, выполните `VACUUM (ANALYZE)` и подключите тестовый контейнер к ней. Укажите `PGHOST=127.0.0.1`, `PGPORT=55433`, `PGUSER=krug`, `PGPASSWORD=krug`, `KRUG_TEST_DATABASE` и `KRUG_TEST_URL=http://127.0.0.1:18081`; отключите автообработку на время ручных тестов.

```bash
python3 scripts/test-avito-exchanges.py --case all --coverage-file /tmp/krug-coverage.json
python3 scripts/test-avito-exchanges.py --ui-fixture /tmp/krug-ui.json --ui-size 6 --ui-mode exact
KRUG_UI_MODE=exact node scripts/test-avito-browser.mjs /tmp/krug-ui.json
```

Браузерный сценарий требует Playwright. При необходимости укажите путь к установленному модулю через `PLAYWRIGHT_MODULE` и к Chrome через `CHROME_EXECUTABLE`. Поддерживаются режимы `exact`, `category` и `mixed`. Фоновый сценарий `scripts/test-avito-maintenance.py` использует независимую базу `krug_avito_maintenance` и порт 18082.

## Проверки

Для автоматического прогона используйте отдельный проект, чтобы демонстрационные данные не смешивались с тестовыми действиями. Отключение планировщика позволяет воспроизвести ручное согласование.

```bash
KRUG_PROJECT=krug-check KRUG_APP_PORT=18080 KRUG_DB_PORT=55433 \
  KRUG_MAIL_PORT=18025 KRUG_MAINTENANCE_ENABLED=false ./scripts/start-local.sh
python3 scripts/test-accepted-api.py
```

Проверки SQL и индексов на этой базе:

```bash
docker compose -p krug-check exec -T db psql -X -U krug -d krug \
  -v ON_ERROR_STOP=1 -f /opt/krug-stage2/08_проверка_данных.sql
docker compose -p krug-check exec -T db psql -X -U krug -d krug \
  -v ON_ERROR_STOP=1 -f /opt/krug-stage2/10_проверка_всех_индексов.sql
```

## Отчёты

- [Этап 3. Архитектура, хранение и API](step%203/)
- [Этап 4. Итоговый отчёт и демонстрация](step%204/)

## Материалы для защиты

**Этап 2**

- [Концептуальная ER-модель Crow’s Foot](step%202/ER%20Crow’s%20Foot%20—%20цепочки%20без%20версий/00_общая_модель.dot)
- [Даталогическая схема](step%202/Даталогическая%20модель%20—%20цепочки%20без%20версий/Даталогическая%20схема.drawio)
- [Функции и процедуры с кодом и сценариями](step%202/Даталогическая%20модель%20—%20цепочки%20без%20версий/Функции%20обмена.md)
- [Триггеры и их назначение](step%202/Даталогическая%20модель%20—%20цепочки%20без%20версий/Триггеры%20обмена.md)
- [Индексы и сравнение планов запросов](step%202/Даталогическая%20модель%20—%20цепочки%20без%20версий/Индексы%20обмена.md)
- [Пример заполненных таблиц и поиска циклов](step%202/Пример%20обмена%20без%20таблицы%20пар/Заполненные%20таблицы.html)

**Этап 3**

- [Диаграмма классов](step%203/class_diagram.dot)
- [Разбор Java-кода, API, сервисов, SQL и отладка с breakpoint](step%203/Разбор%20бэкенда%20и%20отладка.md)
- [SQL-запросы для показа изменений в базе](step%203/Демонстрация%20изменений%20БД.md)
- [Сценарии обмена на данных Avito](reports/Демонстрация%20обмена%20Avito.md)
- [Результаты сквозных проверок](reports/Проверка%20бизнес-процессов%20Avito.md)

DOCX-отчёты хранятся локально. Отчёт этапа 2 предшествует обновлению поиска циклов 21 декабря. Актуальный SQL
и его описание находятся в папке даталогической модели. Развёртывание на Helios
выполнено позднее отчёта этапа 3, его результаты приведены ниже.

## Развёртывание на Helios

21.12.2026 выполнено развёртывание на существующем WildFly 41.0.1.Final (Java 21).
Оба приложения работают в одном процессе WildFly:

| Приложение | Deployment | Адрес через SSH-туннель |
|---|---|---|
| ЛР3 | `ROOT.war` | [localhost:9080](http://localhost:9080/) |
| КРУГ | `krug.war` | [localhost:9080/krug/login](http://localhost:9080/krug/login) |
| Swagger КРУГ | `krug.war` | [Swagger UI](http://localhost:9080/krug/swagger-ui/index.html) |
| Проверка состояния КРУГ | `krug.war` | [Actuator health](http://localhost:9080/krug/actuator/health) |

Курсовая использует JNDI `java:jboss/datasources/StudsDS` (ресурс WildFly `lab1PU`, JTA),
JDBC URL `jdbc:postgresql://pg:5432/studs` и существующую схему `s467830`.
С согласия владельца изменён URL и выполнена одна перезагрузка WildFly.
ЛР3 сохранила HikariCP и удалённый порт 43052. Все запросы КРУГ квалифицируют схему,
а 19 SQL-функций и процедур КРУГ имеют собственный `search_path`.

Сверены 179 столбцов в 22 таблицах и 142 имени ограничений; различия вывода PostgreSQL
17 и 18 включают отдельные записи NOT NULL в каталоге версии 18. Создана актуальная
`krug_search_cycles`, обновлены `find_exchange_cycles` и `propose_exchange`.
Прежние определения сохранены на Helios в `~/krug-deploy/routines-before.sql`.
Данные существующих таблиц сохранены. Активированы 11 предусмотренных генератором
демонстрационных учётных записей, у которых ранее стояла заглушка `seed-no-login`.
Пароль хранится в локальном защищённом файле `/tmp/krug-helios-demo-roles.json`.
Для проверки регистрации созданы две выделенные тестовые учётные записи.

### Подключение с Mac

Если туннель уже работает, открывайте адреса из таблицы напрямую. Иначе в отдельном
терминале запустите следующую команду и оставьте терминал открытым:

```bash
ssh -NT -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \
  -L 127.0.0.1:45433:pg:5432 \
  -R 127.0.0.1:43052:127.0.0.1:45433 \
  -L 127.0.0.1:9080:127.0.0.1:28081 \
  -L 127.0.0.1:9990:127.0.0.1:29991 \
  helios.cs.ifmo.ru
```

Этот проброс 43052 нужен ЛР3; StudsDS подключается непосредственно к кафедральной БД.
Для проверки регистрации настроен отдельный локальный контейнер `krug-helios-mailpit`,
веб-интерфейс [localhost:41085](http://localhost:41085/), SMTP на локальном порту 41025.
Доступ с Helios к нему организован через отдельный SSH-туннель на порт 14820
и свойство WildFly `KRUG_SMTP_PORT=14820`. Если туннель прекратит работу, восстановите его:

```bash
ssh -NT -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \
  -R 127.0.0.1:14820:127.0.0.1:41025 helios.cs.ifmo.ru
```

Если 14820 занят, можно выделить свободный порт через `-R 127.0.0.1:0:127.0.0.1:41025`,
изменить только свойство `KRUG_SMTP_PORT` и повторно развернуть `krug.war`.
Это учебная тестовая почта; отправка на реальные внешние адреса не настроена.

### Повторная сборка и обновление

```bash
(cd frontend && npm ci && npm run build)
(cd app && mvn -Phelios clean package)
scp app/target/krug.war helios.cs.ifmo.ru:krug-deploy/krug.war
ssh helios.cs.ifmo.ru
```

На Helios:

```bash
export JAVA_HOME=/usr/local/openjdk21
export JAVA_OPTS="-Xms32m -Xmx128m -XX:ActiveProcessorCount=2 -XX:+UseSerialGC"
~/wildfly/bin/jboss-cli.sh --connect --controller=127.0.0.1:29991 \
  --command="deploy ~/krug-deploy/krug.war --name=krug.war --runtime-name=krug.war --force"
```

### Результаты проверок на Helios

- `ROOT.war`, `krug.war`, `postgresql.jar`: статус OK.
- ЛР3: HTTP 200 в корне, HTTP 401 при запросе защищённого `/api/flats`;
  подключение к `studs` через порт 43052 подтверждено.
- StudsDS: `test-connection-in-pool` вернул true. КРУГ: health UP.
- Регистрация, доставка письма в Mailpit, активация, вход, создание счёта
  и сохранение участника в PostgreSQL подтверждены.
- Вход в роли участника, оператора, арбитра и администратора подтверждён.
  Запросы списка передач, рейсов, споров, пользователей, справочников и аудита вернули HTTP 200.
  Участнику административный API возвращает HTTP 403.
- Загружены JavaScript и CSS приложения; каталог вернул HTTP 200, OpenAPI содержит 56 путей.
- `GET /api/exchanges/cycles/104?tolerance=20&maxItems=5` от demo-4 вернул
  цикл из четырёх вещей 104, 105, 106, 107 (рюкзак, игра, атлас, лампа).
- Полные сквозные обмены и тесты Garage на учебной БД заново не прогонялись.
  Учебная БД содержит прежние синтетические данные этапа 2; Avito-набор и его
  сквозные тесты остаются в локальной Docker-среде.
