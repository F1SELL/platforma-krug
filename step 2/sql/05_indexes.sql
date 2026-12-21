-- Платформа «КРУГ». Индексы для основных прецедентов и запросов.

-- Поиск доступных вещей по категории и состоянию модерации.
CREATE INDEX items_category_availability_idx
    ON items (category_id, availability_status, moderation_status);

-- Поиск активных желаний при построении цепочки обмена.
CREATE INDEX wishes_matching_idx
    ON wishes (category_id, status, min_value, max_value);

-- Быстрый поиск текущей версии цепочки.
CREATE UNIQUE INDEX chain_versions_current_uq
    ON chain_versions (chain_id)
    WHERE is_current = TRUE;

-- Получение цепочек пользователя и состояния его решений.
CREATE INDEX chain_participants_participant_status_idx
    ON chain_participants (participant_id, decision_status);

-- Отображение звеньев цепочки в нужном порядке.
CREATE INDEX chain_links_version_id_idx
    ON chain_links (chain_version_id, id);

-- Поиск активных перевозок оператора логистики.
CREATE INDEX shipments_status_planned_idx
    ON shipments (status, planned_at);

-- Поиск открытых споров арбитром.
CREATE INDEX disputes_arbiter_status_idx
    ON disputes (responsible_arbiter_id, status);

-- История проводок по счету и операции.
CREATE INDEX ledger_entries_account_time_idx
    ON ledger_entries (account_id, created_at DESC);

CREATE INDEX ledger_entries_operation_group_idx
    ON ledger_entries (operation_group_id);

-- Быстрый поиск действий конкретного пользователя и объекта.
CREATE INDEX audit_log_participant_time_idx
    ON audit_log (participant_id, created_at DESC);

CREATE INDEX audit_log_entity_idx
    ON audit_log (entity_type, entity_id, created_at DESC);

-- Административный просмотр совпадающих подтверждённых телефонов.
CREATE INDEX participants_phone_normalized_idx
    ON participants ((regexp_replace(COALESCE(phone,''),'[^0-9]','','g')))
    WHERE phone IS NOT NULL;

-- Получение времени и сетевого адреса регистрации для ручной проверки сигналов.
CREATE INDEX audit_log_registration_participant_time_idx
    ON audit_log (participant_id, created_at)
    WHERE action_code='REGISTRATION_PENDING';

-- Контроль повторной загрузки одного и того же файла.
CREATE UNIQUE INDEX photos_checksum_uq
    ON photos (checksum);
