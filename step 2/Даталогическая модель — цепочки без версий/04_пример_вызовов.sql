-- Вызовы бизнес-функций PostgreSQL. Запуск в psql на пустой базе
-- после 01_schema.sql и 03_функции_обмена.sql, отдельно от 02_пример_обмена.sql.
\set ON_ERROR_STOP on

BEGIN;
INSERT INTO pickup_points (id,name,address,city,status)
VALUES (21,'Северный','ул. Примерная, 1','Санкт-Петербург','ACTIVE');

INSERT INTO participants (id,email,password_hash,full_name,email_verified,status,default_pickup_point_id)
VALUES (1,'anya@example.test','fixture','Аня',true,'ACTIVE',21),
       (2,'boris@example.test','fixture','Борис',true,'ACTIVE',21),
       (3,'vera@example.test','fixture','Вера',true,'ACTIVE',21);

INSERT INTO roles (code,name)
SELECT 'PARTICIPANT','Участник'
WHERE NOT EXISTS (SELECT 1 FROM roles WHERE code='PARTICIPANT');
INSERT INTO participant_roles (participant_id,role_id)
SELECT p.id,r.id FROM participants p CROSS JOIN roles r
WHERE p.id BETWEEN 1 AND 3 AND r.code='PARTICIPANT';

INSERT INTO categories (id,name) VALUES (11,'Верхняя одежда'),(12,'Наушники');
INSERT INTO items (id,owner_id,category_id,title,condition,declared_value,moderation_status,availability_status)
VALUES (101,1,11,'Куртка','GOOD',100,'APPROVED','AVAILABLE'),
       (102,2,12,'Наушники','GOOD',110,'APPROVED','AVAILABLE'),
       (103,3,11,'Парка','GOOD',115,'APPROVED','AVAILABLE');

-- Желание Ани старше, хотя его ID больше. Сначала сравнивается время.
INSERT INTO wishes (id,item_id,category_id,status,created_at)
VALUES (201,103,12,'ACTIVE',CURRENT_TIMESTAMP - interval '1 day'),
       (202,101,12,'ACTIVE',CURRENT_TIMESTAMP - interval '2 days'),
       (203,102,11,'ACTIVE',CURRENT_TIMESTAMP);
COMMIT;

-- Новая вещь Бориса открыла два цикла: 102–101–102 и 102–103–102.
SELECT * FROM refresh_exchange_candidates(102,20);
SELECT item_ids, receiving_wish_id FROM find_exchange_cycles(102,20);

SELECT propose_exchange(102,20) AS first_chain \gset
SELECT participant_id, decision_status FROM chain_participants WHERE chain_id=:first_chain ORDER BY participant_id;
-- Функция вернёт NULL: у наушников уже есть активный резерв.
SELECT propose_exchange(102,20) AS competing_offer;

-- Аня отказывается, резерв снимается. Повторный подбор выбирает Веру.
SELECT * FROM record_exchange_decision(:first_chain,1,false);
SELECT propose_exchange(102,20) AS next_chain \gset

SELECT * FROM record_exchange_decision(:next_chain,2,true);
SELECT * FROM record_exchange_decision(:next_chain,3,true);
SELECT id, status FROM exchange_chains ORDER BY id;
SELECT chain_id, item_id, sender_id, recipient_id FROM transfers ORDER BY item_id;

-- Ожидается: первая цепочка CANCELLED, вторая CONFIRMED.
-- Борис отдаёт наушники Вере, Вера отдаёт парку Борису.
