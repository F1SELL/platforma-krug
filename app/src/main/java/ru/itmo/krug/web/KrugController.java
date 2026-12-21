package ru.itmo.krug.web;

import jakarta.validation.Valid;
import jakarta.validation.constraints.DecimalMin;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import org.springframework.dao.DataAccessException;
import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.servlet.mvc.support.RedirectAttributes;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.multipart.MultipartFile;
import jakarta.servlet.http.HttpSession;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.core.Authentication;
import ru.itmo.krug.domain.Views;
import ru.itmo.krug.service.KrugService;
import ru.itmo.krug.service.AccountRegistrationService;

import java.math.BigDecimal;

@org.springframework.context.annotation.Profile("legacy-schema")
@Controller
public class KrugController {
    private final KrugService service;
    private final AccountRegistrationService registrationService;

    public KrugController(KrugService service, AccountRegistrationService registrationService) {
        this.service = service;
        this.registrationService = registrationService;
    }

    @ModelAttribute
    public void bindAuthenticatedActor(Authentication authentication, HttpSession session) {
        if (authentication != null && authentication.isAuthenticated()
                && !"anonymousUser".equals(authentication.getName())) {
            long id = service.actorIdByEmail(authentication.getName());
            java.util.Set<String> current = new java.util.HashSet<>(service.roleCodesForParticipant(id));
            java.util.Set<String> authenticated = authentication.getAuthorities().stream()
                    .map(org.springframework.security.core.GrantedAuthority::getAuthority)
                    .collect(java.util.stream.Collectors.toSet());
            if (!current.equals(authenticated))
                throw new AccessDeniedException("Роли изменились. Войдите повторно.");
            session.setAttribute("demoActorId", id);
        }
    }

    @GetMapping("/login")
    public String login() { return "login"; }

    @GetMapping("/register")
    public String registration() { return "register"; }

    @PostMapping("/register")
    public String register(@RequestParam String email, @RequestParam String fullName,
                           @RequestParam(defaultValue = "") String phone, @RequestParam String password,
                           @RequestParam String passwordConfirmation,
                           RedirectAttributes redirect, jakarta.servlet.http.HttpServletRequest request) {
        try {
            if (!password.equals(passwordConfirmation))
                throw new IllegalArgumentException("Пароли не совпадают");
            registrationService.register(email, fullName, phone, password, request.getRemoteAddr());
            redirect.addAttribute("sent", "true");
            return "redirect:/register";
        } catch (IllegalArgumentException exception) {
            redirect.addAttribute("error", exception.getMessage());
            return "redirect:/register";
        } catch (RuntimeException exception) {
            redirect.addAttribute("error", "Не удалось завершить регистрацию. Проверьте адрес и попробуйте снова.");
            return "redirect:/register";
        }
    }

    @PostMapping("/register/resend")
    public String resendVerification(@RequestParam String email, RedirectAttributes redirect) {
        try {
            registrationService.resend(email);
            redirect.addAttribute("sent", "true");
        } catch (RuntimeException ignored) {
            redirect.addAttribute("sent", "true");
        }
        return "redirect:/register";
    }

    @GetMapping("/verify")
    public String verificationPage(@RequestParam String token, Model model) {
        model.addAttribute("token", token);
        model.addAttribute("valid", registrationService.isTokenValid(token));
        return "verify";
    }

    @PostMapping("/verify")
    public String verifyEmail(@RequestParam String token, RedirectAttributes redirect) {
        AccountRegistrationService.ActivationResult result = registrationService.activate(token);
        return "redirect:/login?" + (result == AccountRegistrationService.ActivationResult.ACTIVATED
                ? "verified" : "verificationExpired");
    }

