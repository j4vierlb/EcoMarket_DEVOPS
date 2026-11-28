#!/usr/bin/env bash
# Genera el reporte de observabilidad de un despliegue consultando Prometheus, Loki y Grafana.
# Verifica además que el monitoreo quedó configurado automáticamente: dashboard cargado y logs recibidos.
#
# Uso: scripts/reporte-observabilidad.sh <url-prometheus> <url-grafana> <url-loki> <carpeta-salida>
# Variables: GRAFANA_USER (por defecto admin), GRAFANA_PASS
# Escribe <carpeta-salida>/resumen.md y los JSON de las consultas; imprime el resumen por la salida estándar.
set -uo pipefail

PROM="${1:?URL de Prometheus}"; GRAFANA="${2:?URL de Grafana}"; LOKI="${3:?URL de Loki}"; SALIDA="${4:?Carpeta de salida}"
mkdir -p "$SALIDA"
FALLOS=0

consulta() {
  curl -sfG "${PROM%/}/api/v1/query" --data-urlencode "query=$1" | python3 -c '
import json, sys
resultado = json.load(sys.stdin)["data"]["result"]
print(resultado[0]["value"][1] if resultado else "")' 2>/dev/null
}

# fila <métrica> <consulta> <formato printf> [multiplicador]
fila() {
  local nombre=$1 q=$2 formato=$3 mult=${4:-1} valor
  valor=$(consulta "$q")
  if [ -z "$valor" ] || [ "$valor" = "NaN" ]; then
    echo "| $nombre | sin datos |"
  else
    printf "| %s | $formato |\n" "$nombre" "$(awk -v v="$valor" -v m="$mult" 'BEGIN { printf "%.4f", v * m }')"
  fi
  printf '%s\t%s\n' "$nombre" "$valor" >> "$SALIDA/consultas.tsv"
}

: > "$SALIDA/consultas.tsv"
{
  echo "## Observabilidad del despliegue"
  echo
  echo "### Métricas de la aplicación (Prometheus)"
  echo "| Métrica | Valor |"
  echo "|---------|------:|"
  fila "Réplicas máximas durante la prueba de carga" 'max_over_time(count(up{job="ecomarket"} == 1)[20m:15s])' "%.0f"
  fila "CPU máxima de una instancia (%)" 'max(max_over_time(process_cpu_usage{job="ecomarket"}[20m]))' "%.1f" 100
  fila "Memoria heap máxima de una instancia (MB)" 'max(max_over_time(sum by (pod) (jvm_memory_used_bytes{job="ecomarket",area="heap"})[20m:15s]))' "%.0f" 0.000001
  fila "Peticiones de negocio atendidas" 'sum(http_server_requests_seconds_count{job="ecomarket",uri!~"/actuator.*"})' "%.0f"
  fila "Respuestas 4xx" 'sum(http_server_requests_seconds_count{job="ecomarket",status=~"4.."}) or vector(0)' "%.0f"
  fila "Respuestas 5xx" 'sum(http_server_requests_seconds_count{job="ecomarket",status=~"5.."}) or vector(0)' "%.0f"
  fila "Latencia p95 durante la carga (ms)" 'histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{job="ecomarket",uri!~"/actuator.*"}[20m])))' "%.0f" 1000
  fila "Líneas de log nivel ERROR" 'sum(logback_events_total{job="ecomarket",level="error"}) or vector(0)' "%.0f"
  echo
  echo "### Métricas del pipeline (Pushgateway)"
  echo "| Métrica | Valor |"
  echo "|---------|------:|"
  fila "Tiempo de despliegue (s)" 'max(ecomarket_ci_deploy_duration_seconds)' "%.0f"
  fila "Cobertura de pruebas (%)" 'max(ecomarket_ci_test_coverage_ratio)' "%.1f" 100
  fila "Pruebas ejecutadas" 'sum(ecomarket_ci_tests_total)' "%.0f"
  fila "Pruebas fallidas" 'sum(ecomarket_ci_tests_failed_total)' "%.0f"
} > "$SALIDA/resumen.md"

