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

-- Стрелка идёт от предлагаемой вещи к той, которую получит её владелец.
-- Для конкретной вещи читаем только соседей в пределах допуска. NULL оставляет
-- прежнюю диагностическую выборку явных желаний (без всех пар свободных вещей).
CREATE OR REPLACE FUNCTION krug_live_exchange_edges(p_tolerance numeric, p_item_id bigint)
RETURNS TABLE (
    wish_id bigint, wish_created_at timestamptz,
    offered_item_id bigint, desired_item_id bigint,
    offered_owner_id integer, desired_owner_id integer
) LANGUAGE sql STABLE AS $$
    WITH candidates AS (
        -- Исходящие звенья: от выбранной вещи к сопоставимым экземплярам.
        SELECT w.id AS wish_id, offered.id AS offered_id, desired.id AS desired_id
        FROM items offered
        JOIN wishes w ON w.item_id = offered.id AND w.status = 'ACTIVE'
        JOIN items desired ON desired.exchange_value BETWEEN offered.exchange_value - p_tolerance
                                                        AND offered.exchange_value + p_tolerance
            AND (w.category_id IS NULL OR desired.category_id = w.category_id)
            AND (w.target_item_id IS NULL OR desired.id = w.target_item_id)
        WHERE offered.id = p_item_id
          AND desired.availability_status = 'AVAILABLE' AND desired.moderation_status = 'APPROVED'
        UNION ALL
        -- Входящие звенья: желания владельцев сопоставимых экземпляров.
        SELECT w.id, offered.id, desired.id
        FROM items desired
        JOIN items offered ON offered.exchange_value BETWEEN desired.exchange_value - p_tolerance
                                                        AND desired.exchange_value + p_tolerance
        JOIN wishes w ON w.item_id = offered.id AND w.status = 'ACTIVE'
            AND (w.category_id IS NULL OR desired.category_id = w.category_id)
            AND (w.target_item_id IS NULL OR desired.id = w.target_item_id)
        WHERE desired.id = p_item_id AND offered.id <> p_item_id
          AND offered.availability_status = 'AVAILABLE' AND offered.moderation_status = 'APPROVED'
        UNION ALL
        SELECT w.id, offered.id, desired.id
        FROM wishes w
        JOIN items offered ON offered.id = w.item_id
        JOIN items desired ON desired.category_id = w.category_id
            AND desired.exchange_value BETWEEN offered.exchange_value - p_tolerance
                                           AND offered.exchange_value + p_tolerance
            AND (w.target_item_id IS NULL OR desired.id = w.target_item_id)
        WHERE p_item_id IS NULL AND w.status = 'ACTIVE' AND w.category_id IS NOT NULL
          AND desired.availability_status = 'AVAILABLE' AND desired.moderation_status = 'APPROVED'
    )
    SELECT w.id, w.created_at, offered.id, desired.id, offered.owner_id, desired.owner_id
    FROM candidates c
    JOIN wishes w ON w.id = c.wish_id
    JOIN items offered ON offered.id = c.offered_id
    JOIN items desired ON desired.id = c.desired_id
    JOIN participants op ON op.id = offered.owner_id AND op.status = 'ACTIVE' AND op.email_verified
    JOIN participants dp ON dp.id = desired.owner_id AND dp.status = 'ACTIVE' AND dp.email_verified
    JOIN roles participant_role ON participant_role.code = 'PARTICIPANT'
    JOIN participant_roles opr ON opr.participant_id = op.id AND opr.role_id = participant_role.id
    JOIN participant_roles dpr ON dpr.participant_id = dp.id AND dpr.role_id = participant_role.id
    JOIN categories offered_category ON offered_category.id = offered.category_id AND offered_category.is_active
    JOIN categories desired_category ON desired_category.id = desired.category_id AND desired_category.is_active
    LEFT JOIN pickup_points point ON point.id = dp.default_pickup_point_id AND point.status = 'ACTIVE'
    WHERE offered.id <> desired.id AND offered.owner_id <> desired.owner_id
      AND offered.moderation_status = 'APPROVED' AND desired.moderation_status = 'APPROVED'
      AND offered.availability_status = 'AVAILABLE' AND desired.availability_status = 'AVAILABLE'
      AND (w.category_id IS NOT NULL OR NOT EXISTS (
          SELECT 1 FROM wishes explicit_wish
          WHERE explicit_wish.item_id = offered.id AND explicit_wish.status = 'ACTIVE' AND explicit_wish.category_id IS NOT NULL
      ))
      AND (w.min_value IS NULL OR desired.exchange_value >= w.min_value)
      AND (w.max_value IS NULL OR desired.exchange_value <= w.max_value)
      AND (nullif(btrim(w.city),'') IS NULL OR lower(btrim(w.city)) = lower(btrim(point.city)))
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
        JOIN wishes w ON w.id = e.wish_id AND w.category_id IS NOT NULL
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