    @GetMapping({"/", "/dashboard"})
    public String dashboard(Model model,
                            HttpSession session,
                            @RequestParam(value = "message", required = false) String message,
                            @RequestParam(value = "error", required = false) String error) {
        long actorId = actorId(session);
        Views.Actor currentActor=service.actor(actorId);
        model.addAttribute("actor", currentActor);
        model.addAttribute("profile",service.profile(actorId));
        model.addAttribute("pickupPoints",service.pickupPoints());
        model.addAttribute("account",service.accountSummary(actorId));
        model.addAttribute("actors", service.actors());
        model.addAttribute("roleCodes", service.roleCodes());
        model.addAttribute("auditEntries", service.auditEntries());
        model.addAttribute("riskSignals", currentActor.roles().contains("Администратор")
                ? service.accountRiskSignals() : java.util.List.of());
        model.addAttribute("stats", service.stats());
        model.addAttribute("items", service.items());
        model.addAttribute("chains", service.chains());
        model.addAttribute("disputes", service.disputes());
        model.addAttribute("disputePhotos", service.disputes().stream().collect(
                java.util.stream.Collectors.toMap(Views.Dispute::id,d->service.disputePhotos(d.id()))));
        model.addAttribute("categories", service.categories());
        model.addAttribute("itemForm", new ItemForm());
        model.addAttribute("message", message);
        model.addAttribute("error", error);
        return "dashboard";
    }

    @PostMapping("/chains/build")
    @PreAuthorize("hasAuthority('ADMINISTRATOR')")
    public String buildCycle(RedirectAttributes redirect, HttpSession session) {
        try {
            long versionId = service.buildExchangeCycle(actorId(session));
            redirect.addAttribute("message", "Подбор сформировал замкнутую цепочку из трёх участников");
            return "redirect:/chains/" + versionId;
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
            return "redirect:/#chains";
        }
    }

    @PostMapping("/chains/build/open")
    @PreAuthorize("hasAuthority('ADMINISTRATOR')")
    public String buildOpenChain(RedirectAttributes redirect,HttpSession session) {
        try {
            long versionId=service.buildOpenExchangeChain(actorId(session));
            redirect.addAttribute("message","Открытая цепочка сформирована с участием фонда платформы");
            return "redirect:/chains/"+versionId;
        } catch(DataAccessException exception) {
            redirect.addAttribute("error",userMessage(exception));
            return "redirect:/#chains";
        }
    }

