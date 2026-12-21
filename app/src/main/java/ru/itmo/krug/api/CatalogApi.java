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
import ru.itmo.krug.service.CatalogService;
import ru.itmo.krug.service.CatalogService.Condition;

@Validated
@RestController
@RequestMapping("/api")
@Tag(name="UC-01 Каталог и желания")
class CatalogApi {
    private final CatalogService catalog;
    private final CurrentParticipant participant;

    CatalogApi(CatalogService catalog, CurrentParticipant participant) {
        this.catalog=catalog;
        this.participant=participant;
    }

    record Card(@Min(1) int categoryId, @NotBlank @Size(max=200) String title,@NotBlank @Size(max=4000) String description,
                @NotNull Condition condition,@NotNull @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal declaredValue) {}
    record Revision(@Size(min=1,max=200) String title,@Size(min=1,max=4000) String description,Condition condition,
                    @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal declaredValue) {}
    record Review(@NotNull Boolean approved, @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal value,@Size(max=2000) String note) {}
    record Wish(@Min(1) int categoryId,@Positive Long targetItemId,Condition desiredCondition,
                @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal minValue,
                @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal maxValue,
                @Size(max=120) String city,boolean acceptsPoints) {}

    @GetMapping("/categories")
    List<Map<String,Object>> categories() { return catalog.categories(); }

    @GetMapping("/pickup-points")
    List<Map<String,Object>> pickupPoints() { return catalog.points(); }

    @GetMapping("/items")
    List<Map<String,Object>> items(Authentication a,@RequestParam(required=false) Long categoryId,
                                  @RequestParam(defaultValue="") @Size(max=150) String query,
                                  @RequestParam(defaultValue="false") boolean mine,
                                  @RequestParam(defaultValue="false") boolean pending,
                                  @RequestParam(defaultValue="0") @Min(0) int offset) {
        return catalog.list(participant.get(a),categoryId,query,mine,pending,offset);
    }

    @GetMapping("/items/{id}")
    Map<String,Object> item(Authentication a,@PathVariable long id) { return catalog.detail(participant.get(a),id); }

    @PostMapping("/items")
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> create(Authentication a,@Valid @RequestBody Card b) {
        return Map.of("id",catalog.create(participant.get(a),b.categoryId(),b.title(),b.description(),b.condition(),b.declaredValue()));
    }

    @PostMapping("/items/{id}/submit")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void submit(Authentication a,@PathVariable long id,@Valid @RequestBody(required=false) Revision b) {
        Revision revision=b==null?new Revision(null,null,null,null):b;
        catalog.submit(participant.get(a),id,revision.title(),revision.description(),revision.condition(),revision.declaredValue());
    }

    @PostMapping("/items/{id}/moderation")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void moderate(Authentication a,@PathVariable long id,@Valid @RequestBody Review b) {
        catalog.moderate(participant.get(a),id,b.approved(),b.value(),b.note());
    }

    @PostMapping("/items/{id}/wishes")
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> wish(Authentication a,@PathVariable long id,@Valid @RequestBody Wish b) {
        return Map.of("id",catalog.wish(participant.get(a),id,b.categoryId(),b.targetItemId(),b.desiredCondition(),
                b.minValue(),b.maxValue(),b.city(),b.acceptsPoints()));
    }

    @DeleteMapping("/items/{id}/wishes/{wishId}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void cancelWish(Authentication a,@PathVariable long id,@PathVariable long wishId) {
        catalog.cancelWish(participant.get(a),id,wishId);
    }
}
