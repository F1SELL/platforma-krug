package ru.itmo.krug.service;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant.Actor;

@Service
public class ExchangeService {
    private final ExchangeStore store;
    private final ApplicationEventPublisher events;

    public ExchangeService(ExchangeStore store, ApplicationEventPublisher events) {
        this.store = store;
        this.events = events;
    }

    public List<Map<String,Object>> list(Actor actor, int offset, String section) {
        String filter=switch (section) {
            case "pending" -> "cp.decision_status='PENDING' AND c.status='AWAITING_CONFIRMATION' AND c.confirmation_deadline>now()";
            case "new" -> "c.status='AWAITING_CONFIRMATION' AND c.confirmation_deadline>now()";
            case "active" -> "c.status IN ('CONFIRMED','IN_PROGRESS')";
            case "history" -> "(c.status IN ('CANCELLED','COMPLETED') OR (c.status='AWAITING_CONFIRMATION' AND c.confirmation_deadline<=now()))";
            case "claimable" -> """
                    c.status IN ('CONFIRMED','IN_PROGRESS','COMPLETED') AND c.cancel_reason IS NULL
                    AND (coalesce(c.claim_deadline,c.completed_at+interval '24 hours') IS NULL
                         OR coalesce(c.claim_deadline,c.completed_at+interval '24 hours')>=now())
                    """;
            case "all" -> "true";
            default -> throw new IllegalArgumentException("Неизвестный раздел обменов");
        };
        var rows=store.rows("""
                WITH visible AS (
                    SELECT c.*,cp.decision_status AS my_decision,
                           c.status='AWAITING_CONFIRMATION' AND c.confirmation_deadline<=now() AS expired
                    FROM @krug@.exchange_chains c
                    LEFT JOIN @krug@.chain_participants cp ON cp.chain_id=c.id AND cp.participant_id=?
                    WHERE (? OR cp.participant_id IS NOT NULL OR (? AND EXISTS (
                          SELECT 1 FROM @krug@.disputes d WHERE d.chain_id=c.id AND
                            (d.responsible_arbiter_id=? OR
                             (d.dispute_type='APPEAL' AND d.status IN ('OPEN','IN_REVIEW'))))))
                      AND %s
                    ORDER BY c.id DESC LIMIT 50 OFFSET ?
                )
                SELECT c.*, a.title AS offered_title, b.title AS desired_title,
                    (SELECT count(*) FROM @krug@.chain_links cl WHERE cl.chain_id=c.id) AS links,
                    (SELECT count(*) FROM @krug@.chain_participants cp
                     WHERE cp.chain_id=c.id AND cp.decision_status='ACCEPTED') AS accepted_count
                FROM visible c
                LEFT JOIN @krug@.v_chain_links e ON e.chain_id=c.id AND e.offered_owner_id=?
                LEFT JOIN @krug@.items a ON a.id=e.offered_item_id
                LEFT JOIN @krug@.items b ON b.id=e.desired_item_id
                ORDER BY c.id DESC
                """.formatted(filter), actor.id(), actor.has("ADMIN") || actor.has("OPERATOR"),
                actor.has("ARBITER") && !"claimable".equals(section), actor.id(), offset, actor.id());
        rows.forEach(row->presentChain(actor,row));
        return rows;
    }

    private void presentChain(Actor actor, Map<String,Object> row) {
        if (actor.has("ADMIN")) return;
        // A cancellation note may contain internal details. Keep it in the audit trail.
        if (row.get("cancel_reason") instanceof String reason) {
            row.put("cancel_reason", switch (reason) {
                case "Участник отказался", "Истёк срок согласования" -> reason;
                default -> "CANCELLED".equals(row.get("status")) ? "Обмен отменён" : "Идёт возврат вещей";
            });
        }
    }