    @PostMapping("/items")
    @PreAuthorize("hasAuthority('PARTICIPANT')")
    public String createItem(@Valid @ModelAttribute("itemForm") ItemForm form,
                             BindingResult result, RedirectAttributes redirect, HttpSession session) {
        if (result.hasErrors()) {
            redirect.addAttribute("error", "Проверьте название, категорию и стоимость вещи");
            return "redirect:/";
        }
        try {
            service.createItem(actorId(session), form.categoryId, form.title, form.description,
                    form.condition, form.declaredValue, form.wishCategoryId,
                    form.minValue, form.maxValue, form.city);
            redirect.addAttribute("message", "Вещь и желание опубликованы; вещь отправлена на модерацию");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/";
    }

    @PostMapping(value = "/items/{id}/photos", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    @PreAuthorize("hasAuthority('PARTICIPANT')")
    public String uploadPhoto(@PathVariable long id, @RequestParam("file") MultipartFile file,
                              RedirectAttributes redirect, HttpSession session) {
        try {
            if (file.isEmpty() || file.getSize() > 8_000_000) {
                throw new IllegalArgumentException("Выберите файл размером не более 8 МБ");
            }
            String type = file.getContentType();
            byte[] bytes = file.getBytes();
            if (!isImage(type, bytes)) {
                throw new IllegalArgumentException("Файл должен быть настоящим изображением JPEG, PNG или WebP");
            }
            String filename = java.nio.file.Path.of(file.getOriginalFilename() == null ? "photo" : file.getOriginalFilename())
                    .getFileName().toString();
            service.uploadItemPhoto(id, actorId(session), filename, type, bytes);
            redirect.addAttribute("message", "Фотография сохранена в PostgreSQL");
        } catch (Exception exception) {
            String message = exception instanceof DataAccessException data ? userMessage(data) : exception.getMessage();
            redirect.addAttribute("error", message == null ? "Не удалось загрузить файл" : message);
        }
        return "redirect:/#items";
    }

    @GetMapping("/photos/{id}")
    public ResponseEntity<byte[]> photo(@PathVariable long id) {
        Views.Photo photo = service.photo(id);
        return ResponseEntity.ok().contentType(MediaType.parseMediaType(photo.mimeType()))
                .header("X-Content-Type-Options", "nosniff").body(photo.content());
    }

    @PostMapping(value="/disputes/{id}/photos",consumes=MediaType.MULTIPART_FORM_DATA_VALUE)
    @PreAuthorize("hasAnyAuthority('PARTICIPANT','ARBITER')")
    public String uploadEvidence(@PathVariable long id,@RequestParam("file") MultipartFile file,
                                 RedirectAttributes redirect,HttpSession session) {
        try {
            if(file.isEmpty()||file.getSize()>8_000_000) throw new IllegalArgumentException("Выберите изображение до 8 МБ");
            String type=file.getContentType(); byte[] bytes=file.getBytes();
            if(!isImage(type,bytes)) throw new IllegalArgumentException("Допустимы только JPEG, PNG и WebP");
            String filename=java.nio.file.Path.of(file.getOriginalFilename()==null?"evidence":file.getOriginalFilename()).getFileName().toString();
            service.uploadDisputeEvidence(id,actorId(session),filename,type,bytes);
            redirect.addAttribute("message","Доказательство приложено к спору");
        } catch(Exception exception) {
            redirect.addAttribute("error",exception instanceof DataAccessException data?userMessage(data):exception.getMessage());
        }
        return "redirect:/#disputes";
    }

    @PostMapping("/items/{id}/moderate")
    @PreAuthorize("hasAnyAuthority('MODERATOR','ADMINISTRATOR')")
    public String moderate(@PathVariable long id, @RequestParam boolean approved,
                           @RequestParam(defaultValue = "") String comment,
                           @RequestParam(required=false) BigDecimal moderatedValue,
                           RedirectAttributes redirect, HttpSession session) {
        try {
            service.moderateItem(actorId(session), id, approved, comment,moderatedValue);
            redirect.addAttribute("message", approved ? "Публикация одобрена" : "Публикация отклонена");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        } catch (IllegalArgumentException exception) {
            redirect.addAttribute("error", exception.getMessage());
        }
        return "redirect:/";
    }

    @GetMapping("/chains/{versionId}")
    public String chain(@PathVariable long versionId, Model model,
                        HttpSession session,
                        @RequestParam(value = "message", required = false) String message,
                        @RequestParam(value = "error", required = false) String error) {
        model.addAttribute("actor", service.actor(actorId(session)));
        model.addAttribute("actors", service.actors());
        model.addAttribute("detail", service.chainDetail(versionId));
        model.addAttribute("message", message);
        model.addAttribute("error", error);
        return "chain";
    }

    @PostMapping("/chains/{versionId}/decision")
    @PreAuthorize("hasAuthority('PARTICIPANT')")
    public String decision(@PathVariable long versionId, @RequestParam String decision,
                           RedirectAttributes redirect, HttpSession session) {
        try {
            service.confirm(versionId, actorId(session), decision);
            redirect.addAttribute("message", "Решение участника сохранено через PL/pgSQL-функцию");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/chains/" + versionId;
    }

    @PostMapping("/links/{linkId}/complete")
    @PreAuthorize("hasAnyAuthority('OPERATOR','ADMINISTRATOR')")
    public String complete(@PathVariable long linkId, @RequestParam long versionId,
                           @RequestParam String outcome, RedirectAttributes redirect) {
        try {
            service.completeLink(linkId, outcome);
            redirect.addAttribute("message", "Звено обновлено через PL/pgSQL-процедуру");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/chains/" + versionId;
    }

    @PostMapping("/shipments/{shipmentId}/status")
    @PreAuthorize("hasAnyAuthority('OPERATOR','ADMINISTRATOR')")
    public String shipmentStatus(@PathVariable long shipmentId, @RequestParam long versionId,
                                 @RequestParam String status,
                                 @RequestParam(defaultValue = "") String incident,
                                 RedirectAttributes redirect, HttpSession session) {
        try {
            service.updateShipment(actorId(session), shipmentId, status, incident);
            redirect.addAttribute("message", "Статус перевозки обновлён через PL/pgSQL");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/chains/" + versionId;
    }

    @PostMapping("/links/{linkId}/pickup")
    @PreAuthorize("hasAuthority('PARTICIPANT')")
    public String pickup(@PathVariable long linkId, @RequestParam long versionId,
                         @RequestParam String code, @RequestParam String condition,
                         RedirectAttributes redirect, HttpSession session) {
        try {
            service.confirmDelivery(linkId, actorId(session), code, condition);
            redirect.addAttribute("message", "Получение подтверждено; право собственности передано");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/chains/" + versionId;
    }

    @PostMapping("/links/{linkId}/intake")
    @PreAuthorize("hasAnyAuthority('OPERATOR','ADMINISTRATOR')")
    public String intake(@PathVariable long linkId, @RequestParam long versionId,
                         @RequestParam String status, @RequestParam String condition,
                         @RequestParam(defaultValue = "") String note,
                         RedirectAttributes redirect, HttpSession session) {
        try {
            service.recordLinkIntake(linkId, actorId(session), status, condition, note);
            redirect.addAttribute("message", status.equals("ACCEPTED")
                    ? "Вещь принята оператором" : "Отказ в приёмке зафиксирован");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/chains/" + versionId;
    }

    @PostMapping("/links/{linkId}/refuse")
    @PreAuthorize("hasAuthority('PARTICIPANT')")
    public String refuseDelivery(@PathVariable long linkId, @RequestParam long versionId,
                                 @RequestParam String code, @RequestParam String reason,
                                 @RequestParam(defaultValue = "") String description,
                                 RedirectAttributes redirect, HttpSession session) {
        try {
            long disputeId = service.refuseDelivery(linkId, actorId(session), code, reason, description);
            redirect.addAttribute("message", "Отказ зафиксирован, открыт спор №" + disputeId);
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/chains/" + versionId;
    }

    @PostMapping("/disputes/{disputeId}/resolve")
    @PreAuthorize("hasAuthority('ARBITER')")
    public String resolveDispute(@PathVariable long disputeId, @RequestParam String decision,
                                 @RequestParam(defaultValue = "Решение арбитра") String outcome,
                                 @RequestParam(defaultValue = "0") BigDecimal compensation,
                                 RedirectAttributes redirect, HttpSession session) {
        try {
            service.resolveDispute(disputeId, actorId(session), decision, outcome, compensation);
            redirect.addAttribute("message", "Решение арбитра сохранено через PL/pgSQL");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/#disputes";
    }

    @PostMapping("/disputes/{disputeId}/appeal")
    @PreAuthorize("hasAuthority('PARTICIPANT')")
    public String fileAppeal(@PathVariable long disputeId, @RequestParam @NotBlank String reason,
                             @RequestParam(defaultValue = "") String description,
                             RedirectAttributes redirect, HttpSession session) {
        try {
            service.fileAppeal(disputeId, actorId(session), reason, description);
            redirect.addAttribute("message", "Апелляция зарегистрирована; требуется голосование трёх арбитров");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/#disputes";
    }

    @PostMapping("/disputes/{disputeId}/vote")
    @PreAuthorize("hasAuthority('ARBITER')")
    public String voteAppeal(@PathVariable long disputeId, @RequestParam String decision,
                             @RequestParam(defaultValue = "") String comment,
                             RedirectAttributes redirect, HttpSession session) {
        try {
            String result = service.castAppealVote(disputeId, actorId(session), decision, comment);
            redirect.addAttribute("message", result == null
                    ? "Голос сохранён; ожидаются остальные независимые арбитры"
                    : "Большинство завершило апелляцию: " + result);
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/#disputes";
    }

    @PostMapping("/admin/participants/{participantId}/roles")
    @PreAuthorize("hasAuthority('ADMINISTRATOR')")
    public String assignRole(@PathVariable long participantId, @RequestParam String roleCode,
                             RedirectAttributes redirect, HttpSession session) {
        try {
            service.assignRole(actorId(session), participantId, roleCode);
            redirect.addAttribute("message", "Роль назначена");
        } catch (DataAccessException | IllegalArgumentException exception) {
            redirect.addAttribute("error", exception.getMessage());
        }
        return "redirect:/#roles";
    }

    @PostMapping("/admin/participants/{participantId}/roles/revoke")
    @PreAuthorize("hasAuthority('ADMINISTRATOR')")
    public String revokeRole(@PathVariable long participantId, @RequestParam String roleCode,
                             RedirectAttributes redirect, HttpSession session) {
        try {
            service.revokeRole(actorId(session), participantId, roleCode);
            if (participantId == actorId(session) && "ADMINISTRATOR".equals(roleCode)) {
                session.invalidate();
                return "redirect:/login?logout";
            }
            redirect.addAttribute("message", "Роль отозвана");
        } catch (DataAccessException | IllegalArgumentException exception) {
            redirect.addAttribute("error", exception.getMessage());
        }
        return "redirect:/#roles";
    }

    @PostMapping("/admin/reconciliation")
    @PreAuthorize("hasAuthority('ADMINISTRATOR')")
    public String reconcile(RedirectAttributes redirect,HttpSession session) {
        try {
            service.reconcileNow(actorId(session));
            redirect.addAttribute("message","Сверка выполнена; результаты записаны в журнал действий");
        } catch(DataAccessException exception) {
            redirect.addAttribute("error",userMessage(exception));
        }
        return "redirect:/#audit";
    }

    @PostMapping("/profile")
    @PreAuthorize("hasAuthority('PARTICIPANT')")
    public String updateProfile(@RequestParam @NotBlank String fullName,@RequestParam(defaultValue="") String phone,
                                @RequestParam(required=false) Long pickupPointId,
                                RedirectAttributes redirect,HttpSession session) {
        try {
            service.updateProfile(actorId(session),fullName,phone,pickupPointId);
            redirect.addAttribute("message","Профиль и пункт выдачи обновлены");
        } catch(DataAccessException exception) {
            redirect.addAttribute("error",userMessage(exception));
        } catch(IllegalArgumentException exception) {
            redirect.addAttribute("error",exception.getMessage());
        }
        return "redirect:/#profile";
    }

    @PostMapping("/disputes")
    @PreAuthorize("hasAuthority('PARTICIPANT')")
    public String openDispute(@RequestParam long versionId, @RequestParam long linkId,
                              @RequestParam @NotBlank String reason,
                              @RequestParam(defaultValue = "") String description,
                              RedirectAttributes redirect, HttpSession session) {
        try {
            service.openDispute(versionId, linkId, actorId(session), reason, description);
            redirect.addAttribute("message", "Претензия зарегистрирована через PL/pgSQL-функцию");
        } catch (DataAccessException exception) {
            redirect.addAttribute("error", userMessage(exception));
        }
        return "redirect:/chains/" + versionId;
    }

    private long actorId(HttpSession session) {
        Object selected = session.getAttribute("demoActorId");
        return selected instanceof Number number ? number.longValue() : 0L;
    }

    private boolean isImage(String mime, byte[] data) {
        if (mime == null || data.length < 12) return false;
        if ("image/png".equals(mime)) {
            byte[] signature = {(byte) 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a};
            return java.util.Arrays.equals(signature, java.util.Arrays.copyOf(data, signature.length));
        }
        if ("image/jpeg".equals(mime))
            return (data[0] & 0xff) == 0xff && (data[1] & 0xff) == 0xd8 && (data[2] & 0xff) == 0xff;
        return "image/webp".equals(mime) && data[0] == 'R' && data[1] == 'I'
                && data[2] == 'F' && data[3] == 'F' && data[8] == 'W'
                && data[9] == 'E' && data[10] == 'B' && data[11] == 'P';
    }

    private String userMessage(DataAccessException exception) {
        String message = exception.getMostSpecificCause().getMessage();
        return message == null ? "Операция не выполнена" : message.split("\\n", 2)[0];
    }

    public static class ItemForm {
        @NotNull
        public Long categoryId;
        @NotNull
        public Long wishCategoryId;
        @NotBlank
        public String title;
        public String description;
        @NotBlank
        public String condition = "GOOD";
        @NotNull
        @DecimalMin("0.01")
        public BigDecimal declaredValue;
        public BigDecimal minValue;
        public BigDecimal maxValue;
        public String city = "Санкт-Петербург";

        public Long getCategoryId() { return categoryId; }
        public void setCategoryId(Long categoryId) { this.categoryId = categoryId; }
        public Long getWishCategoryId() { return wishCategoryId; }
        public void setWishCategoryId(Long wishCategoryId) { this.wishCategoryId = wishCategoryId; }
        public String getTitle() { return title; }
        public void setTitle(String title) { this.title = title; }
        public String getDescription() { return description; }
        public void setDescription(String description) { this.description = description; }
        public String getCondition() { return condition; }
        public void setCondition(String condition) { this.condition = condition; }
        public BigDecimal getDeclaredValue() { return declaredValue; }
        public void setDeclaredValue(BigDecimal declaredValue) { this.declaredValue = declaredValue; }
        public BigDecimal getMinValue() { return minValue; }
        public void setMinValue(BigDecimal minValue) { this.minValue = minValue; }
        public BigDecimal getMaxValue() { return maxValue; }
        public void setMaxValue(BigDecimal maxValue) { this.maxValue = maxValue; }
        public String getCity() { return city; }
        public void setCity(String city) { this.city = city; }
    }
}
