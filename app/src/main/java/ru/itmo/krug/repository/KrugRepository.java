package ru.itmo.krug.repository;

import org.springframework.dao.EmptyResultDataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;
import ru.itmo.krug.domain.Views;

import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import java.util.Objects;

@Repository
public class KrugRepository {
    private final JdbcTemplate jdbc;

    public KrugRepository(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public Views.Actor actor(long id) {
        return jdbc.queryForObject("""
                SELECT p.id, p.full_name, p.email,
                       COALESCE(string_agg(r.name, ', ' ORDER BY r.name), 'Участник') AS roles
                  FROM participants p
                  LEFT JOIN participant_roles pr ON pr.participant_id = p.id
                  LEFT JOIN roles r ON r.id = pr.role_id
                 WHERE p.id = ?
                 GROUP BY p.id, p.full_name, p.email
                """, (rs, rowNum) -> new Views.Actor(
                rs.getLong("id"), rs.getString("full_name"), rs.getString("email"),
                List.of(rs.getString("roles").split(", "))), id);
    }

    public Views.Profile profile(long id) {
        return jdbc.queryForObject("SELECT id,full_name,email,phone,default_pickup_point_id FROM participants WHERE id=?",
                (rs,row)->new Views.Profile(rs.getLong("id"),rs.getString("full_name"),rs.getString("email"),
                        rs.getString("phone"),nullableLong(rs,"default_pickup_point_id")),id);
    }

    public List<Views.PickupPoint> pickupPoints() {
        return jdbc.query("SELECT id,name,address,city FROM pickup_points WHERE status='ACTIVE' ORDER BY city,name",
                (rs,row)->new Views.PickupPoint(rs.getLong("id"),rs.getString("name"),rs.getString("address"),rs.getString("city")));
    }

    public Views.AccountSummary accountSummary(long participantId) {
        Map<String,Object> values=jdbc.queryForMap("""
                SELECT COALESCE(balance,0)::NUMERIC AS balance,COALESCE(reserved_balance,0)::NUMERIC AS reserved,
                       COALESCE(balance-reserved_balance,0)::NUMERIC AS available,id AS account_id
                  FROM accounts WHERE participant_id=? AND account_type='PARTICIPANT'
                UNION ALL
                SELECT 0::NUMERIC,0::NUMERIC,0::NUMERIC,NULL::BIGINT WHERE NOT EXISTS(
                    SELECT 1 FROM accounts WHERE participant_id=? AND account_type='PARTICIPANT')
                LIMIT 1
                """,participantId,participantId);
        Object accountId=values.get("account_id");
        List<Views.LedgerEntry> entries=accountId==null?List.of():jdbc.query("""
                SELECT id,entry_type,amount,description,created_at FROM ledger_entries
                 WHERE account_id=? ORDER BY created_at DESC,id DESC LIMIT 10
                """,(rs,row)->new Views.LedgerEntry(rs.getLong("id"),rs.getString("entry_type"),
                rs.getBigDecimal("amount"),rs.getString("description"),rs.getObject("created_at",java.time.OffsetDateTime.class)),accountId);
        return new Views.AccountSummary((BigDecimal)values.get("balance"),(BigDecimal)values.get("reserved"),
                (BigDecimal)values.get("available"),entries);
    }

    public void updateProfile(long id,String fullName,String phone,Long pickupPointId) {
        int updated=jdbc.update("""
                UPDATE participants SET full_name=?,phone=NULLIF(?,'') ,default_pickup_point_id=?
                 WHERE id=? AND status='ACTIVE'
                   AND (? IS NULL OR EXISTS(SELECT 1 FROM pickup_points pp WHERE pp.id=? AND pp.status='ACTIVE'))
                """,fullName.trim(),phone,pickupPointId,id,pickupPointId,pickupPointId);
        if(updated==0) throw new IllegalArgumentException("Профиль не найден или пункт выдачи недоступен");
    }

    public long actorIdByEmail(String email) {
        return jdbc.queryForObject("SELECT id FROM participants WHERE lower(email)=lower(?) AND status='ACTIVE'",
                Long.class, email);
    }

    public List<String> roleCodesForParticipant(long participantId) {
        return jdbc.queryForList("""
                SELECT r.code FROM participant_roles pr JOIN roles r ON r.id=pr.role_id
                 WHERE pr.participant_id=? ORDER BY r.code
                """, String.class, participantId);
    }

    public List<Views.Actor> actors() {
        return jdbc.query("""
                SELECT p.id, p.full_name, p.email,
                       COALESCE(string_agg(r.name, ', ' ORDER BY r.name), 'Участник') AS roles
                  FROM participants p
                  LEFT JOIN participant_roles pr ON pr.participant_id = p.id
                  LEFT JOIN roles r ON r.id = pr.role_id
                 WHERE p.status = 'ACTIVE'
                   AND p.email_verified=TRUE
                   AND p.email<>'fund@krug.internal'
                 GROUP BY p.id, p.full_name, p.email
                 ORDER BY p.full_name
                """, (rs, rowNum) -> new Views.Actor(rs.getLong("id"), rs.getString("full_name"),
                rs.getString("email"), List.of(rs.getString("roles").split(", "))));
    }

    public List<String> roleCodes() {
        return jdbc.queryForList("SELECT code FROM roles ORDER BY code", String.class);
    }

    public List<Views.AuditEntry> auditEntries() {
        return jdbc.query("""
                SELECT a.id, COALESCE(p.full_name,'Система') AS actor, COALESCE(r.name,'Система') AS role,
                       a.action_code,
                       a.entity_type, a.entity_id, a.created_at
                  FROM audit_log a LEFT JOIN participants p ON p.id=a.participant_id
                  LEFT JOIN roles r ON r.id=a.role_id
                 ORDER BY a.created_at DESC, a.id DESC LIMIT 30
                """, (rs, row) -> new Views.AuditEntry(rs.getLong("id"), rs.getString("actor"),
                rs.getString("role"),
                rs.getString("action_code"), rs.getString("entity_type"),
                (Long) rs.getObject("entity_id"), rs.getObject("created_at", java.time.OffsetDateTime.class)));
    }

    public List<Views.RiskSignal> accountRiskSignals() {
        return jdbc.query("""
                WITH verified AS (
                    SELECT id,full_name,email,regexp_replace(COALESCE(phone,''),'[^0-9]','','g') AS phone
                      FROM participants
                     WHERE status='ACTIVE' AND email_verified=TRUE AND email<>'fund@krug.internal'
                ), registration AS (
                    SELECT p.id AS participant_id, MIN(a.created_at) AS registered_at,
                           MIN(NULLIF(a.details->>'remote_addr','')) AS remote_addr
                      FROM verified p JOIN audit_log a ON a.participant_id=p.id
                     WHERE a.action_code='REGISTRATION_PENDING'
                     GROUP BY p.id
                ), signals AS (
                    SELECT a.id AS participant_a,b.id AS participant_b,'Совпадает номер телефона'::TEXT AS indicator
                      FROM verified a JOIN verified b ON b.id>a.id
                     WHERE length(a.phone)>=10 AND a.phone=b.phone
                    UNION ALL
                    SELECT a.participant_id,b.participant_id,'Одна сеть, регистрации с разницей до 5 минут'
                      FROM registration a JOIN registration b ON b.participant_id>a.participant_id
                     WHERE a.remote_addr=b.remote_addr
                       AND a.remote_addr NOT IN ('127.0.0.1','::1','0:0:0:0:0:0:0:1')
                       AND a.remote_addr !~ '^(10\\.|192\\.168\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.)'
                       AND abs(extract(epoch FROM (a.registered_at-b.registered_at)))<=300
                )
                SELECT a.id AS participant_a,a.full_name AS name_a,a.email AS email_a,
                       b.id AS participant_b,b.full_name AS name_b,b.email AS email_b,
                       string_agg(DISTINCT s.indicator,'; ' ORDER BY s.indicator) AS indicators
                  FROM signals s JOIN verified a ON a.id=s.participant_a
                  JOIN verified b ON b.id=s.participant_b
                 GROUP BY a.id,a.full_name,a.email,b.id,b.full_name,b.email
                 ORDER BY a.id,b.id LIMIT 100
                """, (rs,row)->new Views.RiskSignal(rs.getLong("participant_a"),rs.getString("name_a"),
                rs.getString("email_a"),rs.getLong("participant_b"),rs.getString("name_b"),
                rs.getString("email_b"),rs.getString("indicators")));
    }

    public void assignRole(long participantId, String code) {
        Integer roleId = jdbc.query("SELECT id FROM roles WHERE code=?", rs -> rs.next() ? rs.getInt(1) : null, code);
        if (roleId == null) throw new IllegalArgumentException("Неизвестная роль");
        int inserted = jdbc.update("""
                INSERT INTO participant_roles(participant_id,role_id)
                SELECT id,? FROM participants WHERE id=? AND status='ACTIVE'
                ON CONFLICT DO NOTHING
                """, roleId, participantId);
        boolean active = Boolean.TRUE.equals(jdbc.queryForObject(
                "SELECT EXISTS(SELECT 1 FROM participants WHERE id=? AND status='ACTIVE')", Boolean.class, participantId));
        if (!active) throw new IllegalArgumentException("Активный пользователь не найден");
    }

    public void revokeRole(long participantId, String code) {
        if ("ADMINISTRATOR".equals(code)) {
            jdbc.execute("SELECT pg_advisory_xact_lock(731249132)");
            boolean hasRole = Boolean.TRUE.equals(jdbc.queryForObject("""
                    SELECT EXISTS(SELECT 1 FROM participant_roles pr JOIN roles r ON r.id=pr.role_id
                                   WHERE pr.participant_id=? AND r.code='ADMINISTRATOR')
                    """, Boolean.class, participantId));
            Integer otherActiveAdmins = jdbc.queryForObject("""
                    SELECT count(DISTINCT pr.participant_id)
                      FROM participant_roles pr
                      JOIN roles r ON r.id=pr.role_id
                      JOIN participants p ON p.id=pr.participant_id
                     WHERE r.code='ADMINISTRATOR' AND p.status='ACTIVE'
                       AND pr.participant_id<>?
                    """, Integer.class, participantId);
            if (hasRole && (otherActiveAdmins == null || otherActiveAdmins == 0))
                throw new IllegalArgumentException("Нельзя отозвать роль последнего активного администратора");
        }
        jdbc.update("""
                DELETE FROM participant_roles pr USING roles r
                 WHERE pr.role_id=r.id AND pr.participant_id=? AND r.code=?
                """, participantId, code);
    }

    public List<Views.Category> categories() {
        return jdbc.query("SELECT id, name FROM categories WHERE is_active ORDER BY name",
                (rs, rowNum) -> new Views.Category(rs.getLong("id"), rs.getString("name")));
    }

    public List<Views.Item> items() {
        return jdbc.query("""
                SELECT i.id, i.owner_id, photo.id AS photo_id, photo.mime_type AS photo_mime,
                       COALESCE(photo.photo_count,0) AS photo_count,
                       i.title, p.full_name AS owner, c.name AS category,
                       i.condition, i.declared_value, i.moderation_status, i.availability_status
                  FROM items i
                  JOIN participants p ON p.id = i.owner_id
                  JOIN categories c ON c.id = i.category_id
                  LEFT JOIN LATERAL (SELECT id,mime_type,COUNT(*) OVER() AS photo_count
                                       FROM photos WHERE item_id=i.id ORDER BY id LIMIT 1) photo ON TRUE
                 ORDER BY i.created_at DESC, i.id DESC
                """, (rs, rowNum) -> new Views.Item(rs.getLong("id"), rs.getLong("owner_id"),
                (Long) rs.getObject("photo_id"), rs.getString("photo_mime"), rs.getString("title"),
                rs.getString("owner"), rs.getString("category"), rs.getString("condition"),
                rs.getBigDecimal("declared_value"), rs.getInt("photo_count"),rs.getString("moderation_status"),
                rs.getString("availability_status")));
    }

    public List<Views.Chain> chains() {
        return jdbc.query("""
                SELECT ec.id, cv.id AS version_id, cv.version_number, ec.status,
                       ec.confirmation_deadline,ec.collection_deadline,
                       gp.total_participants, gp.accepted_participants, gp.completed_links,
                       gp.total_links, gp.progress_percent
                  FROM exchange_chains ec
                  JOIN chain_versions cv ON cv.chain_id = ec.id AND cv.is_current
                  CROSS JOIN LATERAL get_chain_progress(cv.id) gp
                 ORDER BY ec.created_at DESC, ec.id DESC
                """, (rs, rowNum) -> chain(rs));
    }

    public Views.ChainDetail chainDetail(long versionId) {
        Views.Chain chain = jdbc.queryForObject("""
                SELECT ec.id, cv.id AS version_id, cv.version_number,
                       CASE WHEN cv.is_current THEN ec.status ELSE 'SUPERSEDED' END AS status,
                       ec.confirmation_deadline,ec.collection_deadline,
                       gp.total_participants, gp.accepted_participants, gp.completed_links,
                       gp.total_links, gp.progress_percent
                  FROM chain_versions cv
                  JOIN exchange_chains ec ON ec.id = cv.chain_id
                  CROSS JOIN LATERAL get_chain_progress(cv.id) gp
                 WHERE cv.id = ?
                """, (rs, rowNum) -> chain(rs), versionId);

        List<Views.ChainParticipant> participants = jdbc.query("""
                SELECT p.id AS participant_id,p.full_name,
                       cp.decision_status,
                       cp.hold_amount, cp.hold_status
                  FROM chain_participants cp
                  JOIN participants p ON p.id = cp.participant_id
                 WHERE cp.chain_version_id = ?
                 ORDER BY p.full_name, p.id
                """, (rs, rowNum) -> new Views.ChainParticipant(rs.getLong("participant_id"),rs.getString("full_name"),
                rs.getString("decision_status"),
                rs.getBigDecimal("hold_amount"), rs.getString("hold_status")), versionId);

        List<Views.ChainLink> links = jdbc.query("""
                SELECT cl.id, i.title AS item_title,
                       sender.full_name AS sender, recipient.full_name AS recipient,
                       cl.delivery_status, cl.final_outcome,
                       sp.name AS source_point, dp.name AS destination_point, cl.shipment_id,
                       sh.status AS shipment_status, cl.recipient_id,cl.storage_fee_due,
                       COALESCE(intake.outcome, 'PENDING') AS intake_status, cl.acceptance_status
                  FROM chain_links cl
                  JOIN items i ON i.id = cl.item_id
                  JOIN participants sender ON sender.id = cl.sender_id
                  JOIN participants recipient ON recipient.id = cl.recipient_id
                  JOIN pickup_points sp ON sp.id = cl.source_pickup_point_id
                  JOIN pickup_points dp ON dp.id = cl.destination_pickup_point_id
                  LEFT JOIN shipments sh ON sh.id = cl.shipment_id
                  LEFT JOIN LATERAL (
                      SELECT ir.outcome
                        FROM link_intake_records ir
                       WHERE ir.chain_link_id = cl.id
                       ORDER BY ir.id DESC
                       LIMIT 1
                  ) intake ON TRUE
                 WHERE cl.chain_version_id = ?
                 ORDER BY cl.id
                """, (rs, rowNum) -> new Views.ChainLink(rs.getLong("id"),
                rs.getString("item_title"),
                rs.getString("sender"), rs.getString("recipient"),
                rs.getString("delivery_status"), rs.getString("final_outcome"),
                rs.getString("source_point"), rs.getString("destination_point"),
                (Long) rs.getObject("shipment_id"), rs.getString("shipment_status"),
                rs.getLong("recipient_id"),rs.getBigDecimal("storage_fee_due"),
                rs.getString("intake_status"),rs.getString("acceptance_status")), versionId);
        List<Views.ChainVersion> versions = jdbc.query("""
                SELECT id, version_number, is_current FROM chain_versions
                 WHERE chain_id = ? ORDER BY version_number
                """, (rs, rowNum) -> new Views.ChainVersion(
                rs.getLong("id"), rs.getInt("version_number"), rs.getBoolean("is_current")), chain.id());
        return new Views.ChainDetail(Objects.requireNonNull(chain), participants, links, versions);
    }

    public List<Views.Dispute> disputes() {
        return jdbc.query("""
                SELECT d.id, d.reason, d.status, opened.full_name AS opened_by, opened.id AS opened_by_id,
                       COALESCE(arb.full_name,original_arb.full_name) AS arbiter,
                       COALESCE(arb.id,original_arb.id) AS arbiter_id,
                       d.opened_at, d.compensation_amount, d.description,
                       d.dispute_type, d.parent_dispute_id, d.outcome,
                       (SELECT COUNT(*) FROM appeal_votes av WHERE av.dispute_id=d.id) AS vote_count,
                       EXISTS(SELECT 1 FROM disputes ap WHERE ap.parent_dispute_id=d.id) AS has_appeal
                  FROM disputes d
                  JOIN participants opened ON opened.id = d.opened_by
                  LEFT JOIN participants arb ON arb.id = d.responsible_arbiter_id
                  LEFT JOIN disputes parent ON parent.id=d.parent_dispute_id
                  LEFT JOIN participants original_arb ON original_arb.id=parent.responsible_arbiter_id
                 ORDER BY d.opened_at DESC, d.id DESC
                """, (rs, rowNum) -> new Views.Dispute(rs.getLong("id"), rs.getString("reason"),
                rs.getString("status"), rs.getString("opened_by"), rs.getString("arbiter"),
                rs.getObject("opened_at", java.time.OffsetDateTime.class),
                rs.getBigDecimal("compensation_amount"), rs.getString("description"),
                rs.getString("dispute_type"), rs.getLong("opened_by_id"),
                nullableLong(rs, "parent_dispute_id"), rs.getString("outcome"), rs.getInt("vote_count"),
                nullableLong(rs, "arbiter_id"), rs.getBoolean("has_appeal")));
    }

    public Views.DashboardStats stats() {
        Map<String, Object> row = jdbc.queryForMap("""
                SELECT
                    (SELECT COUNT(*) FROM items WHERE availability_status = 'AVAILABLE' AND moderation_status = 'APPROVED') AS available_items,
                    (SELECT COUNT(*) FROM exchange_chains WHERE status IN ('CONFIRMED', 'IN_PROGRESS')) AS active_chains,
                    (SELECT COUNT(*) FROM disputes WHERE status IN ('OPEN', 'IN_REVIEW')) AS open_disputes,
                    (SELECT COUNT(*) FROM pickup_points WHERE status = 'ACTIVE') AS pickup_points
                """);
        return new Views.DashboardStats(((Number) row.get("available_items")).intValue(),
                ((Number) row.get("active_chains")).intValue(),
                ((Number) row.get("open_disputes")).intValue(),
                ((Number) row.get("pickup_points")).intValue());
    }

    public long createItem(long ownerId, long categoryId, String title, String description,
                           String condition, BigDecimal declaredValue) {
        return jdbc.queryForObject("""
                INSERT INTO items (owner_id, category_id, title, description, condition,
                                   declared_value, moderation_status, availability_status)
                VALUES (?, ?, ?, ?, ?, ?, 'PENDING', 'DRAFT')
                RETURNING id
                """, Long.class, ownerId, categoryId, title, description, condition, declaredValue);
    }

    public void createWish(long itemId, long categoryId, BigDecimal minValue, BigDecimal maxValue, String city) {
        jdbc.update("""
                INSERT INTO wishes(item_id,category_id,min_value,max_value,city,status,priority)
                VALUES(?,?,?, ?,NULLIF(?,''),'ACTIVE',1)
                """, itemId, categoryId, minValue, maxValue, city);
    }

    public void uploadItemPhoto(long itemId, long ownerId, String fileName, String mimeType,
                                byte[] content, String checksum) {
        int inserted = jdbc.update("""
                INSERT INTO photos(item_id,photo_type,file_name,mime_type,size_bytes,content,checksum,uploaded_by)
                SELECT ?, 'ITEM', ?, ?, ?, ?, ?, ?
                 WHERE EXISTS (SELECT 1 FROM items WHERE id=? AND owner_id=?)
                """, itemId, fileName, mimeType, content.length, content, checksum, ownerId, itemId, ownerId);
        if (inserted == 0) throw new IllegalArgumentException("Вещь не найдена или принадлежит другому пользователю");
    }

    public Views.Photo photo(long id) {
        return jdbc.queryForObject("SELECT mime_type,content FROM photos WHERE id=?",
                (rs, rowNum) -> new Views.Photo(rs.getString("mime_type"), rs.getBytes("content")), id);
    }

    public List<Views.PhotoMetadata> disputePhotos(long disputeId) {
        return jdbc.query("""
                SELECT ph.id,ph.file_name,ph.mime_type,p.full_name AS uploaded_by
                  FROM photos ph JOIN participants p ON p.id=ph.uploaded_by
                 WHERE ph.dispute_id=? ORDER BY ph.created_at,ph.id
                """,(rs,row)->new Views.PhotoMetadata(rs.getLong("id"),rs.getString("file_name"),
                rs.getString("mime_type"),rs.getString("uploaded_by")),disputeId);
    }

    public void uploadDisputeEvidence(long disputeId,long actorId,String fileName,String mimeType,
                                      byte[] content,String checksum) {
        int inserted=jdbc.update("""
                INSERT INTO photos(dispute_id,photo_type,file_name,mime_type,size_bytes,content,checksum,uploaded_by)
                SELECT d.id,'EVIDENCE',?,?,?, ?,?,?
                  FROM disputes d
                 WHERE d.id=? AND d.status IN ('OPEN','IN_REVIEW')
                   AND (d.opened_by=? OR d.responsible_arbiter_id=? OR EXISTS(
                       SELECT 1 FROM disputes parent WHERE parent.id=d.parent_dispute_id
                         AND (parent.opened_by=? OR parent.responsible_arbiter_id=?)))
                """,fileName,mimeType,content.length,content,checksum,actorId,
                disputeId,actorId,actorId,actorId,actorId);
        if(inserted==0) throw new IllegalArgumentException("Вы не можете приложить доказательства к этому спору");
    }

    public void audit(long participantId, String action, String entityType, Long entityId) {
        jdbc.update("""
                INSERT INTO audit_log(participant_id,role_id,action_code,entity_type,entity_id,result,details,request_id)
                SELECT ?, r.id, ?, ?, ?, 'SUCCESS',
                       jsonb_build_object('source','web'), gen_random_uuid()
                  FROM roles r
                 WHERE r.code=COALESCE(
                    (SELECT preferred.code FROM (
                        SELECT CASE
                            WHEN ? LIKE 'ITEM_%' THEN 'MODERATOR'
                            WHEN ? LIKE 'SHIPMENT_%' THEN 'OPERATOR'
                            WHEN ? LIKE 'DISPUTE_%' OR ? LIKE 'APPEAL_%' THEN 'ARBITER'
                            WHEN ? LIKE 'ROLE_%' OR ? LIKE 'RECONCILIATION_%' THEN 'ADMINISTRATOR'
                            ELSE 'PARTICIPANT'
                        END AS code
                    ) preferred
                    WHERE EXISTS(SELECT 1 FROM participant_roles pr JOIN roles actor_role ON actor_role.id=pr.role_id
                                  WHERE pr.participant_id=? AND actor_role.code=preferred.code)),
                    (SELECT actor_role.code FROM participant_roles pr JOIN roles actor_role ON actor_role.id=pr.role_id
                      WHERE pr.participant_id=? ORDER BY actor_role.code LIMIT 1))
                """, participantId, action, entityType, entityId,
                action, action, action, action, action, action, participantId, participantId);
    }

    public void moderateItem(long itemId, boolean approved, String comment,BigDecimal moderatedValue) {
        if(approved&& (moderatedValue==null||moderatedValue.signum()<=0))
            throw new IllegalArgumentException("Укажите положительную модерированную стоимость");
        if(approved&&Boolean.TRUE.equals(jdbc.queryForObject(
                "SELECT COUNT(*)<3 FROM photos WHERE item_id=?",Boolean.class,itemId)))
            throw new IllegalArgumentException("Для одобрения необходимо приложить не менее трёх фотографий");
        jdbc.update("""
                UPDATE items
                   SET moderation_status = ?, availability_status = ?, moderation_comment = ?,
                       moderated_value = CASE WHEN ? THEN ? ELSE moderated_value END
                 WHERE id = ?
                """, approved ? "APPROVED" : "REJECTED", approved ? "AVAILABLE" : "ARCHIVED",
                comment,approved,moderatedValue,itemId);
    }

    public void confirmParticipation(long versionId, long participantId, String decision) {
        jdbc.query("SELECT confirm_chain_participation(?::BIGINT, ?::INTEGER, ?::VARCHAR)", rs -> null,
                versionId, participantId, decision);
    }

    public void completeLink(long linkId, String outcome) {
        jdbc.update("CALL complete_chain_link(?, ?)", linkId, outcome);
    }

    public void updateShipment(long shipmentId, String status, String incident) {
        jdbc.query("SELECT update_shipment_status(?::BIGINT, ?::VARCHAR, ?::TEXT)", rs -> null,
                shipmentId, status, incident);
    }

    public void recordLinkIntake(long linkId, long operatorId, String status,
                                 String condition, String note) {
        jdbc.query("SELECT record_link_intake(?::BIGINT,?::INTEGER,?::VARCHAR,?::VARCHAR,?::TEXT)",
                rs -> null, linkId, operatorId, status, condition, note);
    }

    public void confirmDelivery(long linkId, long recipientId, String code, String condition) {
        jdbc.query("SELECT confirm_delivery_code(?::BIGINT, ?::INTEGER, ?::VARCHAR, ?::VARCHAR)",
                rs -> null, linkId, recipientId, code, condition);
    }

    public long refuseDelivery(long linkId, long recipientId, String code,
                               String reason, String description) {
        return jdbc.queryForObject("SELECT refuse_delivery_code(?::BIGINT,?::INTEGER,?::VARCHAR,?::VARCHAR,?::TEXT)",
                Long.class, linkId, recipientId, code, reason, description);
    }

    public void resolveDispute(long disputeId, long arbiterId, String decision, String outcome,
                               BigDecimal compensation) {
        jdbc.update("CALL resolve_dispute(?, ?, ?, ?, ?)", disputeId, arbiterId,
                decision, outcome, compensation);
    }

    public long fileAppeal(long disputeId, long openedBy, String reason, String description) {
        return jdbc.queryForObject("SELECT file_appeal(?::BIGINT,?::INTEGER,?::VARCHAR,?::TEXT)",
                Long.class, disputeId, openedBy, reason, description);
    }

    public String castAppealVote(long disputeId, long arbiterId, String decision, String comment) {
        return jdbc.queryForObject("SELECT cast_appeal_vote(?::BIGINT,?::INTEGER,?::VARCHAR,?::TEXT)",
                String.class, disputeId, arbiterId, decision, comment);
    }

    public long openDispute(long versionId, long linkId, long openedBy, String reason,
                            String description) {
        return jdbc.queryForObject("SELECT open_dispute(?::BIGINT, ?::BIGINT, ?::INTEGER, ?::VARCHAR, ?::TEXT)", Long.class,
                versionId, linkId, openedBy, reason, description);
    }

    public long buildExchangeCycle() {
        return jdbc.queryForObject("SELECT build_exchange_cycle()", Long.class);
    }

    public long buildOpenExchangeChain() {
        return jdbc.queryForObject("SELECT build_open_exchange_chain()", Long.class);
    }

    public void runReconciliation() { jdbc.execute("CALL run_daily_reconciliation()"); }

    private Views.Chain chain(java.sql.ResultSet rs) throws java.sql.SQLException {
        return new Views.Chain(rs.getLong("id"), rs.getLong("version_id"),
                rs.getInt("version_number"), rs.getString("status"),
                rs.getObject("confirmation_deadline",java.time.OffsetDateTime.class),
                rs.getObject("collection_deadline",java.time.OffsetDateTime.class),
                rs.getInt("total_participants"), rs.getInt("accepted_participants"),
                rs.getInt("completed_links"), rs.getInt("total_links"),
                rs.getBigDecimal("progress_percent"));
    }

    private Long nullableLong(java.sql.ResultSet rs, String column) throws java.sql.SQLException {
        Number value = (Number) rs.getObject(column);
        return value == null ? null : value.longValue();
    }
}
