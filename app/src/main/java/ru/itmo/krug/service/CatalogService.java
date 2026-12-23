package ru.itmo.krug.service;

import static ru.itmo.krug.service.ExchangeService.*;

import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant.Actor;

@Service
public class CatalogService {
    private static final int PAGE_SIZE=50;
    private static final Pattern IMPORT_NOTE=Pattern.compile(
            "(?:Учебный импорт Avito(?:\\s*\\(Helios\\))?|Завершение проверки импорта Avito(?: на Helios)?)[.!]?",
            Pattern.CASE_INSENSITIVE|Pattern.UNICODE_CASE);
    private static final String SEARCH_VECTOR="to_tsvector('pg_catalog.russian'::regconfig, coalesce(i.title,'') || ' ' || coalesce(i.description,''))";
    private static final String PUBLIC_ITEM="""
            i.availability_status='AVAILABLE' AND i.moderation_status='APPROVED'
            AND EXISTS(SELECT 1 FROM @krug@.participants owner
                JOIN @krug@.participant_roles pr ON pr.participant_id=owner.id JOIN @krug@.roles r ON r.id=pr.role_id
                WHERE owner.id=i.owner_id AND owner.status='ACTIVE' AND owner.email_verified AND r.code='PARTICIPANT')
            AND EXISTS(SELECT 1 FROM @krug@.categories cat WHERE cat.id=i.category_id AND cat.is_active)
            AND NOT EXISTS(SELECT 1 FROM @krug@.item_reservations ir WHERE ir.item_id=i.id)
            """;
    // Keep card and photo access in one predicate, including closed offers in history.
    private static final String READABLE_ITEM="""
            (i.owner_id=? OR ? OR ({public})
             OR EXISTS(SELECT 1 FROM @krug@.v_chain_links cl
                   WHERE cl.desired_item_id=i.id AND (
                     ? OR EXISTS(SELECT 1 FROM @krug@.chain_participants cp
                                  WHERE cp.chain_id=cl.chain_id AND cp.participant_id=?)
                     OR (? AND EXISTS(SELECT 1 FROM @krug@.disputes d WHERE d.chain_id=cl.chain_id AND
                          (d.responsible_arbiter_id=? OR (d.dispute_type='APPEAL' AND d.status IN ('OPEN','IN_REVIEW')))))
                   )))
            """.replace("{public}",PUBLIC_ITEM);
    private final ExchangeStore store;
    private final ApplicationEventPublisher events;
    public CatalogService(ExchangeStore store, ApplicationEventPublisher events) {
        this.store=store;
        this.events=events;
    }

    public enum Condition { NEW, GOOD, USED, DAMAGED }
    public enum Sort { RELEVANCE, PRICE_ASC, PRICE_DESC, NEWEST }
    public record Page(List<Map<String,Object>> items,long total,int offset,int limit) {}
    public record Interest(int categoryId,Long targetItemId,Condition desiredCondition) {}

    public List<Map<String,Object>> categories() {
        return store.rows("SELECT id,name,parent_category_id,description FROM @krug@.categories WHERE is_active ORDER BY name");
    }

    public List<Map<String,Object>> points() {
        return store.rows("SELECT id,name,address,city,storage_fee_per_day FROM @krug@.pickup_points WHERE status='ACTIVE' ORDER BY name");
    }

    public List<Map<String,Object>> list(Actor actor, Long categoryId, String query, boolean mine, boolean pending, int offset) {
        return search(actor,categoryId,query,mine,pending,false,offset,null,null,null,Sort.RELEVANCE).items();
    }

