package ru.itmo.krug.api;

import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import java.io.IOException;
import java.util.Map;
import org.springframework.http.HttpStatus;
import org.springframework.http.CacheControl;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import ru.itmo.krug.security.CurrentParticipant;
import ru.itmo.krug.service.MediaService;
import ru.itmo.krug.service.MediaService.Target;

@RestController
@RequestMapping("/api")
@Tag(name="Фотографии и доказательства")
class MediaApi {
    private final MediaService media;
    private final CurrentParticipant participant;

    MediaApi(MediaService media,CurrentParticipant participant) {
        this.media=media;
        this.participant=participant;
    }

    @PostMapping(value="/items/{id}/photos",consumes=MediaType.MULTIPART_FORM_DATA_VALUE)
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> item(Authentication a,@PathVariable long id,@RequestPart MultipartFile file) throws IOException {
        return Map.of("id",media.add(participant.get(a),Target.ITEM,id,file));
    }

    @PostMapping(value="/transfers/{id}/photos",consumes=MediaType.MULTIPART_FORM_DATA_VALUE)
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> transfer(Authentication a,@PathVariable long id,@RequestPart MultipartFile file) throws IOException {
        return Map.of("id",media.add(participant.get(a),Target.ACCEPTANCE,id,file));
    }

    @PostMapping(value="/disputes/{id}/photos",consumes=MediaType.MULTIPART_FORM_DATA_VALUE)
    @ResponseStatus(HttpStatus.CREATED)
    Map<String,Long> dispute(Authentication a,@PathVariable long id,@RequestPart MultipartFile file) throws IOException {
        return Map.of("id",media.add(participant.get(a),Target.EVIDENCE,id,file));
    }

    @GetMapping("/photos/{id}")
    @Operation(summary="Получить изображение при наличии доступа к карточке, передаче или спору")
    ResponseEntity<byte[]> photo(Authentication a,@PathVariable long id) {
        MediaService.Photo photo=media.read(participant.get(a),id);
        return ResponseEntity.ok().contentType(MediaType.parseMediaType(photo.mediaType()))
                .cacheControl(CacheControl.noStore()).header("X-Content-Type-Options","nosniff").body(photo.content());
    }
}
