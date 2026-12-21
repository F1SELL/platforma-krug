package ru.itmo.krug;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@SpringBootApplication
@EnableScheduling
public class KrugApplication {
    public static void main(String[] args) {
        SpringApplication.run(KrugApplication.class, args);
    }
}
