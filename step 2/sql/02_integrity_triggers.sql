-- Платформа «КРУГ». Проверки, которые нельзя выразить только ограничениями DDL.

CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at := CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$;

CREATE TRIGGER participants_set_updated_at_trg
BEFORE UPDATE ON participants
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();

CREATE TRIGGER items_set_updated_at_trg
BEFORE UPDATE ON items
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();

CREATE OR REPLACE FUNCTION check_ledger_operation_group()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_operation_group_id UUID;
    v_entries_count     INTEGER;
    v_debit_sum         NUMERIC(14, 2);
    v_credit_sum        NUMERIC(14, 2);
BEGIN
    v_operation_group_id := COALESCE(NEW.operation_group_id, OLD.operation_group_id);

    SELECT COUNT(*),
           COALESCE(SUM(amount) FILTER (WHERE entry_type = 'DEBIT'), 0),
           COALESCE(SUM(amount) FILTER (WHERE entry_type = 'CREDIT'), 0)
      INTO v_entries_count, v_debit_sum, v_credit_sum
      FROM ledger_entries
     WHERE operation_group_id = v_operation_group_id;

    IF v_entries_count < 2 OR v_debit_sum <> v_credit_sum THEN
        RAISE EXCEPTION
            'Операция % должна содержать минимум две сбалансированные проводки',
            v_operation_group_id;
    END IF;

    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER ledger_operation_group_balance_trg
AFTER INSERT OR UPDATE OR DELETE ON ledger_entries
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION check_ledger_operation_group();

CREATE OR REPLACE FUNCTION participant_has_role(
    p_participant_id INTEGER,
    p_role_code      VARCHAR
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
AS $$
    SELECT EXISTS (
        SELECT 1
          FROM participant_roles pr
          JOIN roles r ON r.id = pr.role_id
         WHERE pr.participant_id = p_participant_id
           AND r.code = p_role_code
    );
$$;

-- Preserve at least one active administrator even for direct SQL changes.
CREATE OR REPLACE FUNCTION prevent_last_administrator_revocation()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_role_code VARCHAR(30);
    v_other_active_admins INTEGER;
BEGIN
    SELECT code INTO v_role_code FROM roles WHERE id = OLD.role_id;
    IF v_role_code <> 'ADMINISTRATOR' THEN
        RETURN OLD;
    END IF;

    PERFORM pg_advisory_xact_lock(731249132);
    SELECT COUNT(DISTINCT pr.participant_id)
      INTO v_other_active_admins
      FROM participant_roles pr
      JOIN roles r ON r.id = pr.role_id
      JOIN participants p ON p.id = pr.participant_id
     WHERE r.code = 'ADMINISTRATOR'
       AND p.status = 'ACTIVE'
       AND pr.participant_id <> OLD.participant_id;

    IF v_other_active_admins = 0 THEN
        RAISE EXCEPTION 'Нельзя отозвать роль последнего активного администратора';
    END IF;
    RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS participant_roles_last_admin_trg ON participant_roles;
CREATE TRIGGER participant_roles_last_admin_trg
BEFORE DELETE ON participant_roles
FOR EACH ROW
EXECUTE FUNCTION prevent_last_administrator_revocation();

CREATE OR REPLACE FUNCTION check_arbiter_role()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.responsible_arbiter_id IS NOT NULL
       AND NOT participant_has_role(NEW.responsible_arbiter_id, 'ARBITER') THEN
        RAISE EXCEPTION 'Участник % не имеет роли ARBITER', NEW.responsible_arbiter_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER disputes_arbiter_role_trg
BEFORE INSERT OR UPDATE OF responsible_arbiter_id ON disputes
FOR EACH ROW
EXECUTE FUNCTION check_arbiter_role();

CREATE OR REPLACE FUNCTION check_appeal_vote_role()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NOT participant_has_role(NEW.arbiter_id, 'ARBITER') THEN
        RAISE EXCEPTION 'Участник % не имеет роли ARBITER', NEW.arbiter_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER appeal_votes_arbiter_role_trg
BEFORE INSERT OR UPDATE OF arbiter_id ON appeal_votes
FOR EACH ROW
EXECUTE FUNCTION check_appeal_vote_role();

CREATE OR REPLACE FUNCTION check_photo_owner_type()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.item_id IS NOT NULL AND NEW.photo_type <> 'ITEM' THEN
        RAISE EXCEPTION 'Фото вещи должно иметь тип ITEM';
    END IF;

    IF NEW.chain_link_id IS NOT NULL
       AND NEW.photo_type NOT IN ('ACCEPTANCE', 'DAMAGE') THEN
        RAISE EXCEPTION 'Фото звена цепочки должно иметь тип ACCEPTANCE или DAMAGE';
    END IF;

    IF NEW.dispute_id IS NOT NULL AND NEW.photo_type <> 'EVIDENCE' THEN
        RAISE EXCEPTION 'Фото спора должно иметь тип EVIDENCE';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER photos_owner_type_trg
BEFORE INSERT OR UPDATE ON photos
FOR EACH ROW
EXECUTE FUNCTION check_photo_owner_type();
