package ru.itmo.krug.service;

import static ru.itmo.krug.service.ExchangeService.*;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant.Actor;

@Service
public class CatalogService {
    private final ExchangeStore store;
    private final ApplicationEventPublisher events;
    public CatalogService(ExchangeStore store, ApplicationEventPublisher events) {
        this.store=store;
        this.events=events;
    }

    public enum Condition { NEW, GOOD, USED, DAMAGED }

    public List<Map<String,Object>> categories() {
        return store.rows("SELECT id,name,parent_category_id,description FROM @krug@.categories WHERE is_active ORDER BY name");
    }

    public List<Map<String,Object>> points() {
        return store.rows("SELECT id,name,address,city,storage_fee_per_day FROM @krug@.pickup_points WHERE status='ACTIVE' ORDER BY name");
    }

    public List<Map<String,Object>> list(Actor actor, Long categoryId, String query, boolean mine, boolean pending, int offset) {
        if (pending) actor.require("ADMIN");
        return store.rows("""
                SELECT i.id,i.owner_id,i.title,i.description,i.condition,i.category_id,c.name AS category,
                i.exchange_value,i.declared_value,i.moderation_status,i.availability_status,
                photo.id AS photo_id, coalesce(photo.file_name LIKE 'demo-catalog-%', false) AS demo_photo,
                EXISTS(SELECT 1 FROM @krug@.item_reservations ir WHERE ir.item_id=i.id) AS reserved
                FROM @krug@.items i JOIN @krug@.categories c ON c.id=i.category_id
                LEFT JOIN LATERAL (
                    SELECT p.id,p.file_name FROM @krug@.photos p WHERE p.item_id=i.id AND p.size_bytes>100
                    ORDER BY (p.file_name LIKE 'demo-catalog-%'),p.id LIMIT 1
                ) photo ON true
                WHERE ((? AND i.moderation_status='PENDING' AND i.availability_status='DRAFT'
                            AND i.updated_at IS NOT NULL AND i.moderation_comment IS NULL
                            AND (SELECT count(*) FROM @krug@.photos p WHERE p.item_id=i.id)>=3)
                    OR (? AND i.owner_id=?) OR (NOT ? AND NOT ? AND i.availability_status='AVAILABLE'
                            AND i.moderation_status='APPROVED'))
                AND (?::integer IS NULL OR i.category_id=?) AND i.title ILIKE ?
                ORDER BY i.id DESC LIMIT 50 OFFSET ?
                """,pending,mine,actor.id(),mine,pending,categoryId,categoryId,"%"+query.trim()+"%",offset);
    }

