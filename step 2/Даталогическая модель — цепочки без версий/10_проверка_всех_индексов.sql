-- Запуск через psql в отдельной учебной базе с полным профилем.
-- Сравнение снимает каждый индекс отдельно. Изменения откатываются.
\set ON_ERROR_STOP on
BEGIN;
SELECT set_config('search_path', quote_ident(current_schema()), true) AS krug_search_path \gset

CREATE TEMP TABLE index_cases (
    index_name text PRIMARY KEY,
    query text NOT NULL
);

INSERT INTO index_cases VALUES
('participants_email_normalized_uq', $q$
    SELECT id FROM participants WHERE lower(email) = 'demo-1@example.test'
$q$),
('accounts_single_fund_uq', $q$
    SELECT id FROM accounts WHERE account_type = 'FUND'
$q$),
('link_intake_accepted_uq', format($q$
    SELECT id FROM link_intake_records WHERE transfer_id = %s AND outcome = 'ACCEPTED'
$q$, (SELECT min(transfer_id) FROM link_intake_records WHERE outcome = 'ACCEPTED'))),
('items_available_value_idx', $q$
    SELECT id, exchange_value FROM items
    WHERE exchange_value BETWEEN 1090 AND 1120
      AND availability_status = 'AVAILABLE' AND moderation_status = 'APPROVED'
    ORDER BY exchange_value, id LIMIT 20
$q$),
('items_available_category_value_idx', $q$
    SELECT id, exchange_value FROM items
    WHERE category_id = 108 AND exchange_value BETWEEN 900 AND 1200
      AND availability_status = 'AVAILABLE' AND moderation_status = 'APPROVED'
    ORDER BY exchange_value, id LIMIT 25
$q$),
('items_owner_idx', $q$
    SELECT id, title FROM items WHERE owner_id = 400 ORDER BY id
$q$),
('wishes_active_category_queue_idx', $q$
    SELECT id, item_id, created_at FROM wishes
    WHERE status = 'ACTIVE' AND category_id = 108
    ORDER BY created_at, id LIMIT 20
$q$),
('wishes_active_target_queue_idx', format($q$
    SELECT id, item_id, created_at FROM wishes
    WHERE status = 'ACTIVE' AND target_item_id = %s
    ORDER BY created_at, id LIMIT 20
$q$, (SELECT target_item_id FROM wishes WHERE status='ACTIVE' AND target_item_id IS NOT NULL
      GROUP BY target_item_id ORDER BY count(*) DESC,target_item_id LIMIT 1))),
('wishes_item_idx', $q$
    SELECT id, status FROM wishes WHERE item_id = 1009 ORDER BY id
$q$),
('possible_links_desired_idx', $q$
    SELECT id, wish_id FROM possible_links WHERE desired_item_id = 25005
$q$),
('chain_links_possible_link_idx', $q$
    SELECT chain_id FROM chain_links WHERE possible_link_id = 25004
$q$),
('chain_participants_member_idx', $q$
    SELECT chain_id, decision_status FROM chain_participants
    WHERE participant_id = 16 AND decision_status = 'ACCEPTED' ORDER BY chain_id
$q$),
('item_reservations_chain_idx', $q$
    SELECT item_id FROM item_reservations WHERE chain_id = 1
$q$),
('exchange_chains_pending_deadline_idx', format($q$
    SELECT id FROM exchange_chains WHERE status = 'AWAITING_CONFIRMATION'
      AND confirmation_deadline <= %L::timestamptz
    ORDER BY confirmation_deadline, id LIMIT 20 FOR UPDATE SKIP LOCKED
$q$, (SELECT min(confirmation_deadline) + interval '3 hours'
      FROM exchange_chains WHERE status = 'AWAITING_CONFIRMATION'))),
