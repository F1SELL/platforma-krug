package ru.itmo.krug.api;

import io.swagger.v3.oas.annotations.tags.Tag;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import org.springframework.http.HttpStatus;
import org.springframework.security.core.Authentication;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.*;
import ru.itmo.krug.security.CurrentParticipant;
import ru.itmo.krug.service.DisputeService;

@Validated
@RestController
@RequestMapping("/api/disputes")
@Tag(name="UC-03 Срывы, споры и апелляции")
class DisputeApi {
    private final DisputeService service;
    private final CurrentParticipant participant;
    DisputeApi(DisputeService service, CurrentParticipant participant) {
        this.service=service;
        this.participant=participant;
    }

    record Claim(@Positive long chainId,@Positive Long transferId,@NotNull DisputeService.ClaimType type,
                 @NotBlank @Size(max=200) String reason,@Size(max=4000) String description) {}
    record Assignment(@Positive Integer arbiterId) {}
    record Resolution(@NotNull DisputeService.Outcome outcome,@NotBlank @Size(max=4000) String explanation,
                      @Positive @Digits(integer=10,fraction=2) BigDecimal compensation) {}
    record Appeal(@NotBlank @Size(max=200) String reason,@Size(max=4000) String description) {}
    record Ballot(@NotNull DisputeService.Vote decision,@Size(max=2000) String note) {}

    @GetMapping
    List<Map<String,Object>> list(Authentication a,@RequestParam(defaultValue="0") @Min(0) int offset) {
        return service.list(participant.get(a),offset);
    }

    @GetMapping("/{id}")
    Map<String,Object> details(Authentication a,@PathVariable long id) {
        return service.detail(participant.get(a),id);
    }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> open(Authentication a,@Valid @RequestBody Claim b) {
        return Map.of("id",service.open(participant.get(a),b.chainId(),b.transferId(),b.type(),b.reason(),b.description()));
    }

    @PostMapping("/{id}/assign")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void assign(Authentication a,@PathVariable long id,@Valid @RequestBody(required=false) Assignment b) {
        service.assign(participant.get(a),id,b==null?null:b.arbiterId());
    }

    @PostMapping("/{id}/resolve")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void resolve(Authentication a,@PathVariable long id,@Valid @RequestBody Resolution b) {
        service.resolve(participant.get(a),id,b.outcome(),b.explanation(),b.compensation());
    }

    @PostMapping("/{id}/appeal")
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> appeal(Authentication a,@PathVariable long id,@Valid @RequestBody Appeal b) {
        return Map.of("id",service.appeal(participant.get(a),id,b.reason(),b.description()));
    }

    @PostMapping("/{id}/votes")
    Map<String,Object> vote(Authentication a,@PathVariable long id,@Valid @RequestBody Ballot b) {
        return service.vote(participant.get(a),id,b.decision(),b.note());
    }

    @PostMapping("/{id}/settle")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void settle(Authentication a,@PathVariable long id) {
        service.settle(participant.get(a),id);
    }
}