    public Page search(Actor actor,Long categoryId,String query,boolean mine,boolean pending,boolean excludeMine,int offset,
                       BigDecimal min,BigDecimal max,Condition condition,Sort sort) {
        if (pending) actor.require("ADMIN");
        if (min!=null && max!=null && min.compareTo(max)>0) throw new IllegalArgumentException("Минимальная оценка превышает максимальную");
        String order=switch(sort) {
            case RELEVANCE -> "relevance DESC, created_at DESC, id DESC";
            case PRICE_ASC -> "exchange_value ASC, id DESC";
            case PRICE_DESC -> "exchange_value DESC, id DESC";
            case NEWEST -> "created_at DESC, id DESC";
        };
        String text=query.trim();
        String trigram="false";
        if (!text.isEmpty()) {
            // Look up the installed extension's own schema. No CREATE EXTENSION or search_path dependency.
            var extension=store.row("""
                    SELECT pg_catalog.quote_ident(n.nspname) AS schema_name
                    FROM pg_catalog.pg_extension e JOIN pg_catalog.pg_namespace n ON n.oid=e.extnamespace
                    WHERE e.extname='pg_trgm' AND pg_catalog.has_schema_privilege(n.oid,'USAGE') AND EXISTS(SELECT 1 FROM pg_catalog.pg_proc p
                         WHERE p.pronamespace=n.oid AND p.proname='word_similarity'
                         AND pg_catalog.has_function_privilege(p.oid,'EXECUTE'))
                    """);
            if (extension.isPresent()) {
                String schema=(String)extension.get().get("schema_name");
                trigram="length(term)>=4 AND "+schema+".word_similarity(term, lower(i.title || ' ' || coalesce(i.description,''))) >= 0.6";
            }
        }
        // FTS supplies inflections and ranks results. Per-word literal matching also accepts incomplete words;
        // similarity is optional, so every supported deployment can execute the same basic search.
        List<Map<String,Object>> rows=store.rows("""
                WITH RECURSIVE selected_categories(id) AS (
                    SELECT id FROM @krug@.categories WHERE id=?
                    UNION
                    SELECT c.id FROM @krug@.categories c JOIN selected_categories sc ON c.parent_category_id=sc.id
                ), search_query AS (SELECT lower(?::text) AS text, plainto_tsquery('pg_catalog.russian',?) AS ts),
                terms AS (SELECT term, plainto_tsquery('pg_catalog.russian',term) AS ts
                          FROM search_query, regexp_split_to_table(search_query.text,'[^[:alnum:]]+') term WHERE term<>''),
                matched AS NOT MATERIALIZED (
                    SELECT i.id,i.owner_id,i.title,i.description,i.condition,i.category_id,c.name AS category,
                    i.exchange_value,i.declared_value,i.moderation_status,i.availability_status,i.created_at,
                    (i.moderation_status='PENDING' AND i.availability_status='DRAFT'
                     AND i.updated_at IS NOT NULL AND i.moderation_comment IS NULL) AS submitted_for_review,
                    EXISTS(SELECT 1 FROM @krug@.item_reservations ir WHERE ir.item_id=i.id) AS reserved,
                    ({public}) AS publicly_available,
                    ts_rank({vector}, search_query.ts) + CASE WHEN search_query.text<>'' AND
                       position(search_query.text in lower(i.title))>0 THEN 2 ELSE 0 END AS relevance
                    FROM @krug@.items i JOIN @krug@.categories c ON c.id=i.category_id CROSS JOIN search_query
                    WHERE ((? AND i.moderation_status='PENDING' AND i.availability_status='DRAFT'
                                AND i.updated_at IS NOT NULL AND i.moderation_comment IS NULL
                                AND EXISTS(SELECT 1 FROM @krug@.photos p WHERE p.item_id=i.id))
                        OR (? AND i.owner_id=?) OR (NOT ? AND NOT ? AND ({public})))
                    AND (NOT ? OR i.owner_id<>?)
                    AND (?::bigint IS NULL OR i.category_id IN (SELECT id FROM selected_categories))
                    AND (?::numeric IS NULL OR i.exchange_value>=?) AND (?::numeric IS NULL OR i.exchange_value<=?)
                    AND (?::text IS NULL OR i.condition=?)
                    AND (search_query.text='' OR (numnode(search_query.ts)>0 AND {vector} @@ search_query.ts)
                        OR (EXISTS(SELECT 1 FROM terms) AND NOT EXISTS(SELECT 1 FROM terms WHERE NOT (
                            position(term in lower(i.title || ' ' || coalesce(i.description,'')))>0
                            OR (numnode(terms.ts)>0 AND {vector} @@ terms.ts)
                            OR ({trigram}))))
                        OR position(search_query.text in lower(i.title || ' ' || coalesce(i.description,'')))>0)
                ), page AS (SELECT * FROM matched ORDER BY {order} LIMIT ? OFFSET ?)
                SELECT page.*, totals.total, photo.id AS photo_id, coalesce(photo.file_name LIKE 'demo-catalog-%', false) AS demo_photo
                FROM (SELECT count(*) AS total FROM matched) totals LEFT JOIN page ON true
                LEFT JOIN LATERAL (
                    SELECT p.id,p.file_name FROM @krug@.photos p WHERE p.item_id=page.id
                    ORDER BY (p.size_bytes<=100),(p.file_name LIKE 'demo-catalog-%'),p.id LIMIT 1
                ) photo ON true ORDER BY {order}
                """.replace("{public}",PUBLIC_ITEM).replace("{vector}",SEARCH_VECTOR)
                .replace("{trigram}",trigram).replace("{order}",order),categoryId,text,text,pending,mine,actor.id(),mine,pending,excludeMine,actor.id(),
                categoryId,min,min,max,max,condition==null?null:condition.name(),condition==null?null:condition.name(),PAGE_SIZE,offset);
        long total=((Number)rows.get(0).get("total")).longValue();
        List<Map<String,Object>> items=new ArrayList<>();
        for (Map<String,Object> row:rows) {
            if (row.get("id")==null) continue;
            Map<String,Object> item=new LinkedHashMap<>(row);
            item.remove("total");
            item.remove("relevance");
            if (!actor.has("ADMIN")) hideImportNotes(item);
            items.add(item);
        }
        return new Page(items,total,offset,PAGE_SIZE);
    }

