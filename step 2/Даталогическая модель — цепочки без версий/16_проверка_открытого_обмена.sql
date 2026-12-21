-- Отдельная регрессия для тестовой схемы после 01/03/09 или миграции 15.
-- Установить search_path тестовой схемы. Изменения откатываются.
\set ON_ERROR_STOP on
BEGIN;

INSERT INTO pickup_points (id, name, address, city, status)
VALUES (-16001, 'Регрессионный пункт', 'Тестовый адрес', 'Тестовый город', 'ACTIVE');
INSERT INTO participants (id, email, password_hash, full_name, email_verified, status, default_pickup_point_id)
SELECT -16000-g, 'exchange-regression-'||g||'@example.test', 'fixture', 'Участник '||g, true, 'ACTIVE', -16001
FROM generate_series(1,9) g;
-- В пустой схеме справочник ролей ещё не заполнен; в ранее заполненной
-- схеме используем существующий ID роли, не полагаясь на номер 1.
INSERT INTO roles (id,code,name)
SELECT -16001,'PARTICIPANT','Участник'
WHERE NOT EXISTS (SELECT 1 FROM roles WHERE code='PARTICIPANT');
INSERT INTO participant_roles (participant_id,role_id)
SELECT p.id,r.id FROM participants p CROSS JOIN roles r
WHERE p.id BETWEEN -16009 AND -16001 AND r.code='PARTICIPANT';
INSERT INTO categories (id, name)
SELECT -16000-g, 'Регрессионная категория '||g FROM generate_series(1,9) g;
INSERT INTO items (id, owner_id, category_id, title, condition, declared_value, moderation_status, availability_status)
VALUES (-16001,-16001,-16001,'A','GOOD',8000000000,'APPROVED','AVAILABLE'),
       (-16002,-16002,-16002,'B','GOOD',8000000019,'APPROVED','AVAILABLE'),
       (-16003,-16003,-16003,'C','GOOD',8000000000,'APPROVED','AVAILABLE'),
       (-16004,-16004,-16004,'D','USED',7999999981,'APPROVED','AVAILABLE'),
       (-16005,-16005,-16005,'X','GOOD',8000001000,'APPROVED','AVAILABLE'),
       (-16006,-16006,-16006,'Y','GOOD',8000001000,'APPROVED','AVAILABLE'),
       (-16007,-16007,-16006,'Z','GOOD',8000001000,'APPROVED','AVAILABLE'),
       (-16008,-16008,-16006,'W','GOOD',8000001000,'APPROVED','AVAILABLE'),
       (-16009,-16009,-16009,'No cycle','GOOD',8000002000,'APPROVED','AVAILABLE');
INSERT INTO wishes (id,item_id,category_id,target_item_id,desired_condition,status,created_at)
VALUES (-16101,-16001,-16002,-16002,NULL,'ACTIVE',now()-interval '2 days'),
       (-16102,-16002,NULL,NULL,NULL,'ACTIVE',now()-interval '8 days'),
       (-16103,-16003,-16004,NULL,'GOOD','ACTIVE',now()-interval '2 days'),
       (-16104,-16004,-16001,-16001,NULL,'ACTIVE',now()-interval '2 days'),
       (-16111,-16001,NULL,NULL,NULL,'ACTIVE',now()-interval '8 days'),
       (-16105,-16005,-16006,NULL,NULL,'ACTIVE',now()),
       (-16106,-16006,-16005,-16005,'NEW','ACTIVE',now()-interval '3 days'),
       (-16107,-16007,-16005,-16005,'GOOD','ACTIVE',now()-interval '2 days'),
       (-16108,-16008,-16005,-16005,'GOOD','ACTIVE',now()-interval '1 day'),
       (-16109,-16009,-16005,-16005,NULL,'ACTIVE',now()),
       -- X и Z могут выбрать друг друга и по категории, и по конкретной вещи.
       (-16125,-16005,-16006,-16007,'GOOD','ACTIVE',now()),
       (-16117,-16007,-16005,NULL,'GOOD','ACTIVE',now()-interval '1 day'),
       (-16118,-16007,-16005,NULL,'NEW','ACTIVE',now()-interval '4 days');

