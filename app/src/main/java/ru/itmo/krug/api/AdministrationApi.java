package ru.itmo.krug.api;

import io.swagger.v3.oas.annotations.tags.Tag;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import java.util.List;
import java.util.Map;
import org.springframework.http.HttpStatus;
import org.springframework.security.core.Authentication;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.*;
import ru.itmo.krug.security.CurrentParticipant;
import ru.itmo.krug.service.AdministrationService;

@Validated
@RestController
@RequestMapping("/api")
@Tag(name="Профиль и администрирование")
class AdministrationApi {
    private final AdministrationService service;
    private final CurrentParticipant participant;
    AdministrationApi(AdministrationService service,CurrentParticipant participant) {
        this.service=service;
        this.participant=participant;
    }

    static class Profile {
        @NotBlank @Size(max=200) public String fullName;
        @Size(max=30) private String phone;
        @Positive private Integer pickupPointId;
        private boolean phonePresent;
        private boolean pointPresent;

        public void setPhone(String value) { phone=value; phonePresent=true; }
        public void setPickupPointId(Integer value) { pickupPointId=value; pointPresent=true; }
    }
    record RoleChange(@NotNull Boolean assigned) {}
    record AccountStatus(@NotNull AdministrationService.Status status,@NotBlank @Size(max=1000) String reason) {}

    @GetMapping("/profile")
    Map<String,Object> profile(Authentication a) { return service.profile(participant.get(a)); }

    @PatchMapping("/profile")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void update(Authentication a,@Valid @RequestBody Profile b) {
        service.update(participant.get(a),b.fullName,b.phone,b.phonePresent,b.pickupPointId,b.pointPresent);
    }

    @GetMapping("/admin/participants")
    List<Map<String,Object>> participants(Authentication a,@RequestParam(defaultValue="") @Size(max=120) String query,
                                         @RequestParam(defaultValue="0") @Min(0) int offset) {
        return service.participants(participant.get(a),query,offset);
    }

    @PutMapping("/admin/participants/{id}/roles/{role}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void role(Authentication a,@PathVariable int id,@PathVariable AdministrationService.Role role,@Valid @RequestBody RoleChange b) {
        service.role(participant.get(a),id,role,b.assigned());
    }

    @PutMapping("/admin/participants/{id}/status")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void status(Authentication a,@PathVariable int id,@Valid @RequestBody AccountStatus b) {
        service.status(participant.get(a),id,b.status(),b.reason());
    }

    record Category(@NotBlank @Size(max=120) String name,@Size(max=2000) String description,@NotNull Boolean active) {}
    record Point(@NotBlank @Size(max=150) String name,@NotBlank @Size(max=2000) String address,
                 @NotBlank @Size(max=120) String city,
                 @NotNull @jakarta.validation.constraints.PositiveOrZero
                 @jakarta.validation.constraints.Digits(integer=8,fraction=2) java.math.BigDecimal dailyFee,
                 @NotNull AdministrationService.PointStatus status) {}

    @GetMapping("/admin/directories")
    Map<String,Object> directories(Authentication a) { return service.directories(participant.get(a)); }

    @PostMapping("/admin/categories")
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> newCategory(Authentication a,@Valid @RequestBody Category body) {
        return Map.of("id",service.category(participant.get(a),null,body.name(),body.description(),body.active()));
    }

    @PutMapping("/admin/categories/{id}")
    Map<String,Long> category(Authentication a,@PathVariable long id,@Valid @RequestBody Category body) {
        return Map.of("id",service.category(participant.get(a),id,body.name(),body.description(),body.active()));
    }

    @PostMapping("/admin/pickup-points")
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> newPoint(Authentication a,@Valid @RequestBody Point body) {
        return Map.of("id",service.point(participant.get(a),null,body.name(),body.address(),body.city(),body.dailyFee(),body.status()));
    }

    @PutMapping("/admin/pickup-points/{id}")
    Map<String,Long> point(Authentication a,@PathVariable long id,@Valid @RequestBody Point body) {
        return Map.of("id",service.point(participant.get(a),id,body.name(),body.address(),body.city(),body.dailyFee(),body.status()));
    }

    @GetMapping("/admin/audit")
    List<Map<String,Object>> audit(Authentication a,@RequestParam(required=false) String entityType,
                                  @RequestParam(required=false) Long entityId,@RequestParam(defaultValue="0") @Min(0) int offset) {
        return service.audit(participant.get(a),entityType,entityId,offset);
    }

    @GetMapping("/admin/risk-signals")
    List<Map<String,Object>> risks(Authentication a) { return service.risks(participant.get(a)); }
}
