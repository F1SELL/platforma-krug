package ru.itmo.krug.api;

import io.swagger.v3.oas.annotations.tags.Tag;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import java.math.BigDecimal;
import java.util.Map;
import java.util.UUID;
import org.springframework.security.core.Authentication;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.*;
import ru.itmo.krug.security.CurrentParticipant;
import ru.itmo.krug.service.AccountingService;

@Validated
@RestController
@RequestMapping("/api")
@Tag(name="UC-04 Расчёты и сверка")
class AccountingApi {
    private final AccountingService service;
    private final CurrentParticipant participant;
    AccountingApi(AccountingService service, CurrentParticipant participant) {
        this.service=service;
        this.participant=participant;
    }

    record FundDeposit(@Positive int contributorId,@NotNull @Positive @Digits(integer=10,fraction=2) BigDecimal amount,
                       @NotNull UUID operationId) {}

    @GetMapping("/account")
    Map<String,Object> account(Authentication a,@RequestParam(defaultValue="false") boolean fund,
                               @RequestParam(defaultValue="0") @Min(0) int offset) {
        return service.account(participant.get(a),fund,offset);
    }

    @PostMapping("/account/fund/deposits")
    Map<String,UUID> fund(Authentication a,@Valid @RequestBody FundDeposit b) {
        return Map.of("operationId",service.fund(participant.get(a),b.contributorId(),b.amount(),b.operationId()));
    }

    @PostMapping("/transfers/{id}/storage-payment")
    Map<String,UUID> storage(Authentication a,@PathVariable long id) {
        return Map.of("operationId",service.payStorage(participant.get(a),id));
    }

    @PostMapping("/admin/reconciliation")
    Map<String,Object> reconcile(Authentication a) { return service.reconcile(participant.get(a)); }
}