    public Map<String,Object> detail(Actor actor,long item) {
        Map<String,Object> row=store.row("""
                SELECT id,owner_id,category_id,title,description,condition,declared_value,exchange_value,
                moderation_status,availability_status,moderation_comment,
                EXISTS(SELECT 1 FROM @krug@.item_reservations ir WHERE ir.item_id=i.id) AS reserved
                FROM @krug@.items i WHERE id=?
                """,item).orElseThrow(ExchangeService::missing);
        boolean owns=owner(row)==actor.id() || actor.has("ADMIN");
        if (!owns && !"AVAILABLE".equals(row.get("availability_status"))) throw forbidden();
        return Map.of("item",row,"photos",store.rows("SELECT id,file_name,mime_type,size_bytes FROM @krug@.photos WHERE item_id=? ORDER BY id",item),
                "wishes", owns ? store.rows("SELECT * FROM @krug@.wishes WHERE item_id=? ORDER BY id",item) : List.of());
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

    @Transactional
    public void submit(Actor actor,long id, String title, String description, Condition condition, BigDecimal value) {
        Map<String,Object> item=lockOwned(actor,id);
        if (!"DRAFT".equals(item.get("availability_status"))) throw conflict("Вещь уже опубликована");
        if ("PENDING".equals(item.get("moderation_status")) && item.get("moderation_comment")==null)
            throw conflict("Вещь уже находится на модерации");
        if (store.id("SELECT count(*) FROM @krug@.photos WHERE item_id=?",id)<3) throw conflict("Добавьте минимум три фотографии");
        if (store.id("""
                SELECT count(*) FROM @krug@.audit_log WHERE action_code='ITEM_REJECTED' AND entity_type='items' AND entity_id=?
                """,id)>=3) throw conflict("Исчерпан лимит доработок");
        store.change("""
                UPDATE @krug@.items SET moderation_status='PENDING',moderation_comment=NULL,updated_at=now(),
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
        if (!"PENDING".equals(item.get("moderation_status")) || item.get("moderation_comment")!=null)
            throw conflict("Карточка не находится на модерации");
        if (store.id("SELECT count(*) FROM @krug@.photos WHERE item_id=?",id)<3)
            throw conflict("К карточке нужно приложить три фотографии");
        if (approve && value==null) throw new IllegalArgumentException("Укажите подтверждённую оценку вещи");
        if (!approve && (note==null || note.isBlank())) throw new IllegalArgumentException("Укажите причину отклонения");
        store.change("""
                UPDATE @krug@.items SET moderation_status=?,availability_status=?,moderated_value=?,
                moderation_comment=?,updated_at=now() WHERE id=?
                """,approve?"APPROVED":"REJECTED",approve?"AVAILABLE":"DRAFT",value,note,id);
        store.audit(actor.id(),approve?"ITEM_APPROVED":"ITEM_REJECTED","items",id,note);
        if (approve) events.publishEvent(new MatchingRequested(id));
    }

    @Transactional
    public long wish(Actor actor,long itemId,int category,Long desired,Condition condition,BigDecimal min,BigDecimal max,String city,boolean points) {
        lockOwned(actor,itemId);
        if (min!=null && max!=null && min.compareTo(max)>0) throw new IllegalArgumentException("Минимальная оценка превышает максимальную");
        if (!store.exists("SELECT EXISTS(SELECT 1 FROM @krug@.categories WHERE id=? AND is_active)",category)) throw missing();
        if (desired!=null && !store.exists("""
                SELECT EXISTS(SELECT 1 FROM @krug@.items WHERE id=? AND category_id=? AND owner_id<>? AND availability_status='AVAILABLE')
                """,desired,category,actor.id())) throw new IllegalArgumentException("Целевая вещь недоступна или её категория отличается");
        if (store.id("SELECT count(*) FROM @krug@.wishes WHERE item_id=? AND status='ACTIVE'",itemId)>=5)
            throw conflict("Для вещи уже добавлено пять активных желаний");
        Long id=store.id("""
                INSERT INTO @krug@.wishes(item_id,category_id,target_item_id,desired_condition,min_value,max_value,city,accepts_points,status)
                VALUES (?,?,?,?,?,?,?,?,'ACTIVE') RETURNING id
                """,itemId,category,desired,condition==null?null:condition.name(),min,max,city,points);
        store.audit(actor.id(),"WISH_CREATED","wishes",id,null);
        if (desired!=null) events.publishEvent(new MatchingRequested(desired));
        events.publishEvent(new MatchingRequested(itemId));
        return id;
    }

    @Transactional
    public void cancelWish(Actor actor,long itemId,long wish) {
        lockOwned(actor,itemId);
        if (store.change("UPDATE @krug@.wishes SET status='CANCELLED' WHERE id=? AND item_id=? AND status='ACTIVE'",wish,itemId)!=1)
            throw conflict("Активное желание не найдено");
        store.audit(actor.id(),"WISH_CANCELLED","wishes",wish,null);
    }

    Map<String,Object> lockOwned(Actor actor,long id) {
        actor.require("PARTICIPANT");
        Map<String,Object> item=lockItem(id);
        if (owner(item)!=actor.id()) throw forbidden();
        if ("ARCHIVED".equals(item.get("availability_status"))) throw conflict("Вещь в архиве");
        requireUnreserved(id);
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
