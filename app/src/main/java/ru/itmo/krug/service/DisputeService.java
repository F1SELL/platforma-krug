package ru.itmo.krug.service;

import static ru.itmo.krug.service.ExchangeService.*;
import static ru.itmo.krug.service.LogisticsService.num;

import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant.Actor;

@Service
public class DisputeService {
    private final ExchangeStore store;
    private final ExchangeService exchanges;
    private final AccountingService accounts;

    public DisputeService(ExchangeStore store,ExchangeService exchanges,AccountingService accounts) {
        this.store=store;
        this.exchanges=exchanges;
        this.accounts=accounts;
    }

    public enum ClaimType { CLAIM, INCIDENT }
    public enum Outcome { CONTINUE, RETURN, COMPENSATE, DISMISS }
    public enum Vote { UPHOLD, REVERSE, PARTIAL }

    public List<Map<String,Object>> list(Actor actor,int offset) {
        return store.rows("""
                SELECT d.* FROM @krug@.disputes d WHERE ? OR
                EXISTS(SELECT 1 FROM @krug@.chain_participants p WHERE p.chain_id=d.chain_id AND p.participant_id=?)
                OR (? AND (d.responsible_arbiter_id=? OR
                            (d.status IN ('OPEN','IN_REVIEW') AND
                             (d.responsible_arbiter_id IS NULL OR d.dispute_type='APPEAL'))))
                OR d.opened_by=?
                ORDER BY d.id DESC LIMIT 50 OFFSET ?
                """,actor.has("ADMIN")||actor.has("OPERATOR"),actor.id(),actor.has("ARBITER"),actor.id(),actor.id(),offset);
    }

