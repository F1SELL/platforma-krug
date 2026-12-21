-- Запускается через генератор Python. Параметры подставляются как числа.
\set ON_ERROR_STOP on
BEGIN;
SELECT set_config('search_path', quote_ident(current_schema()), true) AS krug_search_path \gset

-- Проверяем и заполняем модель в одной транзакции. Не трогаем посторонние таблицы.
SELECT format('LOCK TABLE %s IN SHARE ROW EXCLUSIVE MODE',
              string_agg(format('%I.%I', current_schema(), tablename), ', ' ORDER BY tablename))
FROM (VALUES
    ('pickup_points'), ('participants'), ('participant_email_verifications'), ('roles'),
    ('participant_roles'), ('categories'), ('items'), ('wishes'), ('possible_links'), ('exchange_chains'),
    ('chain_links'), ('chain_participants'), ('item_reservations'), ('shipments'), ('transfers'),
    ('link_intake_records'), ('accounts'), ('ledger_entries'), ('disputes'), ('appeal_votes'), ('photos'), ('audit_log')
) model(tablename)
\gexec
DO $$
DECLARE
    target_table text;
    has_rows boolean;
BEGIN
    IF to_regclass(format('%I.v_chain_links', current_schema())) IS NULL
       OR to_regprocedure(format('%I.propose_exchange(bigint,numeric,integer,interval)', current_schema())) IS NULL THEN
        RAISE EXCEPTION 'Нужны файлы 01_schema.sql и 03_функции_обмена.sql';
    END IF;
    FOR target_table IN
        SELECT c.relname FROM pg_locks l
        JOIN pg_class c ON c.oid = l.relation
        WHERE l.pid = pg_backend_pid() AND l.mode = 'ShareRowExclusiveLock' AND l.granted
          AND c.relnamespace = to_regnamespace(current_schema())
    LOOP
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.%I)', current_schema(), target_table) INTO has_rows;
        IF has_rows THEN
            RAISE EXCEPTION 'В таблице %.% уже есть строки. Для загрузки таблицы КРУГ должны быть пустыми',
                current_schema(), target_table;
        END IF;
    END LOOP;
END;
$$;

-- Faker передаёт только отображаемые данные. Связи и контрольные сценарии строятся ниже.
CREATE TEMP TABLE seed_faker_participants (
    id integer PRIMARY KEY,
    full_name varchar(200) NOT NULL,
    phone varchar(30) NOT NULL
) ON COMMIT DROP;
CREATE TEMP TABLE seed_faker_pickup_points (
    id integer PRIMARY KEY,
    address text NOT NULL
) ON COMMIT DROP;
\if :{?faker_details_file}
\i :faker_details_file
\endif

CREATE TEMP TABLE seed_avito_categories (
    id integer PRIMARY KEY,
    name varchar(120) NOT NULL UNIQUE
) ON COMMIT DROP;
CREATE TEMP TABLE seed_avito_items (
    item_id bigint PRIMARY KEY,
    category_id integer NOT NULL REFERENCES seed_avito_categories(id),
    title varchar(200) NOT NULL,
    description text,
    condition varchar(30) NOT NULL,
    price numeric(12,2) NOT NULL CHECK (price > 0),
    file_name varchar(255) NOT NULL UNIQUE,
    content text NOT NULL
) ON COMMIT DROP;
\if :{?avito_details_file}
\i :avito_details_file
-- Each generated ID must have a source listing, including historical items.
WITH expected AS (
    SELECT 1000 + g AS item_id FROM generate_series(1,:catalog_items) g
    UNION ALL
    SELECT 1000 + 2*:catalog_items + 4::bigint*g + side
    FROM generate_series(1,:chains) g
    CROSS JOIN LATERAL generate_series(0,1+(g/10)%3) side
)
SELECT NOT EXISTS (
    SELECT item_id FROM expected EXCEPT SELECT item_id FROM seed_avito_items
) AND (SELECT count(*) FROM expected) = (SELECT count(*) FROM seed_avito_items) AS avito_complete
\gset
\if :avito_complete
\else
DO $$ BEGIN RAISE EXCEPTION 'Неполный импорт Avito'; END $$;
\endif
\endif

