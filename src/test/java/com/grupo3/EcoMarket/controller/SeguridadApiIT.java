package com.grupo3.EcoMarket.controller;

import com.jayway.jsonpath.JsonPath;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.http.MediaType;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.transaction.annotation.Transactional;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.options;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.header;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/** Controles de seguridad de la API: el cliente no controla el id y CORS solo admite orígenes autorizados. */
@SpringBootTest
@AutoConfigureMockMvc
@Transactional
class SeguridadApiIT {

    @Autowired
    private MockMvc mockMvc;

    @Test
    void el_cliente_no_puede_fijar_el_id_de_un_producto() throws Exception {
        String respuesta = mockMvc.perform(post("/api/productos").contentType(MediaType.APPLICATION_JSON)
                        .content("{\"id\": 987654, \"nombre\": \"Peras\", \"stock\": 3, \"precio\": 900}"))
                .andExpect(status().isCreated())
                .andReturn().getResponse().getContentAsString();

        long id = ((Number) JsonPath.read(respuesta, "$.id")).longValue();
        assertThat(id).isNotEqualTo(987654L);
    }

    @Test
    void cors_acepta_solo_origenes_autorizados() throws Exception {
        mockMvc.perform(options("/api/productos")
                        .header("Origin", "http://localhost:3000")
                        .header("Access-Control-Request-Method", "GET"))
                .andExpect(status().isOk())
                .andExpect(header().string("Access-Control-Allow-Origin", "http://localhost:3000"));

        mockMvc.perform(options("/api/productos")
                        .header("Origin", "http://sitio-malicioso.example")
                        .header("Access-Control-Request-Method", "GET"))
                .andExpect(status().isForbidden());
    }
}