-- История отказов и просрочек для направлений, замыкающихся на указанную вещь.
-- Административную отмену без отказа или просрочки сюда не включаем.
CREATE OR REPLACE FUNCTION krug_cycle_rejections(p_item_id bigint)
RETURNS TABLE (src bigint, chain_id bigint, rejected_at timestamptz)
LANGUAGE sql STABLE AS $$
    SELECT closing_link.offered_item_id, old_chain.id,
           coalesce(rejection.at,
               (SELECT max(a.created_at) FROM audit_log a WHERE a.entity_type = 'exchange_chains'
                AND a.entity_id = old_chain.id AND a.action_code = 'EXCHANGE_CANCELLED' AND a.result = 'SUCCESS'),
               old_chain.confirmation_deadline)
    FROM v_chain_links closing_link
    JOIN exchange_chains old_chain ON old_chain.id = closing_link.chain_id
    CROSS JOIN LATERAL (
        SELECT max(cp.decision_at) AS at
        FROM chain_participants cp WHERE cp.chain_id = old_chain.id
          AND cp.decision_status IN ('REJECTED','EXPIRED')
    ) rejection
    WHERE closing_link.desired_item_id = p_item_id AND old_chain.status = 'CANCELLED'
      AND (rejection.at IS NOT NULL
           OR (old_chain.cancel_reason IN ('Участник отказался','Истёк срок согласования')
               AND NOT EXISTS (
                   SELECT 1 FROM audit_log a WHERE a.entity_type = 'exchange_chains'
                     AND a.entity_id = old_chain.id AND a.action_code = 'CANCELLATION_REQUEST'
                     AND a.result = 'SUCCESS'
               )));
$$;

-- Поиск от выбранной вещи. Входящие желания фиксируют приоритет замыкания,
-- а DFS хранит только соседей текущего пути и не материализует граф каталога.
CREATE OR REPLACE FUNCTION krug_search_cycles_impl(
    p_item_id bigint, p_tolerance numeric, p_max_items integer,
    p_limit integer, p_for_proposal boolean, p_require_explicit boolean
) RETURNS TABLE (item_ids bigint[], wish_ids bigint[], receiving_wish_id bigint, receiving_wish_at timestamptz)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    start_owner integer;
    closing record;
    frontier bigint[];
    reached bigint[];
    distance_to_target jsonb;
    distances jsonb;
    hops integer;
    branches jsonb[];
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
    last_rejection_at timestamptz;
    replacement record;
    eligible_cycle boolean;
    returned integer := 0;
    steps integer := 0;
