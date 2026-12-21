-- Вызываемые бизнес-операции для 01_schema.sql. Функции работают внутри
-- транзакции вызывающей стороны. Уведомления и повторный подбор идут после COMMIT.
BEGIN;

CREATE OR REPLACE FUNCTION krug_check_search_limits(p_tolerance numeric, p_max_items integer)
RETURNS void LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    IF p_tolerance IS NULL OR p_tolerance NOT BETWEEN 0 AND 9999999999.99
       OR p_tolerance <> round(p_tolerance, 2) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Допуск должен быть неотрицательным числом с точностью до 0,01';
    END IF;
    IF p_max_items IS NULL OR p_max_items NOT BETWEEN 2 AND 8 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Размер цикла должен быть от 2 до 8';
    END IF;
END;
$$;

-- NULL в p_item_id означает весь каталог. Стрелка идёт от предлагаемой
-- вещи к той, которую получит её владелец.
CREATE OR REPLACE FUNCTION krug_live_exchange_edges(p_tolerance numeric, p_item_id bigint)
RETURNS TABLE (
    wish_id bigint, wish_created_at timestamptz,
    offered_item_id bigint, desired_item_id bigint,
    offered_owner_id integer, desired_owner_id integer
) LANGUAGE sql STABLE AS $$
    SELECT w.id, w.created_at, offered.id, desired.id, offered.owner_id, desired.owner_id
    FROM wishes w
    JOIN items offered ON offered.id = w.item_id
    JOIN items desired ON desired.category_id = w.category_id
       AND desired.exchange_value BETWEEN offered.exchange_value - p_tolerance
                                      AND offered.exchange_value + p_tolerance
    JOIN participants op ON op.id = offered.owner_id AND op.status = 'ACTIVE' AND op.email_verified
    JOIN participants dp ON dp.id = desired.owner_id AND dp.status = 'ACTIVE' AND dp.email_verified
    JOIN categories category ON category.id = w.category_id AND category.is_active
    LEFT JOIN pickup_points point ON point.id = dp.default_pickup_point_id AND point.status = 'ACTIVE'
    WHERE w.status = 'ACTIVE'
      AND offered.id <> desired.id
      AND offered.owner_id <> desired.owner_id
      AND offered.moderation_status = 'APPROVED' AND desired.moderation_status = 'APPROVED'
      AND offered.availability_status = 'AVAILABLE' AND desired.availability_status = 'AVAILABLE'
      AND (p_item_id IS NULL OR p_item_id IN (offered.id, desired.id))
      AND (w.target_item_id IS NULL OR w.target_item_id = desired.id)
      AND (w.desired_condition IS NULL OR w.desired_condition = desired.condition)
      AND (w.min_value IS NULL OR desired.exchange_value >= w.min_value)
      AND (w.max_value IS NULL OR desired.exchange_value <= w.max_value)
      AND (w.city IS NULL OR lower(btrim(w.city)) = lower(btrim(point.city)))
      AND NOT EXISTS (
          SELECT 1 FROM item_reservations ir WHERE ir.item_id IN (offered.id, desired.id)
      );
$$;

CREATE OR REPLACE FUNCTION refresh_exchange_candidates(
    p_item_id bigint, p_tolerance numeric
) RETURNS TABLE (outgoing_count bigint, incoming_count bigint, new_links bigint)
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM krug_check_search_limits(p_tolerance, 2);
    IF p_item_id IS NULL OR NOT EXISTS (SELECT 1 FROM items WHERE id = p_item_id) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Нужен идентификатор существующей вещи';
    END IF;

    RETURN QUERY
    WITH edges AS MATERIALIZED (SELECT * FROM krug_live_exchange_edges(p_tolerance, p_item_id)),
    inserted AS (
        INSERT INTO possible_links (wish_id, desired_item_id)
        SELECT e.wish_id, e.desired_item_id FROM edges e
        ORDER BY e.wish_id, e.desired_item_id
        ON CONFLICT (wish_id, desired_item_id) DO NOTHING
        RETURNING 1
    )
    SELECT count(*) FILTER (WHERE e.offered_item_id = p_item_id),
           count(*) FILTER (WHERE e.desired_item_id = p_item_id),
           (SELECT count(*) FROM inserted)
    FROM edges e;
