-- После 01_schema.sql и 02_пример_обмена.sql в отдельной демонстрационной базе.
-- Служебные примеры дополняют страницу, не меняя состав и статусы цепочек 501 и 502.
BEGIN;

INSERT INTO pickup_points (id, name, address, city, status)
VALUES (22, 'Южный', 'ул. Примерная, 2', 'Санкт-Петербург', 'ACTIVE');

INSERT INTO participants (id, email, password_hash, full_name, email_verified, status, default_pickup_point_id)
VALUES (5, 'operator@example.test', 'fixture', 'Оператор', true, 'ACTIVE', 21),
       (6, 'arbiter@example.test', 'fixture', 'Арбитр', true, 'ACTIVE', 21),
       (7, 'appeal-arbiter@example.test', 'fixture', 'Арбитр апелляции', true, 'ACTIVE', 21),
       (8, 'new-user@example.test', 'fixture', 'Новый участник', false, 'ACTIVE', 22);

INSERT INTO roles (id, code, name)
VALUES (1, 'PARTICIPANT', 'Участник'), (2, 'OPERATOR', 'Оператор логистики'), (3, 'ARBITER', 'Арбитр');

INSERT INTO participant_roles (participant_id, role_id)
VALUES (1,1), (2,1), (3,1), (4,1), (5,2), (6,3), (7,3), (8,1);

INSERT INTO participant_email_verifications (token_hash, participant_id, expires_at)
VALUES (repeat('a',64), 8, CURRENT_TIMESTAMP + interval '1 day');

-- Приёмка одной вещи из подтверждённого обмена. Выдачи пока не было.
INSERT INTO link_intake_records (transfer_id, operator_id, outcome, observed_condition, note)
SELECT id, 5, 'ACCEPTED', 'GOOD', 'Состояние соответствует карточке'
FROM transfers WHERE chain_id = 502 AND item_id = 104;

-- Отдельный запланированный рейс. У двух передач 502 один пункт, поэтому рейс им не назначен.
INSERT INTO shipments (id, from_pickup_point_id, to_pickup_point_id, status, planned_at)
VALUES (301, 21, 22, 'PLANNED', CURRENT_TIMESTAMP + interval '1 day');

-- Учебное пополнение баланса из фонда, без связи с цепочкой.
INSERT INTO accounts (id, participant_id, account_type, balance, status)
VALUES (901, 1, 'PARTICIPANT', 20, 'ACTIVE'), (905, NULL, 'FUND', 980, 'ACTIVE');

INSERT INTO ledger_entries (operation_group_id, account_id, entry_type, amount, description)
VALUES ('00000000-0000-4000-8000-000000000020', 905, 'DEBIT', 20, 'Учебное пополнение из фонда'),
       ('00000000-0000-4000-8000-000000000020', 901, 'CREDIT', 20, 'Учебное пополнение баланса');

-- Пример претензии по отмене 501 и отдельной апелляции, без фактической передачи.
INSERT INTO disputes (id, chain_id, opened_by, responsible_arbiter_id, dispute_type, status,
                      reason, decision_text, outcome, resolved_at)
VALUES (701, 501, 1, 6, 'CLAIM', 'REJECTED', 'Проверить причину отмены предложения',
        'Отказ участника зафиксирован до подтверждения', 'NO_COMPENSATION', CURRENT_TIMESTAMP);

INSERT INTO disputes (id, chain_id, opened_by, responsible_arbiter_id, parent_dispute_id,
                      dispute_type, status, reason)
VALUES (702, 501, 1, 7, 701, 'APPEAL', 'IN_REVIEW', 'Пересмотреть решение по претензии 701');

INSERT INTO appeal_votes (dispute_id, arbiter_id, decision, comment)
VALUES (702, 7, 'UPHOLD', 'Предложение отменено до появления передач');

WITH image AS (
    SELECT decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jgZsAAAAASUVORK5CYII=', 'base64') AS bytes
)
INSERT INTO photos (item_id, transfer_id, dispute_id, photo_type, file_name, mime_type,
                    size_bytes, content, checksum, uploaded_by)
SELECT source.item_id, source.transfer_id, source.dispute_id, source.photo_type, source.file_name, 'image/png',
       octet_length(image.bytes), image.bytes, encode(sha256(image.bytes), 'hex'), source.uploaded_by
FROM image
CROSS JOIN (
    SELECT 101::bigint AS item_id, NULL::bigint AS transfer_id, NULL::bigint AS dispute_id,
           'ITEM' AS photo_type, 'item-demo.png' AS file_name, 1 AS uploaded_by
    UNION ALL
    SELECT NULL, id, NULL, 'ACCEPTANCE', 'intake-demo.png', 5 FROM transfers WHERE chain_id = 502 AND item_id = 104
    UNION ALL
    SELECT NULL, NULL, 701, 'EVIDENCE', 'evidence-demo.png', 1
) source;

INSERT INTO audit_log (participant_id, role_id, action_code, entity_type, entity_id, result, details)
VALUES (2, 1, 'EXCHANGE_REJECTED', 'exchange_chains', 501, 'SUCCESS', '{"previous_status":"AWAITING_CONFIRMATION","status":"CANCELLED"}'),
       (NULL, NULL, 'EXCHANGE_CONFIRMED', 'exchange_chains', 502, 'SUCCESS', '{"transfer_count":2}');

COMMIT;
