#!/usr/bin/env bash
# Puerta de calidad post-despliegue basada en datos de monitoreo (Prometheus).
# Decide si la versión desplegada es sana: todas las réplicas deben estar "arriba" y sin errores 5xx.
# Si no lo está, termina con código 1 y el pipeline revierte el despliegue (rollback).
#
# Uso: scripts/verificar-slo.sh <url-prometheus> [réplicas-esperadas=2] [segundos-de-espera=150]
set -euo pipefail

URL="${1:?Indica la URL de Prometheus, p. ej. http://localhost:9090}"
ESPERADAS="${2:-2}"
ESPERA="${3:-150}"

# Devuelve el primer valor de una consulta instantánea (0 si no hay resultados)
consulta() {
  curl -sfG "${URL%/}/api/v1/query" --data-urlencode "query=$1" | python3 -c '
import json, sys
resultado = json.load(sys.stdin)["data"]["result"]
print(resultado[0]["value"][1] if resultado else "0")'
}

mayor_o_igual() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a >= b) }'; }

echo "Esperando a que Prometheus vea ${ESPERADAS} réplicas de la API (máx. ${ESPERA} s)..."
INICIO=$(date +%s)
ARRIBA=0
while :; do
  ARRIBA=$(consulta 'sum(up{job="ecomarket"})' 2>/dev/null || echo 0)
  if mayor_o_igual "$ARRIBA" "$ESPERADAS"; then break; fi
  if [ $(( $(date +%s) - INICIO )) -ge "$ESPERA" ]; then
    echo "::error title=Disponibilidad::Prometheus solo ve ${ARRIBA} de ${ESPERADAS} réplicas de la API"
    exit 1
  fi
  sleep 5
done
echo "✔ Disponibilidad: ${ARRIBA} réplicas arriba (se esperaban ${ESPERADAS})"

ERRORES_5XX=$(consulta 'sum(http_server_requests_seconds_count{job="ecomarket",status=~"5.."}) or vector(0)')
TOTAL=$(consulta 'sum(http_server_requests_seconds_count{job="ecomarket",uri!~"/actuator.*"}) or vector(0)')
echo "  Peticiones de negocio: ${TOTAL} · respuestas 5xx: ${ERRORES_5XX}"
if mayor_o_igual "$ERRORES_5XX" 1; then
  echo "::error title=Errores 5xx::La nueva versión respondió ${ERRORES_5XX} error(es) 5xx durante la verificación"
  exit 1
fi
echo "✔ Sin errores 5xx en la verificación"
echo "Puerta de calidad post-despliegue superada"
