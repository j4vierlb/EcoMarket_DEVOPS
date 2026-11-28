#!/usr/bin/env bash
# Publica las métricas del pipeline en el Pushgateway para que Prometheus las recoja y Grafana las muestre.
# Uso:  scripts/publicar-metricas-ci.sh <url-pushgateway> <entorno>
# Variables (todas opcionales, lo que falte simplemente no se publica):
#   DEPLOY_SECONDS      segundos que tardó el despliegue
#   PIPELINE_OK         1 si el pipeline terminó bien, 0 si falló
#   COBERTURA           cobertura de líneas entre 0 y 1 (p. ej. 0.891)
#   TESTS_UNITARIAS, TESTS_INTEGRACION, TESTS_FALLIDAS   cantidad de pruebas
#   COMMIT, RUN_ID, AUTOR, IMAGEN                        datos de trazabilidad
set -euo pipefail

URL="${1:?Indica la URL del Pushgateway, p. ej. http://localhost:9091}"
ENTORNO="${2:-produccion}"
AHORA=$(date +%s)

# Escapa comillas y barras para usarlo como valor de una etiqueta Prometheus
etiqueta() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

{
  if [ -n "${DEPLOY_SECONDS:-}" ]; then
    echo "# TYPE ecomarket_ci_deploy_duration_seconds gauge"
    echo "ecomarket_ci_deploy_duration_seconds ${DEPLOY_SECONDS}"
  fi
  if [ -n "${PIPELINE_OK:-}" ]; then
    echo "# TYPE ecomarket_ci_pipeline_success gauge"
    echo "ecomarket_ci_pipeline_success ${PIPELINE_OK}"
  fi
  if [ -n "${COBERTURA:-}" ]; then
    echo "# TYPE ecomarket_ci_test_coverage_ratio gauge"
    echo "ecomarket_ci_test_coverage_ratio ${COBERTURA}"
  fi
  if [ -n "${TESTS_UNITARIAS:-}${TESTS_INTEGRACION:-}" ]; then
    echo "# TYPE ecomarket_ci_tests_total gauge"
    echo "ecomarket_ci_tests_total{tipo=\"unitarias\"} ${TESTS_UNITARIAS:-0}"
    echo "ecomarket_ci_tests_total{tipo=\"integracion\"} ${TESTS_INTEGRACION:-0}"
  fi
  if [ -n "${TESTS_FALLIDAS:-}" ]; then
    echo "# TYPE ecomarket_ci_tests_failed_total gauge"
    echo "ecomarket_ci_tests_failed_total ${TESTS_FALLIDAS}"
  fi
  echo "# TYPE ecomarket_ci_last_deploy_timestamp_seconds gauge"
  echo "ecomarket_ci_last_deploy_timestamp_seconds ${AHORA}"
  echo "# TYPE ecomarket_ci_info gauge"
  echo "ecomarket_ci_info{commit=\"$(etiqueta "${COMMIT:-desconocido}")\",run=\"$(etiqueta "${RUN_ID:-local}")\",autor=\"$(etiqueta "${AUTOR:-desconocido}")\",imagen=\"$(etiqueta "${IMAGEN:-desconocida}")\"} 1"
} | curl -sS --fail --retry 5 --retry-delay 2 --retry-connrefused --data-binary @- \
      "${URL%/}/metrics/job/ecomarket_ci/instance/${ENTORNO}"

echo "Métricas del pipeline publicadas en ${URL} (entorno: ${ENTORNO})"
