-- Только на отдельной копии принятой схемы с данными до миграции.
-- psql -X -v krug_schema=<тестовая схема> -f 17_проверка_миграции_открытого_обмена.sql
-- Проверка намеренно применяет миграцию дважды; тестовую копию затем удалить.
\set ON_ERROR_STOP on
\if :{?krug_schema}
\else
\echo 'Pass -v krug_schema=<isolated test schema>'
SELECT 1/0;
\endif
SELECT pg_catalog.set_config('search_path', pg_catalog.format('%I, pg_catalog', :'krug_schema'), false);
SELECT current_schema()=:'krug_schema' AS correct_schema \gset
\if :correct_schema
\else
DO $$ BEGIN RAISE EXCEPTION 'Incorrect test schema'; END $$;
\endif

CREATE TEMP TABLE migration_wishes_before AS TABLE wishes;
CREATE TEMP TABLE migration_expected_markers AS
SELECT i.id FROM items i WHERE i.availability_status='AVAILABLE' AND i.moderation_status='APPROVED'
AND NOT EXISTS (SELECT 1 FROM wishes w WHERE w.item_id=i.id AND w.category_id IS NULL);
CREATE TEMP TABLE migration_links_before AS TABLE possible_links;
CREATE TEMP TABLE migration_chain_links_before AS TABLE chain_links;
CREATE TEMP TABLE migration_chains_before AS TABLE exchange_chains;
CREATE TEMP TABLE migration_participants_before AS TABLE chain_participants;
CREATE TEMP TABLE migration_reservations_before AS TABLE item_reservations;
CREATE TEMP TABLE migration_transfers_before AS TABLE transfers;
CREATE TEMP TABLE migration_accounts_before AS TABLE accounts;
CREATE TEMP TABLE migration_ledger_before AS TABLE ledger_entries;
CREATE TEMP TABLE migration_photos_before AS TABLE photos;
CREATE TEMP TABLE migration_users_before AS TABLE participants;

\ir 15_открытый_обмен.sql

DO $$
BEGIN
    IF EXISTS (TABLE migration_wishes_before EXCEPT TABLE wishes)
       OR EXISTS (SELECT 1 FROM migration_expected_markers e WHERE NOT EXISTS (
           SELECT 1 FROM wishes w WHERE w.item_id=e.id AND w.category_id IS NULL AND w.status='ACTIVE'))
       OR (SELECT count(*) FROM wishes) <> (SELECT count(*) FROM migration_wishes_before)
                                          + (SELECT count(*) FROM migration_expected_markers) THEN
        RAISE EXCEPTION 'Migration lost wishes or created unexpected markers';
    END IF;
END;
$$;

-- Повторное применение также должно сохранить явный opt-out участника.
UPDATE wishes SET status='CANCELLED' WHERE id = (
    SELECT w.id FROM wishes w JOIN migration_expected_markers e ON e.id=w.item_id
    WHERE w.category_id IS NULL AND w.status='ACTIVE' ORDER BY w.id LIMIT 1
);
CREATE TEMP TABLE migration_wishes_after AS TABLE wishes;

\ir 15_открытый_обмен.sql

DO $$
BEGIN
    IF EXISTS (TABLE migration_wishes_after EXCEPT TABLE wishes)
       OR EXISTS (TABLE wishes EXCEPT TABLE migration_wishes_after)
       OR EXISTS (TABLE migration_links_before EXCEPT TABLE possible_links)
       OR EXISTS (TABLE possible_links EXCEPT TABLE migration_links_before)
       OR EXISTS (TABLE migration_chain_links_before EXCEPT TABLE chain_links)
       OR EXISTS (TABLE chain_links EXCEPT TABLE migration_chain_links_before)
       OR EXISTS (TABLE migration_chains_before EXCEPT TABLE exchange_chains)
       OR EXISTS (TABLE exchange_chains EXCEPT TABLE migration_chains_before)
       OR EXISTS (TABLE migration_participants_before EXCEPT TABLE chain_participants)
       OR EXISTS (TABLE chain_participants EXCEPT TABLE migration_participants_before)
       OR EXISTS (TABLE migration_reservations_before EXCEPT TABLE item_reservations)
       OR EXISTS (TABLE item_reservations EXCEPT TABLE migration_reservations_before)
       OR EXISTS (TABLE migration_transfers_before EXCEPT TABLE transfers)
       OR EXISTS (TABLE transfers EXCEPT TABLE migration_transfers_before)
       OR EXISTS (TABLE migration_accounts_before EXCEPT TABLE accounts)
       OR EXISTS (TABLE accounts EXCEPT TABLE migration_accounts_before)
       OR EXISTS (TABLE migration_ledger_before EXCEPT TABLE ledger_entries)
       OR EXISTS (TABLE ledger_entries EXCEPT TABLE migration_ledger_before)
       OR EXISTS (TABLE migration_photos_before EXCEPT TABLE photos)
       OR EXISTS (TABLE photos EXCEPT TABLE migration_photos_before)
       OR EXISTS (TABLE migration_users_before EXCEPT TABLE participants)
       OR EXISTS (TABLE participants EXCEPT TABLE migration_users_before) THEN
        RAISE EXCEPTION 'Migration is not idempotent or modifies accepted data';
    END IF;
END;
$$;