BEGIN
    PERFORM krug_check_search_limits(p_tolerance, p_max_items);
    SELECT owner_id INTO start_owner FROM items WHERE id = p_item_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Нужен идентификатор существующей вещи';
    END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Размер выборки циклов должен быть от 1 до 100';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM krug_live_exchange_edges(p_tolerance,p_item_id) e
        JOIN wishes w ON w.id = e.wish_id
        WHERE e.offered_item_id = p_item_id AND (NOT p_require_explicit OR w.category_id IS NOT NULL)
    ) THEN
        RETURN;
    END IF;

    -- Явное желание на стартовую вещь важнее свободного выбора. Совпадение
    -- указанного состояния повышает приоритет, затем действует очередь желаний.
    FOR closing IN
        WITH incoming AS MATERIALIZED (
            SELECT e.offered_item_id AS src, e.offered_owner_id AS owner,
                   e.wish_id AS wish, e.wish_created_at AS at, offered.exchange_value AS value,
                   (w.category_id IS NULL) AS is_open,
                   (w.desired_condition IS NOT DISTINCT FROM desired.condition) AS condition_matches
            FROM krug_live_exchange_edges(p_tolerance,p_item_id) e
            JOIN wishes w ON w.id = e.wish_id
            JOIN items offered ON offered.id = e.offered_item_id
            JOIN items desired ON desired.id = e.desired_item_id
            WHERE e.desired_item_id = p_item_id
              AND (NOT p_require_explicit OR w.category_id IS NOT NULL)
              AND (NOT p_for_proposal OR (
                EXISTS (SELECT 1 FROM participants p JOIN pickup_points pt ON pt.id = p.default_pickup_point_id
                        WHERE p.id = e.offered_owner_id AND pt.status = 'ACTIVE')
                AND EXISTS (SELECT 1 FROM participants p JOIN pickup_points pt ON pt.id = p.default_pickup_point_id
                            WHERE p.id = e.desired_owner_id AND pt.status = 'ACTIVE')
            ))
        ), primary_wishes AS (
            SELECT DISTINCT ON (src) src, wish, at
            FROM incoming
            ORDER BY src, is_open, condition_matches DESC, at, wish
        ), prior_rejections AS (
            SELECT h.src, h.chain_id, h.rejected_at
            FROM krug_cycle_rejections(p_item_id) h
            JOIN primary_wishes best ON best.src = h.src
        ), histories AS (
            SELECT src, min(rejected_at) AS first_rejection_at,
                   jsonb_object_agg(chain_id,rejected_at) AS rejections
            FROM prior_rejections GROUP BY src
        )
        -- Основной вариант дополняют только желания, которые могли появиться
        -- после отказа в одном из прежних циклов. Приоритет вычисляется по
        -- фактическому замыкающему желанию, а пригодность — по полному пути.
        SELECT i.src, i.owner, i.wish, i.at, i.value,
               best.wish AS primary_wish, best.at AS primary_at, h.rejections
        FROM incoming i
        JOIN primary_wishes best ON best.src = i.src
        LEFT JOIN histories h ON h.src = i.src
        WHERE i.wish = best.wish OR (NOT i.is_open AND i.at > h.first_rejection_at)
        ORDER BY i.is_open, i.condition_matches DESC, i.at, i.wish
    LOOP
        -- Обратная достижимость до замыкающей вещи. Через EXISTS ищем только
        -- новые вершины, одного предшественника не сохраняем несколько раз.
        -- Это необходимое условие достижимости: точные условия желания,
        -- состояние владельцев и уникальность владельца в пути проверяет DFS.
        -- Даже плотный слой свободных вещей хранится массивом вершин.
        frontier := ARRAY[closing.src]::bigint[];
        reached := frontier;
        distance_to_target := jsonb_build_object(closing.src::text,0);
        FOR hops IN 1..p_max_items-1 LOOP
            SELECT coalesce(array_agg(offered.id),ARRAY[]::bigint[])
            INTO frontier
            FROM items offered
            JOIN categories category ON category.id = offered.category_id AND category.is_active
            JOIN participants owner ON owner.id = offered.owner_id AND owner.status = 'ACTIVE' AND owner.email_verified
            JOIN roles participant_role ON participant_role.code = 'PARTICIPANT'
            JOIN participant_roles membership ON membership.participant_id = owner.id AND membership.role_id = participant_role.id
            WHERE offered.id <> ALL(reached)
              AND offered.moderation_status = 'APPROVED' AND offered.availability_status = 'AVAILABLE'
              AND offered.exchange_value BETWEEN closing.value - p_tolerance * hops
                                             AND closing.value + p_tolerance * hops
              AND NOT EXISTS (SELECT 1 FROM item_reservations ir WHERE ir.item_id = offered.id)
              AND EXISTS (
                  SELECT 1 FROM wishes w
                  WHERE w.item_id = offered.id AND w.status = 'ACTIVE'
                    AND (NOT p_require_explicit OR w.category_id IS NOT NULL)
                    AND (w.category_id IS NOT NULL OR NOT EXISTS (
                        SELECT 1 FROM wishes explicit_wish WHERE explicit_wish.item_id = offered.id
                          AND explicit_wish.status = 'ACTIVE' AND explicit_wish.category_id IS NOT NULL
                    ))
                    AND EXISTS (
                        SELECT 1 FROM items desired
                        WHERE desired.id = ANY(frontier) AND desired.owner_id <> offered.owner_id
                          AND desired.exchange_value BETWEEN offered.exchange_value - p_tolerance
                                                         AND offered.exchange_value + p_tolerance
                          AND (w.category_id IS NULL OR desired.category_id = w.category_id)
                          AND (w.target_item_id IS NULL OR desired.id = w.target_item_id)
                          AND (w.min_value IS NULL OR desired.exchange_value >= w.min_value)
                          AND (w.max_value IS NULL OR desired.exchange_value <= w.max_value)
                    )
              );
            EXIT WHEN cardinality(frontier) = 0;
            SELECT jsonb_object_agg(node,hops) INTO distances FROM unnest(frontier) AS f(node);
            distance_to_target := distance_to_target || distances;
            reached := reached || frontier;
        END LOOP;
        IF distance_to_target->p_item_id::text IS NULL THEN CONTINUE; END IF;

        path_items := ARRAY[p_item_id];
        path_owners := ARRAY[start_owner];
        path_wishes := ARRAY[]::bigint[];
        branches := ARRAY[NULL::jsonb];
        next_edges := ARRAY[0];

        WHILE cardinality(path_items) > 0 LOOP
            steps := steps + 1;
            IF steps > 250000 THEN
                RAISE EXCEPTION USING ERRCODE='22023',
                    MESSAGE='Слишком много вариантов обмена. Уменьшите допуск по оценке или максимальное число вещей';
            END IF;
            depth := cardinality(path_items);
            current_item := path_items[depth];

            IF current_item = closing.src THEN
                item_ids := path_items;
                wish_ids := path_wishes || closing.primary_wish;
                receiving_wish_id := closing.primary_wish;
                receiving_wish_at := closing.primary_at;
                -- Идентичность ранее отклонённого предложения определяется
                -- направленными парами вещей, независимо от старта цикла и
                -- от того, какое из прежних желаний сейчас имеет приоритет.
                SELECT max(matching.rejected_at) INTO last_rejection_at
                FROM (
                    SELECT h.value::timestamptz AS rejected_at
                    FROM jsonb_each_text(coalesce(closing.rejections,'{}'::jsonb)) h
                    JOIN v_chain_links old_edge ON old_edge.chain_id = h.key::bigint
                    GROUP BY h.key,h.value
                    HAVING count(*) = depth AND count(*) FILTER (
                        WHERE old_edge.desired_item_id = item_ids[1 + array_position(item_ids,old_edge.offered_item_id) % depth]
                    ) = count(*)
                ) matching;

                eligible_cycle := last_rejection_at IS NULL;
                IF NOT eligible_cycle AND EXISTS (
                    SELECT 1 FROM wishes w WHERE w.item_id = ANY(item_ids)
                      AND w.status = 'ACTIVE' AND w.category_id IS NOT NULL AND w.created_at > last_rejection_at
                ) THEN
                    -- Новое подходящее желание после последнего отказа позволяет
                    -- повторно рассмотреть этот цикл. Проверяем его только для
                    -- завершённого пути и выбираем одно лучшее, без ветвления DFS.
                    SELECT pair.pos, e.wish_id, e.wish_created_at INTO replacement
                    FROM generate_subscripts(item_ids,1) AS pair(pos)
                    CROSS JOIN LATERAL krug_live_exchange_edges(p_tolerance,item_ids[pair.pos]) e
                    JOIN wishes w ON w.id = e.wish_id
                    JOIN items desired ON desired.id = e.desired_item_id
                    WHERE e.offered_item_id = item_ids[pair.pos]
                      AND e.desired_item_id = item_ids[1 + pair.pos % depth]
                      AND w.category_id IS NOT NULL AND e.wish_created_at > last_rejection_at
                    ORDER BY (w.desired_condition IS NOT DISTINCT FROM desired.condition) DESC,
                             e.wish_created_at, e.wish_id
                    LIMIT 1;
                    IF FOUND THEN
                        wish_ids[replacement.pos] := replacement.wish_id;
                        IF replacement.pos = depth THEN
                            receiving_wish_id := replacement.wish_id;
                            receiving_wish_at := replacement.wish_created_at;
                        END IF;
                        eligible_cycle := true;
                    END IF;
                END IF;
                -- Если новый интерес заменил замыкающее желание, путь
                -- выдаётся только в его позиции общей очереди. В иных случаях
                -- путь возвращает основное желание, один раз за направление.
                IF eligible_cycle AND receiving_wish_id = closing.wish THEN
                    RETURN NEXT;
                    returned := returned + 1;
                    IF returned >= p_limit THEN RETURN; END IF;
                END IF;
            ELSIF depth < p_max_items THEN
                IF branches[depth] IS NULL THEN
                    -- В оставшихся переходах необходимо успеть дойти до
                    -- замыкающей вещи. Не допускаем повторов вещи и владельца.
                    SELECT coalesce(jsonb_agg(jsonb_build_object('dst',c.desired_item_id,
                            'owner',c.desired_owner_id,'wish',c.wish_id)
                        ORDER BY c.is_open, c.condition_matches DESC, c.wish_created_at,c.wish_id,
                            (c.desired_item_id = closing.src) DESC,c.desired_item_id), '[]'::jsonb)
                    INTO branch
                    FROM (
                        -- Для исходящего направления оставляем лучшее желание
                        -- по тому же приоритету, что и у замыкающего звена.
                        SELECT DISTINCT ON (e.desired_item_id) e.desired_item_id, e.desired_owner_id,
                               e.wish_id, e.wish_created_at, (w.category_id IS NULL) AS is_open,
                               (w.desired_condition IS NOT DISTINCT FROM desired.condition) AS condition_matches
                        FROM krug_live_exchange_edges(p_tolerance,current_item) e
                        JOIN wishes w ON w.id = e.wish_id
                        JOIN items desired ON desired.id = e.desired_item_id
                        WHERE e.offered_item_id = current_item
                          AND (NOT p_require_explicit OR w.category_id IS NOT NULL)
                          AND e.desired_item_id <> ALL(path_items) AND e.desired_owner_id <> ALL(path_owners)
                          AND (e.desired_owner_id <> closing.owner OR e.desired_item_id = closing.src)
                          AND (depth + 1 < p_max_items OR e.desired_item_id = closing.src)
                          AND (distance_to_target->>e.desired_item_id::text)::integer <= p_max_items - depth - 1
                          AND (NOT p_for_proposal OR EXISTS (
                              SELECT 1 FROM participants p JOIN pickup_points pt ON pt.id = p.default_pickup_point_id
                              WHERE p.id = e.desired_owner_id AND pt.status = 'ACTIVE'
                          ))
                        ORDER BY e.desired_item_id, is_open, condition_matches DESC, e.wish_created_at, e.wish_id
                    ) AS c;
                    branches[depth] := branch;
                END IF;
                branch := branches[depth];
                IF next_edges[depth] < jsonb_array_length(branch) THEN
                    edge := branch->next_edges[depth];
                    next_edges[depth] := next_edges[depth] + 1;
                    next_item := (edge->>'dst')::bigint;
                    next_owner := (edge->>'owner')::integer;
                    path_items := path_items || next_item;
                    path_owners := path_owners || next_owner;
                    path_wishes := path_wishes || (edge->>'wish')::bigint;
                    branches := array_append(branches, NULL::jsonb);
                    next_edges := next_edges || 0;
                    CONTINUE;
                END IF;
            END IF;

            path_items := path_items[1:depth-1];
            path_owners := path_owners[1:depth-1];
            path_wishes := path_wishes[1:depth-2];
            branches := branches[1:depth-1];
            next_edges := next_edges[1:depth-1];
        END LOOP;
    END LOOP;
