-- Платформа «КРУГ». Критически важные операции предметной области.

CREATE OR REPLACE FUNCTION confirm_chain_participation(
    p_chain_version_id BIGINT,
    p_participant_id   INTEGER,
    p_decision         VARCHAR(30)
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_chain_id BIGINT;
    v_chain_type VARCHAR(20);
    v_payout NUMERIC(12,2);
    v_chain_status VARCHAR(30);
    v_is_current BOOLEAN;
    v_rematched_version BIGINT;
BEGIN
    IF p_decision NOT IN ('ACCEPTED', 'REJECTED') THEN
        RAISE EXCEPTION 'Недопустимое решение участника: %', p_decision;
    END IF;

    SELECT cv.chain_id,ec.chain_type,cv.total_compensation,ec.status,cv.is_current
      INTO v_chain_id,v_chain_type,v_payout,v_chain_status,v_is_current
      FROM chain_versions cv JOIN exchange_chains ec ON ec.id=cv.chain_id
     WHERE cv.id=p_chain_version_id FOR UPDATE OF ec;
    IF NOT FOUND OR v_chain_status<>'AWAITING_CONFIRMATION' OR NOT v_is_current THEN
        RAISE EXCEPTION 'Согласование этой цепочки уже завершено';
    END IF;

    UPDATE chain_participants
       SET decision_status = p_decision,
           decision_at = CURRENT_TIMESTAMP
     WHERE chain_version_id = p_chain_version_id
       AND participant_id = p_participant_id
       AND decision_status='PENDING';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Участник % не найден в версии цепочки %',
            p_participant_id, p_chain_version_id;
    END IF;

    IF p_decision = 'REJECTED' THEN
        UPDATE exchange_chains SET status = 'CANCELLED', cancel_reason = 'Отклонено участником'
         WHERE id = v_chain_id AND status IN ('FORMING','AWAITING_CONFIRMATION');
        UPDATE items SET availability_status = 'AVAILABLE'
         WHERE id IN (SELECT item_id FROM chain_links WHERE chain_version_id = p_chain_version_id)
           AND availability_status = 'RESERVED';
        UPDATE accounts a SET reserved_balance=GREATEST(0,a.reserved_balance-cp.hold_amount)
          FROM chain_participants cp
         WHERE cp.chain_version_id=p_chain_version_id AND cp.hold_status='RESERVED'
           AND a.participant_id=cp.participant_id;
        UPDATE chain_participants SET hold_status = 'RELEASED'
         WHERE chain_version_id = p_chain_version_id AND hold_status = 'RESERVED';
        IF v_chain_type='OPEN' THEN
            UPDATE accounts SET reserved_balance=GREATEST(0,reserved_balance-v_payout)
             WHERE account_type='FUND';
        END IF;
        v_rematched_version := replan_rejected_chain(v_chain_id,p_chain_version_id);
    ELSIF NOT EXISTS (SELECT 1 FROM chain_participants
                       WHERE chain_version_id = p_chain_version_id
                         AND decision_status <> 'ACCEPTED') THEN
        UPDATE exchange_chains SET status = 'CONFIRMED'
         WHERE id = v_chain_id AND status = 'AWAITING_CONFIRMATION';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION get_chain_progress(p_chain_version_id BIGINT)
RETURNS TABLE (
    total_participants INTEGER,
    accepted_participants INTEGER,
    completed_links INTEGER,
    total_links INTEGER,
    progress_percent NUMERIC(5, 2)
)
LANGUAGE sql
STABLE
AS $$
    WITH participant_stats AS (
        SELECT COUNT(*)::INTEGER AS total_participants,
               COUNT(*) FILTER (WHERE decision_status = 'ACCEPTED')::INTEGER
                   AS accepted_participants
          FROM chain_participants
         WHERE chain_version_id = p_chain_version_id
    ),
    link_stats AS (
        SELECT COUNT(*)::INTEGER AS total_links,
               COUNT(*) FILTER (WHERE final_outcome = 'COMPLETED')::INTEGER
                   AS completed_links
          FROM chain_links
         WHERE chain_version_id = p_chain_version_id
    )
    SELECT ps.total_participants,
           ps.accepted_participants,
           ls.completed_links,
           ls.total_links,
           CASE WHEN ls.total_links = 0 THEN 0
                ELSE ROUND(ls.completed_links::NUMERIC / ls.total_links * 100, 2)
           END
      FROM participant_stats ps
      CROSS JOIN link_stats ls;
$$;

CREATE OR REPLACE PROCEDURE complete_chain_link(
    p_chain_link_id BIGINT,
    p_outcome       VARCHAR(30)
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_item_id BIGINT;
    v_recipient_id INTEGER;
    v_chain_version_id BIGINT;
    v_chain_id BIGINT;
    v_chain_type VARCHAR(20);
    v_payout NUMERIC(12,2);
    v_fund_id INTEGER;
    v_final_sender INTEGER;
    v_fund_account BIGINT;
    v_participant_account BIGINT;
    v_operation UUID;
    v_existing_outcome VARCHAR(30);
    v_is_current BOOLEAN;
    v_credit_operation UUID;
BEGIN
    IF p_outcome NOT IN ('COMPLETED', 'RETURNED', 'COMPENSATED', 'CANCELLED') THEN
        RAISE EXCEPTION 'Недопустимый итог звена: %', p_outcome;
    END IF;

    SELECT cl.chain_version_id, cv.chain_id, ec.chain_type, cv.total_compensation, cl.final_outcome, cv.is_current
      INTO v_chain_version_id, v_chain_id, v_chain_type, v_payout, v_existing_outcome, v_is_current
      FROM chain_links cl
      JOIN chain_versions cv ON cv.id = cl.chain_version_id
      JOIN exchange_chains ec ON ec.id=cv.chain_id
     WHERE cl.id = p_chain_link_id
     FOR UPDATE OF cl;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Звено цепочки % не найдено', p_chain_link_id;
    END IF;
    IF NOT v_is_current THEN
        RAISE EXCEPTION 'Звено относится к предыдущей версии цепочки';
    END IF;
    IF v_existing_outcome IS NOT NULL THEN
        RAISE EXCEPTION 'Итог звена уже зафиксирован: %',v_existing_outcome;
    END IF;

    IF EXISTS (SELECT 1 FROM chain_participants
                WHERE chain_version_id = v_chain_version_id
                  AND decision_status <> 'ACCEPTED') THEN
        RAISE EXCEPTION 'Нельзя исполнять звено до согласия всех участников';
    END IF;

    IF p_outcome = 'COMPLETED' AND NOT EXISTS (
        SELECT 1 FROM chain_links
         WHERE id = p_chain_link_id
           AND acceptance_status = 'ACCEPTED'
           AND delivery_status = 'RECEIVED'
    ) THEN
        RAISE EXCEPTION 'Нельзя завершить звено до выдачи вещи и подтверждения получателем';
    END IF;

    UPDATE chain_links
       SET final_outcome = p_outcome,
           delivery_status = CASE
               WHEN p_outcome = 'COMPLETED' THEN 'RECEIVED'
               WHEN p_outcome = 'RETURNED' THEN 'FAILED'
               ELSE delivery_status
           END,
           acceptance_status = CASE
               WHEN p_outcome = 'COMPLETED' THEN 'ACCEPTED'
               ELSE acceptance_status
           END
     WHERE id = p_chain_link_id
     RETURNING item_id, recipient_id INTO v_item_id, v_recipient_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Звено цепочки % не найдено', p_chain_link_id;
    END IF;

    UPDATE items SET availability_status=CASE WHEN p_outcome='COMPLETED' THEN 'IN_EXCHANGE'
                                               ELSE 'AVAILABLE' END
     WHERE id=v_item_id;

    UPDATE exchange_chains
       SET status = 'IN_PROGRESS'
     WHERE id = v_chain_id AND status IN ('CONFIRMED', 'IN_PROGRESS');

    IF p_outcome<>'COMPLETED' THEN
        UPDATE exchange_chains SET status='CANCELLED',cancel_reason='Звено завершено исходом '||p_outcome
         WHERE id=v_chain_id AND status<>'COMPLETED';
        UPDATE items SET availability_status='AVAILABLE'
         WHERE id IN (SELECT item_id FROM chain_links WHERE chain_version_id=v_chain_version_id);
        UPDATE chain_participants SET hold_status='RELEASED'
         WHERE chain_version_id=v_chain_version_id AND hold_status='RESERVED';
        IF v_chain_type='OPEN' THEN
            UPDATE accounts SET reserved_balance=GREATEST(0,reserved_balance-v_payout)
             WHERE account_type='FUND';
        ELSE
            UPDATE accounts a SET reserved_balance=GREATEST(0,a.reserved_balance-cp.hold_amount)
              FROM chain_participants cp
             WHERE cp.chain_version_id=v_chain_version_id AND cp.hold_status='RESERVED'
               AND a.participant_id=cp.participant_id;
        END IF;
        RETURN;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM chain_links
                    WHERE chain_version_id = v_chain_version_id
                      AND final_outcome IS DISTINCT FROM 'COMPLETED') THEN
        IF v_chain_type='OPEN' AND v_payout>0 THEN
            SELECT id INTO v_fund_id FROM participants WHERE email='fund@krug.internal';
            SELECT sender_id INTO STRICT v_final_sender FROM chain_links
             WHERE chain_version_id=v_chain_version_id AND recipient_id=v_fund_id;
            SELECT id INTO v_fund_account FROM accounts WHERE account_type='FUND' AND status='ACTIVE' FOR UPDATE;
            SELECT id INTO v_participant_account FROM accounts
             WHERE participant_id=v_final_sender AND account_type='PARTICIPANT' AND status='ACTIVE' FOR UPDATE;
            IF v_fund_account IS NULL OR v_participant_account IS NULL THEN
                RAISE EXCEPTION 'Не найдены счета фонда или участника для расчёта';
            END IF;
            IF (SELECT balance FROM accounts WHERE id=v_fund_account)<v_payout THEN
                RAISE EXCEPTION 'На счёте фонда недостаточно баллов для расчёта';
            END IF;
            UPDATE accounts SET balance=balance-v_payout,
                                 reserved_balance=GREATEST(0,reserved_balance-v_payout)
             WHERE id=v_fund_account;
            UPDATE accounts SET balance=balance+v_payout WHERE id=v_participant_account;
            v_operation:=gen_random_uuid();
            INSERT INTO ledger_entries(operation_group_id,account_id,chain_version_id,entry_type,amount,description)
            VALUES(v_operation,v_fund_account,v_chain_version_id,'DEBIT',v_payout,'Выплата фонда за открытую цепочку'),
                  (v_operation,v_participant_account,v_chain_version_id,'CREDIT',v_payout,'Баллы участнику за передачу вещи фонду');
        ELSIF v_chain_type='CLOSED' AND v_payout>0 THEN
            SELECT id INTO v_fund_account FROM accounts WHERE account_type='FUND' AND status='ACTIVE' FOR UPDATE;
            v_operation:=gen_random_uuid();
            INSERT INTO ledger_entries(operation_group_id,account_id,chain_version_id,entry_type,amount,description)
            SELECT v_operation,a.id,v_chain_version_id,'DEBIT',cp.hold_amount,'Компенсация разницы ценности в цепочке'
              FROM chain_participants cp JOIN accounts a ON a.participant_id=cp.participant_id
             WHERE cp.chain_version_id=v_chain_version_id AND cp.hold_amount>0
            UNION ALL
            SELECT v_operation,v_fund_account,v_chain_version_id,'CREDIT',SUM(cp.hold_amount),'Получение компенсаций для расчёта цепочки'
              FROM chain_participants cp WHERE cp.chain_version_id=v_chain_version_id AND cp.hold_amount>0;
            UPDATE accounts a SET balance=a.balance-cp.hold_amount,
                                 reserved_balance=GREATEST(0,a.reserved_balance-cp.hold_amount)
              FROM chain_participants cp
             WHERE cp.chain_version_id=v_chain_version_id AND cp.hold_amount>0
               AND a.participant_id=cp.participant_id;
            v_credit_operation:=gen_random_uuid();
            INSERT INTO ledger_entries(operation_group_id,account_id,chain_version_id,entry_type,amount,description)
            SELECT v_credit_operation,v_fund_account,v_chain_version_id,'DEBIT',SUM(out_item.value-in_item.value),
                   'Распределение компенсаций участникам цепочки'
              FROM chain_participants cp
              JOIN LATERAL (SELECT COALESCE(i.moderated_value,i.declared_value) AS value
                              FROM chain_links cl JOIN items i ON i.id=cl.item_id
                             WHERE cl.chain_version_id=cp.chain_version_id AND cl.sender_id=cp.participant_id LIMIT 1) out_item ON TRUE
              JOIN LATERAL (SELECT COALESCE(i.moderated_value,i.declared_value) AS value
                              FROM chain_links cl JOIN items i ON i.id=cl.item_id
                             WHERE cl.chain_version_id=cp.chain_version_id AND cl.recipient_id=cp.participant_id LIMIT 1) in_item ON TRUE
             WHERE cp.chain_version_id=v_chain_version_id AND out_item.value>in_item.value
            UNION ALL
            SELECT v_credit_operation,a.id,v_chain_version_id,'CREDIT',out_item.value-in_item.value,
                   'Компенсация за передачу более ценной вещи'
              FROM chain_participants cp
              JOIN accounts a ON a.participant_id=cp.participant_id
              JOIN LATERAL (SELECT COALESCE(i.moderated_value,i.declared_value) AS value
                              FROM chain_links cl JOIN items i ON i.id=cl.item_id
                             WHERE cl.chain_version_id=cp.chain_version_id AND cl.sender_id=cp.participant_id LIMIT 1) out_item ON TRUE
              JOIN LATERAL (SELECT COALESCE(i.moderated_value,i.declared_value) AS value
                              FROM chain_links cl JOIN items i ON i.id=cl.item_id
                             WHERE cl.chain_version_id=cp.chain_version_id AND cl.recipient_id=cp.participant_id LIMIT 1) in_item ON TRUE
             WHERE cp.chain_version_id=v_chain_version_id AND out_item.value>in_item.value;
            UPDATE accounts a SET balance=a.balance+out_item.value-in_item.value
              FROM chain_participants cp
              JOIN LATERAL (SELECT COALESCE(i.moderated_value,i.declared_value) AS value
                              FROM chain_links cl JOIN items i ON i.id=cl.item_id
                             WHERE cl.chain_version_id=cp.chain_version_id AND cl.sender_id=cp.participant_id LIMIT 1) out_item ON TRUE
              JOIN LATERAL (SELECT COALESCE(i.moderated_value,i.declared_value) AS value
                              FROM chain_links cl JOIN items i ON i.id=cl.item_id
                             WHERE cl.chain_version_id=cp.chain_version_id AND cl.recipient_id=cp.participant_id LIMIT 1) in_item ON TRUE
             WHERE cp.chain_version_id=v_chain_version_id AND out_item.value>in_item.value
               AND a.participant_id=cp.participant_id;
        END IF;
        UPDATE items i SET owner_id=cl.recipient_id,availability_status='AVAILABLE'
          FROM chain_links cl
         WHERE cl.chain_version_id=v_chain_version_id AND i.id=cl.item_id;
        UPDATE exchange_chains
           SET status = 'COMPLETED', completed_at = CURRENT_TIMESTAMP
         WHERE id = v_chain_id;
        UPDATE items
           SET availability_status = 'AVAILABLE'
         WHERE id IN (SELECT item_id FROM chain_links
                       WHERE chain_version_id = v_chain_version_id);
        UPDATE chain_participants
           SET hold_status = CASE WHEN hold_status = 'RESERVED' THEN 'RELEASED' ELSE hold_status END
         WHERE chain_version_id = v_chain_version_id;
        UPDATE participants p SET rating=LEAST(5,p.rating+0.05),updated_at=CURRENT_TIMESTAMP
          FROM chain_participants cp
         WHERE cp.chain_version_id=v_chain_version_id AND p.id=cp.participant_id;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION record_link_intake(
    p_chain_link_id BIGINT,
    p_operator_id INTEGER,
    p_status VARCHAR(30),
    p_condition VARCHAR(30),
    p_note TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_current BOOLEAN;
    v_chain_status VARCHAR(30);
    v_shipment_status VARCHAR(30);
BEGIN
    IF p_operator_id IS NULL OR NOT (participant_has_role(p_operator_id,'OPERATOR')
            OR participant_has_role(p_operator_id,'ADMINISTRATOR')) THEN
        RAISE EXCEPTION 'Приёмку выполняет только оператор или администратор';
    END IF;
    IF p_status IS NULL OR p_status NOT IN ('ACCEPTED','REJECTED') THEN
        RAISE EXCEPTION 'Недопустимое решение о приёмке';
    END IF;
    IF p_condition IS NULL OR p_condition NOT IN ('NEW','GOOD','USED','DAMAGED') THEN
        RAISE EXCEPTION 'Недопустимое фактическое состояние вещи';
    END IF;
    IF p_status='REJECTED' AND NULLIF(trim(COALESCE(p_note,'')),'') IS NULL THEN
        RAISE EXCEPTION 'При отказе в приёмке укажите причину';
    END IF;
    -- Тот же порядок блокировок, что и при отправке перевозки.
    SELECT sh.status INTO v_shipment_status
      FROM shipments sh JOIN chain_links cl ON cl.shipment_id = sh.id
     WHERE cl.id = p_chain_link_id
     FOR UPDATE OF sh;

    SELECT cv.is_current, ec.status INTO v_current, v_chain_status
      FROM chain_links cl
      JOIN chain_versions cv ON cv.id=cl.chain_version_id
      JOIN exchange_chains ec ON ec.id=cv.chain_id
     WHERE cl.id = p_chain_link_id
     FOR UPDATE OF cl;
    IF NOT FOUND OR NOT v_current OR v_chain_status NOT IN ('CONFIRMED','IN_PROGRESS')
       OR v_shipment_status IS DISTINCT FROM 'PLANNED'
       OR EXISTS (
            SELECT 1 FROM link_intake_records
             WHERE chain_link_id = p_chain_link_id AND outcome = 'ACCEPTED'
       ) THEN
        RAISE EXCEPTION 'Вещь сейчас недоступна для приёмки';
    END IF;
    INSERT INTO link_intake_records (chain_link_id, operator_id, outcome, observed_condition, note)
    VALUES (p_chain_link_id, p_operator_id, p_status, p_condition, NULLIF(trim(p_note), ''));
END;
$$;

CREATE OR REPLACE FUNCTION update_shipment_status(
    p_shipment_id BIGINT,
    p_status VARCHAR(30),
    p_incident TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_old_status VARCHAR(30);
    v_chain_link_id BIGINT;
BEGIN
    SELECT status INTO v_old_status
      FROM shipments WHERE id = p_shipment_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Перевозка % не найдена', p_shipment_id;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM chain_links cl
        JOIN chain_versions cv ON cv.id=cl.chain_version_id
         WHERE cl.shipment_id=p_shipment_id AND cv.is_current
    ) THEN
        RAISE EXCEPTION 'Перевозка относится к предыдущей версии цепочки';
    END IF;

    IF NOT ((v_old_status = 'PLANNED' AND p_status IN ('IN_TRANSIT','CANCELLED','INCIDENT'))
         OR (v_old_status = 'IN_TRANSIT' AND p_status IN ('ARRIVED','INCIDENT'))
         OR (v_old_status = 'INCIDENT' AND p_status IN ('IN_TRANSIT','CANCELLED'))) THEN
        RAISE EXCEPTION 'Недопустимый переход перевозки: % -> %', v_old_status, p_status;
    END IF;
    IF p_status='IN_TRANSIT' AND EXISTS(
        SELECT 1 FROM chain_links cl JOIN chain_participants cp
          ON cp.chain_version_id=cl.chain_version_id
         WHERE cl.shipment_id=p_shipment_id AND cp.decision_status<>'ACCEPTED') THEN
        RAISE EXCEPTION 'Нельзя отправить вещи до согласия всех участников цепочки';
    END IF;
    IF p_status='IN_TRANSIT' AND EXISTS(
        SELECT 1 FROM chain_links cl
         WHERE cl.chain_version_id IN (
            SELECT chain_version_id FROM chain_links WHERE shipment_id=p_shipment_id
         ) AND NOT EXISTS (
            SELECT 1 FROM link_intake_records ir
             WHERE ir.chain_link_id = cl.id AND ir.outcome = 'ACCEPTED'
         )
    ) THEN
        RAISE EXCEPTION 'Нельзя отправить вещи до приёмки всех вещей текущей версии';
    END IF;

    UPDATE shipments
       SET status = p_status,
           departed_at = CASE WHEN p_status = 'IN_TRANSIT' AND departed_at IS NULL
                              THEN CURRENT_TIMESTAMP ELSE departed_at END,
           arrived_at = CASE WHEN p_status = 'ARRIVED' THEN CURRENT_TIMESTAMP ELSE arrived_at END,
           incident_description = CASE WHEN p_status = 'INCIDENT' THEN NULLIF(p_incident,'')
                                       ELSE incident_description END
     WHERE id = p_shipment_id;

    IF p_status = 'IN_TRANSIT' THEN
        UPDATE chain_links
           SET delivery_status = 'IN_TRANSIT',
               storage_charged_until = NULL
         WHERE shipment_id = p_shipment_id;
    ELSIF p_status = 'ARRIVED' THEN
        UPDATE chain_links
           SET delivery_status = 'READY_FOR_PICKUP',
               delivery_code = upper(substr(md5(random()::text || clock_timestamp()::text),1,8)),
               code_expires_at = CURRENT_TIMESTAMP + INTERVAL '5 days',
               storage_charged_until = CURRENT_TIMESTAMP
         WHERE shipment_id = p_shipment_id;
        UPDATE chain_links
           SET acceptance_status='ACCEPTED',accepted_at=CURRENT_TIMESTAMP,
               accepted_condition=(SELECT condition FROM items WHERE id=chain_links.item_id),
               delivery_status='RECEIVED'
         WHERE shipment_id=p_shipment_id
           AND recipient_id=(SELECT id FROM participants WHERE email='fund@krug.internal');
        FOR v_chain_link_id IN
            SELECT id FROM chain_links WHERE shipment_id=p_shipment_id
              AND recipient_id=(SELECT id FROM participants WHERE email='fund@krug.internal')
        LOOP
            CALL complete_chain_link(v_chain_link_id,'COMPLETED');
        END LOOP;
    ELSIF p_status = 'INCIDENT' THEN
        UPDATE chain_links SET delivery_status = 'FAILED'
         WHERE shipment_id = p_shipment_id;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION confirm_delivery_code(
    p_chain_link_id BIGINT,
    p_recipient_id INTEGER,
    p_delivery_code VARCHAR(80),
    p_condition VARCHAR(30)
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM charge_pickup_storage();
    IF p_condition NOT IN ('NEW','GOOD','USED','DAMAGED') THEN
        RAISE EXCEPTION 'Недопустимое состояние вещи';
    END IF;
    UPDATE chain_links
       SET acceptance_status = 'ACCEPTED', accepted_at = CURRENT_TIMESTAMP,
           accepted_condition = p_condition, delivery_status = 'RECEIVED'
     WHERE id = p_chain_link_id
       AND recipient_id = p_recipient_id
       AND delivery_status = 'READY_FOR_PICKUP'
       AND delivery_code = upper(trim(p_delivery_code))
       AND code_expires_at > CURRENT_TIMESTAMP;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Код выдачи неверен, просрочен или звено недоступно получателю';
    END IF;
    CALL complete_chain_link(p_chain_link_id, 'COMPLETED');
END;
$$;

CREATE OR REPLACE FUNCTION open_dispute(
    p_chain_version_id BIGINT,
    p_chain_link_id    BIGINT,
    p_opened_by        INTEGER,
    p_reason           VARCHAR(200),
    p_description      TEXT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_dispute_id BIGINT;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM chain_links
                    WHERE id = p_chain_link_id
                      AND chain_version_id = p_chain_version_id) THEN
        RAISE EXCEPTION 'Звено % не относится к версии цепочки %',
            p_chain_link_id, p_chain_version_id;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM chain_participants
                    WHERE chain_version_id = p_chain_version_id
                      AND participant_id = p_opened_by) THEN
        RAISE EXCEPTION 'Подать претензию может только участник этой версии цепочки';
    END IF;
    INSERT INTO disputes (
        chain_version_id, chain_link_id, opened_by, dispute_type,
        status, reason, description
    )
    VALUES (
        p_chain_version_id, p_chain_link_id, p_opened_by, 'CLAIM',
        'OPEN', p_reason, p_description
    )
    RETURNING id INTO v_dispute_id;

    RETURN v_dispute_id;
END;
$$;

CREATE OR REPLACE FUNCTION refuse_delivery_code(
    p_chain_link_id BIGINT,
    p_recipient_id INTEGER,
    p_delivery_code VARCHAR(80),
    p_reason VARCHAR(200),
    p_description TEXT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_chain_version_id BIGINT;
    v_dispute_id BIGINT;
BEGIN
    IF NULLIF(trim(COALESCE(p_reason,'')),'') IS NULL THEN
        RAISE EXCEPTION 'Укажите причину отказа';
    END IF;
    SELECT cl.chain_version_id INTO v_chain_version_id
      FROM chain_links cl
      JOIN chain_versions cv ON cv.id=cl.chain_version_id
     WHERE cl.id=p_chain_link_id
       AND cl.recipient_id=p_recipient_id
       AND cv.is_current
       AND cl.delivery_status='READY_FOR_PICKUP'
       AND cl.acceptance_status='PENDING'
       AND cl.delivery_code=upper(trim(p_delivery_code))
       AND cl.code_expires_at>CURRENT_TIMESTAMP
     FOR UPDATE OF cl;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Код неверен, просрочен или выдача уже завершена';
    END IF;
    v_dispute_id := open_dispute(v_chain_version_id,p_chain_link_id,
                                 p_recipient_id,p_reason,p_description);
    UPDATE chain_links
       SET acceptance_status='REJECTED',
           accepted_at=NULL,
           delivery_status='FAILED',
           delivery_code=NULL,
           code_expires_at=NULL
     WHERE id=p_chain_link_id;
    RETURN v_dispute_id;
END;
$$;

CREATE OR REPLACE PROCEDURE resolve_dispute(
    p_dispute_id BIGINT,
    p_arbiter_id INTEGER,
    p_decision TEXT,
    p_outcome VARCHAR(50),
    p_compensation NUMERIC(12,2)
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_claimant_id INTEGER;
    v_chain_version_id BIGINT;
    v_fund_account_id BIGINT;
    v_claimant_account_id BIGINT;
    v_fund_available NUMERIC(14,2);
    v_operation_id UUID;
BEGIN
    IF NOT participant_has_role(p_arbiter_id, 'ARBITER') THEN
        RAISE EXCEPTION 'Решение может вынести только арбитр';
    END IF;
    IF p_compensation IS NULL OR p_compensation < 0 THEN
        RAISE EXCEPTION 'Компенсация должна быть задана и не может быть отрицательной';
    END IF;
    SELECT opened_by,chain_version_id INTO v_claimant_id,v_chain_version_id
      FROM disputes WHERE id=p_dispute_id AND dispute_type<>'APPEAL'
        AND status IN ('OPEN','IN_REVIEW') FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Спор не найден или уже закрыт';
    END IF;
    UPDATE disputes
       SET status = 'RESOLVED', responsible_arbiter_id = p_arbiter_id,
           decision_text = p_decision, outcome = p_outcome,
           compensation_amount = p_compensation, resolved_at = CURRENT_TIMESTAMP
     WHERE id = p_dispute_id AND status IN ('OPEN', 'IN_REVIEW');
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Спор не найден или уже закрыт';
    END IF;
    IF p_compensation>0 THEN
        PERFORM id FROM accounts
         WHERE status='ACTIVE' AND (account_type='FUND' OR participant_id=v_claimant_id)
         ORDER BY id FOR UPDATE;
        SELECT id,balance-reserved_balance INTO v_fund_account_id,v_fund_available
          FROM accounts WHERE account_type='FUND' AND status='ACTIVE';
        SELECT id INTO v_claimant_account_id FROM accounts
         WHERE participant_id=v_claimant_id AND account_type='PARTICIPANT' AND status='ACTIVE';
        IF v_fund_account_id IS NULL OR v_claimant_account_id IS NULL THEN
            RAISE EXCEPTION 'Не найдены активные счета фонда или заявителя';
        END IF;
        IF v_fund_available<p_compensation THEN
            RAISE EXCEPTION 'Недостаточно свободных баллов фонда для компенсации';
        END IF;
        UPDATE accounts SET balance=balance-p_compensation WHERE id=v_fund_account_id;
        UPDATE accounts SET balance=balance+p_compensation WHERE id=v_claimant_account_id;
        v_operation_id:=gen_random_uuid();
        INSERT INTO ledger_entries(operation_group_id,account_id,chain_version_id,entry_type,amount,description)
        VALUES(v_operation_id,v_fund_account_id,v_chain_version_id,'DEBIT',p_compensation,
               'Компенсация заявителю по решению арбитра'),
              (v_operation_id,v_claimant_account_id,v_chain_version_id,'CREDIT',p_compensation,
               'Компенсация по решению арбитра');
    END IF;
END;
$$;

-- A participant may appeal a resolved claim once. The appeal is a child
-- dispute so the original arbiter's decision remains part of the history.
CREATE OR REPLACE FUNCTION file_appeal(
    p_dispute_id BIGINT,
    p_opened_by INTEGER,
    p_reason VARCHAR(200),
    p_description TEXT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_appeal_id BIGINT;
    v_parent disputes%ROWTYPE;
BEGIN
    SELECT * INTO v_parent FROM disputes WHERE id = p_dispute_id FOR UPDATE;
    IF NOT FOUND OR v_parent.status NOT IN ('RESOLVED','REJECTED') THEN
        RAISE EXCEPTION 'Обжаловать можно только завершённое решение';
    END IF;
    IF v_parent.opened_by <> p_opened_by THEN
        RAISE EXCEPTION 'Подать апелляцию может только заявитель спора';
    END IF;
    IF EXISTS (SELECT 1 FROM disputes WHERE parent_dispute_id=p_dispute_id) THEN
        RAISE EXCEPTION 'Апелляция по этому спору уже зарегистрирована';
    END IF;
    INSERT INTO disputes(chain_version_id,chain_link_id,opened_by,parent_dispute_id,
                         dispute_type,status,reason,description)
    VALUES(v_parent.chain_version_id,v_parent.chain_link_id,p_opened_by,p_dispute_id,
           'APPEAL','IN_REVIEW',p_reason,p_description)
    RETURNING id INTO v_appeal_id;
    RETURN v_appeal_id;
END;
$$;

-- Three independent arbiters decide an appeal by majority vote.
CREATE OR REPLACE FUNCTION cast_appeal_vote(
    p_dispute_id BIGINT,
    p_arbiter_id INTEGER,
    p_decision VARCHAR(30),
    p_comment TEXT DEFAULT NULL
)
RETURNS VARCHAR(30)
LANGUAGE plpgsql
AS $$
DECLARE
    v_appeal disputes%ROWTYPE;
    v_original_arbiter INTEGER;
    v_vote_count INTEGER;
    v_result VARCHAR(30);
BEGIN
    IF p_decision NOT IN ('UPHOLD','REVERSE','PARTIAL') THEN
        RAISE EXCEPTION 'Недопустимый голос по апелляции';
    END IF;
    IF NOT participant_has_role(p_arbiter_id,'ARBITER') THEN
        RAISE EXCEPTION 'Голосовать может только арбитр';
    END IF;
    SELECT * INTO v_appeal FROM disputes WHERE id=p_dispute_id FOR UPDATE;
    IF NOT FOUND OR v_appeal.dispute_type <> 'APPEAL' OR v_appeal.status <> 'IN_REVIEW' THEN
        RAISE EXCEPTION 'Апелляция не найдена или уже завершена';
    END IF;
    SELECT responsible_arbiter_id INTO v_original_arbiter
      FROM disputes WHERE id=v_appeal.parent_dispute_id;
    IF p_arbiter_id IN (v_appeal.opened_by,COALESCE(v_original_arbiter,-1)) THEN
        RAISE EXCEPTION 'Заявитель и первоначальный арбитр не могут голосовать';
    END IF;
    IF (SELECT COUNT(*) FROM appeal_votes WHERE dispute_id=p_dispute_id) >= 3 THEN
        RAISE EXCEPTION 'Собрано необходимое количество голосов';
    END IF;
    INSERT INTO appeal_votes(dispute_id,arbiter_id,decision,comment)
    VALUES(p_dispute_id,p_arbiter_id,p_decision,p_comment);
    SELECT COUNT(*) INTO v_vote_count FROM appeal_votes WHERE dispute_id=p_dispute_id;
    IF v_vote_count < 3 THEN RETURN NULL; END IF;

    SELECT decision INTO v_result
      FROM appeal_votes
     WHERE dispute_id=p_dispute_id
     GROUP BY decision
     ORDER BY COUNT(*) DESC, decision
     LIMIT 1;
    UPDATE disputes
       SET status='RESOLVED', outcome=v_result,
           decision_text='Результат апелляции определён большинством из трёх арбитров: '||v_result,
           resolved_at=CURRENT_TIMESTAMP
     WHERE id=p_dispute_id;
    RETURN v_result;
END;
$$;

-- Finds and atomically creates a closed cycle with 2..8 distinct participants.
CREATE OR REPLACE FUNCTION build_exchange_cycle()
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_item_ids BIGINT[];
    v_owner_ids INTEGER[];
    v_point_ids INTEGER[];
    v_count INTEGER;
    v_index INTEGER;
    v_sender_index INTEGER;
    v_hold NUMERIC(12,2);
    v_total_compensation NUMERIC(12,2):=0;
    chain_id BIGINT;
    version_id BIGINT;
    ship_id BIGINT;
BEGIN
    WITH RECURSIVE eligible AS (
        SELECT i.id AS item_id, i.owner_id, i.category_id, i.condition,
               COALESCE(i.moderated_value,i.declared_value) AS value,
               p.default_pickup_point_id AS point_id,
               w.category_id AS desired_category, w.desired_condition,
               w.min_value, w.max_value, w.city
          FROM items i
          JOIN wishes w ON w.item_id=i.id AND w.status='ACTIVE'
          JOIN participants p ON p.id=i.owner_id AND p.status='ACTIVE'
         WHERE i.moderation_status='APPROVED'
           AND i.availability_status='AVAILABLE'
           AND p.default_pickup_point_id IS NOT NULL
           AND NOT EXISTS (
               SELECT 1 FROM chain_links cl
               JOIN chain_versions cv ON cv.id=cl.chain_version_id
               JOIN exchange_chains ec ON ec.id=cv.chain_id
                WHERE cl.item_id=i.id AND cv.is_current
                  AND ec.status IN ('FORMING','AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS')
           )
           AND NOT EXISTS (
               SELECT 1 FROM chain_links rejected_link
               JOIN chain_versions rejected_version ON rejected_version.id=rejected_link.chain_version_id
               JOIN chain_participants rejected_cp ON rejected_cp.chain_version_id=rejected_version.id
                WHERE rejected_link.item_id=i.id
                  AND rejected_cp.decision_status='REJECTED'
                  AND rejected_cp.decision_at>CURRENT_TIMESTAMP-INTERVAL '24 hours'
           )
    ), edges AS (
        SELECT src.item_id AS from_item, src.owner_id AS from_owner, src.point_id AS from_point,
               dst.item_id AS to_item, dst.owner_id AS to_owner, dst.point_id AS to_point
          FROM eligible src
          JOIN eligible dst ON dst.category_id=src.desired_category
         WHERE dst.item_id<>src.item_id AND dst.owner_id<>src.owner_id
           AND dst.point_id<>src.point_id
           AND (src.min_value IS NULL OR dst.value>=src.min_value)
           AND (src.max_value IS NULL OR dst.value<=src.max_value)
           AND (src.desired_condition IS NULL OR dst.condition=src.desired_condition)
           AND (src.city IS NULL OR EXISTS
                (SELECT 1 FROM pickup_points pp WHERE pp.id=dst.point_id AND pp.city=src.city))
    ), walks AS (
        SELECT e.from_item AS start_item, e.to_item AS current_item,
               ARRAY[e.from_item,e.to_item]::BIGINT[] AS item_path,
               ARRAY[e.from_owner,e.to_owner]::INTEGER[] AS owner_path,
               ARRAY[e.from_point,e.to_point]::INTEGER[] AS point_path,
               2 AS node_count
          FROM edges e
        UNION ALL
        SELECT w.start_item, e.to_item,
               w.item_path || e.to_item, w.owner_path || e.to_owner,
               w.point_path || e.to_point, w.node_count+1
          FROM walks w
          JOIN edges e ON e.from_item=w.current_item
         WHERE w.current_item<>w.start_item
           AND w.node_count<9
           AND (e.to_item=w.start_item OR NOT e.to_item=ANY(w.item_path))
           AND (e.to_item=w.start_item OR NOT e.to_owner=ANY(w.owner_path))
    )
    SELECT item_path, owner_path, point_path
      INTO v_item_ids, v_owner_ids, v_point_ids
      FROM walks
     WHERE current_item=start_item AND node_count BETWEEN 3 AND 9
     ORDER BY node_count, item_path
     LIMIT 1;

    IF v_item_ids IS NULL THEN
        RAISE EXCEPTION 'Не найден замкнутый цикл из 2–8 доступных участников по активным желаниям';
    END IF;
    v_count := cardinality(v_item_ids)-1;

    FOR v_index IN 1..v_count LOOP
        v_sender_index:=v_index+1;
        IF v_sender_index>v_count THEN v_sender_index:=1; END IF;
        SELECT GREATEST(0,COALESCE(received.moderated_value,received.declared_value)
                          -COALESCE(given.moderated_value,given.declared_value))
          INTO v_hold
          FROM items given CROSS JOIN items received
         WHERE given.id=v_item_ids[v_index] AND received.id=v_item_ids[v_sender_index];
        v_total_compensation:=v_total_compensation+v_hold;
        IF v_hold>0 AND NOT EXISTS(
            SELECT 1 FROM accounts a WHERE a.participant_id=v_owner_ids[v_index]
              AND a.account_type='PARTICIPANT' AND a.status='ACTIVE'
              AND a.balance-a.reserved_balance>=v_hold) THEN
            RAISE EXCEPTION 'У участника % недостаточно свободных баллов для компенсации',v_owner_ids[v_index];
        END IF;
    END LOOP;

    PERFORM 1 FROM items WHERE id=ANY(v_item_ids)
     ORDER BY id FOR UPDATE;
    IF EXISTS (SELECT 1 FROM items WHERE id=ANY(v_item_ids)
                AND (availability_status<>'AVAILABLE' OR moderation_status<>'APPROVED')) THEN
        RAISE EXCEPTION 'Одна из вещей уже зарезервирована или снята с публикации';
    END IF;

    INSERT INTO exchange_chains(chain_type,status,confirmation_deadline,collection_deadline,claim_deadline)
    VALUES ('CLOSED','AWAITING_CONFIRMATION',CURRENT_TIMESTAMP + INTERVAL '2 days',
            CURRENT_TIMESTAMP + INTERVAL '5 days',CURRENT_TIMESTAMP + INTERVAL '20 days')
    RETURNING id INTO chain_id;
    INSERT INTO chain_versions(chain_id,version_number,conditions_snapshot,total_compensation,is_current)
    VALUES(chain_id,1,jsonb_build_object('algorithm','category-cycle-2-to-8','items',
           to_jsonb(v_item_ids[1:v_count])),v_total_compensation,TRUE)
    RETURNING id INTO version_id;

    FOR v_index IN 1..v_count LOOP
        v_sender_index:=v_index+1;
        IF v_sender_index>v_count THEN v_sender_index:=1; END IF;
        SELECT GREATEST(0,COALESCE(received.moderated_value,received.declared_value)
                          -COALESCE(given.moderated_value,given.declared_value))
          INTO v_hold
          FROM items given CROSS JOIN items received
         WHERE given.id=v_item_ids[v_index] AND received.id=v_item_ids[v_sender_index];
        INSERT INTO chain_participants(chain_version_id,participant_id,
                                      decision_status,hold_amount,hold_status)
        VALUES(version_id,v_owner_ids[v_index],'PENDING',v_hold,
               CASE WHEN v_hold>0 THEN 'RESERVED' ELSE 'NOT_REQUIRED' END);
        IF v_hold>0 THEN
            UPDATE accounts SET reserved_balance=reserved_balance+v_hold
             WHERE participant_id=v_owner_ids[v_index] AND account_type='PARTICIPANT' AND status='ACTIVE';
        END IF;

        v_sender_index := v_index+1;
        IF v_sender_index>v_count THEN v_sender_index:=1; END IF;
        INSERT INTO shipments(chain_id,from_pickup_point_id,to_pickup_point_id,status,planned_at)
        VALUES(chain_id,v_point_ids[v_sender_index],v_point_ids[v_index],
               'PLANNED',CURRENT_TIMESTAMP)
        RETURNING id INTO ship_id;
        INSERT INTO chain_links(chain_version_id,item_id,sender_id,recipient_id,
                                source_pickup_point_id,destination_pickup_point_id,shipment_id,
                                acceptance_status,delivery_status)
        VALUES(version_id,v_item_ids[v_sender_index],v_owner_ids[v_sender_index],
               v_owner_ids[v_index],v_point_ids[v_sender_index],v_point_ids[v_index],
               ship_id,'PENDING','NOT_STARTED');
    END LOOP;
    UPDATE items SET availability_status='RESERVED' WHERE id=ANY(v_item_ids[1:v_count]);
    RETURN version_id;
END;
$$;

-- Builds an open path backed by the platform pool. The fund supplies the
-- first item and receives the last one; the final participant is paid in points.
CREATE OR REPLACE FUNCTION build_open_exchange_chain()
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_item_ids BIGINT[];
    v_owner_ids INTEGER[];
    v_point_ids INTEGER[];
    v_count INTEGER;
    v_index INTEGER;
    v_fund_id INTEGER;
    v_fund_point INTEGER;
    v_fund_account BIGINT;
    v_final_account BIGINT;
    v_payout NUMERIC(12,2);
    v_fund_item BIGINT;
    v_chain_id BIGINT;
    v_version_id BIGINT;
    v_shipment_id BIGINT;
    v_sender INTEGER;
    v_recipient INTEGER;
    v_item BIGINT;
    v_source_point INTEGER;
    v_destination_point INTEGER;
BEGIN
    SELECT id,default_pickup_point_id INTO v_fund_id,v_fund_point
      FROM participants WHERE email='fund@krug.internal' AND status='ACTIVE';
    IF NOT FOUND THEN RAISE EXCEPTION 'Не настроен системный участник фонда'; END IF;
    SELECT id INTO v_fund_account FROM accounts WHERE account_type='FUND' AND status='ACTIVE' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Не найден активный счёт фонда'; END IF;

    WITH RECURSIVE eligible AS (
        SELECT i.id AS item_id,i.owner_id,i.category_id,i.condition,
               COALESCE(i.moderated_value,i.declared_value) AS item_value,
               p.default_pickup_point_id AS point_id,w.category_id AS desired_category,
               w.desired_condition,w.min_value,w.max_value,w.city
          FROM items i
          JOIN wishes w ON w.item_id=i.id AND w.status='ACTIVE'
          JOIN participants p ON p.id=i.owner_id AND p.status='ACTIVE'
         WHERE i.owner_id<>v_fund_id AND i.moderation_status='APPROVED'
           AND i.availability_status='AVAILABLE' AND p.default_pickup_point_id IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM chain_links cl JOIN chain_versions cv ON cv.id=cl.chain_version_id
                           JOIN exchange_chains ec ON ec.id=cv.chain_id
                           WHERE cl.item_id=i.id AND cv.is_current AND ec.status IN ('FORMING','AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS'))
           AND NOT EXISTS (
               SELECT 1 FROM chain_links rejected_link
               JOIN chain_participants rejected_cp ON rejected_cp.chain_version_id=rejected_link.chain_version_id
               WHERE rejected_link.item_id=i.id
                 AND rejected_cp.decision_status='REJECTED'
                 AND rejected_cp.decision_at>CURRENT_TIMESTAMP-INTERVAL '24 hours'
           )
    ), fund_items AS (
        SELECT i.id AS item_id,i.category_id,i.condition,
               COALESCE(i.moderated_value,i.declared_value) AS item_value, p.default_pickup_point_id AS point_id
          FROM items i JOIN participants p ON p.id=i.owner_id
         WHERE i.owner_id=v_fund_id AND i.moderation_status='APPROVED'
           AND i.availability_status='AVAILABLE'
           AND NOT EXISTS (
               SELECT 1 FROM chain_links rejected_link
               JOIN chain_versions rejected_version ON rejected_version.id=rejected_link.chain_version_id
               JOIN chain_participants rejected_cp ON rejected_cp.chain_version_id=rejected_version.id
                WHERE rejected_link.item_id=i.id
                  AND rejected_cp.decision_status='REJECTED'
                  AND rejected_cp.decision_at>CURRENT_TIMESTAMP-INTERVAL '24 hours'
           )
    ), starts AS (
        SELECT e.owner_id AS first_owner,e.item_id AS first_item,e.point_id AS first_point,
               f.item_id AS fund_item,f.point_id AS fund_point
          FROM eligible e JOIN wishes w ON w.item_id=e.item_id AND w.status='ACTIVE'
          JOIN fund_items f ON f.category_id=w.category_id
         WHERE (w.desired_condition IS NULL OR f.condition=w.desired_condition)
           AND (w.min_value IS NULL OR f.item_value>=w.min_value)
           AND (w.max_value IS NULL OR f.item_value<=w.max_value)
           AND (w.city IS NULL OR EXISTS(SELECT 1 FROM pickup_points pp WHERE pp.id=f.point_id AND pp.city=w.city))
           AND f.point_id<>e.point_id
    ), paths AS (
        SELECT s.first_owner AS current_owner,s.first_item AS current_item,
               ARRAY[s.fund_item,s.first_item]::BIGINT[] AS item_path,
               ARRAY[s.first_owner]::INTEGER[] AS owner_path,
               ARRAY[s.fund_point,s.first_point]::INTEGER[] AS point_path,
               1 AS participant_count
          FROM starts s
        UNION ALL
        SELECT next_item.owner_id,next_item.item_id,p.item_path||next_item.item_id,
               p.owner_path||next_item.owner_id,p.point_path||next_item.point_id,
               p.participant_count+1
          FROM paths p
          JOIN eligible current_item ON current_item.item_id=p.current_item
          JOIN eligible next_item ON next_item.desired_category=current_item.category_id
         WHERE p.participant_count<6
           AND NOT next_item.owner_id=ANY(p.owner_path)
           AND NOT next_item.item_id=ANY(p.item_path)
           AND (next_item.desired_condition IS NULL OR current_item.condition=next_item.desired_condition)
           AND (next_item.min_value IS NULL OR current_item.item_value>=next_item.min_value)
           AND (next_item.max_value IS NULL OR current_item.item_value<=next_item.max_value)
           AND (next_item.city IS NULL OR EXISTS(SELECT 1 FROM pickup_points pp
                                                WHERE pp.id=current_item.point_id AND pp.city=next_item.city))
           AND next_item.point_id<>current_item.point_id
           AND next_item.point_id<>p.point_path[1]
    )
    SELECT item_path,owner_path,point_path
      INTO v_item_ids,v_owner_ids,v_point_ids
      FROM paths WHERE participant_count BETWEEN 2 AND 6
     ORDER BY participant_count,item_path LIMIT 1;

    IF v_item_ids IS NULL THEN
        RAISE EXCEPTION 'Не найден открытый путь от фонда через 2–6 участников';
    END IF;
    v_count:=cardinality(v_owner_ids);
    v_fund_item:=v_item_ids[1];
    SELECT COALESCE(moderated_value,declared_value) INTO v_payout
      FROM items WHERE id=v_item_ids[v_count+1];
    SELECT id INTO v_final_account FROM accounts
     WHERE participant_id=v_owner_ids[v_count] AND account_type='PARTICIPANT' AND status='ACTIVE' FOR UPDATE;
    IF v_final_account IS NULL THEN RAISE EXCEPTION 'У последнего участника нет активного счёта баллов'; END IF;
    IF (SELECT balance-reserved_balance FROM accounts WHERE id=v_fund_account)<v_payout THEN
        RAISE EXCEPTION 'В фонде недостаточно свободных баллов для открытого обмена';
    END IF;

    PERFORM 1 FROM items WHERE id=ANY(v_item_ids) ORDER BY id FOR UPDATE;
    IF EXISTS(SELECT 1 FROM items WHERE id=ANY(v_item_ids)
              AND (availability_status<>'AVAILABLE' OR moderation_status<>'APPROVED')) THEN
        RAISE EXCEPTION 'Вещь открытой цепочки уже недоступна';
    END IF;

    INSERT INTO exchange_chains(chain_type,status,confirmation_deadline,collection_deadline,claim_deadline)
    VALUES('OPEN','AWAITING_CONFIRMATION',CURRENT_TIMESTAMP+INTERVAL '2 days',
           CURRENT_TIMESTAMP+INTERVAL '5 days',CURRENT_TIMESTAMP+INTERVAL '20 days')
    RETURNING id INTO v_chain_id;
    INSERT INTO chain_versions(chain_id,version_number,conditions_snapshot,total_compensation,is_current)
    VALUES(v_chain_id,1,jsonb_build_object('algorithm','open-fund-path-2-to-6',
           'fund_item',v_fund_item,'items',to_jsonb(v_item_ids)),v_payout,TRUE)
    RETURNING id INTO v_version_id;

    FOR v_index IN 1..v_count LOOP
        INSERT INTO chain_participants(chain_version_id,participant_id,
                                      decision_status,hold_amount,hold_status)
        VALUES(v_version_id,v_owner_ids[v_index],'PENDING',0,'NOT_REQUIRED');
    END LOOP;
    UPDATE accounts SET reserved_balance=reserved_balance+v_payout WHERE id=v_fund_account;

    FOR v_index IN 1..(v_count+1) LOOP
        IF v_index=1 THEN
            v_sender:=v_fund_id; v_recipient:=v_owner_ids[1]; v_item:=v_item_ids[1];
            v_source_point:=v_fund_point; v_destination_point:=v_point_ids[2];
        ELSIF v_index<=v_count THEN
            v_sender:=v_owner_ids[v_index-1]; v_recipient:=v_owner_ids[v_index];
            v_item:=v_item_ids[v_index]; v_source_point:=v_point_ids[v_index];
            v_destination_point:=v_point_ids[v_index+1];
        ELSE
            v_sender:=v_owner_ids[v_count]; v_recipient:=v_fund_id; v_item:=v_item_ids[v_count+1];
            v_source_point:=v_point_ids[v_count+1]; v_destination_point:=v_fund_point;
        END IF;
        INSERT INTO shipments(chain_id,from_pickup_point_id,to_pickup_point_id,status,planned_at)
        VALUES(v_chain_id,v_source_point,v_destination_point,'PLANNED',CURRENT_TIMESTAMP)
        RETURNING id INTO v_shipment_id;
        INSERT INTO chain_links(chain_version_id,item_id,sender_id,recipient_id,
                                source_pickup_point_id,destination_pickup_point_id,shipment_id,
                                acceptance_status,delivery_status)
        VALUES(v_version_id,v_item,v_sender,v_recipient,v_source_point,
               v_destination_point,v_shipment_id,'PENDING','NOT_STARTED');
    END LOOP;
    UPDATE items SET availability_status='RESERVED' WHERE id=ANY(v_item_ids);
    RETURN v_version_id;
END;
$$;

-- Create a replacement exchange after a rejection, and allow the daily task to
-- start a chain when there is no active one. Failed alternatives are isolated
-- in savepoints so a missing cycle cannot leave partial data behind.
CREATE OR REPLACE FUNCTION build_next_exchange(p_trigger VARCHAR(40))
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_version_id BIGINT;
    v_kind VARCHAR(20);
    v_closed_error TEXT;
    v_open_error TEXT;
BEGIN
    BEGIN
        v_version_id := build_exchange_cycle();
        v_kind := 'CLOSED';
    EXCEPTION WHEN OTHERS THEN
        v_closed_error := SQLERRM;
    END;

    IF v_version_id IS NULL THEN
        BEGIN
            v_version_id := build_open_exchange_chain();
            v_kind := 'OPEN';
        EXCEPTION WHEN OTHERS THEN
            v_open_error := SQLERRM;
        END;
    END IF;

    INSERT INTO audit_log(participant_id,action_code,entity_type,entity_id,result,details)
    VALUES(NULL,CASE WHEN v_version_id IS NULL THEN 'EXCHANGE_MATCH_UNAVAILABLE' ELSE 'EXCHANGE_MATCH_CREATED' END,
           'chain_versions',v_version_id,CASE WHEN v_version_id IS NULL THEN 'WARNING' ELSE 'SUCCESS' END,
           jsonb_build_object('trigger',p_trigger,'chain_type',v_kind,
                              'closed_error',v_closed_error,'open_error',v_open_error));
    RETURN v_version_id;
END;
$$;

-- A rejected proposal is historical. Replanning retains the chain identity but
-- transfers a freshly generated version, links and shipments from a temporary
-- candidate chain. No chain_link row is ever shared by two versions.
CREATE OR REPLACE FUNCTION replan_rejected_chain(
    p_chain_id BIGINT,
    p_rejected_version_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_candidate_version BIGINT;
    v_candidate_chain BIGINT;
    v_candidate exchange_chains%ROWTYPE;
    v_next_number INTEGER;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM chain_versions
        WHERE id=p_rejected_version_id AND chain_id=p_chain_id AND is_current
    ) THEN
        RAISE EXCEPTION 'Отклонённая версия не является текущей для цепочки %', p_chain_id;
    END IF;

    UPDATE shipments SET status='CANCELLED'
     WHERE id IN (SELECT shipment_id FROM chain_links
                  WHERE chain_version_id=p_rejected_version_id AND shipment_id IS NOT NULL)
       AND status='PLANNED';
    UPDATE chain_links SET final_outcome='CANCELLED', delivery_status='FAILED'
     WHERE chain_version_id=p_rejected_version_id AND final_outcome IS NULL;

    v_candidate_version := build_next_exchange('PARTICIPANT_REJECTION');
    IF v_candidate_version IS NULL THEN
        RETURN NULL;
    END IF;

    SELECT ec.* INTO STRICT v_candidate
      FROM chain_versions cv JOIN exchange_chains ec ON ec.id=cv.chain_id
     WHERE cv.id=v_candidate_version;
    v_candidate_chain := v_candidate.id;
    SELECT COALESCE(MAX(version_number),0)+1 INTO v_next_number
      FROM chain_versions WHERE chain_id=p_chain_id;

    UPDATE chain_versions SET is_current=FALSE, valid_to=CURRENT_TIMESTAMP
     WHERE id=p_rejected_version_id;
    UPDATE chain_versions
       SET chain_id=p_chain_id, version_number=v_next_number,
           valid_from=CURRENT_TIMESTAMP, is_current=TRUE
     WHERE id=v_candidate_version;
    UPDATE shipments SET chain_id=p_chain_id
     WHERE id IN (SELECT shipment_id FROM chain_links
                  WHERE chain_version_id=v_candidate_version AND shipment_id IS NOT NULL);
    UPDATE exchange_chains
       SET chain_type=v_candidate.chain_type,
           status=v_candidate.status,
           confirmation_deadline=v_candidate.confirmation_deadline,
           collection_deadline=v_candidate.collection_deadline,
           claim_deadline=v_candidate.claim_deadline,
           cancel_reason=NULL,
           completed_at=NULL
     WHERE id=p_chain_id;
    DELETE FROM exchange_chains WHERE id=v_candidate_chain;

    INSERT INTO audit_log(participant_id,action_code,entity_type,entity_id,result,details)
    VALUES(NULL,'CHAIN_VERSION_REPLANNED','chain_versions',v_candidate_version,'SUCCESS',
           jsonb_build_object('chain_id',p_chain_id,'previous_version_id',p_rejected_version_id,
                              'version_number',v_next_number,'candidate_chain_id',v_candidate_chain));
    RETURN v_candidate_version;
END;
$$;

-- Accrue one storage-fee day per elapsed 24 hours at the receiving pickup
-- point. Charge only unreserved participant balance; any unpaid remainder is
-- retained on the link and retried by the next daily reconciliation.
CREATE OR REPLACE FUNCTION charge_pickup_storage()
RETURNS INTEGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_link RECORD;
    v_days INTEGER;
    v_due NUMERIC(14,2);
    v_charge NUMERIC(14,2);
    v_available NUMERIC(14,2);
    v_participant_account BIGINT;
    v_fund_account BIGINT;
    v_operation UUID;
    v_charged_count INTEGER := 0;
BEGIN
    FOR v_link IN
        SELECT cl.id,cl.chain_version_id,cl.recipient_id,cl.final_outcome,cl.storage_charged_until,
               cl.storage_fee_due,sh.arrived_at,dp.storage_fee_per_day
          FROM chain_links cl
          JOIN shipments sh ON sh.id=cl.shipment_id
          JOIN pickup_points dp ON dp.id=cl.destination_pickup_point_id
         WHERE cl.final_outcome IS NULL OR cl.storage_fee_due>0
         ORDER BY cl.id
         FOR UPDATE OF cl SKIP LOCKED
    LOOP
        v_days := 0;
        IF v_link.final_outcome IS NULL AND v_link.storage_charged_until IS NOT NULL
           AND v_link.arrived_at IS NOT NULL THEN
            v_days := GREATEST(0,FLOOR(EXTRACT(EPOCH FROM
                (CURRENT_TIMESTAMP-v_link.storage_charged_until))/86400)::INTEGER);
            IF v_days>0 THEN
                v_link.storage_fee_due := v_link.storage_fee_due
                    + v_days*v_link.storage_fee_per_day;
                UPDATE chain_links
                   SET storage_charged_until=storage_charged_until+v_days*INTERVAL '1 day',
                       storage_fee_due=v_link.storage_fee_due
                 WHERE id=v_link.id;
            END IF;
        END IF;

        IF v_link.storage_fee_due<=0 THEN CONTINUE; END IF;

        SELECT id INTO v_participant_account FROM accounts
         WHERE participant_id=v_link.recipient_id AND account_type='PARTICIPANT' AND status='ACTIVE';
        SELECT id INTO v_fund_account FROM accounts
         WHERE account_type='FUND' AND status='ACTIVE';
        IF v_participant_account IS NULL OR v_fund_account IS NULL THEN CONTINUE; END IF;

        PERFORM id FROM accounts WHERE id IN (v_participant_account,v_fund_account)
         ORDER BY id FOR UPDATE;
        SELECT GREATEST(0,balance-reserved_balance) INTO v_available
          FROM accounts WHERE id=v_participant_account;
        v_charge := LEAST(v_link.storage_fee_due,v_available);
        IF v_charge<=0 THEN CONTINUE; END IF;

        UPDATE accounts SET balance=balance-v_charge WHERE id=v_participant_account;
        UPDATE accounts SET balance=balance+v_charge WHERE id=v_fund_account;
        UPDATE chain_links SET storage_fee_due=storage_fee_due-v_charge WHERE id=v_link.id;
        v_operation := gen_random_uuid();
        INSERT INTO ledger_entries(operation_group_id,account_id,chain_version_id,
                                   entry_type,amount,description)
        VALUES(v_operation,v_participant_account,v_link.chain_version_id,'DEBIT',v_charge,
               'Тариф хранения в пункте выдачи, звено #'||v_link.id),
              (v_operation,v_fund_account,v_link.chain_version_id,'CREDIT',v_charge,
               'Поступление тарифа хранения, звено #'||v_link.id);
        INSERT INTO audit_log(participant_id,action_code,entity_type,entity_id,result,details)
        VALUES(v_link.recipient_id,'PICKUP_STORAGE_CHARGED','chain_links',v_link.id,'SUCCESS',
               jsonb_build_object('amount',v_charge,'remaining_due',v_link.storage_fee_due-v_charge,
                                  'elapsed_days',COALESCE(v_days,0)));
        v_charged_count:=v_charged_count+1;
    END LOOP;
    RETURN v_charged_count;
END;
$$;

CREATE OR REPLACE FUNCTION reconcile_platform_state()
RETURNS TABLE(check_name TEXT, expected_value NUMERIC, actual_value NUMERIC,
              passed BOOLEAN, details TEXT)
LANGUAGE sql
STABLE
AS $$
    SELECT 'participant_reserved_balance:'||p.id,
           COALESCE(SUM(cp.hold_amount) FILTER(WHERE cp.hold_status='RESERVED'),0)::NUMERIC,
           a.reserved_balance,
           a.reserved_balance=COALESCE(SUM(cp.hold_amount) FILTER(WHERE cp.hold_status='RESERVED'),0),
           'Сверка резервов счёта и активных холдов'
      FROM accounts a JOIN participants p ON p.id=a.participant_id
      LEFT JOIN chain_participants cp ON cp.participant_id=p.id
     WHERE a.account_type='PARTICIPANT'
     GROUP BY p.id,a.reserved_balance
    UNION ALL
    SELECT 'fund_reserved_balance',
           COALESCE(SUM(cv.total_compensation) FILTER(WHERE ec.chain_type='OPEN'
               AND cv.is_current AND ec.status IN ('AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS')),0)::NUMERIC,
           a.reserved_balance,
           a.reserved_balance=COALESCE(SUM(cv.total_compensation) FILTER(WHERE ec.chain_type='OPEN'
               AND cv.is_current AND ec.status IN ('AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS')),0),
           'Сверка резервов фонда с активными открытыми цепочками'
      FROM accounts a LEFT JOIN chain_versions cv ON TRUE
      LEFT JOIN exchange_chains ec ON ec.id=cv.chain_id
     WHERE a.account_type='FUND'
     GROUP BY a.id,a.reserved_balance
    UNION ALL
    SELECT 'ledger_group:'||operation_group_id::TEXT,
           COALESCE(SUM(amount) FILTER(WHERE entry_type='DEBIT'),0),
           COALESCE(SUM(amount) FILTER(WHERE entry_type='CREDIT'),0),
           COUNT(*)>=2 AND COALESCE(SUM(amount) FILTER(WHERE entry_type='DEBIT'),0)
                         =COALESCE(SUM(amount) FILTER(WHERE entry_type='CREDIT'),0),
           'Проверка нулевого инварианта двойной записи'
      FROM ledger_entries GROUP BY operation_group_id
    UNION ALL
    SELECT 'active_item_conflicts:'||item_id,
           1,COUNT(*),COUNT(*)=1,'Вещь не должна входить в несколько активных цепочек'
      FROM chain_links cl JOIN chain_versions cv ON cv.id=cl.chain_version_id
      JOIN exchange_chains ec ON ec.id=cv.chain_id
     WHERE cv.is_current AND ec.status IN ('AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS')
     GROUP BY item_id HAVING COUNT(*)>1;
$$;

-- Automatically unwind chains whose confirmation or collection window expired.
-- All changes happen in the caller's transaction, so items, holds and logistics
-- cannot be left in a partially rolled-back state.
CREATE OR REPLACE FUNCTION expire_overdue_chains()
RETURNS INTEGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_chain RECORD;
    v_expired INTEGER := 0;
BEGIN
    FOR v_chain IN
        SELECT ec.id AS chain_id, ec.chain_type, ec.status,
               cv.id AS version_id, cv.total_compensation
          FROM exchange_chains ec
          JOIN chain_versions cv ON cv.chain_id=ec.id AND cv.is_current
         WHERE (ec.status='AWAITING_CONFIRMATION'
                AND ec.confirmation_deadline IS NOT NULL
                AND ec.confirmation_deadline<=CURRENT_TIMESTAMP)
            OR (ec.status IN ('CONFIRMED','IN_PROGRESS')
                AND ec.collection_deadline IS NOT NULL
                AND ec.collection_deadline<=CURRENT_TIMESTAMP)
         ORDER BY ec.id
         FOR UPDATE OF ec SKIP LOCKED
    LOOP
        UPDATE chain_participants
           SET decision_status=CASE WHEN decision_status='PENDING' THEN 'EXPIRED' ELSE decision_status END,
               decision_at=CASE WHEN decision_status='PENDING' THEN CURRENT_TIMESTAMP ELSE decision_at END,
               hold_status=CASE WHEN hold_status='RESERVED' THEN 'RELEASED' ELSE hold_status END
         WHERE chain_version_id=v_chain.version_id;

        IF v_chain.chain_type='OPEN' THEN
            UPDATE accounts SET reserved_balance=GREATEST(0,reserved_balance-v_chain.total_compensation)
             WHERE account_type='FUND' AND status='ACTIVE';
        ELSE
            UPDATE accounts a SET reserved_balance=GREATEST(0,a.reserved_balance-cp.hold_amount)
              FROM chain_participants cp
             WHERE cp.chain_version_id=v_chain.version_id
               AND a.participant_id=cp.participant_id;
        END IF;

        UPDATE chain_links SET final_outcome='CANCELLED',
                               delivery_status=CASE WHEN delivery_status='RECEIVED' THEN delivery_status ELSE 'FAILED' END
         WHERE chain_version_id=v_chain.version_id AND final_outcome IS NULL;
        UPDATE shipments SET status='CANCELLED'
         WHERE chain_id=v_chain.chain_id AND status IN ('PLANNED','IN_TRANSIT');
        UPDATE items SET availability_status='AVAILABLE'
         WHERE id IN (SELECT item_id FROM chain_links WHERE chain_version_id=v_chain.version_id);
        UPDATE exchange_chains SET status='CANCELLED',
                                   cancel_reason=CASE WHEN status='AWAITING_CONFIRMATION'
                                     THEN 'Истёк срок подтверждения участия'
                                     ELSE 'Истёк срок исполнения цепочки' END
         WHERE id=v_chain.chain_id;
        INSERT INTO audit_log(participant_id,action_code,entity_type,entity_id,result,details)
        VALUES(NULL,'CHAIN_AUTO_EXPIRED','exchange_chains',v_chain.chain_id,'SUCCESS',
               jsonb_build_object('previous_status',v_chain.status,'chain_type',v_chain.chain_type,
                                  'version_id',v_chain.version_id));
        v_expired:=v_expired+1;
    END LOOP;
    RETURN v_expired;
END;
$$;

CREATE OR REPLACE FUNCTION cleanup_unverified_participants()
RETURNS INTEGER
LANGUAGE plpgsql
AS $$
DECLARE v_deleted INTEGER;
BEGIN
    DELETE FROM participant_email_verifications
     WHERE expires_at < CURRENT_TIMESTAMP - INTERVAL '24 hours';

    WITH expired_accounts AS (
        SELECT p.id
          FROM participants p
         WHERE p.email_verified=FALSE
           AND p.created_at < CURRENT_TIMESTAMP - INTERVAL '24 hours'
           AND NOT EXISTS (SELECT 1 FROM items i WHERE i.owner_id=p.id)
           AND NOT EXISTS (SELECT 1 FROM chain_participants cp WHERE cp.participant_id=p.id)
           AND NOT EXISTS (SELECT 1 FROM chain_links cl WHERE cl.sender_id=p.id OR cl.recipient_id=p.id)
           AND NOT EXISTS (SELECT 1 FROM accounts a WHERE a.participant_id=p.id)
           AND NOT EXISTS (SELECT 1 FROM disputes d WHERE d.opened_by=p.id OR d.responsible_arbiter_id=p.id)
           AND NOT EXISTS (SELECT 1 FROM appeal_votes av WHERE av.arbiter_id=p.id)
           AND NOT EXISTS (SELECT 1 FROM photos ph WHERE ph.uploaded_by=p.id)
    ), deleted_accounts AS (
        DELETE FROM participants p USING expired_accounts e
         WHERE p.id=e.id
         RETURNING p.id
    )
    SELECT COUNT(*)::INTEGER INTO v_deleted FROM deleted_accounts;
    RETURN v_deleted;
END;
$$;

CREATE OR REPLACE PROCEDURE run_daily_reconciliation()
LANGUAGE plpgsql
AS $$
DECLARE r RECORD;
BEGIN
    PERFORM cleanup_unverified_participants();
    PERFORM charge_pickup_storage();
    PERFORM expire_overdue_chains();
    IF NOT EXISTS (SELECT 1 FROM exchange_chains
                    WHERE status IN ('FORMING','AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS'))
       AND EXISTS (SELECT 1 FROM items WHERE availability_status='AVAILABLE'
                     AND moderation_status='APPROVED') THEN
        PERFORM build_next_exchange('SCHEDULED_RECONCILIATION');
    END IF;
    FOR r IN SELECT * FROM reconcile_platform_state() LOOP
        INSERT INTO audit_log(participant_id,action_code,entity_type,entity_id,result,details)
        VALUES(NULL,'DAILY_RECONCILIATION',r.check_name,NULL,
               CASE WHEN r.passed THEN 'SUCCESS' ELSE 'WARNING' END,
               jsonb_build_object('expected',r.expected_value,'actual',r.actual_value,'details',r.details));
    END LOOP;
END;
$$;
