package ru.itmo.krug.api;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import java.util.Map;
import java.util.Objects;
import org.springframework.http.HttpStatus;
import org.springframework.security.core.Authentication;
import org.springframework.security.web.csrf.CsrfToken;
import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;
import ru.itmo.krug.security.CurrentParticipant;
import ru.itmo.krug.service.AccountRegistrationService;
import ru.itmo.krug.service.AccountRegistrationService.VerificationDeliveryException;

@RestController
@RequestMapping("/api/auth")
@io.swagger.v3.oas.annotations.tags.Tag(name = "Доступ и роли")
class AuthApi {
    private final AccountRegistrationService registration;
    private final CurrentParticipant participant;

    AuthApi(AccountRegistrationService registration, CurrentParticipant participant) {
        this.registration = registration;
        this.participant = participant;
    }

    record Registration(@Email @NotBlank @Size(max=255) String email,
                        @NotBlank @Size(max=200) String fullName,
                        @Size(max=30) String phone,
                        @NotBlank @Size(min=12,max=72) String password) {}
    record Contact(@Email @NotBlank @Size(max=255) String email) {}

    @GetMapping("/csrf")
    CsrfToken csrf(CsrfToken token) { return token; }

    @GetMapping("/me")
    CurrentParticipant.Actor me(Authentication authentication) { return participant.get(authentication); }

    @PostMapping("/register")
    @ResponseStatus(HttpStatus.ACCEPTED)
    Map<String,String> register(@Valid @RequestBody Registration body, HttpServletRequest request) {
        try {
            registration.register(body.email(),body.fullName(),body.phone(),body.password(),request.getRemoteAddr());
        } catch (VerificationDeliveryException ignored) {
            // Return the same response regardless of whether an account exists.
        }
        return Map.of("message","Запрос принят. Проверьте почту и папку «Спам». Если письма нет, повторите регистрацию или запросите новое письмо через минуту.");
    }

    @PostMapping("/resend")
    @ResponseStatus(HttpStatus.ACCEPTED)
    Map<String,String> resend(@Valid @RequestBody Contact body) {
        try {
            registration.resend(body.email());
        } catch (VerificationDeliveryException ignored) {
            // Delivery errors must not reveal that the address belongs to an unverified account.
        }
        return Map.of("message","Запрос на повторную отправку принят. Проверьте почту и папку «Спам». Если письма нет, попробуйте ещё раз через минуту.");
    }
}

@Controller
class AccountPages {
    private final AccountRegistrationService registration;

    AccountPages(AccountRegistrationService registration) {
        this.registration = registration;
    }

    @GetMapping("/login")
    String login() { return "login"; }

    @GetMapping("/verify")
    String verification(@RequestParam(required=false) String token, Model model) {
        model.addAttribute("token",token);
        model.addAttribute("valid",registration.isTokenValid(token));
        return "verify";
    }

    @PostMapping("/verify")
    String activate(@RequestParam(required=false) String token) {
        return registration.activate(token) == AccountRegistrationService.ActivationResult.ACTIVATED
                ? "redirect:/login?verified" : "redirect:/login?invalidToken";
    }

    @GetMapping("/register")
    String register() { return "register"; }

    @PostMapping("/register")
    String registerForm(@RequestParam(required=false) String email, @RequestParam(required=false) String fullName,
                        @RequestParam(required=false) String phone, @RequestParam(required=false) String password,
                        @RequestParam(required=false) String passwordConfirmation,
                        HttpServletRequest request, Model model) {
        try {
            if (!Objects.equals(password,passwordConfirmation))
                throw new IllegalArgumentException("Пароли не совпадают");
            registration.register(email,fullName,phone,password,request.getRemoteAddr());
        } catch (IllegalArgumentException ex) {
            model.addAttribute("error",ex.getMessage());
            model.addAttribute("email",email);
            model.addAttribute("fullName",fullName);
            model.addAttribute("phone",phone);
            return "register";
        } catch (VerificationDeliveryException ignored) {
            // The registration transaction has rolled back. Use the same response for every address.
        }
        return "redirect:/login?registered";
    }

    @PostMapping("/register/resend")
    String resendForm(@RequestParam(required=false) String email, Model model) {
        try {
            registration.resend(email);
        } catch (IllegalArgumentException ex) {
            model.addAttribute("resendError",ex.getMessage());
            model.addAttribute("resendEmail",email);
            return "register";
        } catch (VerificationDeliveryException ignored) {
            // Do not distinguish delivery failure from unavailable or recently sent verification.
        }
        return "redirect:/login?sent";
    }
}
