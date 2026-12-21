package ru.itmo.krug;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import ru.itmo.krug.service.MatchingSettings;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@SpringBootApplication
@EnableScheduling
@EnableConfigurationProperties(MatchingSettings.class)
public class KrugApplication {
    public static void main(String[] args) {
        SpringApplication.run(KrugApplication.class, args);
    }
}
