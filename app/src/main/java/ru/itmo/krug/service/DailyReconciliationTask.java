package ru.itmo.krug.service;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

@org.springframework.context.annotation.Profile("legacy-schema")
@Component
public class DailyReconciliationTask {
    private static final Logger log=LoggerFactory.getLogger(DailyReconciliationTask.class);
    private final JdbcTemplate jdbc;

    public DailyReconciliationTask(JdbcTemplate jdbc) { this.jdbc=jdbc; }

    @Scheduled(cron="${krug.reconciliation.cron:0 0 2 * * *}",zone="Europe/Moscow")
    public void runDaily() {
        try {
            jdbc.execute("CALL run_daily_reconciliation()");
            log.info("Ежедневная сверка резервов и проводок выполнена");
        } catch(RuntimeException exception) {
            log.error("Ежедневная сверка не выполнена",exception);
        }
    }
}
