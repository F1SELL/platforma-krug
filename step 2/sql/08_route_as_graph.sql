-- Route links form a cycle or an open path through sender/recipient references.
-- No execution order is stored: links can be collected and transported in parallel.
-- Safe for fresh databases and for databases with either legacy sequence_number
-- or the later sparse position_key columns.
DROP INDEX IF EXISTS chain_links_version_status_idx;
DROP INDEX IF EXISTS chain_links_version_position_idx;

ALTER TABLE chain_participants DROP CONSTRAINT IF EXISTS chain_participants_sequence_ck;
ALTER TABLE chain_participants DROP CONSTRAINT IF EXISTS chain_participants_sequence_uq;
ALTER TABLE chain_participants DROP CONSTRAINT IF EXISTS chain_participants_position_ck;
ALTER TABLE chain_participants DROP CONSTRAINT IF EXISTS chain_participants_position_uq;
ALTER TABLE chain_participants DROP COLUMN IF EXISTS sequence_number;
ALTER TABLE chain_participants DROP COLUMN IF EXISTS position_key;

ALTER TABLE chain_links DROP CONSTRAINT IF EXISTS chain_links_sequence_ck;
ALTER TABLE chain_links DROP CONSTRAINT IF EXISTS chain_links_sequence_uq;
ALTER TABLE chain_links DROP CONSTRAINT IF EXISTS chain_links_position_ck;
ALTER TABLE chain_links DROP CONSTRAINT IF EXISTS chain_links_position_uq;
ALTER TABLE chain_links DROP COLUMN IF EXISTS sequence_number;
ALTER TABLE chain_links DROP COLUMN IF EXISTS position_key;

CREATE INDEX IF NOT EXISTS chain_links_version_id_idx
    ON chain_links(chain_version_id,id);

-- A cycle/path can have only one outgoing and one incoming transfer per actor.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='chain_links_sender_uq') THEN
        ALTER TABLE chain_links ADD CONSTRAINT chain_links_sender_uq UNIQUE(chain_version_id,sender_id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='chain_links_recipient_uq') THEN
        ALTER TABLE chain_links ADD CONSTRAINT chain_links_recipient_uq UNIQUE(chain_version_id,recipient_id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='chain_links_item_uq') THEN
        ALTER TABLE chain_links ADD CONSTRAINT chain_links_item_uq UNIQUE(chain_version_id,item_id);
    END IF;
END;
$$;
