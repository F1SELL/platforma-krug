-- Проверки поверх загруженного профиля. Результаты пробных операций откатываются.
\set ON_ERROR_STOP on
BEGIN;
SELECT set_config('search_path', quote_ident(current_schema()), true) AS krug_search_path \gset

CREATE FUNCTION pg_temp.require(p_passed boolean,p_label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_passed IS NOT TRUE THEN RAISE EXCEPTION 'Проверка не прошла: %',p_label; END IF;
END;
$$;

CREATE FUNCTION pg_temp.expect_error(p_sql text,p_state text,p_text text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE p_sql;
    RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='Ожидалась ошибка: ' || p_text;
EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE <> p_state OR strpos(SQLERRM,p_text)=0 THEN RAISE; END IF;
END;
$$;

DO $$
DECLARE
    first_offer bigint;
    next_offer bigint;
    invalid_offer bigint;
    expired_offer bigint;
    local_transfer bigint;
    remote_transfer bigint;
    other_local_transfer bigint;
    extra_wish bigint;
    deadline timestamptz;
    answer record;
BEGIN
    PERFORM pg_temp.require((SELECT count(*)=7 FROM items WHERE id BETWEEN 101 AND 107),'контрольные вещи 101–107');

    IF EXISTS (SELECT 1 FROM photos WHERE item_id=1010 AND file_name LIKE 'demo-catalog-%')
       AND EXISTS (SELECT 1 FROM items WHERE id=1033 AND owner_id=26) THEN
        PERFORM pg_temp.require(EXISTS(SELECT 1 FROM find_exchange_cycles(1010,20,4)
            WHERE item_ids=ARRAY[1010,1011,1012,1013]::bigint[]),'точные желания на четыре вещи');
        PERFORM pg_temp.require(EXISTS(SELECT 1 FROM find_exchange_cycles(1014,20,5)
            WHERE item_ids=ARRAY[1014,1015,1016,1017,1018]::bigint[]),'категории на пять вещей');
        PERFORM pg_temp.require(EXISTS(SELECT 1 FROM find_exchange_cycles(1019,20,6)
            WHERE item_ids=ARRAY[1019,1029,1030,1031,1032,1033]::bigint[]),'шесть вещей со свободным выбором');
    END IF;

    -- UC-01. Оба направления, повторный вызов и два цикла с разным приоритетом.
    SELECT * INTO answer FROM refresh_exchange_candidates(102,20);
    PERFORM pg_temp.require(answer.outgoing_count=2 AND answer.incoming_count=2 AND answer.new_links=4,'по два входящих и исходящих звена');
    PERFORM pg_temp.require((SELECT new_links=0 FROM refresh_exchange_candidates(102,20)),'повторное обновление без дублей');
    PERFORM pg_temp.require((SELECT array_agg(receiving_wish_id ORDER BY receiving_wish_at)=ARRAY[202,201]::bigint[]
                             FROM find_exchange_cycles(102,20)), 'приоритет по времени желания');
    PERFORM pg_temp.require((SELECT count(*)=0 FROM find_exchange_cycles(104,20,3)),'предел длины 3 отсекает кольцо из четырёх');
    PERFORM pg_temp.require((SELECT item_ids=ARRAY[104,105,106,107]::bigint[]
                             FROM find_exchange_cycles(104,20,4)),'цикл из четырёх вещей');

    first_offer := propose_exchange(102,20);
    PERFORM pg_temp.require((SELECT array_agg(participant_id ORDER BY participant_id)=ARRAY[1,2]
                             FROM chain_participants WHERE chain_id=first_offer),'первое предложение получают Аня и Борис');
    PERFORM pg_temp.require(propose_exchange(102,20) IS NULL,'пересекающееся предложение блокируется резервом');

    -- DDL и триггеры на тех же строках.
    PERFORM pg_temp.expect_error(
        'INSERT INTO wishes (item_id,category_id,target_item_id,status) VALUES (101,11,102,''ACTIVE'')',
        '23503','wishes_target_category_fk');
    PERFORM pg_temp.expect_error(
        'UPDATE participants SET email=upper((SELECT email FROM participants WHERE id=1)) WHERE id=2',
        '23505','participants_email_normalized_uq');
    PERFORM pg_temp.expect_error(
        'UPDATE items SET declared_value=-1 WHERE id=101','23514','items_declared_value_ck');
    PERFORM pg_temp.expect_error(
        'UPDATE items SET owner_id=2 WHERE id=101','P0001','Смена владельца');
    PERFORM pg_temp.expect_error(
        'UPDATE wishes SET target_item_id=NULL WHERE id=202','P0001','создайте новое желание');
    PERFORM pg_temp.expect_error(
        'UPDATE possible_links SET desired_item_id=103 WHERE wish_id=202','P0001','Концы возможного звена');
    PERFORM pg_temp.expect_error(format(
        'DELETE FROM chain_links WHERE chain_id=%s',first_offer),'P0001','только до публикации');
    PERFORM pg_temp.expect_error(format(
        'UPDATE exchange_chains SET status=''CONFIRMED'' WHERE id=%s',first_offer),'P0001','согласие всех участников');
    PERFORM pg_temp.expect_error(format(
        'UPDATE item_reservations SET reserved_at=now() WHERE chain_id=%s',first_offer),'P0001','только установить или освободить');

    -- В ряду уже есть два корректных независимых кольца. Вместе публиковать их нельзя.
    INSERT INTO exchange_chains(value_tolerance,confirmation_deadline)
    VALUES (20,now()+interval '1 day') RETURNING id INTO invalid_offer;
    INSERT INTO chain_links (chain_id,possible_link_id,offered_value,desired_value)
    SELECT invalid_offer,possible_link_id,offered_value,desired_value FROM chain_links WHERE chain_id IN (3,4);
    PERFORM pg_temp.expect_error(format(
        'UPDATE exchange_chains SET status=''AWAITING_CONFIRMATION'' WHERE id=%s',invalid_offer),
        'P0001','содержать один цикл');

    -- Создаём корректную ссылку для второй попытки занять 102.
    INSERT INTO chain_links (chain_id,possible_link_id,offered_value,desired_value)
    SELECT invalid_offer,l.possible_link_id,l.offered_value,l.desired_value
    FROM chain_links l JOIN possible_links pl ON pl.id=l.possible_link_id
    WHERE l.chain_id=first_offer AND pl.desired_item_id=102;
    PERFORM pg_temp.expect_error(format(
        'INSERT INTO item_reservations(item_id,chain_id,possible_link_id)
         SELECT 102,%s,id FROM possible_links WHERE wish_id=202 AND desired_item_id=102',invalid_offer),
        '23505','item_reservations_pkey');

    BEGIN
        INSERT INTO item_reservations(item_id,chain_id,possible_link_id)
        SELECT e.desired_item_id,invalid_offer,e.possible_link_id
        FROM v_chain_links e WHERE e.chain_id=invalid_offer AND e.desired_item_id>1000 LIMIT 1;
        SET CONSTRAINTS chains_reservation_consistency_trg IMMEDIATE;
        RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='Резерв в черновике не должен пройти проверку';
    EXCEPTION WHEN raise_exception THEN
        IF strpos(SQLERRM,'У неактивной цепочки не может быть действующих резервов')=0 THEN RAISE; END IF;
    END;

    -- Ошибка отложенного триггера после снятия только части резерва.
    BEGIN
        DELETE FROM item_reservations WHERE chain_id=first_offer AND item_id=102;
        SET CONSTRAINTS reservations_chain_consistency_trg IMMEDIATE;
        RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='Частичный резерв не должен пройти проверку';
    EXCEPTION WHEN raise_exception THEN
        IF strpos(SQLERRM,'У активной цепочки должен быть полный резерв')=0 THEN RAISE; END IF;
    END;

    -- UC-03. После отказа резерв снят, повторный подбор предлагает другой состав.
    SELECT * INTO answer FROM record_exchange_decision(first_offer,1,false);
    PERFORM pg_temp.require(answer.chain_status='CANCELLED' AND answer.released_item_ids=ARRAY[101,102]::bigint[],
                            'отказ освобождает обе вещи');
    next_offer := propose_exchange(102,20);
    PERFORM pg_temp.require(next_offer<>first_offer AND (SELECT array_agg(participant_id ORDER BY participant_id)=ARRAY[2,3]
                             FROM chain_participants WHERE chain_id=next_offer),'новый состав имеет новый ID');
    SELECT * INTO answer FROM record_exchange_decision(next_offer,2,true);
    PERFORM pg_temp.require(answer.chain_status='AWAITING_CONFIRMATION'
                            AND NOT EXISTS(SELECT 1 FROM transfers WHERE chain_id=next_offer),'до всех согласий передач нет');
    PERFORM pg_temp.expect_error(format(
        'UPDATE chain_participants SET decision_status=''REJECTED'' WHERE chain_id=%s AND participant_id=2',next_offer),
        'P0001','Решение можно принять один раз');
    -- Для контрольной цепочки обе сдачи и выдачи проходят в одном пункте.
    UPDATE participants SET default_pickup_point_id=(
        SELECT default_pickup_point_id FROM participants WHERE id=2
    ) WHERE id=3;
    SELECT * INTO answer FROM record_exchange_decision(next_offer,3,true);

    -- UC-02. Последнее согласие открывает ровно две передачи с верными сторонами.
    PERFORM pg_temp.require(answer.chain_status='CONFIRMED' AND
        (SELECT count(*)=2 AND bool_and(
            (item_id,sender_id,recipient_id) IN ((102,2,3),(103,3,2)))
         FROM transfers WHERE chain_id=next_offer),'две передачи и правильные получатели');
    PERFORM record_exchange_decision(next_offer,3,true);
    PERFORM pg_temp.require((SELECT count(*)=2 FROM transfers WHERE chain_id=next_offer),'повтор согласия без новых передач');
    PERFORM pg_temp.expect_error(format(
        'UPDATE transfers SET recipient_id=1 WHERE chain_id=%s',next_offer),
        'P0001','Состав фактической передачи неизменяем');

    SELECT min(id) INTO local_transfer FROM transfers WHERE chain_id=next_offer;
    PERFORM pg_temp.expect_error(format(
        'CALL record_transfer_intake(%s,1,''GOOD'',true)',local_transfer),
        '42501','Приёмку оформляет действующий оператор');
    PERFORM pg_temp.expect_error(format(
        'CALL record_transfer_intake(%s,8,''USED'',false)',local_transfer),
        '23514','link_intake_operator_details_ck');
    CALL record_transfer_intake(local_transfer,8,'USED',false,'Состояние требует уточнения');
    PERFORM pg_temp.require(
        (SELECT status='CONFIRMED' FROM exchange_chains WHERE id=next_offer)
        AND (SELECT delivery_status='NOT_STARTED' FROM transfers WHERE id=local_transfer),
        'отказ в приёмке сохраняет попытку без перехода к выдаче');
    CALL record_transfer_intake(local_transfer,8,'GOOD',true);
    CALL record_transfer_intake(local_transfer,8,'GOOD',true);
    PERFORM pg_temp.require(
        (SELECT count(*)=2 FROM link_intake_records WHERE transfer_id=local_transfer)
        AND (SELECT status='IN_PROGRESS' FROM exchange_chains WHERE id=next_offer)
        AND (SELECT delivery_status='READY_FOR_PICKUP' FROM transfers WHERE id=local_transfer),
        'местная приёмка готовит выдачу, повтор не добавляет акт');
    PERFORM pg_temp.expect_error(format(
        'CALL record_transfer_intake(%s,8,''USED'',true)',local_transfer),
        'P0001','У передачи уже есть успешный акт');
    SELECT t.id INTO remote_transfer
    FROM transfers t JOIN exchange_chains c ON c.id=t.chain_id
    WHERE c.status='CONFIRMED' AND t.source_pickup_point_id<>t.destination_pickup_point_id
    ORDER BY t.id LIMIT 1;
    CALL record_transfer_intake(remote_transfer,8,'GOOD',true);
    PERFORM pg_temp.require((SELECT delivery_status='NOT_STARTED' FROM transfers WHERE id=remote_transfer),
                            'приёмка в другом пункте не открывает выдачу без перевозки');

    PERFORM pg_temp.expect_error(format('CALL complete_exchange(%s)',next_offer),
        'P0001','все вещи должны быть выданы');
    PERFORM pg_temp.require((SELECT count(*)=2 FROM item_reservations WHERE chain_id=next_offer),
                            'раннее закрытие сохраняет оба резерва');
    SELECT max(id) INTO other_local_transfer FROM transfers WHERE chain_id=next_offer;
    CALL record_transfer_intake(other_local_transfer,8,'GOOD',true);
    INSERT INTO wishes(item_id,category_id,status) VALUES (102,13,'ACTIVE') RETURNING id INTO extra_wish;
    -- Формируем подтверждение двух выдач для теста закрытия.
    UPDATE transfers SET delivery_status='RECEIVED',handover_result='ACCEPTED',
        final_outcome='COMPLETED',received_at=clock_timestamp()
    WHERE chain_id=next_offer;
    CALL complete_exchange(next_offer);
    CALL complete_exchange(next_offer);
    PERFORM pg_temp.require(
        (SELECT status='COMPLETED' AND completed_at IS NOT NULL FROM exchange_chains WHERE id=next_offer)
        AND NOT EXISTS (SELECT 1 FROM item_reservations WHERE chain_id=next_offer)
        AND (SELECT count(*)=2 AND bool_and(availability_status='ARCHIVED') FROM items WHERE id IN (102,103))
        AND (SELECT count(*)=2 AND bool_and(status='FULFILLED') FROM wishes WHERE id IN (201,203))
        AND (SELECT status='CANCELLED' FROM wishes WHERE id=extra_wish)
        AND (SELECT count(*)=1 FROM audit_log
             WHERE entity_type='exchange_chains' AND entity_id=next_offer AND action_code='EXCHANGE_COMPLETED'),
        'закрытие архивирует вещи, закрывает желания, освобождает резервы и записывает аудит один раз');
    RAISE NOTICE 'UC-02: отказ и успешная приёмка записаны, повтор успешной приёмки не создал акт.';
    RAISE NOTICE 'UC-04: цепочка COMPLETED, 2 вещи архивированы, 2 желания исполнены, 0 резервов, 1 запись закрытия.';

    expired_offer := propose_exchange(104,20,4,interval '2 seconds');
    SELECT confirmation_deadline INTO deadline FROM exchange_chains WHERE id=expired_offer;
    PERFORM pg_temp.require(deadline IS NOT NULL,'опубликовано предложение из четырёх вещей');
    PERFORM pg_sleep(greatest(extract(epoch FROM deadline-clock_timestamp()),0)::double precision+0.05);
    SELECT * INTO answer FROM expire_exchange_offers(1000) e WHERE e.chain_id=expired_offer;
    PERFORM pg_temp.require(answer.released_item_ids=ARRAY[104,105,106,107]::bigint[],
                            'просрочка освобождает четыре вещи');
    PERFORM pg_temp.require((SELECT status='CANCELLED' FROM exchange_chains WHERE id=expired_offer)
        AND (SELECT count(*)=4 AND bool_and(decision_status='EXPIRED')
             FROM chain_participants WHERE chain_id=expired_offer),'просрочка фиксирует отмену и четыре истёкших ответа');

    -- UC-04. Проверка данных для сверки, покрывающая обе стороны каждой операции.
    PERFORM pg_temp.require(NOT EXISTS(
        SELECT 1 FROM ledger_entries GROUP BY operation_group_id
        HAVING count(*)<>2 OR sum(CASE entry_type WHEN 'CREDIT' THEN amount ELSE -amount END)<>0
    ) AND EXISTS (SELECT 1 FROM ledger_entries),'проводки каждой операции сбалансированы');

    RAISE NOTICE 'Проверены 5 вызываемых функций, 2 процедуры, ограничения DDL, триггеры и баланс проводок.';
END;
$$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