    // A return or compensation must not race with pickup while the appeal window is open.
    static final String BLOCKING_DISPUTE = """
            (d.status IN ('OPEN','IN_REVIEW') OR
                (d.status='RESOLVED' AND d.transfer_id IS NOT NULL AND d.outcome IN ('RETURN','COMPENSATE')
                 AND NOT EXISTS(SELECT 1 FROM @krug@.audit_log log WHERE log.entity_type='disputes'
                                AND log.entity_id=d.id AND log.action_code='DISPUTE_SETTLED')))
            """;
    static final String CAN_PICKUP = """
            (t.delivery_status='READY_FOR_PICKUP' AND t.final_outcome IS NULL AND NOT t.return_required
             AND c.status='IN_PROGRESS' AND c.cancel_reason IS NULL
             AND NOT EXISTS(SELECT 1 FROM @krug@.transfers other WHERE other.chain_id=c.id AND
                    (other.delivery_status NOT IN ('READY_FOR_PICKUP','RECEIVED') OR other.return_required
                     OR other.final_outcome IN ('RETURNED','COMPENSATED','CANCELLED')))
             AND NOT EXISTS(SELECT 1 FROM @krug@.disputes d WHERE d.chain_id=c.id AND %s))
            """.formatted(BLOCKING_DISPUTE);

    public Map<String,Object> reminders(Actor actor) {
        return store.row("""
                SELECT (SELECT count(*) FROM @krug@.chain_participants p JOIN @krug@.exchange_chains c ON c.id=p.chain_id
                        WHERE participant_id=? AND p.decision_status='PENDING' AND c.status='AWAITING_CONFIRMATION'
                          AND c.confirmation_deadline>now()) AS consents,
                       (SELECT count(*) FROM @krug@.transfers t JOIN @krug@.exchange_chains c ON c.id=t.chain_id
                        WHERE t.recipient_id=? AND %s) AS pickups
                """.formatted(CAN_PICKUP),actor.id(),actor.id()).orElseThrow();
    }

    public Map<String,Object> details(Actor actor, long chainId) {
        requireAccess(actor, chainId);
        var chain=store.row("""
                SELECT *,status='AWAITING_CONFIRMATION' AND confirmation_deadline<=now() AS expired
                FROM @krug@.exchange_chains WHERE id=?
                """, chainId).orElseThrow(ExchangeService::missing);
        presentChain(actor,chain);
        chain.put("has_open_disputes",hasOpenDisputes(chainId));
        return Map.of(
                "chain", chain,
                "participants", store.rows("""
                        SELECT participant_id, decision_status, decision_at, hold_amount, hold_status,
                               'Участник ' || chr(1040 + (row_number() OVER (ORDER BY participant_id)-1)::int) AS display_name
                        FROM @krug@.chain_participants WHERE chain_id=? ORDER BY participant_id
                        """, chainId),
                "links", store.rows("""
                        SELECT e.*, a.title AS offered_title, b.title AS desired_title,
                               a.condition AS offered_condition, b.condition AS desired_condition,
                               (SELECT id FROM @krug@.photos WHERE item_id=a.id ORDER BY size_bytes>100 DESC,id LIMIT 1) AS offered_photo_id,
                               (SELECT id FROM @krug@.photos WHERE item_id=b.id ORDER BY size_bytes>100 DESC,id LIMIT 1) AS desired_photo_id
                        FROM @krug@.v_chain_links e JOIN @krug@.items a ON a.id=e.offered_item_id
                        JOIN @krug@.items b ON b.id=e.desired_item_id WHERE e.chain_id=? ORDER BY e.offered_item_id
                        """, chainId),
                "transfers", store.rows("""
                        SELECT id, item_id, (SELECT title FROM @krug@.items WHERE id=t.item_id) AS title,
                               sender_id, recipient_id, source_pickup_point_id, destination_pickup_point_id,
                               shipment_id, delivery_status, handover_result, received_at, final_outcome,
                               return_required, storage_fee_due,
                               EXISTS(SELECT 1 FROM @krug@.link_intake_records l WHERE l.transfer_id=t.id AND l.outcome='ACCEPTED') AS intake_accepted
                        FROM @krug@.transfers t WHERE chain_id=? ORDER BY item_id
                        """, chainId),
                "reservations", store.rows("SELECT item_id,reserved_at FROM @krug@.item_reservations WHERE chain_id=? ORDER BY item_id", chainId),
                "history", !actor.has("ADMIN") ? List.of() : store.rows("""
                        SELECT participant_id,action_code,result,created_at,details::text AS details
                        FROM @krug@.audit_log WHERE entity_type='exchange_chains' AND entity_id=?
                        ORDER BY created_at DESC,id DESC LIMIT 100
                        """, chainId)
        );
    }

