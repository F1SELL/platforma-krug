-- Safe additive upgrade for databases created before storage-fee tracking.
ALTER TABLE chain_links
    ADD COLUMN IF NOT EXISTS storage_charged_until TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS storage_fee_due NUMERIC(14, 2) NOT NULL DEFAULT 0;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conname='chain_links_storage_fee_due_ck'
           AND conrelid='chain_links'::regclass
    ) THEN
        ALTER TABLE chain_links
            ADD CONSTRAINT chain_links_storage_fee_due_ck CHECK (storage_fee_due >= 0);
    END IF;
END;
$$;