\echo Справочники, пользователи и каталог
INSERT INTO roles (id, code, name)
VALUES (1,'PARTICIPANT','Участник'), (2,'OPERATOR','Оператор логистики'),
       (3,'ARBITER','Арбитр'), (4,'ADMIN','Администратор');

INSERT INTO pickup_points (id, name, address, city, storage_fee_per_day, status)
SELECT g, 'Пункт ' || g, coalesce(details.address, 'ул. Учебная, ' || g),
       'Санкт-Петербург', 5 + g % 5, 'ACTIVE'
FROM generate_series(1, 16) g
LEFT JOIN seed_faker_pickup_points details ON details.id = g;

INSERT INTO categories (id, name) VALUES
(11,'Куртки · контроль'), (12,'Наушники · контроль'), (13,'Кольцо из четырёх · контроль');

INSERT INTO categories (id, name, parent_category_id)
SELECT 99 + ordinality, name,
       CASE WHEN ordinality BETWEEN 9 AND 16 THEN 100 + (ordinality-9)%4 END
FROM unnest(ARRAY[
    'Одежда','Электроника','Дом и быт','Спорт','Книги','Игры','Музыка','Хобби',
    'Верхняя одежда','Аудиотехника','Освещение','Туризм','Обувь','Компьютеры','Посуда','Велосипеды',
    'Рюкзаки','Пазлы','Спортивный инвентарь','Декор','Инструменты','Аксессуары','Путеводители','Фото',
    'Пластинки','Фитнес','Канцелярия','Коллекции','Комиксы','Уход за домом','Сад','Настольные игры'
]) WITH ORDINALITY c(name, ordinality);

INSERT INTO categories (id, name)
SELECT id, name FROM seed_avito_categories
ON CONFLICT (name) DO NOTHING;
-- Reuse a category already present under the same name.
ALTER TABLE seed_avito_categories ADD COLUMN resolved_id integer;
UPDATE seed_avito_categories a SET resolved_id=c.id
FROM categories c WHERE c.name=a.name;

INSERT INTO participants (id, email, password_hash, full_name, phone, email_verified, status,
                          default_pickup_point_id, created_at)
SELECT g, 'demo-' || g || '@example.test', 'seed-no-login',
       coalesce(details.full_name,
                (ARRAY['Аня','Борис','Вера','Глеб','Даша','Егор','Женя','Лена'])[1 + (g-1)%8] || ' · ' || g),
       details.phone, g <= 8 OR g % 37 <> 0,
       CASE WHEN g > 8 AND g % 79 = 0 THEN 'BLOCKED' ELSE 'ACTIVE' END,
       1 + g % 16, CURRENT_TIMESTAMP - interval '180 days' + g % 120 * interval '1 day'
FROM generate_series(1, :members) g
LEFT JOIN seed_faker_participants details ON details.id = g;

INSERT INTO participant_roles (participant_id, role_id)
SELECT id, 1 FROM participants
UNION ALL VALUES (8,2), (9,3), (10,4), (11,3);

INSERT INTO participant_email_verifications (token_hash, participant_id, expires_at)
SELECT lpad(to_hex(id),64,'0'), id, CURRENT_TIMESTAMP + interval '1 day'
FROM participants WHERE NOT email_verified;

-- Изолированные сценарии для пяти вызываемых функций. У 102 два возможных получателя.
INSERT INTO items (id, owner_id, category_id, title, condition, declared_value, moderation_status, availability_status)
VALUES (101,1,11,'Куртка','GOOD',100,'APPROVED','AVAILABLE'),
       (102,2,12,'Наушники','GOOD',110,'APPROVED','AVAILABLE'),
       (103,3,11,'Парка','GOOD',115,'APPROVED','AVAILABLE'),
       (104,4,13,'Рюкзак','GOOD',121,'APPROVED','AVAILABLE'),
       (105,5,13,'Игра','GOOD',124,'APPROVED','AVAILABLE'),
       (106,6,13,'Атлас','GOOD',129,'APPROVED','AVAILABLE'),
       (107,7,13,'Лампа','GOOD',131,'APPROVED','AVAILABLE');