-- Для проверки двух параллельных сессий на отдельной локальной БД:
-- psql -v krug_concurrency_fixture=1 -f 16_проверка_открытого_обмена.sql
-- Эта ветка сохраняет только фикстуру. Далее в первой сессии выполнить
-- BEGIN; SELECT propose_exchange(-16001,20,6); (оставить транзакцию открытой).
-- Во второй: SELECT propose_exchange(-16003,20,6); должен ждать первую.
-- После COMMIT первой вторая вернёт NULL; на A–D ровно четыре резерва одного chain_id.
-- Для проверки rollback первой повторить на новой фикстуре. Вторая сессия
-- после ROLLBACK получит единственный полный резерв. Удалить тестовую БД после опыта.
\if :{?krug_concurrency_fixture}
COMMIT;
\quit
\endif

DO $$
DECLARE
    first_offer bigint;
    alternative bigint;
    new_offer bigint;
    invalid_offer bigint;
    draft_wish bigint;
    unavailable_reason text;
    answer record;
    cycle record;
BEGIN
    BEGIN
        INSERT INTO wishes(item_id,status) VALUES (-16002,'ACTIVE');
        RAISE EXCEPTION 'Duplicate marker accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO wishes(item_id,target_item_id,status) VALUES (-16009,-16005,'ACTIVE');
        RAISE EXCEPTION 'Target without category accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    SELECT * INTO answer FROM refresh_exchange_candidates(-16001,20);
    IF answer.outgoing_count <> 1 OR answer.incoming_count <> 2 OR answer.new_links <> 2 THEN
        RAISE EXCEPTION 'Incorrect edges for marker with explicit wish: %',answer;
    END IF;
    IF (SELECT new_links FROM refresh_exchange_candidates(-16001,20)) <> 0
       OR EXISTS (SELECT 1 FROM possible_links WHERE wish_id IN (-16102,-16111)) THEN
        RAISE EXCEPTION 'Refresh materialized free pairs';
    END IF;

    -- Свободный B исключается при отзыве роли или отключении его категории.
    -- Проверяем входящие и исходящие звенья, обычную публикацию и прямой UPDATE
    -- полностью собранной цепочки. Подтранзакция откатит тестовые изменения.
    FOREACH unavailable_reason IN ARRAY ARRAY['role','category'] LOOP
        BEGIN
            IF unavailable_reason = 'role' THEN
                DELETE FROM participant_roles pr USING roles r
                WHERE pr.role_id=r.id AND r.code='PARTICIPANT' AND pr.participant_id=-16002;
            ELSE
                UPDATE categories SET is_active=false WHERE id=-16002;
            END IF;
            IF EXISTS (SELECT 1 FROM krug_live_exchange_edges(20,-16002))
               OR EXISTS (SELECT 1 FROM krug_live_exchange_edges(20,-16001)
                          WHERE offered_item_id=-16002 OR desired_item_id=-16002)
               OR EXISTS (SELECT 1 FROM find_exchange_cycles(-16001,20,6))
               OR propose_exchange(-16002,20,6) IS NOT NULL
               OR propose_exchange(-16001,20,6) IS NOT NULL THEN
                RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='An unavailable endpoint was eligible: '||unavailable_reason;
            END IF;
            -- В случае категории публикуем два свободных звена, чтобы
            -- прежняя проверка явной категории никак не могла скрыть дефект.
            draft_wish := -16101;
            IF unavailable_reason = 'category' THEN
                UPDATE wishes SET status='CANCELLED' WHERE id=-16101;
                draft_wish := -16111;
            END IF;
            INSERT INTO exchange_chains(value_tolerance,confirmation_deadline)
            VALUES (20,now()+interval '1 day') RETURNING id INTO invalid_offer;
            INSERT INTO possible_links(wish_id,desired_item_id)
            VALUES (draft_wish,-16002),(-16102,-16001) ON CONFLICT (wish_id,desired_item_id) DO NOTHING;
            INSERT INTO chain_links(chain_id,possible_link_id,offered_value,desired_value)
            SELECT invalid_offer,pl.id,o.exchange_value,d.exchange_value
            FROM possible_links pl JOIN wishes w ON w.id=pl.wish_id
            JOIN items o ON o.id=w.item_id JOIN items d ON d.id=pl.desired_item_id
            WHERE (pl.wish_id,pl.desired_item_id) IN ((draft_wish,-16002),(-16102,-16001));
            INSERT INTO chain_participants(chain_id,participant_id,hold_status)
            VALUES (invalid_offer,-16001,'NOT_REQUIRED'),(invalid_offer,-16002,'NOT_REQUIRED');
            INSERT INTO item_reservations(item_id,chain_id,possible_link_id)
            SELECT e.desired_item_id,invalid_offer,e.possible_link_id
            FROM v_chain_links e WHERE e.chain_id=invalid_offer;
            IF (SELECT count(*) FROM chain_links WHERE chain_id=invalid_offer) <> 2
               OR (SELECT count(*) FROM chain_participants WHERE chain_id=invalid_offer AND decision_status='PENDING') <> 2
               OR (SELECT count(*) FROM item_reservations WHERE chain_id=invalid_offer) <> 2 THEN
                RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='Invalid publication fixture was not fully reserved';
            END IF;
            UPDATE exchange_chains SET status='AWAITING_CONFIRMATION' WHERE id=invalid_offer;
            RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='Direct publication accepted unavailable endpoint: '||unavailable_reason;
        EXCEPTION WHEN raise_exception THEN
            IF SQLERRM <> 'Одна из вещей или условий желания изменилась после подбора' THEN RAISE; END IF;
        END;
    END LOOP;
    IF EXISTS (SELECT 1 FROM item_reservations WHERE item_id BETWEEN -16009 AND -16001) THEN
        RAISE EXCEPTION 'Invalid endpoint tests left reservations';
    END IF;

    -- Аналогично свободное желание B не может получить вещь C, чей
    -- владелец потерял роль участника, даже если его категория активна.
    DELETE FROM participant_roles pr USING roles r
    WHERE pr.role_id=r.id AND r.code='PARTICIPANT' AND pr.participant_id=-16003;
    IF EXISTS (SELECT 1 FROM krug_live_exchange_edges(20,-16003))
       OR EXISTS (SELECT 1 FROM krug_live_exchange_edges(20,-16002) WHERE desired_item_id=-16003)
       OR propose_exchange(-16003,20,6) IS NOT NULL THEN
        RAISE EXCEPTION 'Open wish included an item whose owner lost the participant role';
    END IF;
    INSERT INTO participant_roles(participant_id,role_id)
    SELECT -16003,r.id FROM roles r WHERE r.code='PARTICIPANT';

    -- Теперь отключена категория C, на которую претендует свободный B:
    -- несовпадение категорий свободного выбора не отменяет запрет публикации C.
    UPDATE categories SET is_active=false WHERE id=-16003;
    IF EXISTS (SELECT 1 FROM krug_live_exchange_edges(20,-16003))
       OR EXISTS (SELECT 1 FROM krug_live_exchange_edges(20,-16002) WHERE desired_item_id=-16003)
       OR propose_exchange(-16003,20,6) IS NOT NULL THEN
        RAISE EXCEPTION 'Open wish included an item in an inactive category';
    END IF;
    UPDATE categories SET is_active=true WHERE id=-16003;

    -- Явное замыкающее желание выигрывает даже у более раннего свободного.
    SELECT * INTO cycle FROM find_exchange_cycles(-16001,20,6) LIMIT 1;
    IF cycle.item_ids IS DISTINCT FROM ARRAY[-16001,-16002,-16003,-16004]::bigint[]
       OR cycle.wish_ids IS DISTINCT FROM ARRAY[-16101,-16102,-16103,-16104]::bigint[] THEN
        RAISE EXCEPTION 'Expected the four-item explicit/free cycle: %',cycle;
    END IF;
    IF EXISTS (SELECT 1 FROM find_exchange_cycles(-16001,20,3) WHERE receiving_wish_id = -16104)
       OR EXISTS (SELECT 1 FROM find_exchange_cycles(-16009,20,6)) THEN
        RAISE EXCEPTION 'Found a cycle with prohibited depth or value';
    END IF;
    -- Старый диапазон исключает желаемую вещь независимо от общего допуска.
    UPDATE wishes SET status='CANCELLED' WHERE id=-16103;
    INSERT INTO wishes(id,item_id,category_id,min_value,status)
    VALUES (-16113,-16003,-16004,8000000000,'ACTIVE');
    IF EXISTS (SELECT 1 FROM find_exchange_cycles(-16001,20,6) WHERE receiving_wish_id=-16104) THEN
        RAISE EXCEPTION 'Legacy min_value did not constrain the cycle';
    END IF;
    UPDATE wishes SET status='CANCELLED' WHERE id=-16113;
    UPDATE wishes SET status='ACTIVE' WHERE id=-16103;

    first_offer := propose_exchange(-16001,20,6);
    IF first_offer IS NULL OR (SELECT count(*) FROM item_reservations WHERE chain_id=first_offer) <> 4
       OR (SELECT count(*) FROM chain_participants WHERE chain_id=first_offer AND decision_status='PENDING') <> 4
       OR propose_exchange(-16003,20,6) IS NOT NULL THEN
        RAISE EXCEPTION 'Incomplete or conflicting reservations';
    END IF;
    IF (SELECT count(*) FROM possible_links WHERE wish_id=-16102) <> 1 THEN
        RAISE EXCEPTION 'Only the chosen free link should be saved';
    END IF;
    SELECT * INTO answer FROM record_exchange_decision(first_offer,-16002,false);
    IF answer.chain_status IS DISTINCT FROM 'CANCELLED'
       OR answer.released_item_ids IS DISTINCT FROM ARRAY[-16004,-16003,-16002,-16001]::bigint[]
       OR EXISTS (SELECT 1 FROM item_reservations WHERE chain_id=first_offer) THEN
        RAISE EXCEPTION 'Open participant refusal did not release all reservations';
    END IF;
    -- При смене стартовой вещи отвергнутый цикл узнаётся по тем же парам.
    IF EXISTS (SELECT 1 FROM find_exchange_cycles(-16003,20,6) WHERE receiving_wish_id=-16102
               AND wish_ids @> ARRAY[-16101,-16102,-16103,-16104]::bigint[] AND cardinality(wish_ids)=4) THEN
        RAISE EXCEPTION 'Rejected cycle returned after rotation';
    END IF;
    alternative := propose_exchange(-16001,20,6,interval '1 second');
    IF alternative IS NULL OR (SELECT count(*) FROM item_reservations WHERE chain_id=alternative) <> 2 THEN
        RAISE EXCEPTION 'No alternative cycle after refusal';
    END IF;
    PERFORM pg_sleep(1.05);
    IF NOT EXISTS (SELECT 1 FROM expire_exchange_offers(100) e WHERE e.chain_id=alternative
                   AND e.released_item_ids=ARRAY[-16002,-16001]::bigint[]) THEN
        RAISE EXCEPTION 'Expired alternative not released';
    END IF;
    IF propose_exchange(-16001,20,6) IS NOT NULL THEN
        RAISE EXCEPTION 'Repeated identical proposal after refusal or timeout';
    END IF;

    -- У C вместо явной цели появляется новый свободный маркер. Два свободных
    -- участника также могут войти в один цикл, а новый wish_id меняет идентичность.
    UPDATE wishes SET status='CANCELLED' WHERE id=-16103;
    INSERT INTO wishes(id,item_id,status,created_at) VALUES (-16123,-16003,'ACTIVE',clock_timestamp());
    new_offer := propose_exchange(-16001,20,6);
    IF new_offer IS NULL OR (SELECT count(*) FROM item_reservations WHERE chain_id=new_offer) <> 4
       OR (SELECT count(*) FROM v_chain_links WHERE chain_id=new_offer AND wish_id IN (-16102,-16123)) <> 2 THEN
        RAISE EXCEPTION 'Two open wishes did not close a cycle';
    END IF;
    SELECT * INTO answer FROM record_exchange_decision(new_offer,-16002,true);
    IF answer.chain_status IS DISTINCT FROM 'AWAITING_CONFIRMATION' THEN
        RAISE EXCEPTION 'Open participants must give an individual decision';
    END IF;
    PERFORM record_exchange_decision(new_offer,-16003,false);

    -- Два совпадающих желаемых состояния. Из них выигрывает раннее желание;
    -- старое несовпадающее состояние тоже остаётся кандидатом.
    SELECT * INTO cycle FROM find_exchange_cycles(-16005,20,2) LIMIT 1;
    IF cycle.receiving_wish_id IS DISTINCT FROM -16107
       OR cycle.wish_ids IS DISTINCT FROM ARRAY[-16125,-16107]::bigint[] THEN
        RAISE EXCEPTION 'Condition preference or time priority ignored: %',cycle;
    END IF;
    -- При обратном старте те же желания выбраны уже в противоположных
    -- ролях замыкающего и исходящего звеньев. Вторая пара желаний не даёт дублей.
    SELECT * INTO cycle FROM find_exchange_cycles(-16007,20,2);
    IF cycle.wish_ids IS DISTINCT FROM ARRAY[-16107,-16125]::bigint[]
       OR (SELECT count(*) FROM find_exchange_cycles(-16007,20,2)) <> 1 THEN
        RAISE EXCEPTION 'The same pair was expanded into multiple wish combinations: %',cycle;
    END IF;
    IF (SELECT array_agg(receiving_wish_id ORDER BY receiving_wish_id)
        FROM find_exchange_cycles(-16005,20,2)) IS DISTINCT FROM ARRAY[-16108,-16107,-16106]::bigint[] THEN
        RAISE EXCEPTION 'A mismatching condition was treated as a hard constraint';
    END IF;
    -- Новая явная цель, с новым ID, разрешает те же вещи после отказа.
    first_offer := propose_exchange(-16005,20,2);
    PERFORM record_exchange_decision(first_offer,-16007,false);
    -- Старые альтернативы X и Z остаются активны, но не превращают
    -- отвергнутое кольцо X–Z в новое предложение при любом старте.
    IF EXISTS (SELECT 1 FROM find_exchange_cycles(-16005,20,2) WHERE -16007=ANY(item_ids))
       OR EXISTS (SELECT 1 FROM find_exchange_cycles(-16007,20,2))
       OR propose_exchange(-16007,20,2) IS NOT NULL THEN
        RAISE EXCEPTION 'Repeated identical cycle via old alternative wishes';
    END IF;
    -- При смене состояния X другое старое желание Z (-16118) становится
    -- лучшим. Физические направления остались прежними, повтор недопустим.
    UPDATE items SET condition='NEW' WHERE id=-16005;
    IF EXISTS (SELECT 1 FROM find_exchange_cycles(-16005,20,2) WHERE -16007=ANY(item_ids))
       OR EXISTS (SELECT 1 FROM find_exchange_cycles(-16007,20,2))
       OR propose_exchange(-16007,20,2) IS NOT NULL THEN
        RAISE EXCEPTION 'Re-ranking old wishes repeated a rejected physical cycle';
    END IF;
    UPDATE items SET condition='GOOD' WHERE id=-16005;

    -- Пользователь добавил новое подходящее желание после отказа, оставив
    -- старые. Новое имеет худший приоритет, но разрешает повторное рассмотрение.
    INSERT INTO wishes (id,item_id,category_id,target_item_id,desired_condition,status,created_at)
    VALUES (-16126,-16007,-16005,-16005,'DAMAGED','ACTIVE',clock_timestamp());
    SELECT * INTO cycle FROM find_exchange_cycles(-16005,20,2) WHERE -16007=ANY(item_ids);
    IF cycle.wish_ids IS DISTINCT FROM ARRAY[-16125,-16126]::bigint[]
       OR cycle.receiving_wish_id IS DISTINCT FROM -16126
       OR cycle.receiving_wish_at IS DISTINCT FROM (SELECT created_at FROM wishes WHERE id=-16126) THEN
        RAISE EXCEPTION 'Added lower-priority wish did not reopen the cycle: %',cycle;
    END IF;
    SELECT * INTO cycle FROM find_exchange_cycles(-16007,20,2);
    IF cycle.wish_ids IS DISTINCT FROM ARRAY[-16126,-16125]::bigint[]
       OR cycle.receiving_wish_id IS DISTINCT FROM -16125 THEN
        RAISE EXCEPTION 'Added wish not selected after rotating the cycle: %',cycle;
    END IF;
    -- Фактическое замыкающее желание Z имеет более низкий приоритет, чем
    -- W с совпадающим состоянием и более раннее несовпадающее желание Y.
    IF (SELECT array_agg(c.receiving_wish_id ORDER BY c.ordinality)
        FROM find_exchange_cycles(-16005,20,2) WITH ORDINALITY c)
       IS DISTINCT FROM ARRAY[-16108,-16106,-16126]::bigint[] THEN
        RAISE EXCEPTION 'Substituted closing wish bypassed earlier or condition-matching wishes';
    END IF;
    alternative := propose_exchange(-16005,20,2);
    IF alternative IS NULL OR NOT EXISTS (
        SELECT 1 FROM v_chain_links WHERE chain_id=alternative AND wish_id=-16108
    ) THEN
        RAISE EXCEPTION 'Matching-condition wish did not outrank a new lower-priority wish';
    END IF;
    -- Административная отмена без ответа участника освобождает вещи, но не
    -- исключает такой же цикл. После отказа участника новый цикл уже исключён.
    -- Даже если администратор указал причину теми же словами, что и система.
    PERFORM krug_cancel_pending_offer(alternative,'Участник отказался');
    INSERT INTO audit_log(action_code,entity_type,entity_id,result)
    VALUES ('CANCELLATION_REQUEST','exchange_chains',alternative,'SUCCESS');
    IF EXISTS (SELECT 1 FROM item_reservations WHERE chain_id=alternative) THEN
        RAISE EXCEPTION 'Administrative cancellation did not release reservations';
    END IF;
    new_offer := propose_exchange(-16005,20,2);
    IF new_offer IS NULL OR NOT EXISTS (SELECT 1 FROM v_chain_links WHERE chain_id=new_offer AND wish_id=-16108) THEN
        RAISE EXCEPTION 'Administrative cancellation suppressed the same cycle';
    END IF;
    PERFORM record_exchange_decision(new_offer,-16008,false);
    alternative := propose_exchange(-16005,20,2);
    IF alternative IS NULL OR NOT EXISTS (
        SELECT 1 FROM v_chain_links WHERE chain_id=alternative AND wish_id=-16106
    ) THEN
        RAISE EXCEPTION 'Earlier mismatching wish did not outrank a newly added mismatching wish';
    END IF;
    PERFORM record_exchange_decision(alternative,-16006,false);

    new_offer := propose_exchange(-16005,20,2);
    IF new_offer IS NULL OR NOT EXISTS (SELECT 1 FROM v_chain_links WHERE chain_id=new_offer AND wish_id=-16126)
       OR (SELECT count(*) FROM wishes WHERE id IN (-16107,-16117,-16118) AND status='ACTIVE') <> 3 THEN
        RAISE EXCEPTION 'Added wish did not permit a new proposal with older wishes still active';
    END IF;
    PERFORM record_exchange_decision(new_offer,-16007,false);
    IF EXISTS (SELECT 1 FROM find_exchange_cycles(-16005,20,2) WHERE -16007=ANY(item_ids))
       OR propose_exchange(-16007,20,2) IS NOT NULL
       OR propose_exchange(-16005,20,2) IS NOT NULL THEN
        RAISE EXCEPTION 'An already rejected newly added wish permitted another proposal';
    END IF;

    UPDATE wishes SET status='CANCELLED' WHERE id IN (-16107,-16117,-16118,-16126,-16108,-16106);
    INSERT INTO wishes (id,item_id,category_id,target_item_id,desired_condition,status,created_at)
    VALUES (-16127,-16007,-16005,-16005,'GOOD','ACTIVE',clock_timestamp());
    new_offer := propose_exchange(-16005,20,2);
    IF new_offer IS NULL OR NOT EXISTS (SELECT 1 FROM v_chain_links WHERE chain_id=new_offer AND wish_id=-16127) THEN
        RAISE EXCEPTION 'New explicit wish did not permit a new proposal';
    END IF;
    PERFORM record_exchange_decision(new_offer,-16007,false);

    -- Проверка повторной валидации: зарезервированный и архивный экземпляры,
    -- а также потерянное замыкание отсекаются до публикации.
    UPDATE items SET availability_status='ARCHIVED' WHERE id=-16004;
    IF EXISTS (SELECT 1 FROM find_exchange_cycles(-16001,20,6) WHERE -16004=ANY(item_ids)) THEN
        RAISE EXCEPTION 'Archived item included in a cycle';
    END IF;
END;
$$;

-- Для будущего прогона на реалистичном объёме. Сопоставить строки и buffers,
-- отдельно проверить узкий диапазон оценки и совпадение выражения FTS.
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM krug_live_exchange_edges(20,-16001);
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM find_exchange_cycles(-16005,20,6);
EXPLAIN (ANALYZE, BUFFERS)
SELECT id FROM items
WHERE availability_status='AVAILABLE' AND moderation_status='APPROVED'
  AND to_tsvector('pg_catalog.russian'::regconfig,coalesce(title,'') || ' ' || coalesce(description,''))
      @@ plainto_tsquery('pg_catalog.russian'::regconfig,'куртка');

ROLLBACK;