# Alertas definidas y su estado
curl -sf "${PROM%/}/api/v1/rules" > "$SALIDA/reglas-alerta.json" || FALLOS=$((FALLOS + 1))
curl -sf "${PROM%/}/api/v1/targets" > "$SALIDA/targets.json" || FALLOS=$((FALLOS + 1))
curl -sf "${PROM%/}/api/v1/alerts" > "$SALIDA/alertas-activas.json" || FALLOS=$((FALLOS + 1))

ESTADO=$(python3 - "$SALIDA" <<'PY'
import json, sys
d = sys.argv[1]
try:
    objetivos = json.load(open(f"{d}/targets.json"))["data"]["activeTargets"]
    api = [t for t in objetivos if t["labels"].get("job") == "ecomarket"]
    arriba = sum(1 for t in api if t["health"] == "up")
    reglas = sum(len(g["rules"]) for g in json.load(open(f"{d}/reglas-alerta.json"))["data"]["groups"])
    activas = [a["labels"]["alertname"] for a in json.load(open(f"{d}/alertas-activas.json"))["data"]["alerts"] if a["state"] == "firing"]
    print(f"{arriba}|{len(api)}|{reglas}|{', '.join(sorted(set(activas))) or 'ninguna'}")
except Exception as e:
    print(f"0|0|0|error: {e}")
PY
)
IFS='|' read -r ARRIBA TOTAL_OBJ REGLAS ACTIVAS <<< "$ESTADO"

# Dashboard cargado automáticamente en Grafana
PANELES=0
if curl -sf -u "${GRAFANA_USER:-admin}:${GRAFANA_PASS:-admin}" "${GRAFANA%/}/api/dashboards/uid/ecomarket-operacion" -o "$SALIDA/dashboard-ecomarket.json"; then
  PANELES=$(python3 -c 'import json,sys; print(len([p for p in json.load(open(sys.argv[1]))["dashboard"]["panels"] if p["type"] != "row"]))' "$SALIDA/dashboard-ecomarket.json" 2>/dev/null || echo 0)
fi

# Logs recibidos en Loki
INICIO_NS=$(( ($(date +%s) - 3600) * 1000000000 ))
LINEAS=$(curl -sfG "${LOKI%/}/loki/api/v1/query_range" --data-urlencode 'query={namespace="ecomarket"}' \
  --data-urlencode "start=${INICIO_NS}" --data-urlencode "limit=1000" 2>/dev/null | python3 -c '
import json, sys
try:
    print(sum(len(s["values"]) for s in json.load(sys.stdin)["data"]["result"]))
except Exception:
    print(0)' 2>/dev/null || echo 0)

{
  echo
  echo "### Configuración automática del monitoreo"
  echo "| Comprobación | Resultado |"
  echo "|--------------|-----------|"
  echo "| Instancias de la API descubiertas y leídas por Prometheus | ${ARRIBA} de ${TOTAL_OBJ} |"
  echo "| Reglas de alerta cargadas | ${REGLAS} |"
  echo "| Alertas activas al terminar | ${ACTIVAS} |"
  echo "| Paneles del dashboard cargados en Grafana | ${PANELES} |"
  echo "| Líneas de log recibidas en Loki (última hora) | ${LINEAS} |"
} >> "$SALIDA/resumen.md"

cat "$SALIDA/resumen.md"

# El monitoreo debe quedar operativo: sin instancias leídas o sin dashboard, el despliegue no es observable
[ "${ARRIBA:-0}" -ge 1 ] || { echo "::error title=Observabilidad::Prometheus no está leyendo ninguna instancia de la API"; FALLOS=$((FALLOS + 1)); }
[ "${PANELES:-0}" -ge 1 ] || { echo "::error title=Observabilidad::El dashboard no se cargó en Grafana"; FALLOS=$((FALLOS + 1)); }
[ "${LINEAS:-0}" -ge 1 ] || echo "::warning title=Logs::Loki no recibió líneas de log de la API (revisar el pod de Alloy)"
exit $(( FALLOS > 0 ? 1 : 0 ))