END;
$$;

-- Прежняя сигнатура сохраняет предварительный поиск, включая открытые звенья.
CREATE OR REPLACE FUNCTION krug_search_cycles(
    p_item_id bigint, p_tolerance numeric, p_max_items integer,
    p_limit integer, p_for_proposal boolean
) RETURNS TABLE (item_ids bigint[], wish_ids bigint[], receiving_wish_id bigint, receiving_wish_at timestamptz)
LANGUAGE sql STABLE AS $$
    SELECT * FROM krug_search_cycles_impl(p_item_id,p_tolerance,p_max_items,p_limit,p_for_proposal,false);
$$;

CREATE OR REPLACE FUNCTION find_exchange_cycles(
    p_item_id bigint, p_tolerance numeric, p_max_items integer DEFAULT 6
) RETURNS TABLE (item_ids bigint[], wish_ids bigint[], receiving_wish_id bigint, receiving_wish_at timestamptz)
LANGUAGE sql STABLE AS $$
    SELECT * FROM krug_search_cycles(p_item_id,p_tolerance,p_max_items,100,true);
$$;

CREATE OR REPLACE FUNCTION krug_publish_cycle(
    p_item_ids bigint[], p_wish_ids bigint[], p_tolerance numeric,
    p_max_items integer, p_confirmation_window interval
) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    created_chain bigint;
    cycle_size integer;
    available_edges bigint;
    reserved_count integer;
    last_rejection_at timestamptz;
