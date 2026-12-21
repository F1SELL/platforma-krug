package ru.itmo.krug.service;

import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import ru.itmo.krug.domain.Views;
import ru.itmo.krug.repository.KrugRepository;

import java.math.BigDecimal;
import java.util.List;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;

@Service
public class KrugService {
    private final KrugRepository repository;

    public KrugService(KrugRepository repository) {
        this.repository = repository;
    }

    public Views.Actor currentActor() { return repository.actor(1); }
    public Views.Actor actor(long id) { return repository.actor(id); }
    public Views.Profile profile(long id) { return repository.profile(id); }
    public List<Views.PickupPoint> pickupPoints() { return repository.pickupPoints(); }
    public Views.AccountSummary accountSummary(long id) { return repository.accountSummary(id); }
    public List<Views.Actor> actors() { return repository.actors(); }
    public List<String> roleCodes() { return repository.roleCodes(); }
    public List<Views.AuditEntry> auditEntries() { return repository.auditEntries(); }
    public List<Views.RiskSignal> accountRiskSignals() { return repository.accountRiskSignals(); }
    public long actorIdByEmail(String email) { return repository.actorIdByEmail(email); }
    public List<String> roleCodesForParticipant(long id) { return repository.roleCodesForParticipant(id); }
    public List<Views.Category> categories() { return repository.categories(); }
    public List<Views.Item> items() { return repository.items(); }
    public List<Views.Chain> chains() { return repository.chains(); }
    public List<Views.Dispute> disputes() { return repository.disputes(); }
    public Views.DashboardStats stats() { return repository.stats(); }
    public Views.ChainDetail chainDetail(long versionId) { return repository.chainDetail(versionId); }
    public Views.Photo photo(long id) { return repository.photo(id); }
    public List<Views.PhotoMetadata> disputePhotos(long disputeId) { return repository.disputePhotos(disputeId); }

    @Transactional
    public void uploadItemPhoto(long itemId, long ownerId, String fileName, String mimeType, byte[] bytes) {
        try {
            String checksum = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
            repository.uploadItemPhoto(itemId, ownerId, fileName, mimeType, bytes, checksum);
            repository.audit(ownerId, "ITEM_PHOTO_UPLOADED", "items", itemId);
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException("SHA-256 недоступен", impossible);
        }
    }

    @Transactional
    public long buildExchangeCycle(long actorId) {
        long versionId = repository.buildExchangeCycle();
        repository.audit(actorId, "EXCHANGE_CYCLE_BUILT", "chain_versions", versionId);
        return versionId;
    }

    @Transactional
    public long buildOpenExchangeChain(long actorId) {
        long versionId=repository.buildOpenExchangeChain();
        repository.audit(actorId,"OPEN_EXCHANGE_CHAIN_BUILT","chain_versions",versionId);
        return versionId;
    }

    @Transactional
    public void reconcileNow(long actorId) {
        repository.runReconciliation();
        repository.audit(actorId,"RECONCILIATION_REQUESTED","audit_log",null);
    }

    @Transactional
    public void updateProfile(long actorId,String fullName,String phone,Long pickupPointId) {
        repository.updateProfile(actorId,fullName,phone,pickupPointId);
        repository.audit(actorId,"PROFILE_UPDATED","participants",actorId);
    }

    @Transactional
    public long createItem(long ownerId, long categoryId, String title, String description,
                           String condition, BigDecimal value, long wishCategoryId,
                           BigDecimal minValue, BigDecimal maxValue, String city) {
        long itemId = repository.createItem(ownerId, categoryId, title, description, condition, value);
        repository.createWish(itemId, wishCategoryId, minValue, maxValue, city);
        repository.audit(ownerId, "ITEM_AND_WISH_PUBLISHED", "items", itemId);
        return itemId;
    }

    @Transactional
    public void moderateItem(long actorId, long id, boolean approved, String comment,BigDecimal moderatedValue) {
        repository.moderateItem(id, approved, comment,moderatedValue);
        repository.audit(actorId, approved ? "ITEM_APPROVED" : "ITEM_REJECTED", "items", id);
    }

