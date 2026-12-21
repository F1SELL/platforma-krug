package ru.itmo.krug.service;

import static ru.itmo.krug.service.ExchangeService.*;

import java.security.SecureRandom;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant.Actor;

@Service
public class LogisticsService {
    private static final SecureRandom RANDOM = new SecureRandom();
    private final ExchangeStore store;
    private final ExchangeService exchanges;
    private final PasswordEncoder passwords;

    public LogisticsService(ExchangeStore store, ExchangeService exchanges, PasswordEncoder passwords) {
        this.store=store;
        this.exchanges=exchanges;
        this.passwords=passwords;
    }

    public enum ShipmentStatus { IN_TRANSIT, ARRIVED, INCIDENT, CANCELLED }
    public record PickupCode(String code, OffsetDateTime expiresAt) {}
    public record HandoverResult(boolean accepted, Long disputeId, String message) {}

    private static final String TRANSFER_VIEW = """
            SELECT t.id,t.chain_id,t.item_id,t.sender_id,t.recipient_id,i.title,
                t.source_pickup_point_id,t.destination_pickup_point_id,t.shipment_id,t.delivery_status,
                t.final_outcome,t.return_required,t.handover_result,t.received_at,t.storage_fee_due,
                t.storage_charged_until,t.code_expires_at,t.discrepancy_percent,c.collection_deadline,
                coalesce(c.claim_deadline,c.completed_at+interval '24 hours') AS claim_deadline,
                c.status AS chain_status,
                (c.cancel_reason IS NOT NULL AND c.status IN ('CONFIRMED','IN_PROGRESS')) AS chain_cancelling,
                EXISTS(SELECT 1 FROM @krug@.disputes d WHERE d.chain_id=c.id AND %s) AS chain_has_open_disputes,
                p.name AS destination,
                concat_ws(', ',s.name,s.city,s.address) AS source_label,
                concat_ws(', ',p.name,p.city,p.address) AS destination_label,
                (SELECT id FROM @krug@.photos WHERE item_id=i.id ORDER BY size_bytes>100 DESC,id LIMIT 1) AS photo_id,
                EXISTS(SELECT 1 FROM @krug@.link_intake_records l WHERE l.transfer_id=t.id AND l.outcome='ACCEPTED') AS intake_accepted,
                (c.status IN ('CONFIRMED','IN_PROGRESS') AND c.cancel_reason IS NULL
                    AND t.delivery_status='NOT_STARTED' AND t.final_outcome IS NULL AND NOT t.return_required
                    AND NOT EXISTS(SELECT 1 FROM @krug@.link_intake_records l WHERE l.transfer_id=t.id AND l.outcome='ACCEPTED')
                    AND NOT EXISTS(SELECT 1 FROM @krug@.disputes d WHERE d.chain_id=c.id AND %s)) AS can_intake,
                %s AS can_pickup
            FROM @krug@.transfers t
            JOIN @krug@.exchange_chains c ON c.id=t.chain_id
            JOIN @krug@.items i ON i.id=t.item_id
            JOIN @krug@.pickup_points p ON p.id=t.destination_pickup_point_id
            JOIN @krug@.pickup_points s ON s.id=t.source_pickup_point_id
            """.formatted(BLOCKING_DISPUTE,BLOCKING_DISPUTE,CAN_PICKUP);

    private static final String DISPATCHABLE = """
            t.delivery_status='NOT_STARTED' AND t.final_outcome IS NULL AND NOT t.return_required
            AND EXISTS(SELECT 1 FROM @krug@.link_intake_records l WHERE l.transfer_id=t.id AND l.outcome='ACCEPTED')
            """;

