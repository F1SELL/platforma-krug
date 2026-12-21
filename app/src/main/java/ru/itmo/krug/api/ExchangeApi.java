package ru.itmo.krug.api;

import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import jakarta.validation.Valid;
import jakarta.validation.constraints.DecimalMax;
import jakarta.validation.constraints.DecimalMin;
import jakarta.validation.constraints.Digits;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotNull;
import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import org.springframework.http.HttpStatus;
import org.springframework.security.core.Authentication;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.*;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant;
import ru.itmo.krug.service.ExchangeService;

@Validated
@RestController
@RequestMapping("/api/exchanges")
@Tag(name="UC-01 Согласование и UC-04 Закрытие")
class ExchangeApi {
    private final ExchangeService service;
    private final CurrentParticipant participant;
    ExchangeApi(ExchangeService service, CurrentParticipant participant) {
        this.service=service;
        this.participant=participant;
    }

    record Search(@NotNull @DecimalMin("0") @DecimalMax("9999999999.99") @Digits(integer=10,fraction=2) BigDecimal tolerance,
                  @Min(2) @Max(8) Integer maxItems,
                  @Min(1) @Max(720) Integer confirmationHours) {
        int max() { return maxItems == null ? 5 : maxItems; }
        int hours() { return confirmationHours == null ? 24 : confirmationHours; }
    }
    record Answer(@NotNull Boolean accepted) {}
    record Proposal(Long chainId) {}
    record Cancellation(@jakarta.validation.constraints.NotBlank @jakarta.validation.constraints.Size(max=1000) String reason) {}

    @GetMapping
    @Operation(summary="Список доступных пользователю цепочек")
    List<Map<String,Object>> list(Authentication a, @RequestParam(defaultValue="0") @Min(0) int offset) {
        return service.list(participant.get(a),offset);
    }

    @GetMapping("/reminders")
    @Operation(summary="Показать ожидающие согласия и выдачи в личном кабинете")
    Map<String,Object> reminders(Authentication a) { return service.reminders(participant.get(a)); }

    @GetMapping("/{id}")
    @Operation(summary="Звенья, согласия, передачи и история цепочки")
    Map<String,Object> details(Authentication a, @PathVariable long id) {
        return service.details(participant.get(a),id);
    }

    @PostMapping("/candidates/{itemId}")
    @Operation(summary="Обновить возможные звенья функцией refresh_exchange_candidates")
    ExchangeStore.Candidates refresh(Authentication a,@PathVariable long itemId,@Valid @RequestBody Search body) {
        return service.refresh(participant.get(a),itemId,body.tolerance());
    }

    @GetMapping("/cycles/{itemId}")
    @Operation(summary="Найти циклы функцией find_exchange_cycles")
    List<ExchangeStore.Cycle> cycles(Authentication a,@PathVariable long itemId,
                                    @RequestParam(defaultValue="20") @DecimalMin("0") @Digits(integer=10,fraction=2) BigDecimal tolerance,
                                    @RequestParam(defaultValue="5") @Min(2) @Max(8) int maxItems) {
        return service.cycles(participant.get(a),itemId,tolerance,maxItems);
    }

    @PostMapping("/proposals/{itemId}")
    @Operation(summary="Создать предложение с резервами функцией propose_exchange")
    Proposal propose(Authentication a,@PathVariable long itemId,@Valid @RequestBody Search body) {
        return new Proposal(service.propose(participant.get(a),itemId,body.tolerance(),body.max(),body.hours()));
    }

    @PostMapping("/{id}/decision")
    @Operation(summary="Согласие или отказ через record_exchange_decision")
    ExchangeStore.Decision decide(Authentication a,@PathVariable long id,@Valid @RequestBody Answer body) {
        return service.decide(participant.get(a),id,body.accepted());
    }

    @PostMapping("/expire")
    @Operation(summary="UC-03. Отменить просроченные предложения через expire_exchange_offers")
    List<ExchangeStore.Expired> expire(Authentication a,@RequestParam(defaultValue="100") @Min(1) @Max(1000) int limit) {
        return service.expire(participant.get(a),limit);
    }

    @PostMapping("/{id}/cancel")
    @Operation(summary="UC-03. Отменить цепочку или открыть возвраты принятых вещей")
    Map<String,Boolean> cancel(Authentication a,@PathVariable long id,@Valid @RequestBody Cancellation body) {
        return Map.of("completed",service.cancel(participant.get(a),id,body.reason().trim()));
    }

    @PostMapping("/{id}/complete")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Operation(summary="Выполнить расчётное закрытие процедурой complete_exchange")
    void complete(Authentication a,@PathVariable long id) {
        service.complete(participant.get(a),id);
    }
}