INSERT INTO wishes (id, item_id, category_id, target_item_id, status, created_at)
VALUES (201,103,12,NULL,'ACTIVE',CURRENT_TIMESTAMP - interval '1 day'),
       (202,101,12,102,'ACTIVE',CURRENT_TIMESTAMP - interval '2 days'),
       (203,102,11,NULL,'ACTIVE',CURRENT_TIMESTAMP),
       (204,104,13,105,'ACTIVE',CURRENT_TIMESTAMP),
       (205,105,13,106,'ACTIVE',CURRENT_TIMESTAMP),
       (206,106,13,107,'ACTIVE',CURRENT_TIMESTAMP),
       (207,107,13,104,'ACTIVE',CURRENT_TIMESTAMP);

-- Небольшие кольца входят в заданный размер синтетического каталога.
-- Для импорта мы не подменяем ни объявления, ни их исходную стоимость.
CREATE TEMP TABLE seed_rings (
    item_id bigint PRIMARY KEY, receives bigint, owner_id int, category_id int,
    title text, price numeric, preference text
) ON COMMIT DROP;
\if :{?avito_details_file}
\else
INSERT INTO seed_rings
SELECT * FROM (VALUES
    (1010,1011,12,116,'Городской рюкзак 18 л',1490,'exact'),
    (1011,1012,13,115,'Велокомпьютер',1500,'exact'),
    (1012,1013,14,110,'Кемпинговый фонарь',1505,'exact'),
    (1013,1010,15,113,'Планшет для рисования',1495,'exact'),
    (1014,1015,16,125,'Коврик для йоги',805,'category'),
    (1015,1016,17,122,'Карта троп Алтая',790,'category'),
    (1016,1017,18,119,'Керамическая статуэтка',795,'category'),
    (1017,1018,19,116,'Тканевая сумка-шопер',800,'category'),
    (1018,1014,20,110,'Кемпинговый фонарь',810,'category'),
    (1019,1029,21,115,'Велокомпьютер',1190,'exact'),
    (1029,1030,22,125,'Коврик для йоги',1200,'exact'),
    (1030,1031,23,113,'Планшет для рисования',1205,'exact'),
    (1031,1032,24,110,'Кемпинговый фонарь',1195,'exact'),
    (1032,1033,25,116,'Городской рюкзак 18 л',1200,'exact'),
    (1033,1019,26,119,'Керамическая статуэтка',1190,'open')
) fixture WHERE :catalog_items >= 33;
\endif
INSERT INTO items (id,owner_id,category_id,title,description,condition,declared_value,
                   moderation_status,availability_status,created_at)
SELECT item_id,owner_id,category_id,title,
       CASE WHEN owner_id%2=0 THEN 'В оригинальной упаковке, не использовали.' ELSE 'Бережное использование, без повреждений.' END,
       CASE WHEN owner_id%2=0 THEN 'NEW' ELSE 'GOOD' END,
       price,'APPROVED','AVAILABLE',CURRENT_TIMESTAMP-interval '14 days'
FROM seed_rings;
INSERT INTO wishes (id,item_id,category_id,target_item_id,desired_condition,status,created_at)
SELECT s.item_id,s.item_id,CASE WHEN s.preference<>'open' THEN t.category_id END,
       CASE WHEN s.preference='exact' THEN t.item_id END,
       CASE WHEN s.preference<>'open' THEN 'GOOD' END,'ACTIVE',CURRENT_TIMESTAMP-interval '12 days'
FROM seed_rings s JOIN seed_rings t ON t.item_id=s.receives;

INSERT INTO items (id, owner_id, category_id, title, description, condition, declared_value,
                   moderated_value, moderation_status, availability_status, created_at)
SELECT 1000+g, 12+abs(hashint4(g)::bigint)%(:members-11),
       coalesce(ac.resolved_id,100+abs(hashint4(g+87659)::bigint)%32),
       coalesce(a.title,'Карточка вещи ' || g),
       CASE WHEN a.item_id IS NOT NULL THEN a.description
            ELSE 'Учебное описание. Возможна сдача в пункте обмена, детали указаны в карточке.' END,
       coalesce(a.condition,(ARRAY['NEW','GOOD','GOOD','USED','USED','DAMAGED'])[1+g%6]),
       coalesce(a.price,round((10000 + abs(hashint4(g+11707)::bigint)%950000)/100.0,2)),
       CASE WHEN a.item_id IS NULL AND g % 4 = 0 AND g % 20 NOT IN (0,1,2)
            THEN (10000 + abs(hashint4(g+23123)::bigint)%950000)/100.0 END,
       CASE WHEN g%20 IN (0,1) THEN 'PENDING' WHEN g%20=2 THEN 'REJECTED' ELSE 'APPROVED' END,
       CASE WHEN g%20 IN (0,1,2) THEN 'DRAFT' WHEN g%20<9 THEN 'ARCHIVED' ELSE 'AVAILABLE' END,
       CURRENT_TIMESTAMP - (1+g%120) * interval '1 day'