    @Transactional
    public ExchangeStore.Candidates refresh(Actor actor, long item, BigDecimal tolerance) {
        requireItemOwner(actor, item);
        return store.refresh(item, tolerance);
    }

    public List<ExchangeStore.Cycle> cycles(Actor actor, long item, BigDecimal tolerance, int maxItems) {
        requireItemOwner(actor, item);
        return store.cycles(item, tolerance, maxItems);
    }

    @Transactional
    public Long propose(Actor actor, long item, BigDecimal tolerance, int maxItems, int confirmationHours) {
        requireItemOwner(actor, item);
        return store.propose(item, tolerance, maxItems, confirmationHours);
    }

    @Transactional
    public ExchangeStore.Decision decide(Actor actor, long chain, boolean accept) {
        actor.require("PARTICIPANT");
        if (!member(actor.id(), chain)) throw forbidden();
        ExchangeStore.Decision decision=store.decide(chain, actor.id(), accept);
        decision.releasedItemIds().forEach(id->events.publishEvent(new MatchingRequested(id)));
        return decision;
    }

    @Transactional
    public List<ExchangeStore.Expired> expire(Actor actor, int limit) {
        actor.require("ADMIN");
        List<ExchangeStore.Expired> expired=store.expire(limit);
        expired.forEach(row->row.releasedItemIds().forEach(id->events.publishEvent(new MatchingRequested(id))));
        return expired;
    }

    @Transactional
    public void complete(Actor actor, long chain) {
        actor.require("ADMIN");
        if (lockChain(chain).get("cancel_reason")!=null) throw conflict("Цепочка ожидает отмены");
        if (hasOpenDisputes(chain)) throw conflict("Сначала завершите рассмотрение открытых претензий");
        if (store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.transfers WHERE chain_id=? AND storage_fee_due>0)", chain))
            throw conflict("Сначала погасите начисленные сборы за хранение");
        store.complete(chain);
        store.audit(actor.id(),"CLOSURE_REQUEST","exchange_chains",chain,"Расчётное закрытие");
    }

    @Transactional
    public boolean cancel(Actor actor, long chain, String reason) {
        actor.require("ADMIN");
        Map<String,Object> exchange=lockChain(chain);
        String status=String.valueOf(exchange.get("status"));
        if (status.equals("AWAITING_CONFIRMATION")) {
            List<Map<String,Object>> released=store.rows("SELECT item_id FROM @krug@.item_reservations WHERE chain_id=?",chain);
            store.row("SELECT @krug@.krug_cancel_pending_offer(?,?)",chain,reason);
            released.forEach(row->events.publishEvent(new MatchingRequested(((Number)row.get("item_id")).longValue())));
            store.audit(actor.id(),"CANCELLATION_REQUEST","exchange_chains",chain,reason);
            return true;
        }
        if (!List.of("CONFIRMED","IN_PROGRESS").contains(status)) throw conflict("Цепочку уже нельзя отменить");
        if (hasOpenDisputes(chain)) throw conflict("Сначала завершите рассмотрение открытых претензий");
        if (store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.transfers WHERE chain_id=? AND delivery_status='IN_TRANSIT')",chain))
            throw conflict("Перед отменой дождитесь завершения перевозок");
        if (store.exists("""
                SELECT count(*)>0 AND bool_and(delivery_status='RECEIVED') FROM @krug@.transfers WHERE chain_id=?
                """,chain)) throw conflict("Все вещи уже выданы. Погасите сборы за хранение и завершите обмен");
        store.change("UPDATE @krug@.exchange_chains SET cancel_reason=? WHERE id=?",reason,chain);
        store.change("""
                UPDATE @krug@.transfers t
                SET return_required=EXISTS(SELECT 1 FROM @krug@.link_intake_records a
                                           WHERE a.transfer_id=t.id AND a.outcome='ACCEPTED'),
                    shipment_id=CASE WHEN delivery_status='NOT_STARTED' THEN NULL ELSE shipment_id END,
                    delivery_status='FAILED', delivery_code_hash=NULL,code_expires_at=NULL
                WHERE t.chain_id=? AND t.delivery_status<>'RECEIVED'
                  AND t.final_outcome IS DISTINCT FROM 'RETURNED'
                  AND t.final_outcome IS DISTINCT FROM 'COMPENSATED'
                """,chain);
        store.audit(actor.id(),"CANCELLATION_REQUEST","exchange_chains",chain,reason);
        return finishCancellation(actor,chain);
    }

