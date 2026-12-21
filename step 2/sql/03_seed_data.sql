-- Платформа «КРУГ». Небольшой набор данных для демонстрации.

INSERT INTO pickup_points (name, address, city, storage_fee_per_day, status)
VALUES
    ('Пункт на Невском', 'Невский проспект, 28', 'Санкт-Петербург', 50, 'ACTIVE'),
    ('Пункт на Васильевском', 'Средний проспект В.О., 12', 'Санкт-Петербург', 40, 'ACTIVE'),
    ('Пункт в центре', 'Литейный проспект, 7', 'Санкт-Петербург', 60, 'ACTIVE'),
    ('Склад фонда платформы', 'Складской проезд, 1', 'Санкт-Петербург', 0, 'ACTIVE');

INSERT INTO participants (email, phone, password_hash, full_name, rating, default_pickup_point_id, status)
VALUES
    ('anna@example.test', '+79990000001', '$2a$05$f7OY.wX2gvHWRZh2a6vyBeIyBImgP9dJQAQol8xX0JeU/ryN.6vG.', 'Анна Смирнова', 4.80, 1, 'ACTIVE'),
    ('boris@example.test', '+79990000002', '$2a$05$f7OY.wX2gvHWRZh2a6vyBeIyBImgP9dJQAQol8xX0JeU/ryN.6vG.', 'Борис Иванов', 4.50, 2, 'ACTIVE'),
    ('victor@example.test', '+79990000003', '$2a$05$f7OY.wX2gvHWRZh2a6vyBeIyBImgP9dJQAQol8xX0JeU/ryN.6vG.', 'Виктор Крылов', 4.90, 3, 'ACTIVE'),
    ('moderator@example.test', '+79990000004', '$2a$05$f7OY.wX2gvHWRZh2a6vyBeIyBImgP9dJQAQol8xX0JeU/ryN.6vG.', 'Мария Модераторова', 5.00, 1, 'ACTIVE'),
    ('admin@example.test', '+79990000005', '$2a$05$f7OY.wX2gvHWRZh2a6vyBeIyBImgP9dJQAQol8xX0JeU/ryN.6vG.', 'Олег Администраторов', 5.00, 1, 'ACTIVE');

INSERT INTO participants (email, password_hash, full_name, default_pickup_point_id, status)
SELECT 'fund@krug.internal', '!SYSTEM-ONLY-NO-LOGIN!', 'Фонд платформы', id, 'ACTIVE'
  FROM pickup_points WHERE name='Склад фонда платформы';

INSERT INTO roles (code, name, description)
VALUES
    ('PARTICIPANT', 'Участник', 'Публикация вещей и участие в обменах'),
    ('MODERATOR', 'Модератор', 'Проверка публикаций и фотографий'),
    ('OPERATOR', 'Оператор логистики', 'Прием и выдача вещей в пунктах'),
    ('ARBITER', 'Арбитр', 'Рассмотрение споров и апелляций'),
    ('ADMINISTRATOR', 'Администратор', 'Управление справочниками и ролями');

INSERT INTO participant_roles (participant_id, role_id)
SELECT p.id, r.id
  FROM participants p
  JOIN roles r ON r.code = 'PARTICIPANT'
 WHERE p.email IN ('anna@example.test', 'boris@example.test', 'victor@example.test',
                   'moderator@example.test', 'admin@example.test');

INSERT INTO participant_roles (participant_id, role_id)
SELECT p.id, r.id
  FROM participants p
  JOIN roles r ON r.code = 'MODERATOR'
 WHERE p.email = 'moderator@example.test';

INSERT INTO participant_roles (participant_id, role_id)
SELECT p.id, r.id
  FROM participants p
  JOIN roles r ON r.code = 'OPERATOR'
 WHERE p.email = 'moderator@example.test';

-- Three independent appeal arbitrators in addition to the administrator.
INSERT INTO participant_roles (participant_id, role_id)
SELECT p.id, r.id
  FROM participants p
  JOIN roles r ON r.code = 'ARBITER'
 WHERE p.email IN ('boris@example.test', 'victor@example.test', 'moderator@example.test');

INSERT INTO participant_roles (participant_id, role_id)
SELECT p.id, r.id
  FROM participants p
  JOIN roles r ON r.code = 'ARBITER'
 WHERE p.email = 'admin@example.test';

INSERT INTO participant_roles (participant_id, role_id)
SELECT p.id, r.id
  FROM participants p
  JOIN roles r ON r.code = 'ADMINISTRATOR'
 WHERE p.email = 'admin@example.test';

