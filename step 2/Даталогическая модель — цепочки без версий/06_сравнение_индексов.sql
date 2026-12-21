-- Запуск psql после 01_schema.sql в отдельной пустой базе.
-- Учебные записи и временное снятие индексов откатываются в конце.
\set ON_ERROR_STOP on
BEGIN;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM participants) OR EXISTS (SELECT 1 FROM items)
       OR EXISTS (SELECT 1 FROM exchange_chains) OR EXISTS (SELECT 1 FROM audit_log)
       OR EXISTS (SELECT 1 FROM pickup_points) OR EXISTS (SELECT 1 FROM categories) THEN
        RAISE EXCEPTION 'Для сравнения нужна отдельная пустая база';
    END IF;
END;
$$;

INSERT INTO pickup_points (id,name,address,city,status) VALUES (21,'Учебный','Адрес','Город','ACTIVE');
INSERT INTO participants (id,email,password_hash,full_name,email_verified,status,default_pickup_point_id)
SELECT g, 'user' || g || '@example.test', 'fixture', 'Участник ' || g, true, 'ACTIVE', 21
FROM generate_series(1,500) g;
INSERT INTO roles (code,name)
SELECT 'PARTICIPANT','Участник'
WHERE NOT EXISTS (SELECT 1 FROM roles WHERE code='PARTICIPANT');
INSERT INTO participant_roles (participant_id,role_id)
SELECT p.id,r.id FROM participants p CROSS JOIN roles r
WHERE p.id BETWEEN 1 AND 500 AND r.code='PARTICIPANT';

INSERT INTO categories (id,name)
SELECT g, 'Категория ' || g FROM generate_series(11,35) g;

INSERT INTO items (id,owner_id,category_id,title,description,condition,declared_value,moderation_status,availability_status)
SELECT g, 1 + g % 500, 11 + g * 983 % 25, 'Вещь ' || g, repeat('x',180),
       'GOOD', (g * 7919 % 180000) / 100.0, 'APPROVED',
       CASE WHEN g % 5 = 0 THEN 'ARCHIVED' ELSE 'AVAILABLE' END
FROM generate_series(1,60000) g;

INSERT INTO wishes (id,item_id,category_id,target_item_id,status,created_at)
SELECT g, g + 1, CASE WHEN g % 30 = 0 THEN target.category_id ELSE 11 + (g * 19 % 25) END,
       CASE WHEN g % 30 = 0 THEN target.id END,
       CASE WHEN g % 4 = 0 THEN 'FULFILLED' ELSE 'ACTIVE' END,
       CURRENT_TIMESTAMP - g * interval '10 seconds'
FROM generate_series(1,59999) g CROSS JOIN items target
WHERE target.id = 32;

-- История содержит черновики и 1000 полноценных предложений,
-- созданных на двух разных вещах с отдельными владельцами.
INSERT INTO exchange_chains (id,value_tolerance,confirmation_deadline)
SELECT g, 20, CURRENT_TIMESTAMP + interval '1 hour' + g * interval '10 seconds'
FROM generate_series(1,25000) g;
INSERT INTO items (id,owner_id,category_id,title,condition,declared_value,moderation_status,availability_status)
SELECT 100000 + g * 2 + side, 1 + (g + side) % 500, 11, 'Вещь для обмена ' || g || '/' || side,
       'GOOD', 100 + side * 5, 'APPROVED', 'AVAILABLE'
FROM generate_series(1,1000) g CROSS JOIN generate_series(0,1) side;
INSERT INTO wishes (id,item_id,category_id,target_item_id,status)
SELECT 100000 + g * 2 + side, 100000 + g * 2 + side, 11, 100000 + g * 2 + (1-side), 'ACTIVE'
FROM generate_series(1,1000) g CROSS JOIN generate_series(0,1) side;
INSERT INTO possible_links (id,wish_id,desired_item_id)
SELECT id, id, target_item_id FROM wishes WHERE id > 100000;
INSERT INTO chain_links (chain_id,possible_link_id,offered_value,desired_value)
SELECT g, 100000 + g * 2 + side, 100 + side*5, 100 + (1-side)*5
FROM generate_series(1,1000) g CROSS JOIN generate_series(0,1) side;
INSERT INTO chain_participants (chain_id,participant_id,hold_status)
SELECT g, 1 + (g + side) % 500, 'NOT_REQUIRED'
FROM generate_series(1,1000) g CROSS JOIN generate_series(0,1) side;
INSERT INTO item_reservations (item_id,chain_id,possible_link_id)
SELECT pl.desired_item_id,cl.chain_id,cl.possible_link_id
FROM chain_links cl JOIN possible_links pl ON pl.id=cl.possible_link_id;
UPDATE exchange_chains SET status='AWAITING_CONFIRMATION' WHERE id <= 1000;