('transfers_pickup_queue_idx', $q$
    SELECT id, item_id, recipient_id FROM transfers
    WHERE destination_pickup_point_id = 4 AND delivery_status = 'READY_FOR_PICKUP'
    ORDER BY id LIMIT 25
$q$),
('transfers_shipment_idx', format($q$
    SELECT id, item_id FROM transfers WHERE shipment_id = %s
$q$, (SELECT min(shipment_id) FROM transfers))),
('link_intake_latest_idx', format($q$
    SELECT id, outcome, inspected_at FROM link_intake_records WHERE transfer_id = %s
    ORDER BY inspected_at DESC, id DESC LIMIT 1
$q$, (SELECT min(transfer_id) FROM link_intake_records WHERE outcome = 'REJECTED'))),
('disputes_arbiter_queue_idx', $q$
    SELECT id, chain_id, opened_at FROM disputes
    WHERE responsible_arbiter_id = 9 AND status = 'IN_REVIEW'
    ORDER BY opened_at, id LIMIT 20
$q$),
('disputes_transfer_idx', format($q$
    SELECT id, status FROM disputes WHERE chain_id = %s AND transfer_id = %s
$q$, (SELECT chain_id FROM disputes WHERE transfer_id IS NOT NULL ORDER BY id LIMIT 1),
     (SELECT transfer_id FROM disputes WHERE transfer_id IS NOT NULL ORDER BY id LIMIT 1))),
('ledger_account_time_idx', $q$
    SELECT id, amount FROM ledger_entries
    WHERE account_id = (SELECT id FROM accounts WHERE account_type = 'FUND')
    ORDER BY created_at DESC, id DESC LIMIT 20
$q$),
('ledger_operation_idx', $q$
    SELECT id, amount, entry_type FROM ledger_entries
    WHERE operation_group_id = md5('seed-credit-17')::uuid
$q$),
('audit_entity_time_idx', $q$
    SELECT id, action_code FROM audit_log
    WHERE entity_type = 'items' AND entity_id = 1009 ORDER BY created_at DESC LIMIT 20
$q$);

-- Отдельные пробы для новых индексов. Не подменяем данные каталога ради
-- измерения FTS. Контрольная карточка 101 есть в обоих профилях генератора.
INSERT INTO index_cases VALUES
('items_catalog_search_idx', $q$
    SELECT id FROM items
    WHERE availability_status='AVAILABLE' AND moderation_status='APPROVED'
      AND to_tsvector('pg_catalog.russian'::regconfig,coalesce(title,'') || ' ' || coalesce(description,''))
          @@ plainto_tsquery('pg_catalog.russian'::regconfig,'куртка')
    ORDER BY id LIMIT 50
$q$);
-- Явное желание вещи 101 остаётся приоритетным. Вся проба откатывается.
INSERT INTO wishes(id,item_id,status) SELECT -15001,101,'ACTIVE'
WHERE NOT EXISTS (SELECT 1 FROM wishes WHERE item_id=101 AND category_id IS NULL AND status='ACTIVE');
INSERT INTO index_cases VALUES
('wishes_active_open_marker_uq', $q$
    SELECT id FROM wishes WHERE item_id=101 AND category_id IS NULL AND status='ACTIVE'
$q$);

CREATE FUNCTION pg_temp.measure_index_query(query text)
RETURNS TABLE (median_ms numeric, buffers bigint, plan jsonb)
LANGUAGE plpgsql AS $$
DECLARE
    explanation jsonb;
    samples numeric[] := ARRAY[]::numeric[];
BEGIN
    FOR run IN 1..13 LOOP
        EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON) ' || query INTO explanation;
        IF run > 2 THEN
            samples := array_append(samples, (explanation->0->>'Execution Time')::numeric);
        END IF;
    END LOOP;
    plan := explanation->0->'Plan';
    buffers := COALESCE((plan->>'Shared Hit Blocks')::bigint, 0)
             + COALESCE((plan->>'Shared Read Blocks')::bigint, 0);
    SELECT percentile_disc(0.5) WITHIN GROUP (ORDER BY elapsed) INTO median_ms
    FROM unnest(samples) AS sample(elapsed);
    RETURN NEXT;
END;
$$;

CREATE FUNCTION pg_temp.compare_index(index_name text, query text)
RETURNS TABLE (
    dataset_rows integer, buffers_with bigint, buffers_without bigint,
    ms_with numeric, ms_without numeric, used_with boolean,
    sort_with boolean, sort_without boolean, plan_with jsonb, plan_without jsonb
)
LANGUAGE plpgsql AS $$
DECLARE
    rows_with jsonb;
    rows_without jsonb;
    result_query text := 'SELECT jsonb_agg(to_jsonb(row_data) ORDER BY to_jsonb(row_data)) FROM (' || query || ') row_data';
