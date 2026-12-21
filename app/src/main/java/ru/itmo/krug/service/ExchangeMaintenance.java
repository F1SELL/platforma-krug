package ru.itmo.krug.service;

import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.Set;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import org.springframework.transaction.event.TransactionalEventListener;
import org.springframework.transaction.support.TransactionTemplate;
import ru.itmo.krug.repository.ExchangeStore;

@Component
@ConditionalOnProperty(name="krug.maintenance.enabled",havingValue="true",matchIfMissing=true)
class ExchangeMaintenance {
    private static final Logger LOG=LoggerFactory.getLogger(ExchangeMaintenance.class);
    private final ExchangeStore store;
    private final TransactionTemplate transactions;
    private final AccountingService accounts;

    private final Set<Long> queued=Collections.synchronizedSet(new LinkedHashSet<>());
    private final MatchingSettings settings;
    private long scanCursor;

    ExchangeMaintenance(ExchangeStore store,TransactionTemplate transactions,AccountingService accounts,
                        MatchingSettings settings) {
        this.settings=settings;
        this.store=store;
        this.transactions=transactions;
        this.accounts=accounts;
    }

    @TransactionalEventListener
    void requestMatching(MatchingRequested request) {
        queued.add(request.itemId());
    }

    @Scheduled(fixedDelayString="${krug.maintenance.delay:60000}",initialDelayString="${krug.maintenance.initial-delay:60000}")
    void offers() {
        var expired=transactions.execute(tx -> store.expire(100));
        Set<Long> candidates=new LinkedHashSet<>();
        if (expired!=null) expired.stream().flatMap(row -> row.releasedItemIds().stream())
                .forEach(queued::add);
        synchronized (queued) {
            var next=queued.iterator();
            while (candidates.size()<6 && next.hasNext()) {
                candidates.add(next.next());
                next.remove();
            }
        }
        // Leave capacity for recovery even under continuous publication.
        int remaining=8-candidates.size();
        if (remaining>0) {
            var page=store.rows("""
                    SELECT i.id FROM @krug@.items i
                    WHERE i.id>? AND i.availability_status='AVAILABLE' AND i.moderation_status='APPROVED'
                    AND EXISTS(SELECT 1 FROM @krug@.wishes w WHERE w.item_id=i.id AND w.status='ACTIVE')
                    AND NOT EXISTS(SELECT 1 FROM @krug@.item_reservations ir WHERE ir.item_id=i.id)
                    ORDER BY i.id LIMIT ?
                    """,scanCursor,remaining);
            for (var item : page) {
                long id=((Number)item.get("id")).longValue();
                candidates.add(id);
                scanCursor=id;
            }
            if (page.size()<remaining) scanCursor=0;
        }
        Set<Long> attempted=new LinkedHashSet<>();
        candidates.forEach(id -> {
            try {
                // Ask SQL for one eligible path, including category wishes and alternatives.
                // Start at the open item requested by an explicit wish so that all
                // competing interests are ranked before reservations are acquired.
                Long start=store.id("""
                        SELECT (SELECT coalesce((
                            SELECT c.item_ids[edge.pos]
                            FROM generate_subscripts(c.wish_ids,1) AS edge(pos)
                            JOIN @krug@.wishes current_wish ON current_wish.id=c.wish_ids[edge.pos]
                            JOIN @krug@.wishes incoming ON incoming.id=c.wish_ids[
                                CASE WHEN edge.pos=1 THEN cardinality(c.wish_ids) ELSE edge.pos-1 END]
                            WHERE current_wish.category_id IS NULL AND incoming.category_id IS NOT NULL
                            ORDER BY edge.pos LIMIT 1
                        ),c.item_ids[1])
                        FROM @krug@.krug_search_cycles(?,?,?,1,true) c)
                        """,id,settings.tolerance(),settings.maxItems());
                if (start!=null && attempted.add(start))
                    transactions.executeWithoutResult(tx -> store.propose(start,settings.tolerance(),settings.maxItems(),settings.confirmationHours()));
            } catch (RuntimeException error) {
                LOG.warn("Автоматический подбор отложен для вещи {}",id,error);
            }
        });
    }

    @Scheduled(cron="${krug.maintenance.daily:0 0 2 * * *}",zone="Europe/Moscow")
    void daily() {
        transactions.executeWithoutResult(tx -> {
            store.change("""
                    DELETE FROM @krug@.participants p WHERE NOT p.email_verified AND p.created_at<now()-interval '24 hours'
                    AND NOT EXISTS(SELECT 1 FROM @krug@.items i WHERE i.owner_id=p.id)
                    AND NOT EXISTS(SELECT 1 FROM @krug@.accounts a WHERE a.participant_id=p.id)
                    AND NOT EXISTS(SELECT 1 FROM @krug@.chain_participants c WHERE c.participant_id=p.id)
                    """);
            store.change("""
                    UPDATE @krug@.disputes SET status='CANCELLED',outcome='UPHOLD',
                    decision_text='Срок голосования истёк, первичное решение сохранено',resolved_at=clock_timestamp()
                    WHERE dispute_type='APPEAL' AND status='IN_REVIEW' AND opened_at<now()-interval '3 days'
                    """);
            store.change("""
                    WITH chargeable AS (
                        SELECT t.id,p.storage_fee_per_day,
                               coalesce(t.storage_charged_until,s.arrived_at,a.inspected_at) AS charged_until
                        FROM @krug@.transfers t
                        JOIN @krug@.pickup_points p ON p.id=t.destination_pickup_point_id
                        LEFT JOIN @krug@.shipments s ON s.id=t.shipment_id
                        LEFT JOIN @krug@.link_intake_records a ON a.transfer_id=t.id AND a.outcome='ACCEPTED'
                        WHERE t.delivery_status='READY_FOR_PICKUP' AND t.final_outcome IS NULL AND NOT t.return_required
                    )
                    UPDATE @krug@.transfers t SET storage_fee_due=t.storage_fee_due + c.storage_fee_per_day *
                        floor(extract(epoch FROM (now()-c.charged_until))/86400),
                        storage_charged_until=c.charged_until+
                        interval '1 day' * floor(extract(epoch FROM (now()-c.charged_until))/86400)
                    FROM chargeable c WHERE t.id=c.id AND t.delivery_status='READY_FOR_PICKUP'
                        AND t.final_outcome IS NULL AND NOT t.return_required AND c.charged_until<=now()-interval '24 hours'
                    """);
            accounts.reconcileAccounts(null);
        });
    }
}