INSERT INTO categories (name, description)
VALUES
    ('Электроника', 'Электронные устройства'),
    ('Книги', 'Печатные и учебные издания'),
    ('Бытовые товары', 'Товары для дома');

INSERT INTO items (
    owner_id, category_id, title, description, condition, declared_value,
    moderated_value, moderation_status, availability_status
)
SELECT p.id, c.id, 'Электронная книга', 'Рабочее устройство с зарядным кабелем',
       'GOOD', 7000, 6500, 'APPROVED', 'AVAILABLE'
  FROM participants p, categories c
 WHERE p.email = 'anna@example.test' AND c.name = 'Электроника';

INSERT INTO items (
    owner_id, category_id, title, description, condition, declared_value,
    moderated_value, moderation_status, availability_status
)
SELECT p.id, c.id, 'Набор учебников', 'Учебники по программированию',
       'USED', 4500, 4000, 'APPROVED', 'AVAILABLE'
  FROM participants p, categories c
 WHERE p.email = 'boris@example.test' AND c.name = 'Книги';

INSERT INTO items (
    owner_id, category_id, title, description, condition, declared_value,
    moderated_value, moderation_status, availability_status
)
SELECT p.id, c.id, 'Настольная лампа', 'Лампа для рабочего места',
       'GOOD', 2500, 2300, 'APPROVED', 'AVAILABLE'
  FROM participants p, categories c
 WHERE p.email = 'victor@example.test' AND c.name = 'Бытовые товары';

INSERT INTO items (
    owner_id, category_id, title, description, condition, declared_value,
    moderated_value, moderation_status, availability_status
)
SELECT p.id, c.id, 'Набор электроники фонда', 'Резервный лот для открытых цепочек обмена',
       'GOOD', 5000, 5000, 'APPROVED', 'AVAILABLE'
  FROM participants p, categories c
 WHERE p.email = 'fund@krug.internal' AND c.name = 'Электроника';

INSERT INTO wishes (item_id, category_id, desired_condition, min_value, max_value, city, accepts_points, status, priority)
SELECT i.id, c.id, 'USED', 3000, 8000, 'Санкт-Петербург', TRUE, 'ACTIVE', 1
  FROM items i, categories c
 WHERE i.title = 'Электронная книга' AND c.name = 'Книги';

INSERT INTO wishes (item_id, category_id, desired_condition, min_value, max_value, city, accepts_points, status, priority)
SELECT i.id, c.id, 'GOOD', 1000, 5000, 'Санкт-Петербург', TRUE, 'ACTIVE', 1
  FROM items i, categories c
 WHERE i.title = 'Набор учебников' AND c.name = 'Бытовые товары';

INSERT INTO wishes (item_id, category_id, desired_condition, min_value, max_value, city, accepts_points, status, priority)
SELECT i.id, c.id, 'GOOD', 3000, 8000, 'Санкт-Петербург', TRUE, 'ACTIVE', 1
  FROM items i, categories c
 WHERE i.title = 'Настольная лампа' AND c.name = 'Электроника';

INSERT INTO exchange_chains (
    chain_type, status, confirmation_deadline, collection_deadline, claim_deadline
)
VALUES ('CLOSED', 'CONFIRMED', CURRENT_TIMESTAMP + INTERVAL '2 days',
        CURRENT_TIMESTAMP + INTERVAL '5 days', CURRENT_TIMESTAMP + INTERVAL '20 days');

INSERT INTO chain_versions (chain_id, version_number, conditions_snapshot, total_compensation)
SELECT id, 1, '{"algorithm": "demo", "matching": "category-and-value"}'::jsonb, 500
  FROM exchange_chains
 WHERE status = 'CONFIRMED';

INSERT INTO chain_participants (
    chain_version_id, participant_id, decision_status, decision_at, hold_amount, hold_status
)
SELECT cv.id, p.id, 'ACCEPTED', CURRENT_TIMESTAMP, v.hold_amount, 'RESERVED'
  FROM chain_versions cv
  CROSS JOIN (VALUES
      ('anna@example.test', 200::NUMERIC),
      ('boris@example.test', 150::NUMERIC),
      ('victor@example.test', 150::NUMERIC)
  ) AS v(email, hold_amount)
  JOIN participants p ON p.email = v.email;

INSERT INTO shipments (
    chain_id, from_pickup_point_id, to_pickup_point_id, status, planned_at
)
SELECT ec.id, route.source_point, route.destination_point, 'PLANNED', CURRENT_TIMESTAMP
  FROM exchange_chains ec
 CROSS JOIN (VALUES (2,1), (3,2), (1,3)) AS route(source_point,destination_point)
 WHERE ec.status = 'CONFIRMED';