END;
$$;

-- Search by incoming wish priority. Reverse reachability prunes branches
-- that cannot close within the remaining depth. DFS emits paths in item-ID
-- order without materializing every simple path in a dense component.
CREATE OR REPLACE FUNCTION krug_search_cycles(
    p_item_id bigint, p_tolerance numeric, p_max_items integer,
    p_limit integer, p_for_proposal boolean
) RETURNS TABLE (item_ids bigint[], wish_ids bigint[], receiving_wish_id bigint, receiving_wish_at timestamptz)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    start_owner integer;
    forward_edges jsonb;
    reverse_edges jsonb;
    distance_to_target jsonb;
    closing record;
    branch jsonb;
    edge jsonb;
    path_items bigint[];
    path_owners integer[];
    path_wishes bigint[];
    next_edges integer[];
    depth integer;
    current_item bigint;
    next_item bigint;
    next_owner integer;
    next_wish bigint;
    returned integer := 0;
    steps integer := 0;
BEGIN
    PERFORM krug_check_search_limits(p_tolerance, p_max_items);
    SELECT owner_id INTO start_owner FROM items WHERE id=p_item_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Нужен идентификатор существующей вещи';
    END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Размер выборки циклов должен быть от 1 до 100';
    END IF;

    WITH edges AS MATERIALIZED (
        SELECT DISTINCT ON (e.offered_item_id,e.desired_item_id) e.*
        FROM krug_live_exchange_edges(p_tolerance,NULL) e
        WHERE NOT p_for_proposal OR (
            EXISTS(SELECT 1 FROM participants p JOIN pickup_points pt ON pt.id=p.default_pickup_point_id
                   WHERE p.id=e.offered_owner_id AND pt.status='ACTIVE')
            AND EXISTS(SELECT 1 FROM participants p JOIN pickup_points pt ON pt.id=p.default_pickup_point_id
                   WHERE p.id=e.desired_owner_id AND pt.status='ACTIVE')
        )
        ORDER BY e.offered_item_id,e.desired_item_id,e.wish_created_at,e.wish_id
    ), outbound AS (
        SELECT offered_item_id AS node,
               jsonb_agg(jsonb_build_object('dst',desired_item_id,'owner',desired_owner_id,'wish',wish_id)
                         ORDER BY desired_item_id) AS links
        FROM edges GROUP BY offered_item_id
    ), inbound AS (
        SELECT desired_item_id AS node,
               jsonb_agg(jsonb_build_object('src',offered_item_id,'wish',wish_id,'at',wish_created_at)) AS links
        FROM edges GROUP BY desired_item_id
    )
    SELECT (SELECT jsonb_object_agg(node,links) FROM outbound),
           (SELECT jsonb_object_agg(node,links) FROM inbound)
    INTO forward_edges,reverse_edges;

    IF forward_edges->p_item_id::text IS NULL OR reverse_edges->p_item_id::text IS NULL THEN
        RETURN;
    END IF;

    -- Each closing edge fixes the receiving wish. We search the oldest
    -- eligible closing wishes first, even when shorter cycles also exist.
    FOR closing IN
        SELECT c.* FROM jsonb_to_recordset(reverse_edges->p_item_id::text)
             AS c(src bigint,wish bigint,at timestamptz)
        ORDER BY c.at,c.wish
    LOOP
        WITH RECURSIVE reach(node,hops) AS (
            SELECT closing.src::bigint,0
            UNION
            SELECT (incoming.value->>'src')::bigint,reach.hops+1
            FROM reach
            CROSS JOIN LATERAL jsonb_array_elements(coalesce(reverse_edges->reach.node::text,'[]'::jsonb)) incoming
            WHERE reach.hops<p_max_items-1
        ), nearest AS (
            SELECT node,min(hops) AS hops FROM reach GROUP BY node
        )
        SELECT jsonb_object_agg(node,hops) INTO distance_to_target FROM nearest;

        IF distance_to_target->p_item_id::text IS NULL THEN CONTINUE; END IF;
        path_items := ARRAY[p_item_id];
        path_owners := ARRAY[start_owner];
        path_wishes := ARRAY[]::bigint[];
        next_edges := ARRAY[0];

        WHILE cardinality(path_items)>0 LOOP
            steps := steps+1;
            IF steps>250000 THEN
                RAISE EXCEPTION USING ERRCODE='22023',
                    MESSAGE='Слишком много вариантов обмена. Уменьшите допуск по оценке или максимальное число вещей';
            END IF;
            depth := cardinality(path_items);
            current_item := path_items[depth];

            IF current_item=closing.src THEN
                item_ids := path_items;
                wish_ids := path_wishes || closing.wish;
                receiving_wish_id := closing.wish;
                receiving_wish_at := closing.at;
                IF NOT p_for_proposal OR NOT EXISTS (
                    SELECT 1 FROM exchange_chains old_chain
                    JOIN chain_links cl ON cl.chain_id=old_chain.id
                    JOIN possible_links pl ON pl.id=cl.possible_link_id
                    WHERE old_chain.status='CANCELLED'
                      AND old_chain.cancel_reason IN ('Участник отказался','Истёк срок согласования')
                    GROUP BY old_chain.id
                    HAVING count(*)=depth AND count(*) FILTER (
                        WHERE pl.desired_item_id=item_ids[
                            1+array_position(wish_ids,pl.wish_id)%depth
                        ]
                    )=count(*)
                ) THEN
                    RETURN NEXT;
                    returned := returned+1;
                    IF returned>=p_limit THEN RETURN; END IF;
                END IF;
            ELSE
                branch := forward_edges->current_item::text;
                IF depth<p_max_items AND next_edges[depth]<coalesce(jsonb_array_length(branch),0) THEN
                    edge := branch->next_edges[depth];
                    next_edges[depth] := next_edges[depth]+1;
                    next_item := (edge->>'dst')::bigint;
                    next_owner := (edge->>'owner')::integer;
                    next_wish := (edge->>'wish')::bigint;
                    IF next_item<>ALL(path_items) AND next_owner<>ALL(path_owners)
                       AND (distance_to_target->>next_item::text)::integer<=p_max_items-depth-1 THEN
                        path_items := path_items || next_item;
                        path_owners := path_owners || next_owner;
                        path_wishes := path_wishes || next_wish;
                        next_edges := next_edges || 0;
                    END IF;
                    CONTINUE;
                END IF;
            END IF;

            -- Backtrack from a completed cycle or a dead branch.
            path_items := path_items[1:depth-1];
            path_owners := path_owners[1:depth-1];
            path_wishes := path_wishes[1:depth-2];
            next_edges := next_edges[1:depth-1];
        END LOOP;
    END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION find_exchange_cycles(
    p_item_id bigint, p_tolerance numeric, p_max_items integer DEFAULT 5
) RETURNS TABLE (item_ids bigint[], wish_ids bigint[], receiving_wish_id bigint, receiving_wish_at timestamptz)
LANGUAGE sql STABLE AS $$
    SELECT * FROM krug_search_cycles(p_item_id,p_tolerance,p_max_items,100,false);