    boolean finishCancellation(Actor actor, long chain) {
        if (store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.transfers WHERE chain_id=? AND return_required)",chain)) return false;
        store.change("""
                UPDATE @krug@.transfers SET final_outcome=CASE WHEN delivery_status='RECEIVED' THEN 'COMPLETED' ELSE 'CANCELLED' END
                WHERE chain_id=? AND final_outcome IS NULL
                """,chain);
        store.change("""
                UPDATE @krug@.wishes w SET status='FULFILLED' FROM @krug@.transfers t JOIN @krug@.possible_links l ON l.id=t.possible_link_id
                WHERE t.chain_id=? AND t.final_outcome='COMPLETED' AND w.id=l.wish_id AND w.status='ACTIVE'
                """,chain);
        store.change("""
                UPDATE @krug@.items i SET availability_status='ARCHIVED',updated_at=now() FROM @krug@.transfers t
                WHERE t.chain_id=? AND t.final_outcome IN ('COMPLETED','COMPENSATED') AND i.id=t.item_id
                """,chain);
        List<Map<String,Object>> released=store.rows("""
                SELECT r.item_id FROM @krug@.item_reservations r JOIN @krug@.items i ON i.id=r.item_id
                WHERE r.chain_id=? AND i.availability_status='AVAILABLE'
                """,chain);
        store.change("DELETE FROM @krug@.item_reservations WHERE chain_id=?",chain);
        store.change("UPDATE @krug@.exchange_chains SET status='CANCELLED' WHERE id=?",chain);
        released.forEach(row->events.publishEvent(new MatchingRequested(((Number)row.get("item_id")).longValue())));
        store.audit(actor.id(),"CANCELLATION_COMPLETED","exchange_chains",chain,"Резервы освобождены");
        return true;
    }

    public void requireAccess(Actor actor, long chain) {
        if (!store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.exchange_chains WHERE id=?)", chain)) throw missing();
        if (actor.has("ADMIN") || actor.has("OPERATOR") || member(actor.id(),chain)) return;
        if (actor.has("ARBITER") && store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.disputes WHERE chain_id=? AND
                (responsible_arbiter_id=? OR (dispute_type='APPEAL' AND status IN ('OPEN','IN_REVIEW'))))
                """,chain,actor.id())) return;
        throw forbidden();
    }

    boolean member(int actor, long chain) {
        return store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.chain_participants WHERE chain_id=? AND participant_id=?)", chain, actor);
    }

    boolean hasOpenDisputes(long chain) {
        return store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.disputes d WHERE d.chain_id=? AND "+BLOCKING_DISPUTE+")",chain);
    }

    Map<String,Object> lockChain(long chain) {
        return store.row("SELECT * FROM @krug@.exchange_chains WHERE id=? FOR UPDATE", chain)
                .orElseThrow(ExchangeService::missing);
    }

    private void requireItemOwner(Actor actor, long item) {
        Map<String,Object> row = store.row("SELECT owner_id FROM @krug@.items WHERE id=?", item)
                .orElseThrow(ExchangeService::missing);
        if (!actor.has("ADMIN") && ((Number) row.get("owner_id")).intValue() != actor.id()) throw forbidden();
    }

    public static ResponseStatusException missing() { return new ResponseStatusException(HttpStatus.NOT_FOUND, "Объект не найден"); }
    public static ResponseStatusException forbidden() { return new ResponseStatusException(HttpStatus.FORBIDDEN, "Нет доступа к объекту"); }
    public static ResponseStatusException conflict(String message) { return new ResponseStatusException(HttpStatus.CONFLICT, message); }
}
