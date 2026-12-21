package ru.itmo.krug.service;

import static ru.itmo.krug.service.ExchangeService.*;
import static ru.itmo.krug.service.LogisticsService.num;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant.Actor;

@Service
public class AccountingService {
    private final ExchangeStore store;
    private final LogisticsService logistics;

    public AccountingService(ExchangeStore store,LogisticsService logistics) {
        this.store=store;
        this.logistics=logistics;
    }

    public Map<String,Object> account(Actor actor,boolean fund,int offset) {
        if (fund) actor.require("ADMIN");
        Map<String,Object> account=store.row("""
                SELECT *,balance-reserved_balance AS available FROM @krug@.accounts
                WHERE (? AND account_type='FUND') OR (NOT ? AND participant_id=?)
                """,fund,fund,actor.id()).orElseThrow(ExchangeService::missing);
        return Map.of("account",account,"entries",store.rows("""
                SELECT id,operation_group_id,chain_id,entry_type,amount,description,created_at
                FROM @krug@.ledger_entries WHERE account_id=? ORDER BY created_at DESC,id DESC LIMIT 50 OFFSET ?
                """,num(account,"id"),offset));
    }

    @Transactional
    public UUID fund(Actor actor,int contributor,BigDecimal amount,UUID operationId) {
        actor.require("ADMIN");
        long source=participantAccount(contributor);
        long target=fundAccount();
        transfer(source,target,null,amount,operationId,"Пополнение фонда");
        store.audit(actor.id(),"FUND_CREDIT","accounts",target,"Операция "+operationId);
        return operationId;
    }

    @Transactional
    public UUID payStorage(Actor actor,long transferId) {
        Map<String,Object> transfer=logistics.locked(transferId);
        int recipient=(int)num(transfer,"recipient_id");
        if (recipient!=actor.id() && !actor.has("ADMIN")) throw forbidden();
        BigDecimal due=(BigDecimal)transfer.get("storage_fee_due");
        if (due.signum()<=0) throw conflict("По выдаче нет начисленного остатка");
        UUID operation=UUID.randomUUID();
        transfer(participantAccount(recipient),fundAccount(),num(transfer,"chain_id"),due,operation,"Плата за хранение");
        store.change("UPDATE @krug@.transfers SET storage_fee_due=0 WHERE id=?",transferId);
        store.audit(actor.id(),"STORAGE_PAID","transfers",transferId,"Операция "+operation);
        return operation;
    }

    @Transactional
    public Map<String,Object> reconcile(Actor actor) {
        actor.require("ADMIN");
        return reconcileAccounts(actor.id());
    }

    Map<String,Object> reconcileAccounts(Integer actor) {
        long ledgerProblems=store.id("""
                SELECT count(*) FROM (SELECT operation_group_id FROM @krug@.ledger_entries GROUP BY operation_group_id
                  HAVING count(*)<>2 OR sum(CASE entry_type WHEN 'CREDIT' THEN amount ELSE -amount END)<>0) errors
                """);
        long reservationProblems=store.id("""
                SELECT count(*) FROM @krug@.exchange_chains c WHERE
                (SELECT count(*) FROM @krug@.item_reservations r WHERE r.chain_id=c.id) <>
                CASE WHEN c.status IN ('AWAITING_CONFIRMATION','CONFIRMED','IN_PROGRESS')
                THEN (SELECT count(*) FROM @krug@.chain_links l WHERE l.chain_id=c.id) ELSE 0 END
                """);
        long holdProblems=store.id("""
                SELECT count(*) FROM @krug@.accounts a WHERE a.account_type='PARTICIPANT'
                AND a.reserved_balance<>(SELECT coalesce(sum(hold_amount),0) FROM @krug@.chain_participants p
                WHERE p.participant_id=a.participant_id AND p.hold_status='RESERVED')
                """);
        boolean ok=ledgerProblems+reservationProblems+holdProblems==0;
        store.change("""
                INSERT INTO @krug@.audit_log(participant_id,action_code,entity_type,result,details,request_id)
                VALUES (?,'RECONCILIATION','accounts',?,
                jsonb_build_object('ledger_errors',?::bigint,'reservation_errors',?::bigint,'hold_errors',?::bigint),gen_random_uuid())
                """,actor,ok?"SUCCESS":"FAILURE",ledgerProblems,reservationProblems,holdProblems);
        return Map.of("ok",ok,"ledgerErrors",ledgerProblems,"reservationErrors",reservationProblems,"holdErrors",holdProblems);
    }

    long fundAccount() {
        return num(store.row("SELECT id FROM @krug@.accounts WHERE account_type='FUND'").orElseThrow(ExchangeService::missing),"id");
    }

    long participantAccount(int participant) {
        return num(store.row("SELECT id FROM @krug@.accounts WHERE participant_id=?",participant).orElseThrow(ExchangeService::missing),"id");
    }

    void transfer(long source,long target,Long chain,BigDecimal amount,UUID group,String description) {
        if (amount.signum()<=0 || source==target) throw new IllegalArgumentException("Для проводки нужны разные счета и положительная сумма");
        if (store.rows("SELECT id FROM @krug@.accounts WHERE id IN (?,?) AND status='ACTIVE' ORDER BY id FOR UPDATE",source,target).size()!=2)
            throw conflict("Один из счетов недоступен");
        List<Map<String,Object>> existing=store.rows("SELECT account_id,amount,entry_type,chain_id FROM @krug@.ledger_entries WHERE operation_group_id=?",group);
        if (!existing.isEmpty()) {
            if (existing.size()==2 && existing.stream().allMatch(row ->
                    ((BigDecimal)row.get("amount")).compareTo(amount)==0
                    && java.util.Objects.equals(row.get("chain_id"),chain)
                    && ("DEBIT".equals(row.get("entry_type")) && num(row,"account_id")==source
                    || "CREDIT".equals(row.get("entry_type")) && num(row,"account_id")==target))) return;
            throw conflict("Идентификатор уже использован для другой операции");
        }
        if (store.change("""
                UPDATE @krug@.accounts SET balance=balance-? WHERE id=? AND balance-reserved_balance>=?
                """,amount,source,amount)!=1) throw conflict("На счёте недостаточно свободных баллов");
        store.change("UPDATE @krug@.accounts SET balance=balance+? WHERE id=?",amount,target);
        store.change("""
                INSERT INTO @krug@.ledger_entries(operation_group_id,account_id,chain_id,entry_type,amount,description)
                VALUES (?,?,?,'DEBIT',?,?),(?,?,?,'CREDIT',?,?)
                """,group,source,chain,amount,description,group,target,chain,amount,description);
    }
}