    Map<String,Object> readableItem(Actor actor,long item) {
        return store.row("""
                SELECT i.id,i.owner_id,i.category_id,i.title,i.description,i.condition,i.declared_value,i.exchange_value,
                i.moderation_status,i.availability_status,
                CASE WHEN i.availability_status='DRAFT' AND i.moderation_status='PENDING'
                          AND i.updated_at IS NULL AND i.moderation_comment IS NULL THEN 'Черновик'
                     ELSE i.moderation_comment END AS moderation_comment,
                (i.moderation_status='PENDING' AND i.availability_status='DRAFT'
                 AND i.updated_at IS NOT NULL AND i.moderation_comment IS NULL) AS submitted_for_review,
                EXISTS(SELECT 1 FROM @krug@.item_reservations ir WHERE ir.item_id=i.id) AS reserved,
                ({public}) AS publicly_available
                FROM @krug@.items i WHERE i.id=? AND
                """.replace("{public}",PUBLIC_ITEM)+READABLE_ITEM,item,actor.id(),actor.has("ADMIN"),actor.has("OPERATOR"),actor.id(),actor.has("ARBITER"),actor.id())
                .orElseThrow(()->store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.items WHERE id=?)",item)?forbidden():missing());
    }

    public Map<String,Object> detail(Actor actor,long item) {
        Map<String,Object> row=readableItem(actor,item);
        boolean owns=owner(row)==actor.id() || actor.has("ADMIN");
        if (!owns) row.remove("moderation_comment");
        if (!actor.has("ADMIN")) hideImportNotes(row);
        Map<String,Object> detail=new LinkedHashMap<>();
        detail.put("item",row);
        detail.put("photos",store.rows("SELECT id,file_name,mime_type,size_bytes FROM @krug@.photos WHERE item_id=? ORDER BY id",item));
        detail.put("wishes",owns ? wishes(actor,item) : List.of());
        if (owns) detail.put("openToOffers",store.exists("""
                SELECT COALESCE((SELECT status='ACTIVE' FROM @krug@.wishes WHERE item_id=? AND category_id IS NULL
                    ORDER BY (status='ACTIVE') DESC,id LIMIT 1),true)
                """,item));
        return detail;
    }

    private void hideImportNotes(Map<String,Object> item) {
        for (String field:List.of("description","moderation_comment")) {
            if (item.get(field) instanceof String value) {
                var note=IMPORT_NOTE.matcher(value);
                if (note.find()) item.put(field,note.replaceAll("").strip());
            }
        }
    }

