-- Additive, idempotent upgrade for installations created before self-registration.
ALTER TABLE participants
    ADD COLUMN IF NOT EXISTS email_verified BOOLEAN NOT NULL DEFAULT TRUE;

CREATE UNIQUE INDEX IF NOT EXISTS participants_email_normalized_uq
    ON participants (lower(email));

CREATE TABLE IF NOT EXISTS participant_email_verifications (
    token_hash       CHAR(64) PRIMARY KEY,
    participant_id   INTEGER NOT NULL UNIQUE REFERENCES participants(id) ON DELETE CASCADE,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expires_at       TIMESTAMPTZ NOT NULL,
    consumed_at      TIMESTAMPTZ,
    CONSTRAINT email_verification_expiry_ck CHECK (expires_at > created_at)
);

CREATE INDEX IF NOT EXISTS participant_email_verifications_expiry_idx
    ON participant_email_verifications (expires_at)
    WHERE consumed_at IS NULL;

CREATE INDEX IF NOT EXISTS participants_unverified_created_idx
    ON participants (created_at) WHERE email_verified=FALSE;

-- Administrative account-link signals: indexed normalized contact and signup audit lookups.
CREATE INDEX IF NOT EXISTS participants_phone_normalized_idx
    ON participants ((regexp_replace(COALESCE(phone,''),'[^0-9]','','g')))
    WHERE phone IS NOT NULL;

CREATE INDEX IF NOT EXISTS audit_log_registration_participant_time_idx
    ON audit_log (participant_id,created_at)
    WHERE action_code='REGISTRATION_PENDING';