    public List<Map<String,Object>> queue(Actor actor,Integer point,String status,int offset,boolean mine,
                                          boolean dispatch,Integer destination) {
        actor.require("PARTICIPANT","OPERATOR","ADMIN");
        boolean staffQueue=!mine && (actor.has("OPERATOR") || actor.has("ADMIN"));
        if (dispatch) {
            if (!staffQueue) throw forbidden();
            if (point==null || destination==null || point.equals(destination))
                throw new IllegalArgumentException("Выберите разные пункты отправления и назначения");
            return store.rows(TRANSFER_VIEW + """
                    WHERE t.source_pickup_point_id=? AND t.destination_pickup_point_id=? AND t.shipment_id IS NULL
                      AND c.status='IN_PROGRESS' AND c.cancel_reason IS NULL AND p.status='ACTIVE' AND s.status='ACTIVE'
                      AND NOT EXISTS(SELECT 1 FROM @krug@.disputes d WHERE d.chain_id=c.id AND %s)
                      AND %s ORDER BY t.id DESC LIMIT 50 OFFSET ?
                    """.formatted(BLOCKING_DISPUTE,DISPATCHABLE),point,destination,offset);
        }
        return store.rows(TRANSFER_VIEW + """
                WHERE (? OR t.sender_id=? OR t.recipient_id=?)
                AND (?::integer IS NULL OR t.destination_pickup_point_id=? OR t.source_pickup_point_id=?)
                AND (?::text IS NULL OR t.delivery_status=?) ORDER BY t.id DESC LIMIT 50 OFFSET ?
                """,staffQueue,actor.id(),actor.id(),point,point,point,status,status,offset);
    }

    @Transactional
    public void intake(Actor actor,long transfer,CatalogService.Condition condition,boolean accept,String note) {
        actor.require("OPERATOR");
        if (!accept && (note==null || note.isBlank())) throw new IllegalArgumentException("Для отказа укажите причину");
        var row=locked(transfer);
        if (row.get("final_outcome")!=null || Boolean.TRUE.equals(row.get("return_required"))
                || exchanges.hasOpenDisputes(num(row,"chain_id"))) throw conflict("Приёмка приостановлена");
        store.intake(transfer,actor.id(),condition.name(),accept,note);
    }

    @Transactional
    public void returnItem(Actor actor,long id,String note) {
        actor.require("OPERATOR");
        Map<String,Object> transfer=locked(id);
        long chain=num(transfer,"chain_id");
        if (!Boolean.TRUE.equals(transfer.get("return_required")) || "IN_TRANSIT".equals(transfer.get("delivery_status")))
            throw conflict("Для этой передачи нет ожидающего возврата");
        store.change("""
                UPDATE @krug@.transfers SET return_required=false,delivery_status='FAILED',final_outcome='RETURNED',
                  delivery_code_hash=NULL,code_expires_at=NULL WHERE id=?
                """,id);
        store.audit(actor.id(),"TRANSFER_RETURNED","transfers",id,note);
        if (exchanges.lockChain(chain).get("cancel_reason")!=null) exchanges.finishCancellation(actor,chain);
    }

    public Map<String,Object> details(Actor actor,long transferId) {
        Map<String,Object> transfer=store.row(TRANSFER_VIEW+" WHERE t.id=?",transferId)
                .orElseThrow(ExchangeService::missing);
        exchanges.requireAccess(actor,num(transfer,"chain_id"));
        return Map.of("transfer", transfer,"acts",store.rows("""
                SELECT id,operator_id,outcome,observed_condition,note,inspected_at
                FROM @krug@.link_intake_records WHERE transfer_id=? ORDER BY inspected_at DESC,id DESC
                """,transferId),"photos",store.rows("SELECT id,file_name,mime_type,size_bytes FROM @krug@.photos WHERE transfer_id=? ORDER BY id",transferId));
    }

    public List<Map<String,Object>> shipments(Actor actor,int offset) {
        actor.require("OPERATOR","ADMIN");
        return store.rows("""
                SELECT s.*,p.name AS source,q.name AS destination,(SELECT count(*) FROM @krug@.transfers t WHERE t.shipment_id=s.id) AS transfer_count
                FROM @krug@.shipments s JOIN @krug@.pickup_points p ON p.id=s.from_pickup_point_id
                JOIN @krug@.pickup_points q ON q.id=s.to_pickup_point_id ORDER BY s.id DESC LIMIT 50 OFFSET ?
                """,offset);
    }

