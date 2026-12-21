package ru.itmo.krug.api;

import jakarta.validation.ConstraintViolationException;
import java.sql.SQLException;
import org.springframework.web.server.ResponseStatusException;
import java.util.Map;
import org.postgresql.util.PSQLException;
import org.springframework.dao.DataAccessException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ProblemDetail;
import org.springframework.web.bind.MethodArgumentNotValidException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;

@RestControllerAdvice(basePackages = "ru.itmo.krug.api")
class ApiErrors {
    @ExceptionHandler(ResponseStatusException.class)
    ProblemDetail rejected(ResponseStatusException error) {
        return error.getBody();
    }

    @ExceptionHandler(IllegalArgumentException.class)
    ProblemDetail invalid(IllegalArgumentException error) {
        return ProblemDetail.forStatusAndDetail(HttpStatus.BAD_REQUEST, error.getMessage());
    }

    @ExceptionHandler(MethodArgumentNotValidException.class)
    ProblemDetail validation(MethodArgumentNotValidException error) {
        ProblemDetail problem = ProblemDetail.forStatusAndDetail(HttpStatus.BAD_REQUEST, "Проверьте поля запроса");
        problem.setProperty("fields", error.getBindingResult().getFieldErrors().stream()
                .map(field -> Map.of("field", field.getField(), "message", String.valueOf(field.getDefaultMessage()))).toList());
        return problem;
    }

    @ExceptionHandler(ConstraintViolationException.class)
    ProblemDetail parameters(ConstraintViolationException error) {
        ProblemDetail problem = ProblemDetail.forStatusAndDetail(HttpStatus.BAD_REQUEST, "Проверьте параметры запроса");
        problem.setProperty("fields", error.getConstraintViolations().stream()
                .map(violation -> Map.of("field", violation.getPropertyPath().toString(),
                        "message", violation.getMessage())).toList());
        return problem;
    }

    @ExceptionHandler(DataAccessException.class)
    ProblemDetail database(DataAccessException error) {
        Throwable cause = error.getMostSpecificCause();
        if (cause instanceof SQLException sql) {
            String state = sql.getSQLState();
            if ("42501".equals(state)) return ProblemDetail.forStatusAndDetail(HttpStatus.FORBIDDEN, "Операция запрещена");
            if ("P0001".equals(state) || "22023".equals(state)) {
                String message = cause instanceof PSQLException pg && pg.getServerErrorMessage() != null
                        ? pg.getServerErrorMessage().getMessage() : "Операция отклонена правилами базы";
                return ProblemDetail.forStatusAndDetail("22023".equals(state)
                        ? HttpStatus.BAD_REQUEST : HttpStatus.CONFLICT, message);
            }
            if (state != null && (state.startsWith("23") || state.equals("40001") || state.equals("40P01"))) {
                return ProblemDetail.forStatusAndDetail(HttpStatus.CONFLICT, "Операция конфликтует с состоянием данных");
            }
        }
        return ProblemDetail.forStatusAndDetail(HttpStatus.INTERNAL_SERVER_ERROR, "Ошибка при обращении к данным");
    }
}
