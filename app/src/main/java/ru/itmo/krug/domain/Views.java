package ru.itmo.krug.domain;

import java.math.BigDecimal;
import java.time.OffsetDateTime;
import java.util.List;

public final class Views {
    private Views() { }

    public record Actor(long id, String name, String email, List<String> roles) { }
    public record Profile(long id,String fullName,String email,String phone,Long pickupPointId) { }
    public record PickupPoint(long id,String name,String address,String city) { }
    public record LedgerEntry(long id,String type,BigDecimal amount,String description,OffsetDateTime createdAt) { }
    public record AccountSummary(BigDecimal balance,BigDecimal reserved,BigDecimal available,List<LedgerEntry> recentEntries) { }

    public record Category(long id, String name) { }

    public record Item(long id, long ownerId, Long photoId, String photoMime, String title, String owner, String category,
                       String condition, BigDecimal value, int photoCount, String moderationStatus,
                       String availabilityStatus) { }

    public record Photo(String mimeType, byte[] content) { }
    public record PhotoMetadata(long id,String fileName,String mimeType,String uploadedBy) { }

    public record AuditEntry(long id, String actor, String role, String action, String entity,
                             Long entityId, OffsetDateTime createdAt) { }

    public record RiskSignal(long participantA, String nameA, String emailA,
                             long participantB, String nameB, String emailB,
                             String indicators) { }

    public record Chain(long id, long versionId, int versionNumber, String status,
                        OffsetDateTime confirmationDeadline, OffsetDateTime collectionDeadline,
                        int totalParticipants, int acceptedParticipants,
                        int completedLinks, int totalLinks, BigDecimal progressPercent) { }

    public record ChainParticipant(long participantId,String name, String decisionStatus,
                                   BigDecimal holdAmount, String holdStatus) { }

    public record ChainLink(long id, String itemTitle, String sender,
                            String recipient, String deliveryStatus, String finalOutcome,
                            String sourcePoint, String destinationPoint, Long shipmentId,
                            String shipmentStatus, long recipientId, BigDecimal storageFeeDue,
                            String intakeStatus, String acceptanceStatus) { }

    public record ChainVersion(long id, int number, boolean current) { }

    public record ChainDetail(Chain chain, List<ChainParticipant> participants,
                              List<ChainLink> links, List<ChainVersion> versions) { }

    public record Dispute(long id, String reason, String status, String openedBy,
                          String arbiter, OffsetDateTime openedAt, BigDecimal compensation,
                          String description, String type, long openedById, Long parentDisputeId,
                          String outcome, int voteCount, Long arbiterId, boolean hasAppeal) { }

    public record DashboardStats(int availableItems, int activeChains, int openDisputes,
                                 int pickupPoints) { }
}