    @Transactional
    public void confirm(long versionId, long actorId, String decision) {
        repository.confirmParticipation(versionId, actorId, decision);
        repository.audit(actorId, "CHAIN_PARTICIPATION_" + decision, "chain_versions", versionId);
    }

    @Transactional
    public void completeLink(long linkId, String outcome) {
        repository.completeLink(linkId, outcome);
    }

    @Transactional
    public void updateShipment(long actorId, long shipmentId, String status, String incident) {
        repository.updateShipment(shipmentId, status, incident);
        repository.audit(actorId, "SHIPMENT_" + status, "shipments", shipmentId);
    }

    @Transactional
    public void recordLinkIntake(long linkId, long operatorId, String status,
                                 String condition, String note) {
        repository.recordLinkIntake(linkId, operatorId, status, condition, note);
        repository.audit(operatorId, "LINK_INTAKE_" + status, "chain_links", linkId);
    }

    @Transactional
    public void confirmDelivery(long linkId, long recipientId, String code, String condition) {
        repository.confirmDelivery(linkId, recipientId, code, condition);
        repository.audit(recipientId, "DELIVERY_ACCEPTED", "chain_links", linkId);
    }

    @Transactional
    public long refuseDelivery(long linkId, long recipientId, String code,
                               String reason, String description) {
        long disputeId = repository.refuseDelivery(linkId, recipientId, code, reason, description);
        repository.audit(recipientId, "DELIVERY_REJECTED", "chain_links", linkId);
        return disputeId;
    }

    @Transactional
    public void resolveDispute(long disputeId, long arbiterId, String decision, String outcome,
                               BigDecimal compensation) {
        repository.resolveDispute(disputeId, arbiterId, decision, outcome, compensation);
        repository.audit(arbiterId, "DISPUTE_RESOLVED", "disputes", disputeId);
    }

    @Transactional
    public long fileAppeal(long disputeId, long actorId, String reason, String description) {
        long appealId = repository.fileAppeal(disputeId, actorId, reason, description);
        repository.audit(actorId, "APPEAL_FILED", "disputes", appealId);
        return appealId;
    }

    @Transactional
    public String castAppealVote(long disputeId, long arbiterId, String decision, String comment) {
        String result = repository.castAppealVote(disputeId, arbiterId, decision, comment);
        repository.audit(arbiterId, "APPEAL_VOTE_" + decision, "disputes", disputeId);
        if (result != null) repository.audit(arbiterId, "APPEAL_MAJORITY_" + result, "disputes", disputeId);
        return result;
    }

    @Transactional
    public void assignRole(long actorId, long participantId, String code) {
        repository.assignRole(participantId, code);
        repository.audit(actorId, "ROLE_ASSIGNED_" + code, "participants", participantId);
    }

    @Transactional
    public void revokeRole(long actorId, long participantId, String code) {
        repository.revokeRole(participantId, code);
        repository.audit(actorId, "ROLE_REVOKED_" + code, "participants", participantId);
    }

    @Transactional
    public long openDispute(long versionId, long linkId, long actorId,
                            String reason, String description) {
        long disputeId = repository.openDispute(versionId, linkId, actorId, reason, description);
        repository.audit(actorId, "DISPUTE_OPENED", "disputes", disputeId);
        return disputeId;
    }

    @Transactional
    public void uploadDisputeEvidence(long disputeId,long actorId,String fileName,String mimeType,byte[] content) {
        try {
            String checksum=HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(content));
            repository.uploadDisputeEvidence(disputeId,actorId,fileName,mimeType,content,checksum);
            repository.audit(actorId,"DISPUTE_EVIDENCE_UPLOADED","disputes",disputeId);
        } catch(NoSuchAlgorithmException impossible) {
            throw new IllegalStateException("SHA-256 недоступен",impossible);
        }
    }
}