$$;

CREATE OR REPLACE FUNCTION propose_exchange(
    p_item_id bigint, p_tolerance numeric, p_max_items integer DEFAULT 5,
    p_confirmation_window interval DEFAULT interval '24 hours'
) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    selected record;
    created_chain bigint;
    cycle_size integer;
    available_edges bigint;
    reserved_count integer;
BEGIN
    PERFORM krug_check_search_limits(p_tolerance, p_max_items);
    IF p_confirmation_window IS NULL OR p_confirmation_window <= interval '0 second'
       OR p_confirmation_window > interval '30 days' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Срок согласования должен быть больше нуля и не больше 30 дней';
    END IF;

    -- Общая очередь публикации для учебной базы. Все подборы используют этот
    -- ключ, поэтому пересекающиеся циклы не конкурируют за резерв до ранжирования.
    PERFORM pg_advisory_xact_lock(758732, 1);

    PERFORM refresh_exchange_candidates(p_item_id, p_tolerance);
    SELECT cycle.* INTO selected
    FROM krug_search_cycles(p_item_id,p_tolerance,p_max_items,1,true) cycle;
    IF NOT FOUND THEN RETURN NULL; END IF;
    cycle_size := cardinality(selected.item_ids);

    -- Стабильный порядок блокировок, затем сверка с живыми данными.
    PERFORM i.id FROM items i WHERE i.id = ANY(selected.item_ids) ORDER BY i.id FOR UPDATE;
    PERFORM w.id FROM wishes w WHERE w.id = ANY(selected.wish_ids) ORDER BY w.id FOR UPDATE;
    SELECT count(*) INTO available_edges
    FROM generate_subscripts(selected.item_ids, 1) AS edge(pos)
    JOIN krug_live_exchange_edges(p_tolerance, NULL) e
      ON e.wish_id = selected.wish_ids[edge.pos]
     AND e.offered_item_id = selected.item_ids[edge.pos]
     AND e.desired_item_id = selected.item_ids[CASE WHEN edge.pos = cycle_size THEN 1 ELSE edge.pos + 1 END];
    IF available_edges <> cycle_size THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'Условия обмена изменились, повторите подбор';
    END IF;

    INSERT INTO exchange_chains (value_tolerance, confirmation_deadline)
    VALUES (p_tolerance, clock_timestamp() + p_confirmation_window)
    RETURNING id INTO created_chain;

    -- Звенья из других частей цикла могли ещё не быть материализованы.
    INSERT INTO possible_links (wish_id, desired_item_id)
    SELECT selected.wish_ids[edge.pos],
           selected.item_ids[CASE WHEN edge.pos = cycle_size THEN 1 ELSE edge.pos + 1 END]
    FROM generate_subscripts(selected.item_ids, 1) AS edge(pos)
    ORDER BY 1, 2
    ON CONFLICT (wish_id, desired_item_id) DO NOTHING;

    INSERT INTO chain_links (chain_id, possible_link_id, offered_value, desired_value)
    SELECT created_chain, pl.id, offered.exchange_value, desired.exchange_value
    FROM generate_subscripts(selected.item_ids, 1) AS edge(pos)
    JOIN items offered ON offered.id = selected.item_ids[edge.pos]
    JOIN items desired ON desired.id = selected.item_ids[CASE WHEN edge.pos = cycle_size THEN 1 ELSE edge.pos + 1 END]
    JOIN possible_links pl ON pl.wish_id = selected.wish_ids[edge.pos] AND pl.desired_item_id = desired.id;

    INSERT INTO chain_participants (chain_id, participant_id, hold_status)
    SELECT created_chain, i.owner_id, 'NOT_REQUIRED'
    FROM items i WHERE i.id = ANY(selected.item_ids);

    INSERT INTO item_reservations (item_id, chain_id, possible_link_id)
    SELECT e.desired_item_id, created_chain, e.possible_link_id
    FROM v_chain_links e WHERE e.chain_id = created_chain ORDER BY e.desired_item_id
    ON CONFLICT (item_id) DO NOTHING;
    GET DIAGNOSTICS reserved_count = ROW_COUNT;
    IF reserved_count <> cycle_size THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'Вещь уже резервируется, повторите подбор';
    END IF;

    UPDATE exchange_chains SET status = 'AWAITING_CONFIRMATION' WHERE id = created_chain;

    INSERT INTO audit_log (action_code, entity_type, entity_id, result, details)
    VALUES ('EXCHANGE_PROPOSED', 'exchange_chains', created_chain, 'SUCCESS',
            jsonb_build_object('start_item_id', p_item_id, 'receiving_wish_id', selected.receiving_wish_id));
    RETURN created_chain;