    private List<Map<String,Object>> wishes(Actor actor,long item) {
        return store.rows("""
                SELECT w.*,target.title AS target_title,target.photo_id AS target_photo_id,target.id IS NOT NULL AS target_visible
                FROM @krug@.wishes w LEFT JOIN LATERAL (
                    SELECT i.id,i.title,(SELECT p.id FROM @krug@.photos p WHERE p.item_id=i.id
                          ORDER BY (p.size_bytes<=100),(p.file_name LIKE 'demo-catalog-%'),p.id LIMIT 1) AS photo_id
                    FROM @krug@.items i WHERE i.id=w.target_item_id AND
                    {readable}
                ) target ON true WHERE w.item_id=? AND w.category_id IS NOT NULL ORDER BY w.id
                """.replace("{readable}",READABLE_ITEM),actor.id(),actor.has("ADMIN"),actor.has("OPERATOR"),actor.id(),actor.has("ARBITER"),actor.id(),item);
    }

    @Transactional
    public long create(Actor actor,int category,String title,String description,Condition condition,BigDecimal value) {
        actor.require("PARTICIPANT");
        if (!store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.categories WHERE id=? AND is_active)",category)) throw missing();
        Long id=store.id("""
                INSERT INTO @krug@.items(owner_id,category_id,title,description,condition,declared_value,moderation_status,
                availability_status,moderation_comment) VALUES (?,?,?,?,?,?,'PENDING','DRAFT','Черновик') RETURNING id
                """,actor.id(),category,title.trim(),description,condition.name(),value);
        store.audit(actor.id(),"ITEM_DRAFT","items",id,null);
        return id;
    }

    static void requireEditableDraft(Map<String,Object> item) {
        if (!"DRAFT".equals(item.get("availability_status"))) throw conflict("Вещь уже опубликована");
        if ("PENDING".equals(item.get("moderation_status")) && item.get("moderation_comment")==null
                && item.get("updated_at")!=null)
            throw conflict("Вещь уже находится на модерации");
    }

    @Transactional
    public void submit(Actor actor,long id, String title, String description, Condition condition, BigDecimal value) {
        Map<String,Object> item=lockOwned(actor,id);
        requireEditableDraft(item);
        if (store.id("SELECT count(*) FROM @krug@.photos WHERE item_id=?",id)<1) throw conflict("Добавьте хотя бы одну фотографию");
        if (store.id("""
                SELECT count(*) FROM @krug@.audit_log WHERE action_code='ITEM_REJECTED' AND entity_type='items' AND entity_id=?
                """,id)>=3) throw conflict("Исчерпан лимит доработок");
        store.change("""
                UPDATE @krug@.items SET moderation_status='PENDING',moderated_value=NULL,moderation_comment=NULL,updated_at=now(),
                title=COALESCE(?,title),description=COALESCE(?,description),
                condition=COALESCE(?,condition),declared_value=COALESCE(?,declared_value) WHERE id=?
                """,title,description,condition == null ? null : condition.name(),value,id);
        store.audit(actor.id(),"ITEM_SUBMITTED","items",id,null);
    }

    @Transactional
    public void moderate(Actor actor,long id,boolean approve,BigDecimal value,String note) {
        actor.require("ADMIN");
        Map<String,Object> item=lockItem(id);
        requireUnreserved(id);
        if (!"DRAFT".equals(item.get("availability_status")) || !"PENDING".equals(item.get("moderation_status"))
                || item.get("moderation_comment")!=null || item.get("updated_at")==null)
            throw conflict("Карточка не находится на модерации");
        if (store.id("SELECT count(*) FROM @krug@.photos WHERE item_id=?",id)<1)
            throw conflict("К карточке нужно приложить хотя бы одну фотографию");
        if (approve && value==null) throw new IllegalArgumentException("Укажите подтверждённую оценку вещи");
        if (!approve && (note==null || note.isBlank())) throw new IllegalArgumentException("Укажите причину отклонения");
        store.change("""
                UPDATE @krug@.items SET moderation_status=?,availability_status=?,moderated_value=?,
                moderation_comment=?,updated_at=now() WHERE id=?
                """,approve?"APPROVED":"REJECTED",approve?"AVAILABLE":"DRAFT",approve?value:null,note,id);
        store.audit(actor.id(),approve?"ITEM_APPROVED":"ITEM_REJECTED","items",id,note);
        if (approve) {
            ensureMarker(id);
            events.publishEvent(new MatchingRequested(id));
        }
    }