FROM generate_series(1,:catalog_items) g
LEFT JOIN seed_avito_items a ON a.item_id=1000+g
LEFT JOIN seed_avito_categories ac ON ac.id=a.category_id
WHERE NOT EXISTS (SELECT 1 FROM seed_rings r WHERE r.item_id=1000+g);

-- Формируем интересы в ценовых группах шириной 20 баллов. Одно место
-- в каждом круге на владельца. Соседи по кругу всегда разные люди.
CREATE TEMP TABLE seed_targets ON COMMIT DROP AS
WITH eligible AS (
    SELECT i.id, i.owner_id, floor(i.exchange_value/20) AS band,
           row_number() OVER (PARTITION BY floor(i.exchange_value/20), i.owner_id ORDER BY i.id) AS turn
    FROM items i JOIN participants p ON p.id=i.owner_id
    WHERE i.id>1000 AND i.availability_status='AVAILABLE' AND i.moderation_status='APPROVED'
      AND p.status='ACTIVE' AND p.email_verified
      AND NOT EXISTS (SELECT 1 FROM seed_rings r WHERE r.item_id=i.id)
), numbered AS (
    SELECT id,band,turn,(row_number() OVER (PARTITION BY band,turn ORDER BY id)-1)/(4+band::bigint%3) AS batch
    FROM eligible
)
SELECT id, nullif(coalesce(lead(id) OVER circle,first_value(id) OVER circle),id) AS target
FROM numbered
WINDOW circle AS (PARTITION BY band,turn,batch ORDER BY id);
ALTER TABLE seed_targets ADD PRIMARY KEY(id);

-- Для одиночной строки на границе группы ищем ближайшую доступную цель
-- в пределах допуска. Не создаём фиктивных цен и не строим все пары.
UPDATE seed_targets st SET target=(
    SELECT t.id FROM items i JOIN items t ON t.exchange_value BETWEEN i.exchange_value-20 AND i.exchange_value+20
    JOIN participants p ON p.id=t.owner_id
    WHERE i.id=st.id AND t.id>1000 AND t.owner_id<>i.owner_id
      AND t.availability_status='AVAILABLE' AND t.moderation_status='APPROVED'
      AND p.status='ACTIVE' AND p.email_verified
      AND NOT EXISTS (SELECT 1 FROM seed_rings r WHERE r.item_id=t.id)
    ORDER BY abs(i.exchange_value-t.exchange_value),t.id LIMIT 1
) WHERE st.target IS NULL;

INSERT INTO wishes (id,item_id,category_id,target_item_id,desired_condition,status,created_at)
SELECT i.id,i.id,
       CASE WHEN t.id IS NOT NULL THEN t.category_id
            WHEN i.exchange_value<300 THEN i.category_id END,
       CASE WHEN i.id%4<>0 THEN t.id END,
       CASE WHEN i.id%3=0 THEN t.condition WHEN i.id%7=0 AND t.id IS NOT NULL THEN 'GOOD' END,
       'ACTIVE',i.created_at + interval '1 hour'
FROM seed_targets st JOIN items i ON i.id=st.id LEFT JOIN items t ON t.id=st.target;

-- Второй интерес к категории не заменяет точный выбор. Сохраняем
-- исторические статусы и у недоступных карточек, не включая их в подбор.
INSERT INTO wishes (id,item_id,category_id,status,created_at)
SELECT i.id+:catalog_items,i.id,t.category_id,'ACTIVE',i.created_at+interval '2 hours'
FROM seed_targets st JOIN items i ON i.id=st.id JOIN items t ON t.id=st.target
WHERE i.id%5=0 AND i.id%4<>0;

INSERT INTO wishes (id,item_id,category_id,status,created_at)
SELECT i.id,i.id,i.category_id,CASE WHEN i.availability_status='ARCHIVED' THEN 'FULFILLED' ELSE 'CANCELLED' END,
       i.created_at+interval '1 hour'