END;
$$;

-- Вызывается под блокировкой строки цепочки.
CREATE OR REPLACE FUNCTION krug_cancel_pending_offer(p_chain_id bigint, p_reason text)
RETURNS bigint[] LANGUAGE plpgsql AS $$
DECLARE
    freed_ids bigint[];
BEGIN
    PERFORM 1 FROM exchange_chains c WHERE c.id = p_chain_id
        AND c.status = 'AWAITING_CONFIRMATION' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Отменить можно только предложение на согласовании';
    END IF;

    WITH released AS (
        DELETE FROM item_reservations r WHERE r.chain_id = p_chain_id RETURNING r.item_id
    )
    SELECT COALESCE(array_agg(item_id ORDER BY item_id), ARRAY[]::bigint[])
    INTO freed_ids FROM released;
    UPDATE exchange_chains SET status = 'CANCELLED', cancel_reason = p_reason WHERE id = p_chain_id;
    INSERT INTO audit_log (action_code, entity_type, entity_id, result, details)
    VALUES ('EXCHANGE_CANCELLED', 'exchange_chains', p_chain_id, 'SUCCESS',
            jsonb_build_object('reason', p_reason, 'released_items', freed_ids));
    RETURN freed_ids;
END;
$$;

CREATE OR REPLACE FUNCTION krug_expire_locked_offer(p_chain_id bigint, p_now timestamptz)
RETURNS bigint[] LANGUAGE plpgsql AS $$
BEGIN
    UPDATE chain_participants p SET decision_status = 'EXPIRED', decision_at = p_now
    WHERE p.chain_id = p_chain_id AND p.decision_status = 'PENDING';
    RETURN krug_cancel_pending_offer(p_chain_id, 'Истёк срок согласования');
