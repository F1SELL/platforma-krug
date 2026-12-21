package ru.itmo.krug.security;

import org.springframework.context.annotation.Bean;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Configuration;
import ru.itmo.krug.repository.KrugJdbc;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.core.userdetails.User;
import org.springframework.security.core.userdetails.UserDetailsService;
import org.springframework.security.core.userdetails.UsernameNotFoundException;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.security.config.annotation.method.configuration.EnableMethodSecurity;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.web.SecurityFilterChain;
import org.springframework.security.web.authentication.AuthenticationFailureHandler;
import org.springframework.security.web.authentication.AuthenticationSuccessHandler;

import java.util.List;

@Configuration
@EnableMethodSecurity
public class SecurityConfiguration {
    @Bean
    UserDetailsService userDetailsService(KrugJdbc jdbc) {
        return email -> {
            Integer recentFailures = jdbc.queryForObject("""
                    SELECT COUNT(*)::INTEGER
                      FROM @krug@.audit_log f
                     WHERE f.action_code='LOGIN_FAILED'
                       AND lower(f.details->>'email')=lower(?)
                       AND f.created_at > GREATEST(
                           CURRENT_TIMESTAMP - INTERVAL '15 minutes',
                           COALESCE((SELECT MAX(s.created_at)
                                       FROM @krug@.audit_log s
                                      WHERE s.action_code='LOGIN_SUCCEEDED'
                                        AND lower(s.details->>'email')=lower(?)),
                                    CURRENT_TIMESTAMP - INTERVAL '15 minutes'))
                    """, Integer.class, email, email);
            if (recentFailures != null && recentFailures >= 5)
                throw new UsernameNotFoundException("Вход временно ограничен после серии неудачных попыток");

            List<User> found = jdbc.query("""
                    SELECT id, email, password_hash FROM @krug@.participants
                    WHERE lower(email)=lower(?) AND status='ACTIVE' AND email_verified=TRUE
                    """, (rs, rowNum) -> {
                List<SimpleGrantedAuthority> authorities = jdbc.query("""
                        SELECT r.code FROM @krug@.participant_roles pr JOIN @krug@.roles r ON r.id=pr.role_id
                        WHERE pr.participant_id=?
                        """, (roles, index) -> new SimpleGrantedAuthority(roles.getString(1)), rs.getLong("id"));
                return new User(rs.getString("email"), rs.getString("password_hash"), authorities);
            }, email);
            if (found.isEmpty()) throw new UsernameNotFoundException("Учетная запись не найдена");
            return found.get(0);
        };
    }

    @Bean
    PasswordEncoder passwordEncoder() { return new BCryptPasswordEncoder(); }

    @Bean
    SecurityFilterChain securityFilterChain(HttpSecurity http, KrugJdbc jdbc,
            @Value("${krug.security.csrf-cookie-name:XSRF-TOKEN}") String csrfCookieName) throws Exception {
        AuthenticationFailureHandler failureHandler = (request, response, exception) -> {
            String email = request.getParameter("username");
            String normalizedEmail = email == null ? "" : email.trim().toLowerCase(java.util.Locale.ROOT);
            jdbc.update("""
                    INSERT INTO @krug@.audit_log(action_code,entity_type,result,details,request_id)
                    VALUES ('LOGIN_FAILED','authentication','FAILURE',
                            jsonb_build_object('email',?,'remote_addr',?),gen_random_uuid())
                    """, normalizedEmail, request.getRemoteAddr());
            Integer failures = jdbc.queryForObject("""
                    SELECT COUNT(*)::INTEGER FROM @krug@.audit_log
                     WHERE action_code='LOGIN_FAILED'
                       AND lower(details->>'email')=lower(?)
                       AND created_at > GREATEST(
                           CURRENT_TIMESTAMP - INTERVAL '15 minutes',
                           COALESCE((SELECT MAX(created_at) FROM @krug@.audit_log
                                      WHERE action_code='LOGIN_SUCCEEDED'
                                        AND lower(details->>'email')=lower(?)),
                                    CURRENT_TIMESTAMP - INTERVAL '15 minutes'))
                    """, Integer.class, normalizedEmail, normalizedEmail);
            response.sendRedirect(request.getContextPath()+"/login?" + (failures != null && failures >= 5 ? "locked" : "error"));
        };
        AuthenticationSuccessHandler successHandler = (request, response, authentication) -> {
            String email = authentication.getName().trim().toLowerCase(java.util.Locale.ROOT);
            jdbc.update("""
                    INSERT INTO @krug@.audit_log(action_code,entity_type,result,details,request_id)
                    VALUES ('LOGIN_SUCCEEDED','authentication','SUCCESS',
                            jsonb_build_object('email',?,'remote_addr',?),gen_random_uuid())
                    """, email, request.getRemoteAddr());
            response.sendRedirect(request.getContextPath()+"/");
        };
        var csrfHandler = new org.springframework.security.web.csrf.CsrfTokenRequestAttributeHandler();
        var csrfRepository=org.springframework.security.web.csrf.CookieCsrfTokenRepository.withHttpOnlyFalse();
        csrfRepository.setCookieName(csrfCookieName);
        return http.csrf(csrf -> csrf
                        .csrfTokenRepository(csrfRepository)
                        .csrfTokenRequestHandler(csrfHandler))
                .httpBasic(org.springframework.security.config.Customizer.withDefaults())
                .authorizeHttpRequests(auth -> auth
                        .requestMatchers("/api/auth/csrf", "/api/auth/register", "/api/auth/resend",
                                "/v3/api-docs/**", "/swagger-ui/**", "/swagger-ui.html", "/assets/**").permitAll()
                        .requestMatchers("/login", "/register", "/register/resend", "/verify", "/css/**", "/actuator/health").permitAll()
                        .anyRequest().authenticated())
                .formLogin(form -> form.loginPage("/login").successHandler(successHandler)
                        .failureHandler(failureHandler).permitAll())
                .logout(logout -> logout.logoutSuccessUrl("/login?logout"))
                .build();
    }
}
