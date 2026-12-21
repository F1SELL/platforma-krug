package ru.itmo.krug.service;

import static ru.itmo.krug.service.ExchangeService.*;
import static ru.itmo.krug.service.LogisticsService.num;

import java.io.IOException;
import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.Map;
import java.util.List;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.multipart.MultipartFile;
import ru.itmo.krug.repository.ExchangeStore;
import ru.itmo.krug.security.CurrentParticipant.Actor;

@Service
public class MediaService {
    private static final byte[] PNG = {(byte)137,80,78,71,13,10,26,10};
    private final ExchangeStore store;
    private final CatalogService catalog;
    private final LogisticsService logistics;
    private final ExchangeService exchanges;
    private final DisputeService disputes;

    public MediaService(ExchangeStore store,CatalogService catalog,LogisticsService logistics,ExchangeService exchanges,DisputeService disputes) {
        this.store=store; this.catalog=catalog; this.logistics=logistics; this.exchanges=exchanges; this.disputes=disputes;
    }

    public enum Target { ITEM, ACCEPTANCE, EVIDENCE }
    public record Photo(String mediaType,String fileName,byte[] content) {}

    @Transactional(rollbackFor=IOException.class)
    public long publish(Actor actor,int category,String title,String description,CatalogService.Condition condition,
                        BigDecimal value,List<CatalogService.Interest> wishes,boolean openToOffers,
                        List<MultipartFile> files) throws IOException {
        if (files.isEmpty()) throw new IllegalArgumentException("Добавьте хотя бы одну фотографию");
        long id=catalog.create(actor,category,title,description,condition,value);
        for (MultipartFile file:files) add(actor,Target.ITEM,id,file);
        if (!openToOffers) catalog.openToOffers(actor,id,false);
        for (CatalogService.Interest wish:wishes) {
            catalog.wish(actor,id,wish.categoryId(),wish.targetItemId(),wish.desiredCondition(),null,null,null,false);
        }
        catalog.submit(actor,id,null,null,null,null);
        return id;
    }

    @Transactional(rollbackFor=IOException.class)
    public long add(Actor actor,Target target,long id,MultipartFile file) throws IOException {
        Long item=null;
        Long transfer=null;
        Long disputeId=null;
        switch (target) {
            case ITEM -> {
                if (!"DRAFT".equals(catalog.lockOwned(actor,id).get("availability_status")))
                    throw conflict("Фотографии меняются в черновике");
                item=id;
            }
            case ACCEPTANCE -> {
                actor.require("OPERATOR");
                logistics.locked(id);
                transfer=id;
            }
            case EVIDENCE -> {
                Map<String,Object> dispute=disputes.find(id);
                exchanges.lockChain(num(dispute,"chain_id"));
                dispute=disputes.find(id);
                disputes.requireAccess(actor,dispute);
                if (!java.util.List.of("OPEN","IN_REVIEW").contains(dispute.get("status")))
                    throw conflict("Приложения принимаются пока спор рассматривается");
                disputeId=id;
            }
        }
        if (file.isEmpty() || file.getSize()>8_388_608) throw new IllegalArgumentException("Загрузите изображение до 8 МБ");
        byte[] bytes=file.getBytes();
        String mime=type(bytes);
        String name=file.getOriginalFilename();
        if (name==null || name.isBlank()) name="image";
        name=name.replaceAll("[\\r\\n\\p{Cntrl}/\\\\]", "_");
        if (name.length()>255) throw new IllegalArgumentException("Слишком длинное имя файла");
        Long photo=store.id("""
                INSERT INTO @krug@.photos(item_id,transfer_id,dispute_id,photo_type,file_name,mime_type,size_bytes,content,checksum,uploaded_by)
                VALUES (?,?,?,?,?,?,?,?,?,?) RETURNING id
                """,item,transfer,disputeId,target.name(),name,mime,bytes.length,bytes,sha256(bytes),actor.id());
        store.audit(actor.id(),"PHOTO_ADDED","photos",photo,target.name());
        return photo;
    }

    @Transactional(readOnly=true)
    public Photo read(Actor actor,long id) {
        Map<String,Object> photo=store.row("SELECT item_id,transfer_id,dispute_id,mime_type,file_name FROM @krug@.photos WHERE id=?",id)
                .orElseThrow(ExchangeService::missing);
        if (photo.get("item_id")!=null) catalog.readableItem(actor,num(photo,"item_id"));
        if (photo.get("transfer_id")!=null) exchanges.requireAccess(actor,num(logistics.find(num(photo,"transfer_id")),"chain_id"));
        if (photo.get("dispute_id")!=null) disputes.requireAccess(actor,disputes.find(num(photo,"dispute_id")));
        return new Photo((String)photo.get("mime_type"),(String)photo.get("file_name"),store.content(id));
    }

    private String type(byte[] b) {
        if (b.length>=8 && Arrays.equals(b,0,8,PNG,0,8)) return "image/png";
        if (b.length>=3 && (b[0]&255)==255 && (b[1]&255)==216 && (b[2]&255)==255) return "image/jpeg";
        if (b.length>=12 && new String(b,0,4,StandardCharsets.US_ASCII).equals("RIFF")
                && new String(b,8,4,StandardCharsets.US_ASCII).equals("WEBP")) return "image/webp";
        throw new IllegalArgumentException("Поддерживаются PNG, JPEG и WebP");
    }

    private String sha256(byte[] b) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(b));
        } catch (java.security.NoSuchAlgorithmException error) {
            throw new IllegalStateException(error);
        }
    }
}
