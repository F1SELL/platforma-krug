-- Пример для пустой схемы после 01_schema.sql. Данные остаются после COMMIT.
-- Операции показывают, какие записи меняются в одной транзакции.
BEGIN;
INSERT INTO pickup_points (id, name, address, city, status)
VALUES (21, 'Северный', 'ул. Примерная, 1', 'Санкт-Петербург', 'ACTIVE');

INSERT INTO participants (id, email, password_hash, full_name, email_verified, status, default_pickup_point_id)
VALUES (1,'anya@example.test','fixture','Аня',true,'ACTIVE',21),
       (2,'boris@example.test','fixture','Борис',true,'ACTIVE',21),
       (3,'vera@example.test','fixture','Вера',true,'ACTIVE',21),
       (4,'gleb@example.test','fixture','Глеб',true,'ACTIVE',21);

INSERT INTO roles (code,name)
SELECT 'PARTICIPANT','Участник'
WHERE NOT EXISTS (SELECT 1 FROM roles WHERE code='PARTICIPANT');
INSERT INTO participant_roles (participant_id,role_id)
SELECT p.id,r.id FROM participants p CROSS JOIN roles r
WHERE p.id BETWEEN 1 AND 4 AND r.code='PARTICIPANT';

INSERT INTO categories (id, name)
VALUES (11,'Верхняя одежда'), (12,'Наушники'), (13,'Рюкзаки'), (14,'Настольные игры');

INSERT INTO items (id, owner_id, category_id, title, condition,
                   declared_value, moderation_status, availability_status)
VALUES (101,1,11,'Куртка','GOOD',100,'APPROVED','AVAILABLE'),
       (102,2,12,'Наушники','GOOD',110,'APPROVED','AVAILABLE'),
       (103,3,13,'Рюкзак','GOOD',115,'APPROVED','AVAILABLE'),
       (104,4,14,'Настольная игра','GOOD',105,'APPROVED','AVAILABLE');

INSERT INTO wishes (id, item_id, category_id, target_item_id, status)
VALUES (201,101,12,102,'ACTIVE'), (202,101,14,NULL,'ACTIVE'),
       (203,102,13,NULL,'ACTIVE'), (204,103,11,NULL,'ACTIVE'), (205,104,11,NULL,'ACTIVE');

INSERT INTO possible_links (id, wish_id, desired_item_id)
VALUES (417,201,102), (489,202,104), (432,203,103), (405,204,101), (462,205,101);

-- Автогенерируемые значения после примера продолжатся после показанных ID.
SELECT setval(pg_get_serial_sequence('pickup_points','id'), 21);
SELECT setval(pg_get_serial_sequence('participants','id'), 4);
SELECT setval(pg_get_serial_sequence('categories','id'), 14);
SELECT setval(pg_get_serial_sequence('items','id'), 104);
SELECT setval(pg_get_serial_sequence('wishes','id'), 205);
SELECT setval(pg_get_serial_sequence('possible_links','id'), 489);
COMMIT;

-- Первая опубликованная цепочка. Резерв и публикация составляют одну транзакцию.
BEGIN;
SELECT id FROM items WHERE id IN (101,102,103) ORDER BY id FOR UPDATE;
INSERT INTO exchange_chains (id, value_tolerance, confirmation_deadline)
VALUES (501,20,CURRENT_TIMESTAMP + interval '1 day');
INSERT INTO chain_links (chain_id, possible_link_id, offered_value, desired_value)
VALUES (501,417,100,110), (501,432,110,115), (501,405,115,100);
INSERT INTO chain_participants (chain_id, participant_id, hold_status)
VALUES (501,1,'NOT_REQUIRED'), (501,2,'NOT_REQUIRED'), (501,3,'NOT_REQUIRED');
INSERT INTO item_reservations (item_id, chain_id, possible_link_id)
VALUES (101,501,405), (102,501,417), (103,501,432);
UPDATE exchange_chains SET status = 'AWAITING_CONFIRMATION' WHERE id = 501;
COMMIT;

-- Отказ Бориса. Состав и решения сохраняются, а резерв освобождается.
BEGIN;
SELECT id FROM exchange_chains WHERE id = 501 FOR UPDATE;
UPDATE chain_participants SET decision_status='ACCEPTED', decision_at=statement_timestamp()
WHERE chain_id=501 AND participant_id=1;
UPDATE chain_participants SET decision_status='REJECTED', decision_at=statement_timestamp()
WHERE chain_id=501 AND participant_id=2;
DELETE FROM item_reservations WHERE chain_id=501;
UPDATE exchange_chains SET status='CANCELLED', cancel_reason='Борис отказался' WHERE id=501;
COMMIT;

-- Система повторно проверила доступность и нашла другой состав. Новый ID — 502.
BEGIN;
SELECT id FROM items WHERE id IN (101,104) ORDER BY id FOR UPDATE;
INSERT INTO exchange_chains (id, value_tolerance, confirmation_deadline)
VALUES (502,20,CURRENT_TIMESTAMP + interval '1 day');
INSERT INTO chain_links (chain_id, possible_link_id, offered_value, desired_value)
VALUES (502,489,100,105), (502,462,105,100);
INSERT INTO chain_participants (chain_id, participant_id, hold_status)
VALUES (502,1,'NOT_REQUIRED'), (502,4,'NOT_REQUIRED');
INSERT INTO item_reservations (item_id, chain_id, possible_link_id)
VALUES (101,502,462), (104,502,489);
UPDATE exchange_chains SET status='AWAITING_CONFIRMATION' WHERE id=502;
SELECT setval(pg_get_serial_sequence('exchange_chains','id'), 502);
COMMIT;

BEGIN;
SELECT id FROM exchange_chains WHERE id = 502 FOR UPDATE;
UPDATE chain_participants SET decision_status='ACCEPTED', decision_at=statement_timestamp()
WHERE chain_id=502;
UPDATE exchange_chains SET status='CONFIRMED' WHERE id=502;
INSERT INTO transfers (chain_id, possible_link_id, item_id, sender_id, recipient_id,
                       source_pickup_point_id, destination_pickup_point_id)
VALUES (502,489,104,4,1,21,21), (502,462,101,1,4,21,21);
COMMIT;

-- Состояние обеих цепочек и направления их звеньев.
SELECT c.id AS chain_id, c.status, e.possible_link_id, a.title AS offers, b.title AS receives
FROM exchange_chains c
JOIN v_chain_links e ON e.chain_id = c.id
JOIN items a ON a.id = e.offered_item_id
JOIN items b ON b.id = e.desired_item_id
ORDER BY c.id, e.possible_link_id;

-- Маршрут показа 502. Путь вычисляется из состава и начинается с меньшего ID вещи.
WITH RECURSIVE edges AS (
    SELECT offered_item_id, desired_item_id FROM v_chain_links WHERE chain_id=502
), route AS (
    SELECT min(offered_item_id) AS first_id, min(offered_item_id) AS current_id,
           ARRAY[min(offered_item_id)] AS path
    FROM edges HAVING count(*) > 0
    UNION ALL
    SELECT r.first_id, e.desired_item_id, r.path || e.desired_item_id
    FROM route r JOIN edges e ON e.offered_item_id=r.current_id
    WHERE (cardinality(r.path) = 1 OR r.current_id <> r.first_id)
      AND (e.desired_item_id = r.first_id OR e.desired_item_id <> ALL(r.path))
)
SELECT array_to_string(path, ' → ') AS cycle
FROM route
WHERE current_id = first_id AND cardinality(path) = (SELECT count(*) + 1 FROM edges);