FROM items i WHERE i.id>1000 AND NOT EXISTS (SELECT 1 FROM seed_targets st WHERE st.id=i.id)
  AND NOT EXISTS (SELECT 1 FROM seed_rings r WHERE r.item_id=i.id);

\echo Состав цепочек, согласования и резервы
CREATE TEMP TABLE seed_history ON COMMIT DROP AS
SELECT g AS chain_id, CASE g%10 WHEN 0 THEN 'WAIT' WHEN 1 THEN 'CONFIRMED'
      WHEN 2 THEN 'IN_PROGRESS' WHEN 3 THEN 'REJECTED' WHEN 4 THEN 'REJECTED'
      ELSE 'COMPLETED' END AS outcome,
      2 + (g / 10)%3 AS member_count,
      CURRENT_TIMESTAMP - (1+g%12) * interval '1 day' - g%120 * interval '1 minute' AS created
FROM generate_series(1,:chains) g;
ALTER TABLE seed_history ADD PRIMARY KEY (chain_id);

CREATE TEMP TABLE seed_members ON COMMIT DROP AS
SELECT h.chain_id, 1000+2*:catalog_items+4::bigint*h.chain_id+side AS item_id,
       1000+2*:catalog_items+4::bigint*h.chain_id+(side+1)%h.member_count AS receives,
       p.id AS owner_id, coalesce(ac.resolved_id,100+(h.chain_id+side*3)%32) AS category_id,
       coalesce(a.price,200+h.chain_id%3000+side*2) AS value, h.created
FROM seed_history h CROSS JOIN LATERAL generate_series(0,h.member_count-1) side
JOIN participants p ON p.id=12+(h.chain_id*4+side)%(:members-11)
LEFT JOIN seed_avito_items a ON a.item_id=1000+2*:catalog_items+4::bigint*h.chain_id+side
LEFT JOIN seed_avito_categories ac ON ac.id=a.category_id;
ALTER TABLE seed_members ADD PRIMARY KEY (item_id);

INSERT INTO items (id,owner_id,category_id,title,description,condition,declared_value,moderation_status,availability_status,created_at)
SELECT m.item_id,m.owner_id,m.category_id,coalesce(a.title,'Вещь из обмена ' || m.chain_id),
       a.description,coalesce(a.condition,'GOOD'),m.value,'APPROVED','AVAILABLE',
       m.created - interval '1 day'
FROM seed_members m LEFT JOIN seed_avito_items a ON a.item_id=m.item_id;

INSERT INTO wishes (id,item_id,category_id,target_item_id,status,created_at)
SELECT src.item_id,src.item_id,dst.category_id,dst.item_id,'ACTIVE',src.created - interval '2 hours'
FROM seed_members src JOIN seed_members dst ON dst.item_id=src.receives;

INSERT INTO possible_links (id,wish_id,desired_item_id)
SELECT item_id,item_id,receives FROM seed_members;

INSERT INTO exchange_chains (id,value_tolerance,created_at,confirmation_deadline)
SELECT chain_id,20,created,CURRENT_TIMESTAMP + interval '1 hour' + (chain_id%24) * interval '1 hour'
FROM seed_history;

INSERT INTO chain_links (chain_id,possible_link_id,offered_value,desired_value)
SELECT src.chain_id,src.item_id,src.value,dst.value
FROM seed_members src JOIN seed_members dst ON dst.item_id=src.receives;

INSERT INTO chain_participants (chain_id,participant_id,hold_status)
SELECT chain_id,owner_id,'NOT_REQUIRED' FROM seed_members;

INSERT INTO item_reservations (item_id,chain_id,possible_link_id,reserved_at)
SELECT receives,chain_id,item_id,created FROM seed_members;

UPDATE exchange_chains SET status='AWAITING_CONFIRMATION';

UPDATE chain_participants cp
SET decision_status='ACCEPTED',decision_at=h.created+interval '15 minutes'
FROM seed_history h WHERE cp.chain_id=h.chain_id AND h.outcome IN ('CONFIRMED','IN_PROGRESS','COMPLETED');

UPDATE chain_participants cp
SET decision_status='REJECTED',decision_at=h.created+interval '15 minutes'
FROM seed_history h
WHERE cp.chain_id=h.chain_id AND h.outcome='REJECTED'
  AND cp.participant_id=(SELECT min(p.participant_id) FROM chain_participants p WHERE p.chain_id=h.chain_id);