END;
$$;

CREATE OR REPLACE FUNCTION record_exchange_decision(
    p_chain_id bigint, p_participant_id integer, p_accept boolean
) RETURNS TABLE (chain_status varchar(30), released_item_ids bigint[])
LANGUAGE plpgsql AS $$
DECLARE
    chain exchange_chains%ROWTYPE;
    previous_decision varchar(30);
    decision varchar(30);
    decided_at timestamptz;
BEGIN
    IF p_accept IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Укажите согласие или отказ';
    END IF;
    SELECT c.* INTO chain FROM exchange_chains c WHERE c.id = p_chain_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Цепочка % не найдена', p_chain_id; END IF;
    SELECT p.decision_status INTO previous_decision FROM chain_participants p
    WHERE p.chain_id = p_chain_id AND p.participant_id = p_participant_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Участник не приглашён в эту цепочку'; END IF;

    decision := CASE WHEN p_accept THEN 'ACCEPTED' ELSE 'REJECTED' END;
    released_item_ids := ARRAY[]::bigint[];
    decided_at := clock_timestamp();
    IF chain.status = 'AWAITING_CONFIRMATION' AND chain.confirmation_deadline <= decided_at THEN
        released_item_ids := krug_expire_locked_offer(p_chain_id, decided_at);
        chain_status := 'CANCELLED';
        RETURN NEXT;
        RETURN;
    END IF;
    IF previous_decision = decision OR chain.status <> 'AWAITING_CONFIRMATION' THEN
        chain_status := chain.status;
        RETURN NEXT;
        RETURN;
    END IF;
    IF previous_decision <> 'PENDING' THEN
        RAISE EXCEPTION 'Ответ уже записан';
    END IF;

    UPDATE chain_participants p SET decision_status = decision, decision_at = decided_at
    WHERE p.chain_id = p_chain_id AND p.participant_id = p_participant_id;

    INSERT INTO audit_log (participant_id, action_code, entity_type, entity_id, result, details)
    VALUES (p_participant_id, 'EXCHANGE_DECISION', 'exchange_chains', p_chain_id, 'SUCCESS',
            jsonb_build_object('decision', decision));

    IF NOT p_accept THEN
        released_item_ids := krug_cancel_pending_offer(p_chain_id, 'Участник отказался');
        chain_status := 'CANCELLED';
    ELSIF NOT EXISTS (
        SELECT 1 FROM chain_participants cp WHERE cp.chain_id = p_chain_id AND cp.decision_status <> 'ACCEPTED'
    ) THEN
        -- Пока создаём передачи, владельцы не меняют выбранные пункты,
        -- а оператор не закрывает эти пункты.
        PERFORM p.id
        FROM participants p JOIN chain_participants cp ON cp.participant_id = p.id
        WHERE cp.chain_id = p_chain_id ORDER BY p.id FOR SHARE OF p;
        PERFORM point.id FROM pickup_points point
        WHERE EXISTS (
            SELECT 1 FROM chain_participants cp JOIN participants p ON p.id = cp.participant_id
            WHERE cp.chain_id = p_chain_id AND p.default_pickup_point_id = point.id
        )
        ORDER BY point.id FOR SHARE;
        IF EXISTS (
            SELECT 1 FROM chain_participants cp JOIN participants p ON p.id = cp.participant_id
            LEFT JOIN pickup_points point ON point.id = p.default_pickup_point_id AND point.status = 'ACTIVE'
            WHERE cp.chain_id = p_chain_id AND (p.status <> 'ACTIVE' OR point.id IS NULL)
        ) THEN
            RAISE EXCEPTION 'Для подтверждения у участников должны быть активные пункты выдачи';
        END IF;

        UPDATE exchange_chains SET status = 'CONFIRMED' WHERE id = p_chain_id;
        -- Физически желаемую вещь сдаёт её текущий владелец. Получатель —
        -- владелец вещи, указанной в желании как предлагаемая.
        INSERT INTO transfers (chain_id, possible_link_id, item_id, sender_id, recipient_id,
                               source_pickup_point_id, destination_pickup_point_id)
        SELECT e.chain_id, e.possible_link_id, e.desired_item_id, sender.id, recipient.id,
               sender.default_pickup_point_id, recipient.default_pickup_point_id
        FROM v_chain_links e
        JOIN participants sender ON sender.id = e.desired_owner_id
        JOIN participants recipient ON recipient.id = e.offered_owner_id
        WHERE e.chain_id = p_chain_id;
        INSERT INTO audit_log (action_code, entity_type, entity_id, result)
        VALUES ('EXCHANGE_CONFIRMED', 'exchange_chains', p_chain_id, 'SUCCESS');
        chain_status := 'CONFIRMED';
    ELSE
        chain_status := 'AWAITING_CONFIRMATION';
    END IF;
    RETURN NEXT;
END;
$$;

CREATE OR REPLACE FUNCTION expire_exchange_offers(p_limit integer DEFAULT 100)
RETURNS TABLE (chain_id bigint, released_item_ids bigint[])
LANGUAGE plpgsql AS $$
DECLARE
    target_id bigint;
    cutoff timestamptz := clock_timestamp();
BEGIN
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 1000 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Размер пакета должен быть от 1 до 1000';
    END IF;
    FOR target_id IN
        SELECT c.id FROM exchange_chains c
        WHERE c.status = 'AWAITING_CONFIRMATION' AND c.confirmation_deadline <= cutoff
        ORDER BY c.confirmation_deadline, c.id
        LIMIT p_limit FOR UPDATE OF c SKIP LOCKED
    LOOP
        chain_id := target_id;
        released_item_ids := krug_expire_locked_offer(target_id, cutoff);
        RETURN NEXT;
    END LOOP;
END;
$$;

COMMIT;
