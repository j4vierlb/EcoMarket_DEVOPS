package com.grupo3.EcoMarket.dto;

import com.grupo3.EcoMarket.model.Pedido;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.PositiveOrZero;

import java.math.BigDecimal;
import java.time.LocalDate;

/** Datos que el cliente puede enviar para crear o actualizar un pedido (nunca el id). */
public record PedidoRequest(
        @NotBlank(message = "La descripción es obligatoria")
        String descripcion,

        // Si no se envía, se usa la fecha actual
        LocalDate fecha,

        @NotNull(message = "El total es obligatorio")
        @PositiveOrZero(message = "El total no puede ser negativo")
        BigDecimal total) {

    public Pedido aEntidad() {
        Pedido pedido = new Pedido();
        pedido.setDescripcion(descripcion);
        pedido.setFecha(fecha);
        pedido.setTotal(total);
        return pedido;
    }
}