    @Transactional
    public long wish(Actor actor,long itemId,int category,Long desired,Condition condition,BigDecimal min,BigDecimal max,String city,boolean points) {
        Map<String,Object> item=lockOwnedItem(actor,itemId,true);
        return saveWish(actor,item,itemId,category,desired,condition,min,max,city,points);
    }

    @Transactional
    public List<Long> selectWishes(Actor actor,long itemId,List<Interest> wishes) {
        if (wishes==null || wishes.isEmpty() || wishes.size()>5)
            throw new IllegalArgumentException("Выберите от одной до пяти вещей");
        for (Interest wish:wishes) {
            if (wish==null || wish.categoryId()<=0 || wish.targetItemId()==null || wish.targetItemId()<=0 || wish.desiredCondition()!=null)
                throw new IllegalArgumentException("Выбор должен содержать конкретную вещь и её категорию");
        }
        Map<String,Object> item=lockOwnedItem(actor,itemId,true);
        List<Long> ids=new ArrayList<>(wishes.size());
        for (Interest wish:wishes) {
            ids.add(saveWish(actor,item,itemId,wish.categoryId(),wish.targetItemId(),null,null,null,null,false));
        }
        return ids;
    }

    private long saveWish(Actor actor,Map<String,Object> item,long itemId,int category,Long desired,Condition condition,BigDecimal min,BigDecimal max,String city,boolean points) {
        // The item lock serializes additions, including two requests for the same exact wish.
        if (desired!=null) {
            var existing=store.row("""
                    SELECT id FROM @krug@.wishes WHERE item_id=? AND category_id=? AND target_item_id=?
                    AND status='ACTIVE' AND desired_condition IS NOT DISTINCT FROM ?
                    AND min_value IS NOT DISTINCT FROM ? AND max_value IS NOT DISTINCT FROM ?
                    AND city IS NOT DISTINCT FROM ? AND accepts_points=?
                    ORDER BY created_at,id LIMIT 1
                    """,itemId,category,desired,condition==null?null:condition.name(),min,max,city,points);
            // The first request may already have triggered a reservation. Repeating it makes no changes.
            if (existing.isPresent()) return ((Number)existing.get().get("id")).longValue();
        }
        requireUnreserved(itemId);
        long id=insertWish(actor,itemId,category,desired,condition,min,max,city,points);
        matchChanged(item,itemId,desired);
        return id;
    }

    @Transactional
    public long replaceWish(Actor actor,long itemId,long wish,int category,Long desired,Condition condition,BigDecimal min,BigDecimal max,String city,boolean points) {
        Map<String,Object> item=lockOwned(actor,itemId);
        cancelExplicitWish(actor,itemId,wish);
        long id=insertWish(actor,itemId,category,desired,condition,min,max,city,points);
        matchChanged(item,itemId,desired);
        return id;
    }