    public Map<String,Object> detail(Actor actor,long id) {
        Map<String,Object> dispute=find(id);
        boolean preview=actor.has("ARBITER") && dispute.get("responsible_arbiter_id")==null
                && !"APPEAL".equals(dispute.get("dispute_type")) && List.of("OPEN","IN_REVIEW").contains(dispute.get("status"));
        if (!preview) requireAccess(actor,dispute);
        boolean appeal="APPEAL".equals(dispute.get("dispute_type"));
        boolean open=List.of("OPEN","IN_REVIEW").contains(dispute.get("status"));
        boolean member=exchanges.member(actor.id(),num(dispute,"chain_id"));
        boolean assigned=Integer.valueOf(actor.id()).equals(dispute.get("responsible_arbiter_id"));
        boolean owner=num(dispute,"opened_by")==actor.id();
        var facts=store.row("""
                SELECT d.resolved_at+interval '24 hours' AS appeal_deadline,
                    d.resolved_at+interval '24 hours'>clock_timestamp() AS within_deadline,
                    d.opened_at+interval '3 days'>clock_timestamp() AS voting_open,
                    child.id AS appeal_id,child.status AS appeal_status,child.outcome AS appeal_outcome,
                    t.delivery_status='IN_TRANSIT' AND d.outcome IN ('RETURN','COMPENSATE')
                        AND child.outcome IS DISTINCT FROM 'REVERSE' AS await_arrival,
                    parent.decision_text AS original_decision,parent.outcome AS original_outcome,
                    parent.responsible_arbiter_id IS DISTINCT FROM ? AS independent,
                    EXISTS(SELECT 1 FROM @krug@.audit_log WHERE entity_type='disputes' AND entity_id=d.id
                           AND action_code='DISPUTE_SETTLED') AS settled,
                    (t.id IS NULL OR t.final_outcome='COMPLETED' OR (t.final_outcome IS NULL AND NOT t.return_required)) AS compensation_possible,
                    (t.final_outcome IS NULL AND NOT t.return_required AND
                        EXISTS(SELECT 1 FROM @krug@.link_intake_records l WHERE l.transfer_id=t.id AND l.outcome='ACCEPTED')) AS return_possible
                FROM @krug@.disputes d
                LEFT JOIN @krug@.disputes child ON child.parent_dispute_id=d.id
                LEFT JOIN @krug@.disputes parent ON parent.id=d.parent_dispute_id
                LEFT JOIN @krug@.transfers t ON t.id=d.transfer_id WHERE d.id=?
                """,actor.id(),id).orElseThrow(ExchangeService::missing);
        boolean decided=!appeal && List.of("RESOLVED","REJECTED").contains(dispute.get("status"));
        boolean window=Boolean.TRUE.equals(facts.get("within_deadline"));
        boolean settled=Boolean.TRUE.equals(facts.get("settled"));
        boolean noAppeal=facts.get("appeal_id")==null;
        var votes=store.rows("SELECT arbiter_id,decision,comment,voted_at FROM @krug@.appeal_votes WHERE dispute_id=? ORDER BY id",id);
        boolean party=owner || member || actor.has("ADMIN") || actor.has("OPERATOR");
        dispute.putAll(facts);
        dispute.put("can_view_appeal",actor.has("ADMIN") || actor.has("OPERATOR") || member);
        dispute.put("can_view_evidence",!preview || party);
        dispute.put("can_appeal",decided && actor.has("PARTICIPANT") && member && window && noAppeal && !settled);
        dispute.put("can_settle",decided && actor.has("ADMIN") && !settled && !Boolean.TRUE.equals(facts.get("await_arrival"))
                && (noAppeal ? !window :
                List.of("RESOLVED","CANCELLED").contains(facts.get("appeal_status"))));
        dispute.put("can_take",open && !appeal && actor.has("ARBITER") && !member && !owner && dispute.get("responsible_arbiter_id")==null);
        dispute.put("can_vote",appeal && open && actor.has("ARBITER") && !member && Boolean.TRUE.equals(facts.get("independent"))
                && Boolean.TRUE.equals(facts.get("voting_open")) && votes.stream().noneMatch(v -> num(v,"arbiter_id")==actor.id()));
        dispute.put("can_view_chain",actor.has("ADMIN") || actor.has("OPERATOR") || member ||
                (actor.has("ARBITER") && (assigned || (appeal && open))));
        dispute.put("can_compensate",open && !appeal && assigned && Boolean.TRUE.equals(facts.get("compensation_possible")) &&
                exchanges.member((int)num(dispute,"opened_by"),num(dispute,"chain_id")));
        var arbiters=open && !appeal && actor.has("ADMIN") ? store.rows("""
                SELECT p.id,p.full_name FROM @krug@.participants p JOIN @krug@.participant_roles pr ON pr.participant_id=p.id
                JOIN @krug@.roles r ON r.id=pr.role_id WHERE r.code='ARBITER' AND p.status='ACTIVE' AND p.email_verified
                AND p.id<>? AND NOT EXISTS(SELECT 1 FROM @krug@.chain_participants cp WHERE cp.participant_id=p.id AND cp.chain_id=?)
                ORDER BY p.full_name,p.id
                """,dispute.get("opened_by"),dispute.get("chain_id")) : List.of();
        return Map.of("dispute",dispute,"votes",votes,"arbiters",arbiters,
                "photos",preview && !party ? List.of() :
                        store.rows("SELECT id,file_name,mime_type,size_bytes FROM @krug@.photos WHERE dispute_id=? ORDER BY id",id));
    }

