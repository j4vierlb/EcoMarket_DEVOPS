#!/usr/bin/env bash
# Levanta EcoMarket + el stack de observabilidad en un clúster kind local para ver el dashboard y tomar evidencias.
# Requiere: Docker en ejecución, kind y kubectl.
#
# Uso: scripts/observabilidad-local.sh <subir|abrir|carga|error|bajar>
#   subir   crea el clúster, construye la imagen, despliega la API y el monitoreo, y publica métricas de ejemplo del pipeline
#   abrir   deja Grafana en http://localhost:3000 y Prometheus en http://localhost:9090 (Ctrl+C para cerrar)
#   carga   genera tráfico durante 3 minutos para ver CPU, latencia y el autoescalado del HPA
#   error   provoca errores 4xx/5xx para ver el panel de errores, los logs y las alertas
#   bajar   elimina el clúster
set -euo pipefail

cd "$(dirname "$0")/.."
CLUSTER=ecomarket-obs
CTX="kind-${CLUSTER}"
# Puerto local para hablar con la API. No usar 8080: suele estar ocupado por otras aplicaciones (p. ej. otro proyecto en Docker)
PUERTO_API=18080
K="kubectl --context ${CTX}"

subir() {
  kind get clusters 2>/dev/null | grep -qx "$CLUSTER" || kind create cluster --name "$CLUSTER"
  docker build -t ecomarket:local .
  kind load docker-image ecomarket:local --name "$CLUSTER"

  # metrics-server: necesario para que el HPA lea el uso de CPU
  $K apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.0/components.yaml
  $K -n kube-system patch deployment metrics-server --type=json \
    -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' || true

  $K apply -f k8s/namespace.yaml
  $K apply -f k8s/observabilidad/namespace.yaml
  $K -n ecomarket get secret ecomarket-db >/dev/null 2>&1 || $K -n ecomarket create secret generic ecomarket-db \
    --from-literal=DB_USER=ecomarket \
    --from-literal=DB_PASSWORD="$(openssl rand -hex 16)" \
    --from-literal=DB_ROOT_PASSWORD="$(openssl rand -hex 16)"
  $K -n monitoreo get secret grafana-admin >/dev/null 2>&1 || $K -n monitoreo create secret generic grafana-admin \
    --from-literal=usuario=admin --from-literal=clave=admin

  $K apply -k k8s/observabilidad
  $K apply -k k8s
  for d in prometheus pushgateway loki alloy grafana; do $K -n monitoreo rollout status deployment/$d --timeout=300s; done
  $K -n ecomarket rollout status statefulset/mysql --timeout=300s
  $K -n ecomarket rollout status deployment/ecomarket --timeout=300s

  # Métricas de ejemplo del pipeline para que el dashboard muestre la sección CI/CD
  $K -n monitoreo port-forward svc/pushgateway 9091:9091 >/dev/null 2>&1 &
  PF=$!; sleep 3
  DEPLOY_SECONDS=95 PIPELINE_OK=1 COBERTURA=0.89 TESTS_UNITARIAS=17 TESTS_INTEGRACION=15 TESTS_FALLIDAS=0 \
    COMMIT="$(git rev-parse --short HEAD)" RUN_ID=local AUTOR="$(git config user.name | tr -d '\n' | tr ' ' '_')" IMAGEN=ecomarket:local \
    scripts/publicar-metricas-ci.sh http://localhost:9091 local
  kill $PF 2>/dev/null || true
  echo "Listo. Ejecuta: scripts/observabilidad-local.sh abrir   (usuario: admin · clave: admin)"
}

abrir() {
  echo "Grafana:    http://localhost:3000  (admin / admin)"
  echo "Prometheus: http://localhost:9090  (pestañas Alerts y Targets)"
  $K -n monitoreo port-forward svc/prometheus 9090:9090 &
  trap 'kill $(jobs -p) 2>/dev/null' EXIT
  $K -n monitoreo port-forward svc/grafana 3000:3000
}

carga() {
  $K -n ecomarket port-forward svc/ecomarket ${PUERTO_API}:80 >/dev/null 2>&1 &
  PF=$!
  trap 'kill $PF 2>/dev/null' EXIT
  sleep 3
  echo "Generando tráfico durante 3 minutos con 24 clientes en paralelo (Ctrl+C para detener)..."
  FIN=$(( $(date +%s) + 180 ))
  PIDS=()
  # Cada alta de usuario cifra la contraseña con BCrypt, que consume CPU: así se ve subir la CPU y escalar el HPA
  for w in $(seq 1 24); do
    ( n=0
      while [ "$(date +%s)" -lt "$FIN" ]; do
        n=$((n + 1))
        curl -s -o /dev/null -X POST localhost:${PUERTO_API}/api/usuarios -H 'Content-Type: application/json' \
          -d "{\"nombre\":\"Carga\",\"correo\":\"c${w}x${n}$RANDOM@carga.cl\",\"contrasena\":\"segura123\"}"
        [ $((n % 5)) -eq 0 ] && curl -s -o /dev/null localhost:${PUERTO_API}/api/productos
      done ) &
    PIDS+=($!)
  done
  wait "${PIDS[@]}"   # espera solo a los clientes, no al túnel de kubectl
  echo "Carga terminada. Observa la CPU y las réplicas: kubectl --context ${CTX} -n ecomarket get hpa"
}

error() {
  $K -n ecomarket port-forward svc/ecomarket ${PUERTO_API}:80 >/dev/null 2>&1 &
  PF=$!; sleep 3
  for _ in $(seq 1 30); do
    curl -s -o /dev/null localhost:${PUERTO_API}/api/productos/999999                                   # 404
    curl -s -o /dev/null -X POST localhost:${PUERTO_API}/api/productos -H 'Content-Type: application/json' -d '{"nombre":""}'  # 400
  done
  # Un error real del servidor (5xx): se detiene MySQL un momento
  $K -n ecomarket scale statefulset/mysql --replicas=0
  sleep 20
  for _ in $(seq 1 20); do curl -s -o /dev/null localhost:${PUERTO_API}/api/productos; sleep 1; done
  $K -n ecomarket scale statefulset/mysql --replicas=1
  kill $PF 2>/dev/null || true
  echo "MySQL se está recuperando. Mira el panel de errores, los logs y las alertas (Prometheus > Alerts)."
}

case "${1:-}" in
  subir) subir ;;
  abrir) abrir ;;
  carga) carga ;;
  error) error ;;
  bajar) kind delete cluster --name "$CLUSTER" ;;
  *) sed -n '2,10p' "$0"; exit 1 ;;
esac
