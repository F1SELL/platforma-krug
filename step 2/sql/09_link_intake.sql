-- Подготовка схем, созданных до введения отдельных актов приёмки.
SELECT to_regclass('link_intake_records') IS NULL AS needs_legacy_intake \gset
\if :needs_legacy_intake
-- Separate operator intake at the source point from recipient acceptance.
ALTER TABLE chain_links ADD COLUMN IF NOT EXISTS intake_status VARCHAR(30) NOT NULL DEFAULT 'PENDING';
ALTER TABLE chain_links ADD COLUMN IF NOT EXISTS intake_decided_at TIMESTAMPTZ;
ALTER TABLE chain_links ADD COLUMN IF NOT EXISTS intake_condition VARCHAR(30);
ALTER TABLE chain_links ADD COLUMN IF NOT EXISTS intake_note TEXT;

-- Existing shipments already in motion were necessarily handed over earlier.
UPDATE chain_links cl
   SET intake_status = 'ACCEPTED',
       intake_decided_at = COALESCE(sh.departed_at, sh.arrived_at, CURRENT_TIMESTAMP),
       intake_condition = i.condition,
       intake_note = 'Перенесено из существующей перевозки'
  FROM shipments sh, items i
 WHERE cl.shipment_id = sh.id AND cl.item_id = i.id
   AND cl.intake_status = 'PENDING'
   AND sh.status IN ('IN_TRANSIT', 'ARRIVED');

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='chain_links_intake_status_ck') THEN
        ALTER TABLE chain_links ADD CONSTRAINT chain_links_intake_status_ck
            CHECK (intake_status IN ('PENDING','ACCEPTED','REJECTED'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='chain_links_intake_decision_ck') THEN
        ALTER TABLE chain_links ADD CONSTRAINT chain_links_intake_decision_ck
            CHECK ((intake_status='PENDING' AND intake_decided_at IS NULL)
                OR (intake_status<>'PENDING' AND intake_decided_at IS NOT NULL));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='chain_links_accepted_at_ck') THEN
        ALTER TABLE chain_links ADD CONSTRAINT chain_links_accepted_at_ck
            CHECK (accepted_at IS NULL OR acceptance_status='ACCEPTED');
    END IF;
END;
$$;
\endif