BEGIN
    EXECUTE result_query INTO rows_with;
    IF rows_with IS NULL THEN
        RAISE EXCEPTION 'Пустая выборка для %. Нужен полный профиль приложения', index_name;
    END IF;
    SELECT m.median_ms, m.buffers, m.plan INTO ms_with, buffers_with, plan_with
    FROM pg_temp.measure_index_query(query) m;

    BEGIN
        EXECUTE format('DROP INDEX %I.%I', current_schema(), index_name);
        EXECUTE result_query INTO rows_without;
        SELECT m.median_ms, m.buffers, m.plan INTO ms_without, buffers_without, plan_without
        FROM pg_temp.measure_index_query(query) m;
        RAISE SQLSTATE 'Z0001'; -- Откатываем снятие индекса, сохраняя переменные замера.
    EXCEPTION WHEN SQLSTATE 'Z0001' THEN
        NULL;
    END;

    IF rows_with IS DISTINCT FROM rows_without THEN
        RAISE EXCEPTION 'Снятие индекса % изменило набор строк', index_name;
    END IF;
    dataset_rows := jsonb_array_length(rows_with);
    used_with := EXISTS (
        SELECT 1 FROM jsonb_path_query(plan_with, '$.**."Index Name"') e(name)
        WHERE e.name = to_jsonb(index_name)
    );
    sort_with := jsonb_path_exists(plan_with, '$.**."Node Type" ? (@ == "Sort" || @ == "Incremental Sort")');
    sort_without := jsonb_path_exists(plan_without, '$.**."Node Type" ? (@ == "Sort" || @ == "Incremental Sort")');
    RETURN NEXT;
END;
$$;

SELECT c.index_name, r.dataset_rows, r.buffers_with, r.buffers_without, r.ms_with, r.ms_without,
       r.used_with, r.sort_with, r.sort_without
FROM index_cases c
CROSS JOIN LATERAL pg_temp.compare_index(c.index_name, c.query) AS r
ORDER BY c.index_name;

CREATE FUNCTION pg_temp.check_unique_index(index_name text, duplicate_sql text)
RETURNS TABLE (error_with text, accepted_without boolean)
LANGUAGE plpgsql AS $$
DECLARE
    violation_name text;
BEGIN
    BEGIN
        EXECUTE duplicate_sql;
        RAISE EXCEPTION 'Индекс % пропустил повторную запись', index_name;
    EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS violation_name = CONSTRAINT_NAME;
        IF violation_name <> index_name THEN RAISE; END IF;
        error_with := SQLSTATE;
    END;

    BEGIN
        EXECUTE format('DROP INDEX %I.%I', current_schema(), index_name);
        EXECUTE duplicate_sql;
        accepted_without := true;
        RAISE SQLSTATE 'Z0001'; -- Откатываем снятие индекса и контрольную запись.
    EXCEPTION WHEN SQLSTATE 'Z0001' THEN
        NULL;
    END;
    RETURN NEXT;
END;
$$;

SELECT c.index_name, r.error_with, r.accepted_without
FROM (VALUES
    ('wishes_active_open_marker_uq', $q$
        INSERT INTO wishes(id,item_id,status) VALUES (-15002,101,'ACTIVE')
    $q$),
    ('participants_email_normalized_uq', $q$
        INSERT INTO participants (id, email, password_hash, full_name, status)
        VALUES (-1, 'DEMO-1@EXAMPLE.TEST', 'seed-no-login', 'Учебная проверка', 'ACTIVE')
    $q$),
    ('accounts_single_fund_uq', $q$
        INSERT INTO accounts (id, account_type, status) VALUES (-1, 'FUND', 'ACTIVE')
    $q$),
    ('link_intake_accepted_uq', $q$
        INSERT INTO link_intake_records (id, transfer_id, operator_id, outcome, observed_condition)
        SELECT -1, transfer_id, operator_id, 'ACCEPTED', observed_condition
        FROM link_intake_records WHERE outcome = 'ACCEPTED' ORDER BY id LIMIT 1
    $q$)
) AS c(index_name, duplicate_sql)
CROSS JOIN LATERAL pg_temp.check_unique_index(c.index_name, c.duplicate_sql) AS r
ORDER BY c.index_name;

ROLLBACK;
