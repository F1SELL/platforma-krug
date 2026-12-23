-- Only named KRUG routines. This changes their execution search_path, never
-- the PostgreSQL role, database default or any shared connection.
\set ON_ERROR_STOP on
\if :{?krug_schema}
\else
\echo 'Pass -v krug_schema=<existing KRUG schema>'
SELECT 1/0;
\endif

BEGIN;
SELECT set_config('search_path', format('%I, pg_catalog', :'krug_schema'), true);
SELECT current_schema()=:'krug_schema' AS correct_schema \gset
\if :correct_schema
\else
DO $$ BEGIN RAISE EXCEPTION 'Incorrect KRUG schema'; END $$;
\endif

ALTER FUNCTION :"krug_schema".krug_check_search_limits(numeric, integer)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".krug_live_exchange_edges(numeric, bigint)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".refresh_exchange_candidates(bigint, numeric)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".krug_cycle_rejections(bigint)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".krug_search_cycles_impl(bigint, numeric, integer, integer, boolean, boolean)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".krug_publish_cycle(bigint[], bigint[], numeric, integer, interval)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".krug_search_cycles(bigint, numeric, integer, integer, boolean)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".find_exchange_cycles(bigint, numeric, integer)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".propose_exchange(bigint, numeric, integer, interval)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".krug_cancel_pending_offer(bigint, text)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".krug_expire_locked_offer(bigint, timestamptz)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".record_exchange_decision(bigint, integer, boolean)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".expire_exchange_offers(integer)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER PROCEDURE :"krug_schema".record_transfer_intake(bigint, integer, text, boolean, text)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER PROCEDURE :"krug_schema".complete_exchange(bigint)
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".protect_matching_identity()
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".guard_chain_composition()
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".guard_chain_transition()
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".guard_transfer_identity()
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".guard_chain_participant()
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".lock_item_reservation_chain()
    SET search_path TO :"krug_schema", pg_catalog;
ALTER FUNCTION :"krug_schema".check_active_reservations()
    SET search_path TO :"krug_schema", pg_catalog;

COMMIT;