    @Transactional
    public long plan(Actor actor,int origin,int destination,OffsetDateTime date,List<Long> requested) {
        actor.require("OPERATOR","ADMIN");
        if (origin==destination) throw new IllegalArgumentException("Укажите разные пункты отправления и назначения");
        List<Long> ids=requested.stream().distinct().sorted().toList();
        if (ids.size()!=requested.size()) throw new IllegalArgumentException("Передача указана несколько раз");
        Set<Long> chains=new TreeSet<>();
        for (Long id:ids) chains.add(num(find(id),"chain_id"));
        for (long chain:chains) requireDispatch(chain);
        requireActiveRoute(origin,destination);
        long shipment=store.id("""
                INSERT INTO @krug@.shipments(from_pickup_point_id,to_pickup_point_id,status,planned_at)
                VALUES (?,?,'PLANNED',?) RETURNING id
                """,origin,destination,date);
        for (long id:ids) {
            int changed=store.change("""
                    UPDATE @krug@.transfers t SET shipment_id=? WHERE t.id=? AND t.shipment_id IS NULL
                    AND t.source_pickup_point_id=? AND t.destination_pickup_point_id=? AND %s
                    """.formatted(DISPATCHABLE),shipment,id,origin,destination);
            if (changed!=1) throw conflict("Передача "+id+" не принята, уже назначена или имеет другой маршрут");
        }
        store.audit(actor.id(),"SHIPMENT_PLANNED","shipments",shipment,null);
        return shipment;
    }

    private void requireActiveRoute(long origin,long destination) {
        if (store.rows("SELECT id FROM @krug@.pickup_points WHERE id IN (?,?) AND status='ACTIVE' ORDER BY id FOR SHARE",
                origin,destination).size()!=2) throw conflict("Один из пунктов недоступен. Выберите другой маршрут");
    }

    private void requireDispatch(long chain) {
        var exchange=exchanges.lockChain(chain);
        if (!"IN_PROGRESS".equals(exchange.get("status")) || exchange.get("cancel_reason")!=null)
            throw conflict("Обмен больше не находится в исполнении");
        if (exchanges.hasOpenDisputes(chain)) throw conflict("Рейс приостановлен из-за претензии");
    }

    @Transactional
    public void move(Actor actor,long shipment,ShipmentStatus next,String incident) {
        actor.require("OPERATOR","ADMIN");
        Map<String,Object> route=store.row("SELECT * FROM @krug@.shipments WHERE id=? FOR UPDATE",shipment)
                .orElseThrow(ExchangeService::missing);
        String current=String.valueOf(route.get("status"));
        if (current.equals(next.name())) return;
        boolean allowed=switch(next) {
            case IN_TRANSIT,CANCELLED -> current.equals("PLANNED");
            case ARRIVED,INCIDENT -> current.equals("IN_TRANSIT");
        };
        if (!allowed) throw conflict("Переход статуса рейса недоступен");
        if (next==ShipmentStatus.INCIDENT && (incident==null || incident.isBlank()))
            throw new IllegalArgumentException("Опишите происшествие");
        if (next==ShipmentStatus.IN_TRANSIT) {
            for (var row:store.rows("SELECT DISTINCT chain_id FROM @krug@.transfers WHERE shipment_id=? ORDER BY chain_id",shipment))
                requireDispatch(num(row,"chain_id"));
            requireActiveRoute(num(route,"from_pickup_point_id"),num(route,"to_pickup_point_id"));
            if (!store.exists("""
                    SELECT count(*)>0 AND bool_and(%s) FROM @krug@.transfers t WHERE t.shipment_id=?
                    """.formatted(DISPATCHABLE),shipment))
                throw conflict("В рейсе нет подходящих передач. Отмените рейс и соберите его заново");
        }
        store.change("""
                UPDATE @krug@.shipments SET status=?,incident_description=?,
                departed_at=CASE WHEN ?='IN_TRANSIT' THEN clock_timestamp() ELSE departed_at END,
                arrived_at=CASE WHEN ?='ARRIVED' THEN clock_timestamp() ELSE arrived_at END WHERE id=?
                """,next.name(),incident,next.name(),next.name(),shipment);
        switch(next) {
            case CANCELLED -> store.change("UPDATE @krug@.transfers SET shipment_id=NULL WHERE shipment_id=? AND delivery_status='NOT_STARTED'",shipment);
            case IN_TRANSIT -> store.change("UPDATE @krug@.transfers SET delivery_status='IN_TRANSIT' WHERE shipment_id=? AND delivery_status='NOT_STARTED'",shipment);
            case ARRIVED -> store.change("UPDATE @krug@.transfers SET delivery_status='READY_FOR_PICKUP' WHERE shipment_id=? AND delivery_status='IN_TRANSIT'",shipment);
            case INCIDENT -> store.change("UPDATE @krug@.transfers SET delivery_status='FAILED' WHERE shipment_id=? AND delivery_status='IN_TRANSIT'",shipment);
        }
        store.audit(actor.id(),"SHIPMENT_"+next.name(),"shipments",shipment,incident);
    }