BEGIN
    PERFORM krug_check_search_limits(p_tolerance, p_max_items);
    IF p_confirmation_window IS NULL OR p_confirmation_window <= interval '0 second'
       OR p_confirmation_window > interval '30 days' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Срок согласования должен быть больше нуля и не больше 30 дней';
    END IF;

    cycle_size := cardinality(p_item_ids);
    IF p_item_ids IS NULL OR p_wish_ids IS NULL
       OR cycle_size NOT BETWEEN 2 AND p_max_items
       OR cardinality(p_wish_ids) <> cycle_size
       OR array_ndims(p_item_ids) <> 1 OR array_ndims(p_wish_ids) <> 1
       OR array_lower(p_item_ids,1) <> 1 OR array_lower(p_wish_ids,1) <> 1
       OR array_position(p_item_ids,NULL) IS NOT NULL OR array_position(p_wish_ids,NULL) IS NOT NULL
       OR (SELECT count(DISTINCT id) FROM unnest(p_item_ids) AS i(id)) <> cycle_size THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Нужен замкнутый цикл разных вещей и по одному желанию на вещь';
    END IF;

    -- Общая очередь публикации для учебной базы.
    PERFORM pg_advisory_xact_lock(758732, 1);

    -- Стабильный порядок блокировок, затем сверка с живыми данными.
    PERFORM i.id FROM items i WHERE i.id = ANY(p_item_ids) ORDER BY i.id FOR UPDATE;
    IF (SELECT count(DISTINCT i.owner_id) FROM items i WHERE i.id = ANY(p_item_ids)) <> cycle_size THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'Состав участников изменился, повторите подбор';
    END IF;
    PERFORM w.id FROM wishes w WHERE w.item_id = ANY(p_item_ids) ORDER BY w.id FOR UPDATE;
    PERFORM p.id FROM participants p
    WHERE p.id IN (SELECT i.owner_id FROM items i WHERE i.id = ANY(p_item_ids))
    ORDER BY p.id FOR SHARE;
    PERFORM pr.participant_id FROM participant_roles pr JOIN roles r ON r.id = pr.role_id
    WHERE r.code = 'PARTICIPANT'
      AND pr.participant_id IN (SELECT i.owner_id FROM items i WHERE i.id = ANY(p_item_ids))
    ORDER BY pr.participant_id FOR SHARE OF pr, r;
    PERFORM point.id FROM pickup_points point
    WHERE point.id IN (SELECT p.default_pickup_point_id FROM participants p
                       JOIN items i ON i.owner_id = p.id WHERE i.id = ANY(p_item_ids))
    ORDER BY point.id FOR SHARE;
    PERFORM c.id FROM categories c
    WHERE c.id IN (SELECT i.category_id FROM items i WHERE i.id = ANY(p_item_ids))
    ORDER BY c.id FOR SHARE;
    SELECT count(*) INTO available_edges
    FROM generate_subscripts(p_item_ids, 1) AS edge(pos)
    CROSS JOIN LATERAL krug_live_exchange_edges(p_tolerance, p_item_ids[edge.pos]) e
    JOIN wishes w ON w.id = e.wish_id AND w.category_id IS NOT NULL
    JOIN participants p ON p.id = e.desired_owner_id
    JOIN pickup_points point ON point.id = p.default_pickup_point_id AND point.status = 'ACTIVE'
    WHERE e.wish_id = p_wish_ids[edge.pos]
      AND e.offered_item_id = p_item_ids[edge.pos]
      AND e.desired_item_id = p_item_ids[CASE WHEN edge.pos = cycle_size THEN 1 ELSE edge.pos + 1 END];
    IF available_edges <> cycle_size THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'Условия обмена изменились, повторите подбор';
    END IF;

    -- Проверяем тот же физический круг независимо от поворота и wish_id
    -- старых звеньев. В повторной попытке должно участвовать новое желание.
    SELECT max(matching.rejected_at) INTO last_rejection_at
    FROM (
        SELECT h.rejected_at
        FROM krug_cycle_rejections(p_item_ids[1]) h
        JOIN v_chain_links old_edge ON old_edge.chain_id = h.chain_id
        WHERE h.src = p_item_ids[cycle_size]
        GROUP BY h.chain_id,h.rejected_at
        HAVING count(*) = cycle_size AND count(*) FILTER (
            WHERE old_edge.desired_item_id = p_item_ids[1 + array_position(p_item_ids,old_edge.offered_item_id) % cycle_size]
        ) = count(*)
    ) matching;
    IF last_rejection_at IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM wishes w WHERE w.id = ANY(p_wish_ids) AND w.created_at > last_rejection_at
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'Этот круг уже был отклонён, повторите подбор';
    END IF;

    INSERT INTO exchange_chains (value_tolerance, confirmation_deadline)
    VALUES (p_tolerance, clock_timestamp() + p_confirmation_window)
    RETURNING id INTO created_chain;

    -- Звенья из других частей цикла могли ещё не быть материализованы.
    INSERT INTO possible_links (wish_id, desired_item_id)
    SELECT p_wish_ids[edge.pos],
           p_item_ids[CASE WHEN edge.pos = cycle_size THEN 1 ELSE edge.pos + 1 END]
    FROM generate_subscripts(p_item_ids, 1) AS edge(pos)
    ORDER BY 1, 2
    ON CONFLICT (wish_id, desired_item_id) DO NOTHING;

    INSERT INTO chain_links (chain_id, possible_link_id, offered_value, desired_value)
    SELECT created_chain, pl.id, offered.exchange_value, desired.exchange_value
    FROM generate_subscripts(p_item_ids, 1) AS edge(pos)
    JOIN items offered ON offered.id = p_item_ids[edge.pos]
    JOIN items desired ON desired.id = p_item_ids[CASE WHEN edge.pos = cycle_size THEN 1 ELSE edge.pos + 1 END]
    JOIN possible_links pl ON pl.wish_id = p_wish_ids[edge.pos] AND pl.desired_item_id = desired.id;

    INSERT INTO chain_participants (chain_id, participant_id, hold_status)
    SELECT created_chain, i.owner_id, 'NOT_REQUIRED'
    FROM items i WHERE i.id = ANY(p_item_ids);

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
            jsonb_build_object('start_item_id', p_item_ids[1], 'receiving_wish_id', p_wish_ids[cycle_size]));
    RETURN created_chain;
END;
$$;

-- Ручной путь выбирает первый готовый круг и публикует его тем же способом.
CREATE OR REPLACE FUNCTION propose_exchange(
    p_item_id bigint, p_tolerance numeric, p_max_items integer DEFAULT 6,
    p_confirmation_window interval DEFAULT interval '24 hours'
) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    selected record;
BEGIN
    PERFORM krug_check_search_limits(p_tolerance, p_max_items);
    IF p_confirmation_window IS NULL OR p_confirmation_window <= interval '0 second'
       OR p_confirmation_window > interval '30 days' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Срок согласования должен быть больше нуля и не больше 30 дней';
    END IF;

    PERFORM pg_advisory_xact_lock(758732, 1);
    PERFORM refresh_exchange_candidates(p_item_id, p_tolerance);
    SELECT cycle.* INTO selected
    FROM krug_search_cycles_impl(p_item_id,p_tolerance,p_max_items,1,true,true) cycle;
    IF NOT FOUND THEN RETURN NULL; END IF;
    RETURN krug_publish_cycle(selected.item_ids,selected.wish_ids,p_tolerance,p_max_items,p_confirmation_window);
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
