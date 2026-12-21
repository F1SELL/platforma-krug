package ru.itmo.krug.service;

import jakarta.validation.constraints.*;
import java.math.BigDecimal;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.boot.context.properties.bind.DefaultValue;
import org.springframework.validation.annotation.Validated;

@Validated
@ConfigurationProperties("krug.matching")
public record MatchingSettings(
        @DefaultValue("20") @DecimalMin("0") @Digits(integer=10, fraction=2) BigDecimal tolerance,
        @DefaultValue("6") @Min(2) @Max(8) int maxItems,
        @DefaultValue("24") @Min(1) @Max(720) int confirmationHours) {}
