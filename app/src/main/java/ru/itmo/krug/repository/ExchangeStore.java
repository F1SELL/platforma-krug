package ru.itmo.krug.repository;

import java.math.BigDecimal;
import java.sql.Array;
import java.sql.SQLException;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.stream.Collectors;
import org.springframework.stereotype.Repository;
import ru.itmo.krug.domain.ExchangeBatchOptimizer;

@Repository
public class ExchangeStore {
    private final KrugJdbc jdbc;

    public ExchangeStore(KrugJdbc jdbc) {
        this.jdbc = jdbc;
    }

    public record Candidates(long outgoing, long incoming, long added) {}
    public record Cycle(List<Long> itemIds, List<Long> wishIds, long receivingWishId,
                        OffsetDateTime receivingWishAt, List<String> itemTitles) {}
    public record Decision(String status, List<Long> releasedItemIds) {}
    public record Expired(long chainId, List<Long> releasedItemIds) {}

    public Candidates refresh(long itemId, BigDecimal tolerance) {
        return jdbc.queryForObject("SELECT * FROM @krug@.refresh_exchange_candidates(?, ?)",
                (r, n) -> new Candidates(r.getLong(1), r.getLong(2), r.getLong(3)), itemId, tolerance);
    }

    public List<Cycle> cycles(long itemId, BigDecimal tolerance, int maxItems) {
        return jdbc.query("""
                SELECT c.*, ARRAY(SELECT i.title FROM unnest(c.item_ids) WITH ORDINALITY p(item_id,position)
                                  JOIN @krug@.items i ON i.id=p.item_id ORDER BY p.position) AS item_titles
                FROM @krug@.find_exchange_cycles(?, ?, ?) c
                """, (r, n) -> new Cycle(ids(r.getArray(1)), ids(r.getArray(2)), r.getLong(3),
                        r.getObject(4, OffsetDateTime.class), strings(r.getArray(5))), itemId, tolerance, maxItems);
    }

    public Long propose(long itemId, BigDecimal tolerance, int maxItems, int confirmationHours) {
        return jdbc.queryForObject("SELECT @krug@.propose_exchange(?, ?, ?, make_interval(hours => ?))",
                Long.class, itemId, tolerance, maxItems, confirmationHours);
    }

    public List<ExchangeBatchOptimizer.Cycle> readyCycles(long itemId, BigDecimal tolerance, int maxItems) {
        return jdbc.query("""
                SELECT c.ordinality, offered.id AS item_id, offered.owner_id, w.id AS wish_id, w.created_at,
                       w.desired_condition IS NOT DISTINCT FROM desired.condition AS condition_matches
                FROM @krug@.items seed
                CROSS JOIN LATERAL @krug@.krug_search_cycles_impl(seed.id, ?, ?, ?, true, true) WITH ORDINALITY c
                CROSS JOIN LATERAL generate_subscripts(c.wish_ids, 1) AS edge(pos)
                JOIN @krug@.items offered ON offered.id=c.item_ids[edge.pos]
                JOIN @krug@.items desired ON desired.id=c.item_ids[1 + edge.pos % cardinality(c.item_ids)]
                JOIN @krug@.wishes w ON w.id=c.wish_ids[edge.pos]
                WHERE seed.id=?
                ORDER BY c.ordinality, edge.pos
                """, r -> {
            Map<Long, List<ExchangeBatchOptimizer.Link>> links = new LinkedHashMap<>();
            while (r.next()) {
                links.computeIfAbsent(r.getLong("ordinality"), id -> new ArrayList<>())
                        .add(new ExchangeBatchOptimizer.Link(r.getLong("item_id"), r.getInt("owner_id"),
                                r.getLong("wish_id"), r.getObject("created_at", OffsetDateTime.class).toInstant(),
                                r.getBoolean("condition_matches")));
            }
            return links.values().stream().map(ExchangeBatchOptimizer.Cycle::new).toList();
        }, tolerance, maxItems, ExchangeBatchOptimizer.CYCLES_PER_START, itemId);
    }

    public Long publishCycle(ExchangeBatchOptimizer.Cycle cycle, BigDecimal tolerance, int maxItems,
                             int confirmationHours) {
        return jdbc.queryForObject("SELECT @krug@.krug_publish_cycle(?::bigint[], ?::bigint[], ?, ?, make_interval(hours => ?))",
                Long.class, arrayLiteral(cycle.itemIds()), arrayLiteral(cycle.wishIds()),
                tolerance, maxItems, confirmationHours);
    }

    private static String arrayLiteral(List<Long> values) {
        return values.stream().map(String::valueOf).collect(Collectors.joining(",", "{", "}"));
    }

    public Decision decide(long chainId, int participantId, boolean accepted) {
        return jdbc.queryForObject("SELECT * FROM @krug@.record_exchange_decision(?, ?, ?)",
                (r, n) -> new Decision(r.getString(1), ids(r.getArray(2))), chainId, participantId, accepted);
    }

    public List<Expired> expire(int limit) {
        return jdbc.query("SELECT * FROM @krug@.expire_exchange_offers(?)",
                (r, n) -> new Expired(r.getLong(1), ids(r.getArray(2))), limit);
    }

    public void intake(long transferId, int operatorId, String condition, boolean accepted, String note) {
        jdbc.update("CALL @krug@.record_transfer_intake(?, ?, ?, ?, ?)", transferId, operatorId, condition, accepted, note);
    }

    public void complete(long chainId) {
        jdbc.update("CALL @krug@.complete_exchange(?)", chainId);
    }

    public List<Map<String, Object>> rows(String sql, Object... args) {
        return jdbc.queryForList(sql, args);
    }

    public Optional<Map<String, Object>> row(String sql, Object... args) {
        return rows(sql, args).stream().findFirst();
    }

    public Long id(String sql, Object... args) {
        return jdbc.queryForObject(sql, Long.class, args);
    }

    public boolean exists(String sql, Object... args) {
        return Boolean.TRUE.equals(jdbc.queryForObject(sql, Boolean.class, args));
    }

    public int change(String sql, Object... args) {
        return jdbc.update(sql, args);
    }

    public void audit(Integer actor, String action, String entity, Long id, String description) {
        jdbc.update("""
                INSERT INTO @krug@.audit_log(participant_id,role_id,action_code,entity_type,entity_id,result,details,request_id)
                VALUES (?, (SELECT r.id FROM @krug@.roles r JOIN @krug@.participant_roles pr ON pr.role_id=r.id
                            WHERE pr.participant_id=? ORDER BY CASE r.code
                                WHEN 'ADMIN' THEN 0 WHEN 'OPERATOR' THEN 1 WHEN 'ARBITER' THEN 2 ELSE 3 END
                            LIMIT 1), ?, ?, ?, 'SUCCESS',jsonb_build_object('description',?::text),gen_random_uuid())
                """, actor, actor, action, entity, id, description);
    }

    public byte[] content(long photoId) {
        return jdbc.queryForObject("SELECT content FROM @krug@.photos WHERE id=?", byte[].class, photoId);
    }

    private static List<String> strings(Array sqlArray) throws SQLException {
        if (sqlArray == null) return List.of();
        try {
            return List.of((String[]) sqlArray.getArray());
        } finally {
            sqlArray.free();
        }
    }

    private static List<Long> ids(Array sqlArray) throws SQLException {
        if (sqlArray == null) return List.of();
        try {
            return List.of((Long[]) sqlArray.getArray());
        } finally {
            sqlArray.free();
        }
    }
}
