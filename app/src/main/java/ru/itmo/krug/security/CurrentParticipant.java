package ru.itmo.krug.security;

import java.util.List;
import org.springframework.http.HttpStatus;
import ru.itmo.krug.repository.KrugJdbc;
import org.springframework.security.core.Authentication;
import org.springframework.stereotype.Component;
import org.springframework.web.server.ResponseStatusException;

@Component
public class CurrentParticipant {
    private final KrugJdbc jdbc;

    public CurrentParticipant(KrugJdbc jdbc) {
        this.jdbc = jdbc;
    }

    public record Actor(int id, List<String> roles, Integer pickupPointId) {
        public boolean has(String role) {
            return roles.contains(role);
        }

        public void require(String... allowed) {
            for (String role : allowed) {
                if (has(role)) return;
            }
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "У роли нет доступа к операции");
        }
    }

    public Actor get(Authentication authentication) {
        if (authentication == null) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Войдите в систему");
        }
        record Participant(int id, Integer point) {}
        List<Participant> ids = jdbc.query("""
                SELECT id,default_pickup_point_id FROM @krug@.participants WHERE lower(email) = lower(?)
                AND email_verified AND status='ACTIVE'
                """, (row, n) -> new Participant(row.getInt(1),row.getObject(2,Integer.class)), authentication.getName());
        if (ids.isEmpty()) throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Аккаунт недоступен");
        int id = ids.get(0).id();
        List<String> roles = jdbc.queryForList("""
                SELECT r.code FROM @krug@.participant_roles pr JOIN @krug@.roles r ON r.id=pr.role_id
                WHERE pr.participant_id=? ORDER BY r.code
                """, String.class, id);
        return new Actor(id, roles, ids.get(0).point());
    }
}