UPDATE exchange_chains c SET status='CONFIRMED'
FROM seed_history h WHERE c.id=h.chain_id AND h.outcome IN ('CONFIRMED','IN_PROGRESS','COMPLETED');

\echo Перевозки, приёмка, выдача и споры
INSERT INTO shipments (id,from_pickup_point_id,to_pickup_point_id,status,planned_at,departed_at,arrived_at,created_at)
SELECT 100*a.id+b.id,a.id,b.id,'ARRIVED',CURRENT_TIMESTAMP-interval '10 hours',
       CURRENT_TIMESTAMP-interval '9 hours',CURRENT_TIMESTAMP-interval '5 hours',CURRENT_TIMESTAMP-interval '1 day'
FROM pickup_points a CROSS JOIN pickup_points b WHERE a.id<>b.id;

INSERT INTO transfers (chain_id,possible_link_id,item_id,sender_id,recipient_id,
                       source_pickup_point_id,destination_pickup_point_id,shipment_id)
SELECT e.chain_id,e.possible_link_id,e.desired_item_id,e.desired_owner_id,e.offered_owner_id,
       sender.default_pickup_point_id,receiver.default_pickup_point_id,
       CASE WHEN h.outcome='COMPLETED' AND e.chain_id%4=0
                 AND sender.default_pickup_point_id<>receiver.default_pickup_point_id
            THEN 100*sender.default_pickup_point_id+receiver.default_pickup_point_id END
FROM v_chain_links e JOIN seed_history h ON h.chain_id=e.chain_id
JOIN participants sender ON sender.id=e.desired_owner_id
JOIN participants receiver ON receiver.id=e.offered_owner_id
WHERE h.outcome IN ('CONFIRMED','IN_PROGRESS','COMPLETED')
ORDER BY e.chain_id,e.possible_link_id;

UPDATE exchange_chains c SET status='IN_PROGRESS'
FROM seed_history h WHERE c.id=h.chain_id AND h.outcome IN ('IN_PROGRESS','COMPLETED');

INSERT INTO link_intake_records (transfer_id,operator_id,outcome,inspected_at,observed_condition,note)
SELECT t.id,8,'REJECTED',h.created+interval '45 minutes','USED','Повторная сдача после уточнения карточки'
FROM transfers t JOIN seed_history h ON h.chain_id=t.chain_id
WHERE h.outcome IN ('IN_PROGRESS','COMPLETED') AND t.id%13=0;

INSERT INTO link_intake_records (transfer_id,operator_id,outcome,inspected_at,observed_condition)
SELECT t.id,8,'ACCEPTED',h.created+interval '1 hour','GOOD'
FROM transfers t JOIN seed_history h ON h.chain_id=t.chain_id
WHERE h.outcome IN ('IN_PROGRESS','COMPLETED');

UPDATE transfers t
SET delivery_status='READY_FOR_PICKUP'
FROM seed_history h WHERE t.chain_id=h.chain_id AND h.outcome='IN_PROGRESS';

UPDATE transfers t
SET delivery_status='RECEIVED', handover_result='ACCEPTED', final_outcome='COMPLETED',
    received_at=CASE WHEN t.shipment_id IS NULL THEN h.created+interval '5 hours'
                     ELSE CURRENT_TIMESTAMP-interval '4 hours' END
FROM seed_history h WHERE t.chain_id=h.chain_id AND h.outcome='COMPLETED';

DELETE FROM item_reservations r USING seed_history h
WHERE r.chain_id=h.chain_id AND h.outcome IN ('REJECTED','COMPLETED');

UPDATE exchange_chains c SET status='CANCELLED',cancel_reason='Участник отказался'
FROM seed_history h WHERE c.id=h.chain_id AND h.outcome='REJECTED';

UPDATE exchange_chains c SET status='COMPLETED',
    completed_at=(SELECT max(t.received_at) FROM transfers t WHERE t.chain_id=h.chain_id)
FROM seed_history h WHERE c.id=h.chain_id AND h.outcome='COMPLETED';

UPDATE wishes w SET status='FULFILLED' FROM seed_members m JOIN seed_history h ON h.chain_id=m.chain_id
WHERE w.id=m.item_id AND h.outcome='COMPLETED';
UPDATE items i SET availability_status='ARCHIVED' FROM seed_members m JOIN seed_history h ON h.chain_id=m.chain_id
WHERE i.id=m.item_id AND h.outcome='COMPLETED';