    private long insertWish(Actor actor,long itemId,int category,Long desired,Condition condition,BigDecimal min,BigDecimal max,String city,boolean points) {
        if (min!=null && max!=null && min.compareTo(max)>0) throw new IllegalArgumentException("Минимальная оценка превышает максимальную");
        if (!store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.categories WHERE id=? AND is_active)",category)) throw missing();
        if (desired!=null && !store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.items i WHERE i.id=? AND i.category_id=? AND i.owner_id<>? AND (
                {public}))
                """.replace("{public}",PUBLIC_ITEM),desired,category,actor.id())) throw new IllegalArgumentException("Целевая вещь недоступна или её категория отличается");
        if (store.id("SELECT count(*) FROM @krug@.wishes WHERE item_id=? AND category_id IS NOT NULL AND status='ACTIVE'",itemId)>=5)
            throw conflict("Для вещи уже добавлено пять активных желаний");
        Long id=store.id("""
                INSERT INTO @krug@.wishes(item_id,category_id,target_item_id,desired_condition,min_value,max_value,city,accepts_points,status)
                VALUES (?,?,?,?,?,?,?,?,'ACTIVE') RETURNING id
                """,itemId,category,desired,condition==null?null:condition.name(),min,max,city,points);
        store.audit(actor.id(),"WISH_CREATED","wishes",id,null);
        return id;
    }

    @Transactional
    public void cancelWish(Actor actor,long itemId,long wish) {
        Map<String,Object> item=lockOwned(actor,itemId);
        cancelExplicitWish(actor,itemId,wish);
        if ("AVAILABLE".equals(item.get("availability_status"))) ensureMarker(itemId);
        matchChanged(item,itemId,null);
    }

    private void cancelExplicitWish(Actor actor,long itemId,long wish) {
        if (store.change("UPDATE @krug@.wishes SET status='CANCELLED' WHERE id=? AND item_id=? AND category_id IS NOT NULL AND status='ACTIVE'",wish,itemId)!=1)
            throw conflict("Активное желание не найдено");
        store.audit(actor.id(),"WISH_CANCELLED","wishes",wish,null);
    }

    @Transactional
    public void openToOffers(Actor actor,long itemId,boolean enabled) {
        Map<String,Object> item=lockOwned(actor,itemId);
        var marker=store.row("""
                SELECT id,status FROM @krug@.wishes WHERE item_id=? AND category_id IS NULL
                ORDER BY (status='ACTIVE') DESC,id LIMIT 1
                """,itemId);
        String status=enabled?"ACTIVE":"CANCELLED";
        if (marker.isEmpty()) {
            store.change("INSERT INTO @krug@.wishes(item_id,status) VALUES (?,?)",itemId,status);
        } else {
            if (status.equals(marker.get().get("status"))) return;
            store.change("UPDATE @krug@.wishes SET status=? WHERE id=?",status,marker.get().get("id"));
        }
        store.audit(actor.id(),enabled?"OPEN_TO_OFFERS_ENABLED":"OPEN_TO_OFFERS_DISABLED","items",itemId,null);
        matchChanged(item,itemId,null);
    }

    private void ensureMarker(long itemId) {
        store.change("""
                INSERT INTO @krug@.wishes(item_id,status)
                SELECT ?,'ACTIVE' WHERE NOT EXISTS(SELECT 1 FROM @krug@.wishes WHERE item_id=? AND category_id IS NULL)
                """,itemId,itemId);
    }

    private void matchChanged(Map<String,Object> item,long id,Long desired) {
        if ("AVAILABLE".equals(item.get("availability_status"))) {
            if (desired!=null) events.publishEvent(new MatchingRequested(desired));
            events.publishEvent(new MatchingRequested(id));
        }
    }

    Map<String,Object> lockOwned(Actor actor,long id) {
        Map<String,Object> item=lockOwnedItem(actor,id,false);
        requireUnreserved(id);
        return item;
    }

    private Map<String,Object> lockOwnedItem(Actor actor,long id,boolean allowingKeyShare) {
        actor.require("PARTICIPANT");
        // Wish creation locks the source against writers and publication, but permits the foreign key
        // check from another participant adding a wish for this same item.
        Map<String,Object> item=allowingKeyShare
                ? store.row("SELECT * FROM @krug@.items WHERE id=? FOR NO KEY UPDATE",id).orElseThrow(ExchangeService::missing)
                : lockItem(id);
        if (owner(item)!=actor.id()) throw forbidden();
        if ("ARCHIVED".equals(item.get("availability_status"))) throw conflict("Вещь в архиве");
        return item;
    }

    private Map<String,Object> lockItem(long item) {
        return store.row("SELECT * FROM @krug@.items WHERE id=? FOR UPDATE",item).orElseThrow(ExchangeService::missing);
    }

    private void requireUnreserved(long id) {
        if (store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.item_reservations WHERE item_id=?)",id))
            throw conflict("Вещь зарезервирована в обмене");
    }

    private int owner(Map<String,Object> row) { return ((Number)row.get("owner_id")).intValue(); }
}