    @Transactional
    public long open(Actor actor,long chain,Long transfer,ClaimType type,String reason,String description) {
        actor.require("PARTICIPANT","OPERATOR","ADMIN");
        Map<String,Object> row=exchanges.lockChain(chain);
        if (!actor.has("OPERATOR") && !actor.has("ADMIN") && !exchanges.member(actor.id(),chain)) throw forbidden();
        if (type==ClaimType.INCIDENT && !actor.has("OPERATOR") && !actor.has("ADMIN")) throw forbidden();
        if (row.get("cancel_reason")!=null) throw conflict("По отменяемому обмену нельзя подать претензию");
        if (List.of("FORMING","AWAITING_CONFIRMATION","CANCELLED").contains(row.get("status")))
            throw conflict("Претензия доступна по подтверждённому обмену");
        if (transfer!=null && !store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.transfers WHERE chain_id=? AND id=?)",chain,transfer))
            throw new IllegalArgumentException("Передача относится к другой цепочке");
        if (store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.exchange_chains WHERE id=? AND
                coalesce(claim_deadline, completed_at+interval '24 hours') < now())
                """,chain)) throw conflict("Срок подачи претензии истёк");
        if (store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.disputes d WHERE d.chain_id=?
                AND d.transfer_id IS NOT DISTINCT FROM ? AND %s)
                """.formatted(BLOCKING_DISPUTE),chain,transfer))
            throw conflict("По этому обращению ещё нет окончательного решения");
        Long id=store.id("""
                INSERT INTO @krug@.disputes(chain_id,transfer_id,opened_by,dispute_type,status,reason,description)
                VALUES (?,?,?,?,'OPEN',?,?) RETURNING id
                """,chain,transfer,actor.id(),type.name(),reason,description);
        store.audit(actor.id(),"DISPUTE_OPENED","disputes",id,reason);
        return id;
    }

    @Transactional
    public void assign(Actor actor,long id,Integer arbiter) {
        actor.require("ADMIN","ARBITER");
        Map<String,Object> dispute=lock(id);
        openState(dispute);
        if ("APPEAL".equals(dispute.get("dispute_type"))) throw conflict("Апелляция рассматривается коллегиально");
        int target=arbiter==null?actor.id():arbiter;
        if (!actor.has("ADMIN") && target!=actor.id()) throw forbidden();
        Object current=dispute.get("responsible_arbiter_id");
        if (!actor.has("ADMIN") && current!=null && ((Number)current).intValue()!=actor.id()) throw forbidden();
        if (exchanges.member(target,num(dispute,"chain_id")) || num(dispute,"opened_by")==target) throw forbidden();
        if (!store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.participant_roles pr JOIN @krug@.roles r ON r.id=pr.role_id
                JOIN @krug@.participants p ON p.id=pr.participant_id WHERE p.id=? AND p.status='ACTIVE' AND p.email_verified AND r.code='ARBITER')
                """,target)) throw new IllegalArgumentException("Для назначения нужен действующий арбитр");
        store.change("UPDATE @krug@.disputes SET responsible_arbiter_id=?,status='IN_REVIEW' WHERE id=?",target,id);
        store.audit(actor.id(),"ARBITER_ASSIGNED","disputes",id,null);
    }

    @Transactional
    public void resolve(Actor actor,long id,Outcome outcome,String explanation,BigDecimal compensation) {
        actor.require("ARBITER");
        Map<String,Object> dispute=lock(id);
        openState(dispute);
        if ("APPEAL".equals(dispute.get("dispute_type")) || !Integer.valueOf(actor.id()).equals(dispute.get("responsible_arbiter_id")))
            throw forbidden();
        if (outcome==Outcome.RETURN && (dispute.get("transfer_id")==null || !store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.transfers t WHERE t.id=? AND t.final_outcome IS NULL AND NOT t.return_required
                    AND EXISTS(SELECT 1 FROM @krug@.link_intake_records l WHERE l.transfer_id=t.id AND l.outcome='ACCEPTED'))
                """,dispute.get("transfer_id")))) throw conflict("Вернуть можно только принятую и ещё не выданную вещь");
        if (outcome==Outcome.COMPENSATE && dispute.get("transfer_id")!=null && store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.transfers WHERE id=? AND
                    (return_required OR final_outcome IN ('COMPENSATED','RETURNED','CANCELLED')))
                """,dispute.get("transfer_id"))) throw conflict("По передаче уже принято решение");
        if (outcome==Outcome.COMPENSATE && (compensation==null || compensation.signum()<=0))
            throw new IllegalArgumentException("Укажите сумму компенсации");
        if (outcome==Outcome.COMPENSATE && !exchanges.member((int)num(dispute,"opened_by"),num(dispute,"chain_id")))
            throw conflict("Компенсация назначается участнику цепочки");
        store.change("""
                UPDATE @krug@.disputes SET status=?,outcome=?,decision_text=?,compensation_amount=?,resolved_at=clock_timestamp()
                WHERE id=?
                """,outcome==Outcome.DISMISS?"REJECTED":"RESOLVED",outcome.name(),explanation,
                outcome==Outcome.COMPENSATE?compensation:null,id);
        store.audit(actor.id(),"DISPUTE_DECIDED","disputes",id,outcome.name());
    }

    @Transactional
    public long appeal(Actor actor,long parentId,String reason,String description) {
        actor.require("PARTICIPANT");
        Map<String,Object> parent=lock(parentId);
        if ("APPEAL".equals(parent.get("dispute_type")) ||
                !List.of("RESOLVED","REJECTED").contains(parent.get("status"))) throw conflict("Решение ещё недоступно для апелляции");
        if (!exchanges.member(actor.id(),num(parent,"chain_id"))) throw forbidden();
        if (!store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.disputes WHERE id=? AND resolved_at+interval '24 hours'>clock_timestamp())",parentId))
            throw conflict("Срок подачи апелляции истёк");
        if (store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.disputes WHERE parent_dispute_id=?)",parentId))
            throw conflict("Апелляция уже подана");
        Long id=store.id("""
                INSERT INTO @krug@.disputes(chain_id,transfer_id,opened_by,parent_dispute_id,dispute_type,status,reason,description)
                VALUES (?,?,?,?,'APPEAL','IN_REVIEW',?,?) RETURNING id
                """,num(parent,"chain_id"),parent.get("transfer_id"),actor.id(),parentId,reason,description);
        store.audit(actor.id(),"APPEAL_OPENED","disputes",id,null);
        return id;
    }

    @Transactional
    public Map<String,Object> vote(Actor actor,long id,Vote vote,String note) {
        actor.require("ARBITER");
        Map<String,Object> appeal=lock(id);
        openState(appeal);
        if (!"APPEAL".equals(appeal.get("dispute_type"))) throw conflict("Голосование доступно по апелляции");
        Map<String,Object> parent=find(num(appeal,"parent_dispute_id"));
        if (Integer.valueOf(actor.id()).equals(parent.get("responsible_arbiter_id"))
                || exchanges.member(actor.id(),num(appeal,"chain_id"))) throw forbidden();
        if (!store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.disputes WHERE id=? AND opened_at+interval '3 days'>clock_timestamp())",id))
            throw conflict("Срок голосования истёк");
        if (store.change("""
                INSERT INTO @krug@.appeal_votes(dispute_id,arbiter_id,decision,comment) VALUES (?,?,?,?)
                ON CONFLICT(dispute_id,arbiter_id) DO NOTHING
                """,id,actor.id(),vote.name(),note)!=1) throw conflict("Ваш голос уже записан");
        int count=store.id("SELECT count(*) FROM @krug@.appeal_votes WHERE dispute_id=?",id).intValue();
        String status="IN_REVIEW";
        if (count==3) {
            String result=store.row("""
                    SELECT decision FROM @krug@.appeal_votes WHERE dispute_id=? GROUP BY decision HAVING count(*)>=2
                    """,id).map(r -> (String)r.get("decision")).orElse("PARTIAL");
            store.change("""
                    UPDATE @krug@.disputes SET status='RESOLVED',outcome=?,resolved_at=clock_timestamp(),
                    decision_text='Три голоса коллегии' WHERE id=?
                    """,result,id);
            status="RESOLVED";
        }
        store.audit(actor.id(),"APPEAL_VOTE","disputes",id,vote.name());
        return Map.of("status",status,"votes",count);
    }

    @Transactional
    public void settle(Actor actor,long id) {
        actor.require("ADMIN");
        Map<String,Object> dispute=lock(id);
        if ("APPEAL".equals(dispute.get("dispute_type")) || !List.of("RESOLVED","REJECTED").contains(dispute.get("status")))
            throw conflict("Для исполнения требуется решение по первичному спору");
        if (store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.audit_log WHERE entity_type='disputes' AND entity_id=? AND action_code='DISPUTE_SETTLED')
                """,id)) return;
        Map<String,Object> appeal=store.row("SELECT status,outcome FROM @krug@.disputes WHERE parent_dispute_id=?",id).orElse(null);
        if (appeal==null && store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.disputes WHERE id=? AND resolved_at+interval '24 hours'>clock_timestamp())",id))
            throw conflict("Окно подачи апелляции ещё открыто");
        if (appeal!=null && !List.of("RESOLVED","CANCELLED").contains(appeal.get("status"))) throw conflict("Апелляция ещё рассматривается");
        String outcome=String.valueOf(dispute.get("outcome"));
        String appealOutcome=appeal==null?"UPHOLD":String.valueOf(appeal.get("outcome"));
        if ("REVERSE".equals(appealOutcome)) outcome="DISMISS";
        Object transfer=dispute.get("transfer_id");
        if (transfer!=null && ("RETURN".equals(outcome)||"COMPENSATE".equals(outcome)))
            settleTransfer(num(dispute,"transfer_id"),outcome);
        if ("COMPENSATE".equals(outcome)) {
            BigDecimal sum=(BigDecimal)dispute.get("compensation_amount");
            if ("PARTIAL".equals(appealOutcome)) sum=sum.divide(BigDecimal.valueOf(2),2,java.math.RoundingMode.HALF_UP);
            if (sum.signum()>0) accounts.transfer(accounts.fundAccount(),
                    accounts.participantAccount((int)num(dispute,"opened_by")),num(dispute,"chain_id"),sum,
                    UUID.nameUUIDFromBytes(("krug:dispute:"+id).getBytes(StandardCharsets.UTF_8)), "Компенсация по спору "+id);
        }
        if (transfer!=null && "CONTINUE".equals(outcome)) {
            store.change("""
                    UPDATE @krug@.transfers t SET delivery_status='READY_FOR_PICKUP',handover_result=NULL
                    WHERE id=? AND t.delivery_status='FAILED' AND t.handover_result='REFUSED'
                      AND t.final_outcome IS NULL AND NOT t.return_required
                    """,transfer);
        }
        store.audit(actor.id(),"DISPUTE_SETTLED","disputes",id,outcome);
    }

    private void settleTransfer(long id,String outcome) {
        var row=store.row("SELECT delivery_status,final_outcome,return_required FROM @krug@.transfers WHERE id=? FOR UPDATE",id)
                .orElseThrow(ExchangeService::missing);
        if ("IN_TRANSIT".equals(row.get("delivery_status")))
            throw conflict("Для исполнения решения дождитесь окончания перевозки");
        // A claim after pickup can change the balance, but never undo the physical handover.
        if ("COMPENSATE".equals(outcome) && "COMPLETED".equals(row.get("final_outcome"))) return;
        // Older versions allowed two return decisions for the same item. Both may be
        // settled, but a completed return must never be requested a second time.
        boolean returning="RETURN".equals(outcome);
        if (returning && "RETURNED".equals(row.get("final_outcome"))) return;
        if (row.get("final_outcome")!=null || (!returning && Boolean.TRUE.equals(row.get("return_required")))
                || "RECEIVED".equals(row.get("delivery_status"))) throw conflict("По передаче уже принято решение");
        store.change("""
                UPDATE @krug@.transfers SET return_required=(?='RETURN'),
                    final_outcome=CASE WHEN ?='COMPENSATE' THEN 'COMPENSATED' ELSE NULL END,
                    shipment_id=CASE WHEN delivery_status='NOT_STARTED' THEN NULL ELSE shipment_id END,
                    delivery_status='FAILED',delivery_code_hash=NULL,code_expires_at=NULL WHERE id=?
                """,outcome,outcome,id);
    }

    Map<String,Object> find(long id) { return store.row("SELECT * FROM @krug@.disputes WHERE id=?",id).orElseThrow(ExchangeService::missing); }

    void requireAccess(Actor actor,Map<String,Object> dispute) {
        long chain=num(dispute,"chain_id");
        if (actor.has("ADMIN") || actor.has("OPERATOR") || num(dispute,"opened_by")==actor.id() || exchanges.member(actor.id(),chain)) return;
        if (actor.has("ARBITER") && (Integer.valueOf(actor.id()).equals(dispute.get("responsible_arbiter_id"))
                || ("APPEAL".equals(dispute.get("dispute_type")) && List.of("OPEN","IN_REVIEW").contains(dispute.get("status"))))) return;
        throw forbidden();
    }

    private Map<String,Object> lock(long id) {
        exchanges.lockChain(num(find(id),"chain_id"));
        return store.row("SELECT * FROM @krug@.disputes WHERE id=? FOR UPDATE",id).orElseThrow(ExchangeService::missing);
    }

    private void openState(Map<String,Object> row) {
        if (!List.of("OPEN","IN_REVIEW").contains(row.get("status"))) throw conflict("Решение уже зафиксировано");
    }
}