INSERT INTO disputes (id,chain_id,transfer_id,opened_by,responsible_arbiter_id,dispute_type,status,reason,opened_at,resolved_at)
SELECT t.id,t.chain_id,t.id,t.recipient_id,9,'CLAIM',
       CASE WHEN t.id%3=0 THEN 'RESOLVED' ELSE 'IN_REVIEW' END,
       'Проверить состояние вещи при выдаче',t.received_at+interval '20 minutes',
       CASE WHEN t.id%3=0 THEN t.received_at+interval '40 minutes' END
FROM transfers t WHERE t.delivery_status='RECEIVED' AND (t.id%7=0 OR t.id=(SELECT min(id) FROM transfers WHERE delivery_status='RECEIVED'));

INSERT INTO disputes (id,chain_id,transfer_id,opened_by,responsible_arbiter_id,parent_dispute_id,dispute_type,status,reason,opened_at)
SELECT 1000000+id,chain_id,transfer_id,opened_by,11,id,'APPEAL','IN_REVIEW','Пересмотр решения',resolved_at+interval '1 minute'
FROM disputes
WHERE resolved_at IS NOT NULL AND (id%2=0 OR id=(SELECT min(id) FROM disputes WHERE resolved_at IS NOT NULL));

INSERT INTO appeal_votes (dispute_id,arbiter_id,decision,voted_at)
SELECT id,11,'UPHOLD',opened_at+interval '10 minutes' FROM disputes WHERE dispute_type='APPEAL';

\echo Баллы, фотографии и аудит
INSERT INTO accounts (id,participant_id,account_type,status)
SELECT id,id,'PARTICIPANT','ACTIVE' FROM participants;
INSERT INTO accounts (id,account_type,balance,status) VALUES (1+:members,'FUND',:operations*20,'ACTIVE');

INSERT INTO ledger_entries (operation_group_id,account_id,entry_type,amount,description,created_at)
SELECT md5('seed-credit-' || g)::uuid, CASE WHEN side=0 THEN 1+:members ELSE 1+g%:members END,
       CASE WHEN side=0 THEN 'DEBIT' ELSE 'CREDIT' END,
       5+g%15,'Учебное начисление из фонда',CURRENT_TIMESTAMP-g%150 * interval '1 day'
FROM generate_series(1,:operations) g CROSS JOIN generate_series(0,1) side;

WITH totals AS (
    SELECT account_id,sum(CASE entry_type WHEN 'CREDIT' THEN amount ELSE -amount END) AS delta
    FROM ledger_entries GROUP BY account_id
)
UPDATE accounts a SET balance=a.balance+t.delta FROM totals t WHERE a.id=t.account_id;

WITH image AS (
    SELECT decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jgZsAAAAASUVORK5CYII=', 'base64') AS bytes
), attachments AS (
    SELECT i.id AS item_id,NULL::bigint AS transfer_id,NULL::bigint AS dispute_id,
           i.owner_id AS author,'ITEM' AS kind, 'item-' || i.id || '-' || idx AS filename, i.created_at
    FROM items i CROSS JOIN generate_series(1,2) idx WHERE i.availability_status<>'DRAFT'
      AND NOT EXISTS (SELECT 1 FROM seed_avito_items a WHERE a.item_id=i.id)
    UNION ALL
    SELECT NULL,t.id,NULL,8,'ACCEPTANCE','intake-' || t.id,r.inspected_at
    FROM transfers t JOIN link_intake_records r ON r.transfer_id=t.id AND r.outcome='ACCEPTED'
    WHERE t.id%3=0
    UNION ALL
    SELECT NULL,NULL,id,opened_by,'EVIDENCE','claim-' || id,opened_at FROM disputes WHERE dispute_type='CLAIM'
)
INSERT INTO photos (item_id,transfer_id,dispute_id,photo_type,file_name,mime_type,size_bytes,content,checksum,uploaded_by,created_at)
SELECT a.item_id,a.transfer_id,a.dispute_id,a.kind,a.filename || '.png','image/png',
       octet_length(image.bytes),image.bytes,encode(sha256(image.bytes),'hex'),a.author,a.created_at
