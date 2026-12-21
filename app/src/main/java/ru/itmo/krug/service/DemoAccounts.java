package ru.itmo.krug.service;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.context.annotation.Profile;
import ru.itmo.krug.repository.KrugJdbc;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;

@Profile("local-demo")
@Component
class DemoAccounts implements ApplicationRunner {
    private final KrugJdbc jdbc;
    private final PasswordEncoder encoder;
    private final String password;

    DemoAccounts(KrugJdbc jdbc, PasswordEncoder encoder,
                 @Value("${krug.demo-password}") String password) {
        this.jdbc = jdbc;
        this.encoder = encoder;
        this.password = password;
    }

    @Override
    public void run(ApplicationArguments args) {
        if (password.length() < 12) throw new IllegalStateException("Демонстрационный пароль должен содержать минимум 12 символов");
        jdbc.update("""
                UPDATE @krug@.participants u SET password_hash=?
                WHERE u.email=('demo-' || u.id || '@example.test') AND u.password_hash='seed-no-login'
                AND (u.id BETWEEN 1 AND 11 OR (u.id BETWEEN 12 AND 26 AND EXISTS (
                    SELECT 1 FROM @krug@.items i JOIN @krug@.photos p ON p.item_id=i.id
                    WHERE i.owner_id=u.id AND (i.id BETWEEN 1010 AND 1019 OR i.id BETWEEN 1029 AND 1033)
                      AND p.file_name LIKE 'demo-catalog-%'
                )))
                """, encoder.encode(password));
    }
}
