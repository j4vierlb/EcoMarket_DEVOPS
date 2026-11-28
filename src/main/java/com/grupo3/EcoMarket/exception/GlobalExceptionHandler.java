package com.grupo3.EcoMarket.exception;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.TypeMismatchException;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.web.ErrorResponse;
import org.springframework.web.bind.MethodArgumentNotValidException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import org.springframework.web.server.ResponseStatusException;

import java.util.LinkedHashMap;
import java.util.Map;

@RestControllerAdvice
public class GlobalExceptionHandler {

    private static final Logger log = LoggerFactory.getLogger(GlobalExceptionHandler.class);

    @ExceptionHandler(MethodArgumentNotValidException.class)
    public ResponseEntity<Map<String, Object>> manejarValidacion(MethodArgumentNotValidException ex) {
        Map<String, String> errores = new LinkedHashMap<>();
        ex.getBindingResult().getFieldErrors()
                .forEach(error -> errores.putIfAbsent(error.getField(), error.getDefaultMessage()));
        return ResponseEntity.badRequest().body(Map.of("status", 400, "errores", errores));
    }

    @ExceptionHandler(ResponseStatusException.class)
    public ResponseEntity<Map<String, Object>> manejarEstado(ResponseStatusException ex) {
        String mensaje = ex.getReason() != null ? ex.getReason() : "Error";
        return ResponseEntity.status(ex.getStatusCode())
                .body(Map.of("status", ex.getStatusCode().value(), "mensaje", mensaje));
    }

    @ExceptionHandler(DataIntegrityViolationException.class)
    public ResponseEntity<Map<String, Object>> manejarIntegridad(DataIntegrityViolationException ex) {
        return ResponseEntity.status(HttpStatus.CONFLICT)
                .body(Map.of("status", 409, "mensaje", "El recurso entra en conflicto con datos existentes"));
    }

    // JSON mal formado o parámetro con tipo incorrecto: es un error del cliente (400), no del servidor
    @ExceptionHandler({HttpMessageNotReadableException.class, TypeMismatchException.class})
    public ResponseEntity<Map<String, Object>> manejarSolicitudInvalida(Exception ex) {
        return ResponseEntity.badRequest().body(Map.of("status", 400, "mensaje", "Solicitud mal formada"));
    }

    // Cualquier otro error. Los que Spring ya clasifica con un código HTTP (404 ruta inexistente, 405, 415...)
    // conservan ese código. Los inesperados se registran con nivel ERROR (quedan en los logs y en la métrica
    // logback_events_total{level="error"}) y el cliente recibe un 500 sin detalles internos.
    @ExceptionHandler(Exception.class)
    public ResponseEntity<Map<String, Object>> manejarInesperado(Exception ex) {
        if (ex instanceof ErrorResponse errorHttp) {
            HttpStatus estado = HttpStatus.resolve(errorHttp.getStatusCode().value());
            String mensaje = estado != null ? estado.getReasonPhrase() : "Error";
            return ResponseEntity.status(errorHttp.getStatusCode())
                    .body(Map.of("status", errorHttp.getStatusCode().value(), "mensaje", mensaje));
        }
        log.error("Error inesperado al procesar la solicitud", ex);
        return ResponseEntity.status(HttpStatus.INTERNAL_SERVER_ERROR)
                .body(Map.of("status", 500, "mensaje", "Error interno del servidor"));
    }
}