    @Transactional
    public PickupCode code(Actor actor,long transferId) {
        actor.require("PARTICIPANT");
        Map<String,Object> transfer=locked(transferId);
        if (num(transfer,"recipient_id")!=actor.id()) throw forbidden();
        validateHandover(transfer);
        String code=String.format(Locale.ROOT,"%08d",RANDOM.nextInt(100_000_000));
        OffsetDateTime expires=OffsetDateTime.now().plusMinutes(15);
        store.change("UPDATE @krug@.transfers SET delivery_code_hash=?,code_expires_at=? WHERE id=?",passwords.encode(code),expires,transferId);
        store.audit(actor.id(),"PICKUP_CODE_ISSUED","transfers",transferId,null);
        return new PickupCode(code,expires);
    }

    @Transactional
    public HandoverResult handover(Actor actor,long id,String code,boolean accepted,String reason) {
        actor.require("OPERATOR");
        Map<String,Object> transfer=locked(id);
        validateHandover(transfer);
        String hash=(String)transfer.get("delivery_code_hash");
        if (hash!=null && store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.transfers WHERE id=? AND code_expires_at>now())",id)
                && passwords.matches(code,hash)) {
            if (accepted) {
                store.change("""
                        UPDATE @krug@.transfers SET delivery_status='RECEIVED',handover_result='ACCEPTED',
                        received_at=clock_timestamp(),final_outcome='COMPLETED',delivery_code_hash=NULL,code_expires_at=NULL
                        WHERE id=?
                        """,id);
                store.audit(actor.id(),"TRANSFER_ISSUED","transfers",id,null);
                return new HandoverResult(true,null,"Вещь выдана");
            }
            if (reason==null || reason.isBlank()) throw new IllegalArgumentException("Укажите причину отказа");
            store.change("""
                    UPDATE @krug@.transfers SET handover_result='REFUSED',delivery_status='FAILED',
                    delivery_code_hash=NULL,code_expires_at=NULL WHERE id=?
                    """,id);
            Long dispute=store.id("""
                    INSERT INTO @krug@.disputes(chain_id,transfer_id,opened_by,dispute_type,status,reason,description)
                    VALUES (?,?,?,'CLAIM','OPEN','Отказ при выдаче',?) RETURNING id
                    """,num(transfer,"chain_id"),id,(int)num(transfer,"recipient_id"),reason);
            store.audit(actor.id(),"TRANSFER_REFUSED","transfers",id,reason);
            return new HandoverResult(false,dispute,"Отказ зафиксирован, создана претензия");
        }
        store.audit(actor.id(),"PICKUP_CODE_FAILED","transfers",id,null);
        if (store.id("""
                SELECT count(*) FROM @krug@.audit_log f WHERE f.action_code='PICKUP_CODE_FAILED'
                AND f.entity_type='transfers' AND f.entity_id=? AND f.id>(
                    SELECT coalesce(max(id),0) FROM @krug@.audit_log WHERE entity_type='transfers'
                    AND entity_id=? AND action_code='PICKUP_CODE_ISSUED')
                """,id,id)>=5) store.change("UPDATE @krug@.transfers SET delivery_code_hash=NULL,code_expires_at=NULL WHERE id=?",id);
        return new HandoverResult(false,null,"Код не подходит или истёк");
    }

    private void validateHandover(Map<String,Object> transfer) {
        if (!store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.transfers t JOIN @krug@.exchange_chains c ON c.id=t.chain_id
                              WHERE t.id=? AND %s)
                """.formatted(CAN_PICKUP),num(transfer,"id")))
            throw conflict("Выдача недоступна. Проверьте готовность всех вещей и статус претензий");
    }

    Map<String,Object> find(long id) { return store.row("SELECT * FROM @krug@.transfers WHERE id=?",id).orElseThrow(ExchangeService::missing); }

    Map<String,Object> locked(long id) {
        long chain=num(find(id),"chain_id");
        exchanges.lockChain(chain);
        return store.row("SELECT * FROM @krug@.transfers WHERE id=? FOR UPDATE",id).orElseThrow(ExchangeService::missing);
    }

    static long num(Map<String,Object> row,String name) { return ((Number)row.get(name)).longValue(); }
}
