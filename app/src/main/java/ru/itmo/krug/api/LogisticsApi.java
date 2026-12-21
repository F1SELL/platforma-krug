package ru.itmo.krug.api;

import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.Map;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.Authentication;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.*;
import ru.itmo.krug.security.CurrentParticipant;
import ru.itmo.krug.service.CatalogService.Condition;
import ru.itmo.krug.service.LogisticsService;

@Validated
@RestController
@RequestMapping("/api")
@Tag(name="UC-02 Приёмка, перевозка и выдача")
class LogisticsApi {
    private final LogisticsService service;
    private final CurrentParticipant participant;
    LogisticsApi(LogisticsService service, CurrentParticipant participant) {
        this.service=service;
        this.participant=participant;
    }

    record Intake(@NotNull Condition condition,@NotNull Boolean accepted,@Size(max=2000) String note) {}
    record Shipment(@Positive int origin,@Positive int destination,OffsetDateTime plannedAt,
                    @NotEmpty @Size(max=50) List<@NotNull @Positive Long> transferIds) {}
    record Movement(@NotNull LogisticsService.ShipmentStatus status,@Size(max=2000) String reason) {}
    record Return(@jakarta.validation.constraints.NotBlank @Size(max=2000) String note) {}
    record Handover(@Pattern(regexp="\\d{8}") @NotNull String code,@NotNull Boolean accepted,@Size(max=2000) String reason) {}

    @GetMapping("/transfers")
    @Operation(summary="Мои передачи и очередь по пунктам",
               description="Для сотрудников mine=false открывает общую очередь. При dispatch=true задайте пункт отправления pointId и назначения destinationId. В ответе будут принятые вещи, доступные для планирования рейса.")
    List<Map<String,Object>> queue(Authentication a,@RequestParam(required=false) Integer pointId,
                                  @RequestParam(required=false) String status,@RequestParam(defaultValue="0") @Min(0) int offset,
                                  @RequestParam(defaultValue="false") boolean mine,
                                  @RequestParam(defaultValue="false") boolean dispatch,
                                  @RequestParam(required=false) Integer destinationId) {
        return service.queue(participant.get(a),pointId,status,offset,mine,dispatch,destinationId);
    }

    @GetMapping("/transfers/{id}")
    Map<String,Object> details(Authentication a,@PathVariable long id) {
        return service.details(participant.get(a),id);
    }

    @PostMapping("/transfers/{id}/intake")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Operation(summary="Оформить акт процедурой record_transfer_intake")
    void intake(Authentication a,@PathVariable long id,@Valid @RequestBody Intake b) {
        service.intake(participant.get(a),id,b.condition(),b.accepted(),b.note());
    }

    @PostMapping("/transfers/{id}/return")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Operation(summary="UC-03. Зафиксировать возврат вещи отправителю")
    void returned(Authentication a,@PathVariable long id,@Valid @RequestBody Return body) {
        service.returnItem(participant.get(a),id,body.note().trim());
    }

    @PostMapping("/transfers/{id}/code")
    LogisticsService.PickupCode code(Authentication a,@PathVariable long id) {
        return service.code(participant.get(a),id);
    }

    @PostMapping("/transfers/{id}/handover")
    ResponseEntity<LogisticsService.HandoverResult> issue(Authentication a,@PathVariable long id,@Valid @RequestBody Handover b) {
        var result=service.handover(participant.get(a),id,b.code(),b.accepted(),b.reason());
        return ResponseEntity.status(result.accepted() || result.disputeId()!=null?HttpStatus.OK:HttpStatus.UNPROCESSABLE_ENTITY)
                .body(result);
    }

    @GetMapping("/shipments")
    List<Map<String,Object>> shipments(Authentication a,@RequestParam(defaultValue="0") @Min(0) int offset) {
        return service.shipments(participant.get(a),offset);
    }

    @PostMapping("/shipments")
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> plan(Authentication a,@Valid @RequestBody Shipment b) {
        return Map.of("id",service.plan(participant.get(a),b.origin(),b.destination(),b.plannedAt(),b.transferIds()));
    }

    @PostMapping("/shipments/{id}/status")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void status(Authentication a,@PathVariable long id,@Valid @RequestBody Movement b) {
        service.move(participant.get(a),id,b.status(),b.reason());
    }
}
