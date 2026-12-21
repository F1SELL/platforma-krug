package ru.itmo.krug.service;

import static ru.itmo.krug.service.ExchangeService.*;

import java.util.List;
import java.util.Map;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant.Actor;

@Service
public class AdministrationService {
    private final ExchangeStore store;
    private final ApplicationEventPublisher events;
    public AdministrationService(ExchangeStore store, ApplicationEventPublisher events) {
        this.store=store;
        this.events=events;
    }
    public enum Role { PARTICIPANT, OPERATOR, ARBITER, ADMIN }
    public enum Status { ACTIVE, BLOCKED }

    public Map<String,Object> profile(Actor actor) {
        return Map.of("profile",store.row("""
                SELECT id,email,full_name,phone,rating,status,email_verified,default_pickup_point_id,created_at,updated_at
                FROM @krug@.participants WHERE id=?
                """,actor.id()).orElseThrow(ExchangeService::missing),
                "roles",actor.roles(),
                "history",store.rows("""
                        SELECT action_code,created_at,details::text AS details
                        FROM @krug@.audit_log WHERE entity_type='participants' AND entity_id=? ORDER BY created_at DESC,id DESC LIMIT 20
                        """,actor.id()));
    }

    @Transactional
    public void update(Actor actor,String name,String phone,boolean phonePresent,Integer point,boolean pointPresent) {
        var current=store.row("SELECT phone,default_pickup_point_id FROM @krug@.participants WHERE id=? FOR UPDATE",actor.id())
                .orElseThrow(ExchangeService::missing);
        Integer previous=(Integer)current.get("default_pickup_point_id");
        if (!pointPresent) point=previous;
        if (!phonePresent) phone=(String)current.get("phone");
        boolean moved=!java.util.Objects.equals(previous,point);
        if (pointPresent && point!=null && store.row(
                "SELECT id FROM @krug@.pickup_points WHERE id=? AND status='ACTIVE' FOR SHARE",point).isEmpty())
            throw new IllegalArgumentException("Пункт выдачи недоступен");
        if (moved && point==null && store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.chain_participants p JOIN @krug@.exchange_chains c ON c.id=p.chain_id
                    WHERE p.participant_id=? AND c.status='AWAITING_CONFIRMATION' AND c.confirmation_deadline>now())
                """,actor.id())) throw conflict("На согласовании есть обмен. Выберите другой пункт выдачи");
        store.change("UPDATE @krug@.participants SET full_name=?,phone=NullIf(?,''),default_pickup_point_id=?,updated_at=now() WHERE id=?",
                name.trim(), phone==null?null:phone.trim(),point,actor.id());
        if (moved && point!=null) {
            store.rows("""
                    SELECT id FROM @krug@.items
                    WHERE owner_id=? AND moderation_status='APPROVED' AND availability_status='AVAILABLE'
                    """,actor.id()).forEach(row->events.publishEvent(new MatchingRequested(((Number)row.get("id")).longValue())));
        }
        store.audit(actor.id(),"PROFILE_UPDATED","participants",(long) actor.id(),null);
    }

    public List<Map<String,Object>> participants(Actor actor,String query,int offset) {
        actor.require("ADMIN");
        return store.rows("""
                SELECT p.id,p.email,p.full_name,p.status,p.email_verified,
                COALESCE((SELECT string_agg(r.code,',' ORDER BY r.code) FROM @krug@.roles r
                    JOIN @krug@.participant_roles pr ON pr.role_id=r.id WHERE pr.participant_id=p.id),'') AS roles
                FROM @krug@.participants p WHERE p.email ILIKE ? OR p.full_name ILIKE ? ORDER BY p.id LIMIT 50 OFFSET ?
                ""","%"+query+"%","%"+query+"%",offset);
    }

    @Transactional
    public void role(Actor actor,int target,Role role,boolean assigned) {
        actor.require("ADMIN");
        Map<String,Object> adminRole=store.row("SELECT id FROM @krug@.roles WHERE code='ADMIN' FOR UPDATE").orElseThrow(ExchangeService::missing);
        store.row("SELECT id FROM @krug@.participants WHERE id=? FOR UPDATE",target).orElseThrow(ExchangeService::missing);
        if (!assigned && role==Role.ADMIN && activeAdmin(target,adminRole.get("id")) && activeAdmins(adminRole.get("id"))<=1)
            throw conflict("Должен остаться действующий администратор");
        if (!assigned && role==Role.PARTICIPANT) requireNoActiveChains(target);
        int changed=assigned?store.change("""
                INSERT INTO @krug@.participant_roles(participant_id,role_id) SELECT ?,id FROM @krug@.roles WHERE code=?
                ON CONFLICT DO NOTHING
                """,target,role.name()):store.change("""
                DELETE FROM @krug@.participant_roles pr USING @krug@.roles r WHERE pr.role_id=r.id AND pr.participant_id=? AND r.code=?
                """,target,role.name());
        if (changed>0) store.audit(actor.id(),assigned?"ROLE_GRANTED":"ROLE_REVOKED","participants",(long)target,role.name());
    }

    @Transactional
    public void status(Actor actor,int target,Status next,String reason) {
        actor.require("ADMIN");
        Map<String,Object> adminRole=store.row("SELECT id FROM @krug@.roles WHERE code='ADMIN' FOR UPDATE").orElseThrow(ExchangeService::missing);
        store.row("SELECT id FROM @krug@.participants WHERE id=? FOR UPDATE",target).orElseThrow(ExchangeService::missing);
        if (next==Status.BLOCKED) {
            if (activeAdmin(target,adminRole.get("id")) && activeAdmins(adminRole.get("id"))<=1)
                throw conflict("Должен остаться действующий администратор");
            requireNoActiveChains(target);
        }
        if (store.change("UPDATE @krug@.participants SET status=?,updated_at=now() WHERE id=? AND status<>'DELETED'",next.name(),target)!=1)
            throw conflict("Аккаунт удалён");
        store.audit(actor.id(),"ACCOUNT_"+next.name(),"participants",(long)target,reason);
    }

    public Map<String,Object> directories(Actor actor) {
        actor.require("ADMIN");
        return Map.of("categories",store.rows("SELECT * FROM @krug@.categories ORDER BY name,id"),
                "points",store.rows("SELECT * FROM @krug@.pickup_points ORDER BY name,id"));
    }

    @Transactional
    public long category(Actor actor, Long id, String name, String description, boolean active) {
        actor.require("ADMIN");
        long categoryId;
        if (id==null) {
            categoryId=store.id("INSERT INTO @krug@.categories(name,description,is_active) VALUES (?,?,?) RETURNING id",
                    name.trim(),description,active);
        } else {
            if (store.change("UPDATE @krug@.categories SET name=?,description=?,is_active=? WHERE id=?",
                    name.trim(),description,active,id)==0) throw missing();
            categoryId=id;
        }
        store.audit(actor.id(),"CATEGORY_SAVED","categories",categoryId,null);
        return categoryId;
    }

    public enum PointStatus { ACTIVE, INACTIVE, CLOSED }

    @Transactional
    public long point(Actor actor, Long id, String name, String address, String city,
                      java.math.BigDecimal fee, PointStatus status) {
        actor.require("ADMIN");
        long pointId;
        if (id==null) {
            pointId=store.id("""
                    INSERT INTO @krug@.pickup_points(name,address,city,storage_fee_per_day,status)
                    VALUES (?,?,?,?,?) RETURNING id
                    """,name.trim(),address.trim(),city.trim(),fee,status.name());
        } else {
            if (store.change("""
                    UPDATE @krug@.pickup_points SET name=?,address=?,city=?,storage_fee_per_day=?,status=? WHERE id=?
                    """,name.trim(),address.trim(),city.trim(),fee,status.name(),id)==0) throw missing();
            pointId=id;
        }
        store.audit(actor.id(),"PICKUP_POINT_SAVED","pickup_points",pointId,null);
        return pointId;
    }

    public List<Map<String,Object>> audit(Actor actor,String entity,Long id,int offset) {
        actor.require("ADMIN");
        return store.rows("""
                SELECT a.id,a.participant_id,r.code AS role,a.action_code,a.entity_type,a.entity_id,a.result,
                a.details::text AS details,a.created_at,a.request_id
                FROM @krug@.audit_log a LEFT JOIN @krug@.roles r ON r.id=a.role_id
                WHERE (?::text IS NULL OR a.entity_type=?) AND (?::bigint IS NULL OR a.entity_id=?)
                ORDER BY a.created_at DESC,a.id DESC LIMIT 50 OFFSET ?
                """,entity,entity,id,id,offset);
    }

    public List<Map<String,Object>> risks(Actor actor) {
        actor.require("ADMIN");
        return store.rows("""
                WITH normalized AS (
                    SELECT id, regexp_replace(phone,'[^0-9]','','g') AS phone
                    FROM @krug@.participants WHERE status='ACTIVE' AND phone IS NOT NULL AND password_hash<>'seed-no-login'
                )
                SELECT 'PHONE' AS signal, string_agg(id::text,',' ORDER BY id) AS participants, count(*) AS accounts
                FROM normalized WHERE length(phone)>=10 GROUP BY phone HAVING count(*)>1
                UNION ALL
                SELECT 'REGISTRATION_NETWORK',string_agg(DISTINCT participant_id::text,','),count(DISTINCT participant_id)
                FROM @krug@.audit_log WHERE action_code='REGISTRATION_PENDING' AND created_at>=now()-interval '30 minutes'
                AND nullif(details->>'remote_addr','') IS NOT NULL
                GROUP BY details->>'remote_addr' HAVING count(DISTINCT participant_id)>1
                ORDER BY accounts DESC LIMIT 50
                """);
    }

    private void requireNoActiveChains(int target) {
        if (store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.chain_participants p JOIN @krug@.exchange_chains c ON c.id=p.chain_id
                WHERE p.participant_id=? AND c.status IN ('AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS'))
                """,target)) throw conflict("Сначала урегулируйте активные цепочки участника");
    }

    private boolean activeAdmin(int participant,Object roleId) {
        return store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.participant_roles pr JOIN @krug@.participants p ON p.id=pr.participant_id
                WHERE pr.participant_id=? AND pr.role_id=? AND p.email_verified AND p.status='ACTIVE')
                """,participant,roleId);
    }

    private long activeAdmins(Object id) {
        return store.id("""
                SELECT count(*) FROM @krug@.participant_roles pr JOIN @krug@.participants p ON p.id=pr.participant_id
                WHERE pr.role_id=? AND p.email_verified AND p.status='ACTIVE'
                """,id);
    }
}