FROM attachments a CROSS JOIN image;

INSERT INTO photos (item_id,photo_type,file_name,mime_type,size_bytes,content,checksum,uploaded_by,created_at)
SELECT a.item_id,'ITEM',a.file_name,'image/jpeg',octet_length(image.bytes),image.bytes,
       encode(sha256(image.bytes),'hex'),i.owner_id,i.created_at
FROM seed_avito_items a JOIN items i ON i.id=a.item_id
CROSS JOIN LATERAL (SELECT decode(a.content,'base64') AS bytes) image;

INSERT INTO audit_log (participant_id,role_id,action_code,entity_type,entity_id,result,details,created_at)
SELECT i.owner_id,1, CASE WHEN g%6=0 THEN 'ITEM_PUBLISHED' ELSE 'ITEM_VIEWED' END,
       'items',i.id,'SUCCESS',jsonb_build_object('source',CASE WHEN a.item_id IS NULL THEN 'seed' ELSE 'avito' END,'channel','web'),
       i.created_at + g%43200 * interval '1 second'
FROM generate_series(1,:audit_events) g
JOIN items i ON i.id=1000+1+abs(hashint4(g)::bigint)%:catalog_items
LEFT JOIN seed_avito_items a ON a.item_id=i.id
UNION ALL
SELECT NULL,NULL,'EXCHANGE_' || c.status,'exchange_chains',c.id,'SUCCESS',
       jsonb_build_object('source','seed','status',c.status),
       coalesce(c.completed_at,c.created_at)
FROM exchange_chains c;

\ir 12_реалистичные_карточки.sql
\if :{?avito_details_file}
\else
\ir 13_демо_фотографии.sql
\endif

-- Проверяем только что созданные данные, до возможных действий участников.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM seed_targets s JOIN items src ON src.id=s.id
        LEFT JOIN wishes w ON w.item_id=src.id AND w.id=src.id
        LEFT JOIN items dst ON dst.id=s.target
        WHERE w.status IS DISTINCT FROM 'ACTIVE' OR (s.target IS NOT NULL AND (
            src.owner_id=dst.owner_id OR abs(src.exchange_value-dst.exchange_value)>20
            OR w.category_id IS DISTINCT FROM dst.category_id
            OR (w.target_item_id IS NOT NULL AND w.target_item_id<>dst.id)))
    ) THEN RAISE EXCEPTION 'Проверьте цели сгенерированных желаний'; END IF;
    IF EXISTS (
        SELECT 1 FROM seed_rings r WHERE NOT EXISTS (
            SELECT 1 FROM photos p WHERE p.item_id=r.item_id AND p.file_name LIKE 'demo-catalog-%' AND p.size_bytes>100)
    ) THEN RAISE EXCEPTION 'Для контрольных обменов нужны демонстрационные фотографии'; END IF;
END;
$$;

-- Сначала выполняем отложенные проверки. ALTER SEQUENCE … RESTART откатится при ошибке.
SET CONSTRAINTS ALL IMMEDIATE;
SELECT format('ALTER SEQUENCE %s RESTART WITH %s', pg_get_serial_sequence(table_name, 'id'), next_id)
FROM (VALUES ('pickup_points',(SELECT max(id)+1 FROM pickup_points)), ('participants',(SELECT max(id)+1 FROM participants)),
             ('categories',(SELECT max(id)+1 FROM categories)), ('roles',(SELECT max(id)+1 FROM roles)),
             ('items',(SELECT max(id)+1 FROM items)), ('wishes',(SELECT max(id)+1 FROM wishes)),
             ('possible_links',(SELECT max(id)+1 FROM possible_links)), ('exchange_chains',(SELECT max(id)+1 FROM exchange_chains)),
             ('shipments',(SELECT max(id)+1 FROM shipments)), ('disputes',(SELECT max(id)+1 FROM disputes)),
             ('accounts',(SELECT max(id)+1 FROM accounts))) seq(table_name,next_id)
\gexec
COMMIT;
VACUUM (ANALYZE) pickup_points, participants, participant_email_verifications,
    roles, participant_roles, categories, items, wishes, possible_links, exchange_chains,
    chain_links, chain_participants, item_reservations, shipments, transfers, link_intake_records,
    accounts, ledger_entries, disputes, appeal_votes, photos, audit_log;