INSERT INTO audit_log (participant_id,action_code,entity_type,entity_id,result,details,created_at)
SELECT 1 + g % 500, 'DEMO_EVENT', 'items', 1 + g * 31 % 5000, 'SUCCESS',
       jsonb_build_object('sample', repeat('x',60)), CURRENT_TIMESTAMP - g * interval '1 second'
FROM generate_series(1,200000) g;

WITH image AS (
    SELECT decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jgZsAAAAASUVORK5CYII=','base64') AS bytes
)
INSERT INTO photos (item_id,photo_type,file_name,mime_type,size_bytes,content,checksum,uploaded_by)
SELECT i.id, 'ITEM', 'demo-' || g || '.png', 'image/png', octet_length(image.bytes),
       image.bytes, encode(sha256(image.bytes),'hex'), i.owner_id
FROM generate_series(1,70000) g JOIN items i ON i.id = 1 + g * 31 % 2000
CROSS JOIN image;

-- Из предложенного набора 05 здесь отдельно измеряется индекс галереи вещи.
CREATE INDEX photos_item_list_idx ON photos (item_id, id) WHERE item_id IS NOT NULL;

SET CONSTRAINTS ALL IMMEDIATE;
ANALYZE items;
ANALYZE wishes;
ANALYZE exchange_chains;
ANALYZE audit_log;
ANALYZE photos;

CREATE TEMP VIEW krug_index_price_query AS
SELECT id,exchange_value FROM items
WHERE moderation_status='APPROVED' AND availability_status='AVAILABLE'
  AND category_id=12 AND exchange_value BETWEEN 100 AND 120
ORDER BY exchange_value,id LIMIT 50;

CREATE TEMP VIEW krug_index_wish_query AS
SELECT id,item_id,created_at FROM wishes
WHERE status='ACTIVE' AND target_item_id=32
ORDER BY created_at,id LIMIT 20;

CREATE TEMP VIEW krug_index_audit_query AS
SELECT id,action_code,created_at FROM audit_log
WHERE entity_type='items' AND entity_id=101
ORDER BY created_at DESC LIMIT 20;

CREATE TEMP VIEW krug_index_photo_query AS
SELECT id,file_name,mime_type FROM photos
WHERE item_id=101 ORDER BY id LIMIT 10;

\echo INDEX_SIZES_KIB
SELECT relname AS index_name, pg_relation_size(oid)/1024 AS kib
FROM pg_class WHERE relname IN (
    'items_available_category_value_idx', 'wishes_active_target_queue_idx',
    'exchange_chains_pending_deadline_idx', 'audit_entity_time_idx', 'photos_item_list_idx'
) ORDER BY relname;

\echo PRICE_WITH
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM krug_index_price_query;
\echo WISH_WITH
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM krug_index_wish_query;
\echo DEADLINE_WITH
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT id FROM exchange_chains
WHERE status='AWAITING_CONFIRMATION' AND confirmation_deadline <= CURRENT_TIMESTAMP + interval '2 hours'
ORDER BY confirmation_deadline,id LIMIT 50 FOR UPDATE SKIP LOCKED;
\echo AUDIT_WITH
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM krug_index_audit_query;

\echo PHOTOS_WITH
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM krug_index_photo_query;

DROP INDEX photos_item_list_idx, items_available_category_value_idx, items_available_value_idx,
    wishes_active_target_queue_idx, exchange_chains_pending_deadline_idx, audit_entity_time_idx;

\echo PRICE_WITHOUT
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM krug_index_price_query;
\echo WISH_WITHOUT
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM krug_index_wish_query;
\echo DEADLINE_WITHOUT
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT id FROM exchange_chains
WHERE status='AWAITING_CONFIRMATION' AND confirmation_deadline <= CURRENT_TIMESTAMP + interval '2 hours'
ORDER BY confirmation_deadline,id LIMIT 50 FOR UPDATE SKIP LOCKED;
\echo AUDIT_WITHOUT
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM krug_index_audit_query;
\echo PHOTOS_WITHOUT
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM krug_index_photo_query;
ROLLBACK;
