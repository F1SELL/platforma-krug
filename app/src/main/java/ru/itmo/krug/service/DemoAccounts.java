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
                UPDATE @krug@.participants SET password_hash=?
                WHERE id BETWEEN 1 AND 11 AND email=('demo-' || id || '@example.test')
                AND password_hash='seed-no-login'
                """, encoder.encode(password));
    }
}
