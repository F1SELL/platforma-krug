package ru.itmo.krug.api;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import java.util.Map;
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
        registration.register(body.email(),body.fullName(),body.phone(),body.password(),request.getRemoteAddr());
        return Map.of("message","Если контакт доступен, отправлено письмо подтверждения");
    }

    @PostMapping("/resend")
    @ResponseStatus(HttpStatus.ACCEPTED)
    Map<String,String> resend(@Valid @RequestBody Contact body) {
        registration.resend(body.email());
        return Map.of("message","Если подтверждение доступно, отправлено письмо");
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
    String verification(@RequestParam String token, Model model) {
        model.addAttribute("token",token);
        model.addAttribute("valid",registration.isTokenValid(token));
        return "verify";
    }

    @PostMapping("/verify")
    String activate(@RequestParam String token) {
        return registration.activate(token) == AccountRegistrationService.ActivationResult.ACTIVATED
                ? "redirect:/login?verified" : "redirect:/login?invalidToken";
    }

    @GetMapping("/register")
    String register() { return "register"; }

    @PostMapping("/register")
    String registerForm(@RequestParam String email, @RequestParam String fullName,
                        @RequestParam(required=false) String phone, @RequestParam String password,
                        HttpServletRequest request, Model model) {
        try {
            registration.register(email,fullName,phone,password,request.getRemoteAddr());
            return "redirect:/login?registered";
        } catch (IllegalArgumentException ex) {
            model.addAttribute("error",ex.getMessage());
            return "register";
        }
    }

    @PostMapping("/register/resend")
    String resendForm(@RequestParam String email) {
        registration.resend(email);
        return "redirect:/login?sent";
    }
}