INSERT INTO chain_links (
    chain_version_id, item_id, sender_id, recipient_id,
    source_pickup_point_id, destination_pickup_point_id, shipment_id,
    acceptance_status, delivery_status
)
SELECT cv.id, i.id, sender.id, recipient.id,
       route.source_point, route.destination_point, s.id, 'PENDING', 'NOT_STARTED'
  FROM chain_versions cv
 CROSS JOIN (VALUES
      ('Набор учебников', 'boris@example.test', 'anna@example.test', 2, 1),
      ('Настольная лампа', 'victor@example.test', 'boris@example.test', 3, 2),
      ('Электронная книга', 'anna@example.test', 'victor@example.test', 1, 3)
 ) AS route(item_title,sender_email,recipient_email,source_point,destination_point)
  JOIN items i ON i.title = route.item_title
  JOIN participants sender ON sender.email = route.sender_email
  JOIN participants recipient ON recipient.email = route.recipient_email
  JOIN shipments s ON s.chain_id = cv.chain_id
                  AND s.from_pickup_point_id = route.source_point
                  AND s.to_pickup_point_id = route.destination_point;

INSERT INTO accounts (participant_id, account_type, balance, reserved_balance, status)
SELECT id, 'PARTICIPANT', 10000,
       CASE email WHEN 'anna@example.test' THEN 200 ELSE 150 END, 'ACTIVE'
  FROM participants
 WHERE email IN ('anna@example.test', 'boris@example.test', 'victor@example.test');

INSERT INTO accounts (participant_id, account_type, balance, reserved_balance, status)
VALUES (NULL, 'FUND', 100000, 0, 'ACTIVE');

INSERT INTO ledger_entries (operation_group_id, account_id, chain_version_id, entry_type, amount, description)
SELECT '00000000-0000-0000-0000-000000000001'::UUID, a.id, cv.id, 'DEBIT', 200,
       'Резервирование баллов участника'
  FROM accounts a
  JOIN participants p ON p.id = a.participant_id
  CROSS JOIN chain_versions cv
 WHERE p.email = 'anna@example.test'
UNION ALL
SELECT '00000000-0000-0000-0000-000000000001'::UUID, a.id, cv.id, 'CREDIT', 200,
       'Зачисление резерва в системный фонд'
  FROM accounts a
  CROSS JOIN chain_versions cv
 WHERE a.account_type = 'FUND';

INSERT INTO ledger_entries (operation_group_id, account_id, chain_version_id, entry_type, amount, description)
SELECT '00000000-0000-0000-0000-000000000002'::UUID, a.id, cv.id, 'DEBIT', 150,
       'Резервирование баллов участника'
  FROM accounts a JOIN participants p ON p.id=a.participant_id
 CROSS JOIN chain_versions cv
 WHERE p.email IN ('boris@example.test','victor@example.test')
UNION ALL
SELECT '00000000-0000-0000-0000-000000000002'::UUID, a.id, cv.id, 'CREDIT', 300,
       'Зачисление резервов в системный фонд'
  FROM accounts a CROSS JOIN chain_versions cv WHERE a.account_type='FUND';

INSERT INTO disputes (
    chain_version_id, chain_link_id, opened_by, responsible_arbiter_id,
    dispute_type, status, reason, description
)
SELECT cv.id, cl.id, p.id, arb.id, 'CLAIM', 'OPEN',
       'Пример претензии', 'Демонстрационная запись для проверки сценария спора'
  FROM chain_versions cv
  JOIN chain_links cl ON cl.chain_version_id = cv.id
  JOIN participants p ON p.email = 'boris@example.test'
  JOIN participants arb ON arb.email = 'admin@example.test';

INSERT INTO photos (
    item_id, photo_type, file_name, mime_type, size_bytes, content, checksum, uploaded_by
)
SELECT i.id, 'ITEM', 'ebook.txt', 'text/plain', 10,
       convert_to('demo photo', 'UTF8'), 'demo-checksum-ebook', p.id
  FROM items i
  JOIN participants p ON p.email = 'anna@example.test'
 WHERE i.title = 'Электронная книга';

INSERT INTO audit_log (participant_id, role_id, action_code, entity_type, entity_id, result, details)
SELECT p.id, r.id, 'CHAIN_CONFIRMED', 'exchange_chains', ec.id, 'SUCCESS',
       '{"source": "seed"}'::jsonb
  FROM participants p
  JOIN roles r ON r.code = 'PARTICIPANT'
  CROSS JOIN exchange_chains ec
 WHERE p.email = 'anna@example.test';
