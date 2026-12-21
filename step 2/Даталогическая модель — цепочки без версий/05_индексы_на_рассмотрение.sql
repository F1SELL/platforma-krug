-- Кандидаты к новой схеме. Добавлять по отдельности после проверки
-- соответствующего запроса и распределения данных. 01_schema.sql их не устанавливает.

-- Входящие и исходящие передачи для личного кабинета. Два направления
-- обслуживают две ветки запроса; существующие UNIQUE начинаются с chain_id.
CREATE INDEX transfers_recipient_chain_idx ON transfers (recipient_id, chain_id DESC);
CREATE INDEX transfers_sender_chain_idx ON transfers (sender_id, chain_id DESC);

-- Галереи и материалы спора. Бинарное содержимое фотографии остаётся в таблице.
CREATE INDEX photos_item_list_idx ON photos (item_id, id) WHERE item_id IS NOT NULL;
CREATE INDEX photos_transfer_list_idx ON photos (transfer_id, id) WHERE transfer_id IS NOT NULL;
CREATE INDEX photos_dispute_list_idx ON photos (dispute_id, id) WHERE dispute_id IS NOT NULL;

-- Настроить только при использовании соответствующих запросов.
CREATE INDEX shipments_planned_route_idx
    ON shipments (from_pickup_point_id, to_pickup_point_id, planned_at, id)
    WHERE status = 'PLANNED';
CREATE INDEX categories_children_idx ON categories (parent_category_id, id)
    WHERE parent_category_id IS NOT NULL;
CREATE INDEX email_verifications_pending_expiry_idx
    ON participant_email_verifications (expires_at) WHERE consumed_at IS NULL;
