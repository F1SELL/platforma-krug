-- После 01_schema.sql и 03_функции_обмена.sql.
BEGIN;

CREATE OR REPLACE PROCEDURE record_transfer_intake(
    p_transfer_id bigint,
    p_operator_id integer,
    p_observed_condition text,
    p_accepted boolean,
    p_note text DEFAULT NULL
)
LANGUAGE plpgsql AS $$
DECLARE
    v_role_id smallint;
    v_chain_id bigint;
    v_chain_status varchar(30);
    v_transfer transfers%ROWTYPE;
    v_existing link_intake_records%ROWTYPE;
    v_note text := nullif(btrim(p_note), '');
    v_outcome text;
BEGIN
    IF p_accepted IS NULL OR p_observed_condition IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Укажите решение и состояние вещи';
    END IF;

    SELECT r.id INTO v_role_id
    FROM participants p
    JOIN participant_roles pr ON pr.participant_id = p.id
    JOIN roles r ON r.id = pr.role_id
    WHERE p.id = p_operator_id AND p.status = 'ACTIVE' AND r.code = 'OPERATOR'
    FOR SHARE OF p, pr, r;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Приёмку оформляет действующий оператор';
    END IF;

    SELECT t.chain_id INTO v_chain_id FROM transfers t WHERE t.id = p_transfer_id;
    SELECT c.status INTO v_chain_status FROM exchange_chains c WHERE c.id = v_chain_id FOR UPDATE;
    SELECT * INTO v_transfer FROM transfers t WHERE t.id = p_transfer_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Передача % не найдена', p_transfer_id;
    END IF;

    SELECT * INTO v_existing
    FROM link_intake_records
    WHERE transfer_id = p_transfer_id AND outcome = 'ACCEPTED';
    IF FOUND THEN
        IF p_accepted AND ROW(v_existing.operator_id, v_existing.observed_condition, v_existing.note)
            IS NOT DISTINCT FROM ROW(p_operator_id, p_observed_condition, v_note) THEN
            RETURN;
        END IF;
        RAISE EXCEPTION 'У передачи уже есть успешный акт приёмки';
    END IF;

    IF v_chain_status NOT IN ('CONFIRMED', 'IN_PROGRESS') OR v_transfer.delivery_status <> 'NOT_STARTED' THEN
        RAISE EXCEPTION 'Приёмка доступна до отправки или выдачи вещи в согласованной цепочке';
    END IF;

    v_outcome := CASE WHEN p_accepted THEN 'ACCEPTED' ELSE 'REJECTED' END;
    INSERT INTO link_intake_records (transfer_id, operator_id, outcome, observed_condition, note)
    VALUES (p_transfer_id, p_operator_id, v_outcome, p_observed_condition, v_note);

    IF p_accepted AND v_chain_status = 'CONFIRMED' THEN
        UPDATE exchange_chains SET status = 'IN_PROGRESS' WHERE id = v_chain_id;
    END IF;

    IF p_accepted AND v_transfer.source_pickup_point_id = v_transfer.destination_pickup_point_id THEN
        UPDATE transfers SET delivery_status = 'READY_FOR_PICKUP' WHERE id = p_transfer_id;
    END IF;

    INSERT INTO audit_log (participant_id, role_id, action_code, entity_type, entity_id, result, details)
    VALUES (p_operator_id, v_role_id, 'TRANSFER_INTAKE', 'transfers', p_transfer_id, 'SUCCESS',
            jsonb_build_object('outcome', v_outcome, 'observed_condition', p_observed_condition));
END;
$$;

CREATE OR REPLACE PROCEDURE complete_exchange(p_chain_id bigint)
LANGUAGE plpgsql AS $$
DECLARE
    v_status varchar(30);
    v_expected bigint;
    v_transfers bigint;
    v_all_issued boolean;
    v_now timestamptz;
BEGIN
    SELECT status INTO v_status FROM exchange_chains WHERE id = p_chain_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Цепочка % не найдена', p_chain_id;
    END IF;
    IF v_status = 'COMPLETED' THEN
        RETURN;
    END IF;
    IF v_status <> 'IN_PROGRESS' THEN
        RAISE EXCEPTION 'Штатно завершить можно только цепочку в исполнении';
    END IF;

    -- Тот же порядок блокировок, что при приёмке: сначала цепочка, затем передачи.
    PERFORM id FROM transfers WHERE chain_id = p_chain_id ORDER BY id FOR UPDATE;

    SELECT count(*) INTO v_expected FROM chain_links WHERE chain_id = p_chain_id;
    SELECT count(*), bool_and(delivery_status = 'RECEIVED'
                             AND final_outcome IS NOT DISTINCT FROM 'COMPLETED'
                             AND NOT return_required)
    INTO v_transfers, v_all_issued
    FROM transfers WHERE chain_id = p_chain_id;
    IF v_transfers <> v_expected OR v_all_issued IS NOT TRUE THEN
        RAISE EXCEPTION 'Для закрытия все вещи должны быть выданы без ожидаемых возвратов';
    END IF;

    v_now := clock_timestamp();
    PERFORM i.id FROM items i JOIN transfers t ON t.item_id = i.id
    WHERE t.chain_id = p_chain_id ORDER BY i.id FOR UPDATE OF i;

    UPDATE items i SET availability_status = 'ARCHIVED', updated_at = v_now
    FROM transfers t
    WHERE t.chain_id = p_chain_id AND t.item_id = i.id AND i.availability_status <> 'ARCHIVED';

    -- В каждом опубликованном цикле у предлагаемой вещи ровно одно выбранное звено.
    UPDATE wishes w
    SET status = CASE WHEN w.id = e.wish_id THEN 'FULFILLED' ELSE 'CANCELLED' END
    FROM v_chain_links e
    WHERE e.chain_id = p_chain_id AND w.item_id = e.offered_item_id
      AND ((w.id = e.wish_id AND w.status <> 'FULFILLED')
           OR (w.id <> e.wish_id AND w.status = 'ACTIVE'));

    DELETE FROM item_reservations WHERE chain_id = p_chain_id;
    UPDATE exchange_chains SET status = 'COMPLETED', completed_at = v_now WHERE id = p_chain_id;
    INSERT INTO audit_log (action_code, entity_type, entity_id, result, details)
    VALUES ('EXCHANGE_COMPLETED', 'exchange_chains', p_chain_id, 'SUCCESS',
            jsonb_build_object('transfer_count', v_transfers));
END;
$$;

COMMIT;
