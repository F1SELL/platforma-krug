package ru.itmo.krug.api;

import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import java.io.IOException;
import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.security.core.Authentication;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import ru.itmo.krug.security.CurrentParticipant;
import ru.itmo.krug.service.CatalogService;
import ru.itmo.krug.service.CatalogService.Condition;
import ru.itmo.krug.service.CatalogService.Sort;
import ru.itmo.krug.service.MediaService;

@Validated
@RestController
@RequestMapping("/api")
@Tag(name="UC-01 Каталог и желания")
class CatalogApi {
    private final CatalogService catalog;
    private final CurrentParticipant participant;
    private final MediaService media;

    CatalogApi(CatalogService catalog, CurrentParticipant participant, MediaService media) {
        this.catalog=catalog;
        this.participant=participant;
        this.media=media;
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
    record Interest(@Min(1) int categoryId,@Positive Long targetItemId,Condition desiredCondition) {}
    record Choice(@Positive int categoryId,@Positive long targetItemId) {}
    record WishSelection(@NotEmpty @Size(max=5) List<@NotNull @Valid Choice> wishes) {}
    record Publication(@Min(1) int categoryId,@NotBlank @Size(max=200) String title,@NotBlank @Size(max=4000) String description,
                       @NotNull Condition condition,@NotNull @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal declaredValue,
                       @Size(max=5) List<@NotNull @Valid Interest> wishes,Boolean openToOffers) {}
    record Availability(@NotNull Boolean enabled) {}

    @GetMapping("/categories")
    List<Map<String,Object>> categories() { return catalog.categories(); }

    @GetMapping("/pickup-points")
    List<Map<String,Object>> pickupPoints() { return catalog.points(); }

    @GetMapping("/items")
    @Operation(summary="Каталог (до 50 карточек), собственные карточки или очередь модерации")
    List<Map<String,Object>> items(Authentication a,@RequestParam(required=false) Long categoryId,
                                  @RequestParam(defaultValue="") @Size(max=150) String query,
                                  @RequestParam(defaultValue="false") boolean mine,
                                  @RequestParam(defaultValue="false") boolean pending,
                                  @RequestParam(defaultValue="0") @Min(0) int offset,
                                  @RequestParam(required=false) @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal minValue,
                                  @RequestParam(required=false) @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal maxValue,
                                  @RequestParam(required=false) Condition condition,
                                  @RequestParam(defaultValue="RELEVANCE") Sort sort) {
        return catalog.search(participant.get(a),categoryId,query,mine,pending,false,offset,minValue,maxValue,condition,sort).items();
    }

    @GetMapping("/items/search")
    @Operation(summary="Поиск по названию и описанию с фильтрами, сортировкой и общим числом результатов",
               description="Категория включает подкатегории. Размер страницы 50. Сортировка RELEVANCE без поисковой строки соответствует NEWEST.")
    CatalogService.Page search(Authentication a,@RequestParam(required=false) Long categoryId,
                               @RequestParam(defaultValue="") @Size(max=150) String query,
                               @RequestParam(defaultValue="false") boolean mine,
                               @RequestParam(defaultValue="false") boolean pending,
                               @RequestParam(defaultValue="false") boolean excludeMine,
                               @RequestParam(defaultValue="0") @Min(0) int offset,
                               @RequestParam(required=false) @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal minValue,
                               @RequestParam(required=false) @PositiveOrZero @Digits(integer=10,fraction=2) BigDecimal maxValue,
                               @RequestParam(required=false) Condition condition,
                               @RequestParam(defaultValue="RELEVANCE") Sort sort) {
        return catalog.search(participant.get(a),categoryId,query,mine,pending,excludeMine,offset,minValue,maxValue,condition,sort);
    }

    @GetMapping("/items/{id}")
    @Operation(summary="Карточка, фотографии и доступные владельцу желания")
    Map<String,Object> item(Authentication a,@PathVariable long id) { return catalog.detail(participant.get(a),id); }

    @PostMapping("/items")
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> create(Authentication a,@Valid @RequestBody Card b) {
        return Map.of("id",catalog.create(participant.get(a),b.categoryId(),b.title(),b.description(),b.condition(),b.declaredValue()));
    }

    @PostMapping(value="/items/publish",consumes=MediaType.MULTIPART_FORM_DATA_VALUE)
    @ResponseStatus(HttpStatus.CREATED)
    @Operation(summary="Создать и отправить карточку на модерацию вместе с фотографиями и желаниями",
               description="Часть card — JSON, files — одно или несколько изображений PNG, JPEG, WebP. Карточка и все вложения сохраняются в одной транзакции. Минимум одно фото, файл до 8 МБ, запрос до 9 МБ.")
    Map<String,Long> publish(Authentication a,@Valid @RequestPart("card") Publication b,
                             @RequestPart("files") List<MultipartFile> files) throws IOException {
        List<CatalogService.Interest> wishes=b.wishes()==null ? List.of() : b.wishes().stream()
                .map(w->new CatalogService.Interest(w.categoryId(),w.targetItemId(),w.desiredCondition())).toList();
        long id=media.publish(participant.get(a),b.categoryId(),b.title(),b.description(),b.condition(),
                b.declaredValue(),wishes,!Boolean.FALSE.equals(b.openToOffers()),files);
        return Map.of("id",id);
    }

    @PostMapping("/items/{id}/submit")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Operation(summary="Отправить черновик с одной или несколькими фотографиями на модерацию")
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
    @Operation(summary="Добавить явное желание",
               description="Укажите categoryId для любой вещи категории или дополнительно targetItemId для конкретной вещи. "
                       + "Повтор активного точного желания с теми же условиями возвращает его ID. "
                       + "Желаемое состояние влияет на приоритет. Границы оценки, город и компенсация сохранены для совместимости.")
    Map<String,Long> wish(Authentication a,@PathVariable long id,@Valid @RequestBody Wish b) {
        return Map.of("id",catalog.wish(participant.get(a),id,b.categoryId(),b.targetItemId(),b.desiredCondition(),
                b.minValue(),b.maxValue(),b.city(),b.acceptsPoints()));
    }

    @PostMapping("/items/{id}/wishes/selection")
    @ResponseStatus(HttpStatus.CREATED)
    @Operation(summary="Сохранить выбор встречных вещей",
               description="От одной до пяти конкретных целей в одной транзакции. При ошибке любой цели откатывается весь "
                       + "запрос. Повторный выбор возвращает прежние ID. Подбор получает изменения после фиксации.")
    Map<String,List<Long>> selectWishes(Authentication a,@PathVariable long id,@Valid @RequestBody WishSelection b) {
        var choices=b.wishes().stream().map(w -> new CatalogService.Interest(w.categoryId(),w.targetItemId(),null)).toList();
        return Map.of("ids",catalog.selectWishes(participant.get(a),id,choices));
    }

    @PutMapping("/items/{id}/wishes/{wishId}")
    @Operation(summary="Заменить активное явное желание",
               description="Даже при тех же условиях создаёт желание с новым ID и временем, а прежнее переводит в CANCELLED "
                       + "в той же транзакции. Позволяет снова участвовать в подборе прежнего круга после отказа или просрочки.")
    Map<String,Long> replaceWish(Authentication a,@PathVariable long id,@PathVariable long wishId,@Valid @RequestBody Wish b) {
        return Map.of("id",catalog.replaceWish(participant.get(a),id,wishId,b.categoryId(),b.targetItemId(),b.desiredCondition(),
                b.minValue(),b.maxValue(),b.city(),b.acceptsPoints()));
    }

    @DeleteMapping("/items/{id}/wishes/{wishId}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void cancelWish(Authentication a,@PathVariable long id,@PathVariable long wishId) {
        catalog.cancelWish(participant.get(a),id,wishId);
    }

    @PutMapping("/items/{id}/open-to-offers")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Operation(summary="Включить или отключить показ вариантов при отсутствии явных желаний",
               description="Открытость позволяет увидеть варианты в карточке. Для резерва добавьте подходящее желание.")
    void openToOffers(Authentication a,@PathVariable long id,@Valid @RequestBody Availability b) {
        catalog.openToOffers(participant.get(a),id,b.enabled());
    }
}
