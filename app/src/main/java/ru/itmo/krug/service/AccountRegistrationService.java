package ru.itmo.krug.service;

import jakarta.mail.internet.InternetAddress;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import ru.itmo.krug.repository.KrugJdbc;
import org.springframework.mail.MailException;
import org.springframework.mail.SimpleMailMessage;
import org.springframework.mail.javamail.JavaMailSender;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.OffsetDateTime;
import java.util.HexFormat;
import java.util.List;
import java.util.Locale;

@Service
public class AccountRegistrationService {
    public enum ActivationResult { ACTIVATED, INVALID_OR_EXPIRED }

    public static final class VerificationDeliveryException extends RuntimeException {
        private VerificationDeliveryException() {
            super("Не удалось отправить письмо подтверждения. Повторите попытку позже.");
        }
    }

    private static final Logger LOG = LoggerFactory.getLogger(AccountRegistrationService.class);
    private static final SecureRandom RANDOM = new SecureRandom();
    private final KrugJdbc jdbc;
    private final PasswordEncoder passwordEncoder;
    private final JavaMailSender mailSender;
    private final String publicBaseUrl;
    private final String mailFrom;

    public AccountRegistrationService(KrugJdbc jdbc, PasswordEncoder passwordEncoder,
                                      JavaMailSender mailSender,
                                      @Value("${krug.public-base-url}") String publicBaseUrl,
                                      @Value("${krug.mail.from}") String mailFrom) {
        this.jdbc = jdbc;
        this.passwordEncoder = passwordEncoder;
        this.mailSender = mailSender;
        this.publicBaseUrl = publicBaseUrl.replaceAll("/+$", "");
        this.mailFrom = mailFrom;
    }

    @Transactional
    public boolean register(String email, String fullName, String phone, String password, String remoteAddress) {
        String normalizedEmail = normalizeEmail(email);
        String name = fullName == null ? "" : fullName.trim();
        String phoneValue = phone == null ? "" : phone.trim();
        validateEmail(normalizedEmail);
        if (name.isBlank() || name.length() > 200) throw new IllegalArgumentException("Укажите имя не длиннее 200 символов");
        if (phoneValue.length() > 30) throw new IllegalArgumentException("Номер телефона не должен превышать 30 символов");
        validatePassword(password);

        List<Integer> ids = jdbc.query("""
                INSERT INTO @krug@.participants(email,phone,password_hash,full_name,status,email_verified)
                VALUES (?,NULLIF(?,'') ,?,?, 'ACTIVE',FALSE)
                ON CONFLICT (lower(email)) DO NOTHING
                RETURNING id
                """, (rs, row) -> rs.getInt(1), normalizedEmail, phoneValue,
                passwordEncoder.encode(password), name);
        if (ids.isEmpty()) return false;

        int participantId = ids.get(0);
        jdbc.update("""
                INSERT INTO @krug@.participant_roles(participant_id,role_id)
                SELECT ?,id FROM @krug@.roles WHERE code='PARTICIPANT'
                """, participantId);
        String token = newToken();
        saveToken(participantId, token);
        jdbc.update("""
                INSERT INTO @krug@.audit_log(participant_id,action_code,entity_type,entity_id,result,details,request_id)
                VALUES (?,'REGISTRATION_PENDING','participants',?,'SUCCESS',jsonb_build_object('remote_addr',?),gen_random_uuid())
                """, participantId, participantId, remoteAddress);
        sendVerification(normalizedEmail, token);
        return true;
    }

    @Transactional
    public ActivationResult activate(String rawToken) {
        if (rawToken == null || rawToken.length() < 40 || rawToken.length() > 128)
            return ActivationResult.INVALID_OR_EXPIRED;
        String hash = sha256(rawToken);
        List<Integer> participants = jdbc.query("""
                SELECT participant_id FROM @krug@.participant_email_verifications
                 WHERE token_hash=? AND consumed_at IS NULL AND expires_at>CURRENT_TIMESTAMP
                   AND EXISTS(SELECT 1 FROM @krug@.participants p
                               WHERE p.id=participant_email_verifications.participant_id
                                 AND p.status='ACTIVE')
                 FOR UPDATE
                """, (rs, row) -> rs.getInt(1), hash);
        if (participants.isEmpty()) return ActivationResult.INVALID_OR_EXPIRED;
        int participantId = participants.get(0);
        int activated = jdbc.update("UPDATE @krug@.participants SET email_verified=TRUE,updated_at=CURRENT_TIMESTAMP WHERE id=? AND status='ACTIVE' AND email_verified=FALSE", participantId);
        if (activated != 1) return ActivationResult.INVALID_OR_EXPIRED;
        jdbc.update("""
                INSERT INTO @krug@.accounts(participant_id,account_type,balance,reserved_balance,status)
                VALUES (?,'PARTICIPANT',0,0,'ACTIVE')
                ON CONFLICT (participant_id) DO NOTHING
                """, participantId);
        jdbc.update("UPDATE @krug@.participant_email_verifications SET consumed_at=CURRENT_TIMESTAMP WHERE token_hash=?", hash);
        jdbc.update("""
                INSERT INTO @krug@.audit_log(participant_id,action_code,entity_type,entity_id,result,details,request_id)
                VALUES (?,'EMAIL_VERIFIED','participants',?,'SUCCESS','{}'::jsonb,gen_random_uuid())
                """, participantId, participantId);
        return ActivationResult.ACTIVATED;
    }

