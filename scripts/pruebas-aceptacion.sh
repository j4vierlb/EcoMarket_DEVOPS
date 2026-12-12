#!/usr/bin/env bash
# Pruebas de aceptación: recorren historias de usuario completas contra la aplicación ya desplegada.
# Deben pasar antes de publicar la imagen y de desplegar a producción (puerta de calidad previa al despliegue).
# Uso: scripts/pruebas-aceptacion.sh http://localhost:8080
set -uo pipefail

BASE_URL="${1:-http://localhost:8080}"
CUERPO=$(mktemp)
FALLOS=0
TOTAL=0

# solicitar <método> <ruta> [json]  -> deja el código HTTP en $CODIGO y el cuerpo en $CUERPO
solicitar() {
  local metodo=$1 ruta=$2 datos=${3:-}
  if [ -n "$datos" ]; then
    CODIGO=$(curl -s -o "$CUERPO" -w '%{http_code}' -X "$metodo" "$BASE_URL$ruta" -H 'Content-Type: application/json' -d "$datos")
  else
    CODIGO=$(curl -s -o "$CUERPO" -w '%{http_code}' -X "$metodo" "$BASE_URL$ruta")
  fi
}
json() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2], ""))' "$CUERPO" "$1" 2>/dev/null; }
verificar() { # <descripción> <código esperado>
  TOTAL=$((TOTAL + 1))
  if [ "$CODIGO" = "$2" ]; then echo "  ✔ $1 ($CODIGO)"; else echo "  ✘ $1: se esperaba $2 y llegó $CODIGO"; head -c 300 "$CUERPO"; echo; FALLOS=$((FALLOS + 1)); fi
}
afirmar() { # <descripción> <condición verdadera=0>
  TOTAL=$((TOTAL + 1))
  if [ "$2" -eq 0 ]; then echo "  ✔ $1"; else echo "  ✘ $1"; FALLOS=$((FALLOS + 1)); fi
}

echo "Esperando a la aplicación en $BASE_URL ..."
for _ in $(seq 1 60); do curl -sf "$BASE_URL/actuator/health/readiness" >/dev/null && break; sleep 2; done

echo "Historia 1: un cliente se registra de forma segura"
CORREO="aceptacion$(date +%s)$RANDOM@ecomarket.cl"
solicitar POST /api/usuarios "{\"nombre\":\"Cliente Aceptación\",\"correo\":\"$CORREO\",\"contrasena\":\"segura1234\"}"
verificar "El cliente se registra" 201
# Solo vale si hubo respuesta con datos: una respuesta vacía no demuestra nada
[ -s "$CUERPO" ] && ! grep -q contrasena "$CUERPO"; afirmar "La contraseña nunca se devuelve en la respuesta" $?
solicitar POST /api/usuarios "{\"nombre\":\"Otro\",\"correo\":\"$CORREO\",\"contrasena\":\"segura1234\"}"
verificar "No se puede registrar dos veces el mismo correo" 409

echo "Historia 2: el administrador gestiona el catálogo"
solicitar POST /api/productos '{"nombre":"Quinoa orgánica","descripcion":"Sin pesticidas","stock":20,"precio":3500}'
verificar "Crea un producto" 201
ID=$(json id)
solicitar GET "/api/productos/$ID"; verificar "Consulta el producto creado" 200
solicitar PUT "/api/productos/$ID" '{"nombre":"Quinoa orgánica","descripcion":"Sin pesticidas","stock":15,"precio":3900}'
verificar "Actualiza su precio y stock" 200
[ "$(json stock)" = "15" ]; afirmar "El cambio quedó guardado (stock = 15)" $?
solicitar DELETE "/api/productos/$ID"; verificar "Elimina el producto" 204
solicitar GET "/api/productos/$ID"; verificar "El producto eliminado ya no existe" 404

echo "Historia 3: la API rechaza datos incorrectos y abusos"
solicitar POST /api/productos '{"nombre":"","stock":-5,"precio":0}'; verificar "Producto inválido es rechazado con detalle" 400
solicitar POST /api/productos '{mal formado'; verificar "JSON mal formado es un error del cliente (no un 500)" 400
solicitar POST /api/productos '{"id":987654,"nombre":"Id forzado","stock":1,"precio":100}'
verificar "Crea un producto aunque el cliente intente fijar el id" 201
[ -n "$(json id)" ] && [ "$(json id)" != "987654" ]; afirmar "El cliente NO puede fijar el id (protección contra mass assignment)" $?
solicitar DELETE "/api/productos/$(json id)"

echo "Historia 4: un cliente hace un pedido"
solicitar POST /api/pedidos '{"descripcion":"Pedido de aceptación","total":12500}'
verificar "Crea un pedido sin indicar fecha" 201
[ -n "$(json fecha)" ]; afirmar "Se asigna la fecha actual automáticamente" $?

echo "Historia 5: la operación es observable"
solicitar GET /actuator/health/liveness; verificar "El servicio informa que está vivo" 200
CODIGO=$(curl -s -o "$CUERPO" -w '%{http_code}' "$BASE_URL/actuator/prometheus")
verificar "Expone métricas para Prometheus" 200
grep -q http_server_requests "$CUERPO"; afirmar "Las métricas incluyen las peticiones HTTP atendidas" $?

rm -f "$CUERPO"
echo "Pruebas de aceptación: $((TOTAL - FALLOS))/$TOTAL superadas"
[ "$FALLOS" -eq 0 ] || { echo "::error title=Pruebas de aceptación::$FALLOS verificación(es) fallaron; no se publica ni se despliega"; exit 1; }
