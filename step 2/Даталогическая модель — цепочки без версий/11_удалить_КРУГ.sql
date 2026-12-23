-- Запуск: psql -X -d studs -v krug_schema=s467830 -f 11_удалить_КРУГ.sql
-- Без параметра krug_schema используем схему с именем логина PostgreSQL.
\set ON_ERROR_STOP on
\if :{?krug_schema}
\else
SELECT session_user AS krug_schema \gset
\endif

BEGIN;
SELECT pg_catalog.set_config(
    'krug.cleanup_namespace',
    pg_catalog.format('%I', :'krug_schema')::pg_catalog.regnamespace::oid::text,
    true
) AS cleanup_namespace \gset

-- Перед DROP проверяем признаки именно этой даталогической модели.
DO $$
DECLARE
    target_namespace oid := pg_catalog.current_setting('krug.cleanup_namespace')::oid;
    matching_names integer;
    unconfirmed_tables text;
BEGIN
    WITH expected(table_name, constraint_name) AS (VALUES
        ('pickup_points', 'pickup_points_storage_fee_ck'),
        ('participants', 'participants_rating_ck'),
        ('participant_email_verifications', 'email_verification_expiry_ck'),
        ('roles', 'roles_code_key'),
        ('participant_roles', 'participant_roles_role_id_fkey'),
        ('categories', 'categories_no_self_parent_ck'),
        ('items', 'items_publication_ck'),
        ('wishes', 'wishes_target_category_fk'),
        ('possible_links', 'possible_links_wish_item_uq'),
        ('exchange_chains', 'chains_result_ck'),
        ('chain_links', 'chain_links_possible_link_id_fkey'),
        ('chain_participants', 'chain_participants_decision_time_ck'),
        ('item_reservations', 'item_reservations_link_item_fk'),
        ('shipments', 'shipments_route_uq'),
        ('transfers', 'transfers_link_item_fk'),
        ('link_intake_records', 'link_intake_operator_details_ck'),
        ('accounts', 'accounts_type_owner_ck'),
        ('ledger_entries', 'ledger_entries_amount_ck'),
        ('disputes', 'disputes_appeal_parent_ck'),
        ('appeal_votes', 'appeal_votes_uq'),
        ('photos', 'photos_owner_ck'),
        ('audit_log', NULL)
    )
    SELECT count(c.oid),
           string_agg(e.table_name, ', ' ORDER BY e.table_name) FILTER (
               WHERE c.relkind IS DISTINCT FROM 'r'
                   OR CASE
                       WHEN e.constraint_name IS NULL THEN NOT EXISTS (
                           SELECT 1 FROM pg_catalog.pg_index i
                           JOIN pg_catalog.pg_class idx ON idx.oid = i.indexrelid
                           WHERE i.indrelid = c.oid AND idx.relname = 'audit_entity_time_idx'
                       )
                       ELSE NOT EXISTS (
                           SELECT 1 FROM pg_catalog.pg_constraint ck
                           WHERE ck.conrelid = c.oid AND ck.conname = e.constraint_name
                       )
                   END
           )
    INTO matching_names, unconfirmed_tables
    FROM expected e
    LEFT JOIN pg_catalog.pg_class c
        ON c.relnamespace = target_namespace AND c.relname = e.table_name;

    IF matching_names > 0 AND unconfirmed_tables IS NOT NULL THEN
        RAISE EXCEPTION 'Удаление остановлено: не подтверждены таблицы КРУГ: %', unconfirmed_tables;
    END IF;
    PERFORM pg_catalog.set_config('krug.cleanup_has_tables', (matching_names > 0)::text, true);
END
$$;
SELECT pg_catalog.current_setting('krug.cleanup_has_tables') AS krug_cleanup_has_tables \gset

\if :krug_cleanup_has_tables
DROP VIEW IF EXISTS :"krug_schema".v_chain_links RESTRICT;

-- Перечисляем таблицы вместе из-за внешних ключей между ними.
-- Индексы, триггеры и последовательности столбцов удалятся с их таблицами.
DROP TABLE IF EXISTS
    :"krug_schema".pickup_points,
    :"krug_schema".participants,
    :"krug_schema".participant_email_verifications,
    :"krug_schema".roles,
    :"krug_schema".participant_roles,
    :"krug_schema".categories,
    :"krug_schema".items,
    :"krug_schema".wishes,
    :"krug_schema".possible_links,
    :"krug_schema".exchange_chains,
    :"krug_schema".chain_links,
    :"krug_schema".chain_participants,
    :"krug_schema".item_reservations,
    :"krug_schema".shipments,
    :"krug_schema".transfers,
    :"krug_schema".link_intake_records,
    :"krug_schema".accounts,
    :"krug_schema".ledger_entries,
    :"krug_schema".disputes,
    :"krug_schema".appeal_votes,
    :"krug_schema".photos,
    :"krug_schema".audit_log
RESTRICT;

DROP PROCEDURE IF EXISTS
    :"krug_schema".record_transfer_intake(bigint, integer, text, boolean, text),
    :"krug_schema".complete_exchange(bigint)
RESTRICT;

DROP FUNCTION IF EXISTS
    :"krug_schema".refresh_exchange_candidates(bigint, numeric),
    :"krug_schema".find_exchange_cycles(bigint, numeric, integer),
    :"krug_schema".propose_exchange(bigint, numeric, integer, interval),
    :"krug_schema".record_exchange_decision(bigint, integer, boolean),
    :"krug_schema".expire_exchange_offers(integer),
    :"krug_schema".krug_check_search_limits(numeric, integer),
    :"krug_schema".krug_search_cycles(bigint, numeric, integer, integer, boolean),
    :"krug_schema".krug_cycle_rejections(bigint),
    :"krug_schema".krug_search_cycles_impl(bigint, numeric, integer, integer, boolean, boolean),
    :"krug_schema".krug_publish_cycle(bigint[], bigint[], numeric, integer, interval),
    :"krug_schema".krug_live_exchange_edges(numeric, bigint),
    :"krug_schema".krug_cancel_pending_offer(bigint, text),
    :"krug_schema".krug_expire_locked_offer(bigint, timestamptz),
    :"krug_schema".protect_matching_identity(),
    :"krug_schema".guard_chain_composition(),
    :"krug_schema".guard_chain_transition(),
    :"krug_schema".guard_transfer_identity(),
    :"krug_schema".guard_chain_participant(),
    :"krug_schema".lock_item_reservation_chain(),
    :"krug_schema".check_active_reservations()
RESTRICT;
\else
\echo В указанной схеме таблиц КРУГ нет.
\endif

COMMIT;
