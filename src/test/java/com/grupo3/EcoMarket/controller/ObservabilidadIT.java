package com.grupo3.EcoMarket.controller;

import com.grupo3.EcoMarket.exception.GlobalExceptionHandler;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.web.servlet.MockMvc;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.content;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/** Verifica que la observabilidad que consume Prometheus está disponible y que los errores 500 se controlan. */
@SpringBootTest
@AutoConfigureMockMvc
// En las pruebas Spring desactiva la exportación de métricas; aquí se activa para validar el endpoint real
@TestPropertySource(properties = "management.prometheus.metrics.export.enabled=true")
class ObservabilidadIT {

    @Autowired
    private MockMvc mockMvc;

    @Test
    void expone_metricas_en_formato_prometheus() throws Exception {
        mockMvc.perform(get("/api/productos")).andExpect(status().isOk());

        mockMvc.perform(get("/actuator/prometheus"))
                .andExpect(status().isOk())
                // métricas de la JVM (CPU y memoria) y de las peticiones HTTP, con la etiqueta de la aplicación
                .andExpect(content().string(org.hamcrest.Matchers.containsString("jvm_memory_used_bytes")))
                .andExpect(content().string(org.hamcrest.Matchers.containsString("process_cpu_usage")))
                .andExpect(content().string(org.hamcrest.Matchers.containsString("http_server_requests_seconds")))
                .andExpect(content().string(org.hamcrest.Matchers.containsString("application=\"EcoMarket\"")));
    }

    @Test
    void expone_salud_para_liveness_y_readiness() throws Exception {
        mockMvc.perform(get("/actuator/health/liveness")).andExpect(status().isOk());
        mockMvc.perform(get("/actuator/health/readiness")).andExpect(status().isOk());
    }

    @Test
    void errores_del_cliente_no_se_convierten_en_500() throws Exception {
        mockMvc.perform(post("/api/productos").contentType(MediaType.APPLICATION_JSON).content("{mal"))
                .andExpect(status().isBadRequest());
        mockMvc.perform(get("/api/productos/abc")).andExpect(status().isBadRequest());
        mockMvc.perform(get("/ruta/que/no/existe")).andExpect(status().isNotFound());
        mockMvc.perform(delete("/api/productos")).andExpect(status().isMethodNotAllowed());
    }

    @Test
    void error_inesperado_devuelve_500_sin_detalles_internos() {
        var respuesta = new GlobalExceptionHandler().manejarInesperado(new IllegalStateException("detalle interno secreto"));

        assertThat(respuesta.getStatusCode()).isEqualTo(HttpStatus.INTERNAL_SERVER_ERROR);
        assertThat(respuesta.getBody()).containsEntry("status", 500);
        assertThat(respuesta.getBody().toString()).doesNotContain("secreto");
    }
}