    public boolean isTokenValid(String rawToken) {
        if (rawToken == null || rawToken.length() < 40 || rawToken.length() > 128) return false;
        return Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT EXISTS(
                    SELECT 1 FROM @krug@.participant_email_verifications ev
                    JOIN @krug@.participants p ON p.id=ev.participant_id
                    WHERE ev.token_hash=? AND ev.consumed_at IS NULL
                      AND ev.expires_at>CURRENT_TIMESTAMP AND p.status='ACTIVE')
                """, Boolean.class, sha256(rawToken)));
    }

    @Transactional
    public boolean resend(String email) {
        String normalizedEmail = normalizeEmail(email);
        validateEmail(normalizedEmail);
        List<Integer> participants = jdbc.query("""
                SELECT id FROM @krug@.participants
                 WHERE lower(email)=? AND status='ACTIVE' AND email_verified=FALSE
                 FOR UPDATE
                """, (rs, row) -> rs.getInt(1), normalizedEmail);
        if (participants.isEmpty()) return false;
        int participantId = participants.get(0);
        OffsetDateTime lastSent = jdbc.query("""
                SELECT created_at FROM @krug@.participant_email_verifications WHERE participant_id=?
                """, rs -> rs.next() ? rs.getObject(1, OffsetDateTime.class) : null, participantId);
        if (lastSent != null && lastSent.isAfter(OffsetDateTime.now().minusMinutes(1))) return false;
        String token = newToken();
        saveToken(participantId, token);
        sendVerification(normalizedEmail, token);
        return true;
    }

    private void saveToken(int participantId, String token) {
        jdbc.update("""
                INSERT INTO @krug@.participant_email_verifications(token_hash,participant_id,expires_at)
                VALUES (?, ?, CURRENT_TIMESTAMP + INTERVAL '30 minutes')
                ON CONFLICT (participant_id) DO UPDATE
                   SET token_hash=EXCLUDED.token_hash,created_at=CURRENT_TIMESTAMP,
                       expires_at=EXCLUDED.expires_at,consumed_at=NULL
                """, sha256(token), participantId);
    }

    private void sendVerification(String email, String token) {
        SimpleMailMessage message = new SimpleMailMessage();
        message.setFrom(mailFrom);
        message.setTo(email);
        message.setSubject("Подтверждение электронной почты — КРУГ");
        message.setText("Чтобы активировать аккаунт КРУГ, откройте ссылку в течение 30 минут:\n\n"
                + publicBaseUrl + "/verify?token=" + token + "\n\nЕсли вы не создавали аккаунт, проигнорируйте письмо.");
        try {
            mailSender.send(message);
        } catch (MailException exception) {
            LOG.warn("Не удалось отправить письмо подтверждения");
            // Let the transaction roll back without exposing the recipient or verification token.
            throw new VerificationDeliveryException();
        }
    }

    private static String normalizeEmail(String email) {
        return email == null ? "" : email.trim().toLowerCase(Locale.ROOT);
    }

    private static void validateEmail(String email) {
        if (email.length() > 255) throw new IllegalArgumentException("Почта слишком длинная");
        try {
            InternetAddress address = new InternetAddress(email, true);
            address.validate();
            if (address.isGroup() || !email.equals(address.getAddress()))
                throw new IllegalArgumentException("Укажите корректный адрес электронной почты");
        } catch (jakarta.mail.internet.AddressException exception) {
            throw new IllegalArgumentException("Укажите корректный адрес электронной почты");
        }
    }

    private static void validatePassword(String password) {
        if (password == null || password.length() < 12)
            throw new IllegalArgumentException("Пароль должен содержать не менее 12 символов");
        if (password.getBytes(StandardCharsets.UTF_8).length > 72)
            throw new IllegalArgumentException("Пароль должен занимать не более 72 байт. Кириллица и эмодзи занимают больше одного байта на символ.");
    }

    private static String newToken() {
        byte[] bytes = new byte[32];
        RANDOM.nextBytes(bytes);
        return HexFormat.of().formatHex(bytes);
    }

    private static String sha256(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (java.security.NoSuchAlgorithmException impossible) {
            throw new IllegalStateException("SHA-256 недоступен", impossible);
        }
    }
}
