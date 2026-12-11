#!/usr/bin/env bash
# Auditoría automatizada de cumplimiento ("policy as code").
# Revisa que el repositorio cumpla las políticas de seguridad y calidad del proyecto y entrega un informe.
# Si falla un control de severidad CRÍTICA o ALTA, termina con código 1 y el pipeline se detiene.
#
# Uso:    scripts/auditoria-cumplimiento.sh [--sin-github] [--informe archivo.md]
#   --sin-github   no consulta la API de GitHub (solo controles sobre los archivos del repositorio)
# Variables:
#   REPO=dueño/repo        repositorio a consultar en GitHub (por defecto, el del directorio actual)
#   GH_TOKEN               token para la API; con permisos de administrador también se auditan los detalles
#                          de la protección de ramas (sin ellos se audita solo que la rama esté protegida)
#
# Referencias normativas de cada control (columna "Norma"): OWASP, CIS Docker/Kubernetes, ISO/IEC 27001:2022
# (Anexo A) y NIST SSDF. Son referencias de buenas prácticas; este script no certifica el cumplimiento de la norma.
set -uo pipefail

cd "$(dirname "$0")/.."

CONSULTAR_GITHUB=true
INFORME="auditoria-cumplimiento.md"
while [ $# -gt 0 ]; do
  case "$1" in
    --sin-github) CONSULTAR_GITHUB=false ;;
    --informe) INFORME="${2:?Falta el nombre del archivo}"; shift ;;
    *) echo "Opción desconocida: $1"; exit 2 ;;
  esac
  shift
done

FILAS=$(mktemp)
BLOQUEANTES=0
FALLOS_MENORES=0
TOTAL=0
PASS=0

# registrar <id> <severidad> <norma> <descripción> <resultado PASS|FAIL|SKIP> [detalle]
registrar() {
  local id=$1 sev=$2 norma=$3 desc=$4 res=$5 detalle=${6:-}
  TOTAL=$((TOTAL + 1))
  local icono="OK"
  case "$res" in
    PASS) PASS=$((PASS + 1)) ;;
    SKIP) icono="OMITIDO" ;;
    FAIL)
      icono="FALLA"
      if [ "$sev" = "CRÍTICA" ] || [ "$sev" = "ALTA" ]; then BLOQUEANTES=$((BLOQUEANTES + 1)); else FALLOS_MENORES=$((FALLOS_MENORES + 1)); fi
      ;;
  esac
  printf '| %s | %s | %s | %s | %s | %s |\n' "$id" "$sev" "$norma" "$desc" "$icono" "$detalle" >> "$FILAS"
  printf '%-8s %-8s %-7s %s%s\n' "$id" "$sev" "$icono" "$desc" "${detalle:+  → $detalle}"
}

# comprobar <id> <severidad> <norma> <descripción> <detalle si falla> -- <comando que debe devolver 0>
comprobar() {
  local id=$1 sev=$2 norma=$3 desc=$4 detalle=$5
  shift 6
  if "$@" >/dev/null 2>&1; then registrar "$id" "$sev" "$norma" "$desc" PASS; else registrar "$id" "$sev" "$norma" "$desc" FAIL "$detalle"; fi
}

# --- Funciones auxiliares de comprobación (sobre los archivos del repositorio) ---------------------------

dockerfile_sin_root() {
  local ultimo
  ultimo=$(grep -E '^USER[[:space:]]+' Dockerfile | tail -1 | awk '{print $2}')
  [ -n "$ultimo" ] && [ "$ultimo" != "root" ] && [ "$ultimo" != "0" ]
}

dockerfile_base_fijada() {
  # Ninguna instrucción FROM usa ":latest" ni queda sin etiqueta de versión.
  # "FROM <etapa>" (p. ej. "FROM build AS pruebas") referencia una etapa anterior del mismo Dockerfile, no una imagen.
  ! awk '
    tolower($1) == "from" {
      imagen = $2
      if (imagen == "--platform" || imagen ~ /^--/) imagen = $3
      if (imagen in etapas) { if (tolower($(NF-1)) == "as") etapas[$NF] = 1; next }
      if (imagen ~ /:latest$/ || imagen !~ /:/) { print "SIN_VERSION " imagen }
      if (tolower($(NF-1)) == "as") etapas[$NF] = 1
    }' Dockerfile | grep -q .
}

manifiestos_con_limites() {
  # Cada contenedor declara límites de CPU y memoria
  local f imagenes limites
  for f in k8s/app.yaml k8s/mysql.yaml; do
    imagenes=$(grep -cE '^[[:space:]]+image:' "$f")
    limites=$(grep -cE '^[[:space:]]+limits:' "$f")
    [ "$imagenes" -gt 0 ] && [ "$limites" -ge "$imagenes" ] || return 1
  done
}

manifiestos_sin_escalada() {
  local f imagenes n
  for f in k8s/app.yaml k8s/mysql.yaml; do
    imagenes=$(grep -cE '^[[:space:]]+image:' "$f")
    n=$(grep -cE 'allowPrivilegeEscalation:[[:space:]]*false' "$f")
    [ "$imagenes" -gt 0 ] && [ "$n" -ge "$imagenes" ] || return 1
  done
}

manifiestos_sin_latest() {
  ! grep -RnE 'image:[[:space:]]+[^[:space:]]+:latest' k8s docker-compose.yml 2>/dev/null | grep -q .
}

# sin_coincidencias <argumentos de git grep>: éxito solo si git grep no encuentra nada (código 1).
# Si git grep falla (código 2 o más, p. ej. una expresión regular inválida) se considera un fallo del control:
# un detector que no se puede ejecutar nunca debe dar por bueno el repositorio.
sin_coincidencias() {
  git grep "$@" >/dev/null 2>&1
  [ $? -eq 1 ]
}

secretos_en_repositorio() {
  [ -z "$(git ls-files '.env' '*.pem' '*.key' '*.p12')" ] &&
    sin_coincidencias -InE '(ghp_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{50,}|AKIA[0-9A-Z]{16}|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----)' \
        -- . ':!scripts/auditoria-cumplimiento.sh' &&
    sin_coincidencias -InEi '^[[:space:]]*(spring\.datasource\.password|password|db_password|secret_key)[[:space:]]*[:=][[:space:]]*["'"'"']?[A-Za-z0-9!@#%^&*_-]{6,}' \
        -- '*.properties' '*.yml' '*.yaml' ':!*.example*' ':!*example.yaml' ':!src/test/*'
}

cobertura_minima_ok() {
  local minimo
  minimo=$(sed -n 's|.*<jacoco.minimo.lineas>\([0-9.]*\)</jacoco.minimo.lineas>.*|\1|p' pom.xml | head -1)
  [ -n "$minimo" ] && awk -v m="$minimo" 'BEGIN { exit !(m >= 0.80) }'
}

pipeline_con_bloqueos() {
  grep -q 'severity-threshold=high' .github/workflows/ci-cd.yml &&
    grep -q 'severity-threshold=critical' .github/workflows/ci-cd.yml &&
    grep -qE '^\s+needs:\s*\[pruebas, seguridad' .github/workflows/ci-cd.yml
}

pipeline_permisos_minimos() {
  grep -qE '^permissions:' .github/workflows/ci-cd.yml &&
    ! grep -qE 'permissions:\s*write-all' .github/workflows/ci-cd.yml
}

acciones_fijadas_por_sha() {
  # Toda acción de terceros (no "actions/" ni "github/") debe fijarse por hash de commit completo, no por etiqueta
  ! grep -E '^[[:space:]]*(-[[:space:]]+)?uses:' .github/workflows/*.yml |
    grep -vE 'uses:[[:space:]]+(actions|github)/' |
    grep -vE '@[0-9a-f]{40}([[:space:]]|$)' | grep -q .
}

observabilidad_configurada() {
  grep -q 'micrometer-registry-prometheus' pom.xml &&
    grep -q 'prometheus.io/scrape' k8s/app.yaml &&
    grep -qE 'livenessProbe:' k8s/app.yaml && grep -qE 'readinessProbe:' k8s/app.yaml &&
    [ -f k8s/observabilidad/dashboards/ecomarket.json ]
}

# --- Controles sobre el repositorio -----------------------------------------------------------------------

echo "Auditoría de cumplimiento — $(date '+%Y-%m-%d %H:%M')"
echo

comprobar SEC-01 CRÍTICA "CIS Docker 4.1 · ISO 27001 A.8.2" "La imagen Docker no se ejecuta como root" \
  "Falta la instrucción USER o apunta a root en el Dockerfile" -- dockerfile_sin_root
comprobar SEC-02 CRÍTICA "OWASP A02 · ISO 27001 A.8.24" "No hay secretos ni credenciales en el código versionado" \
  "Se encontró un secreto, clave privada o archivo .env versionado (revisar con git grep)" -- secretos_en_repositorio
comprobar SEC-03 ALTA "CIS Docker 4.2" "Las imágenes base usan una versión fija (no :latest)" \
  "Una instrucción FROM usa :latest o no indica versión" -- dockerfile_base_fijada
comprobar SEC-04 ALTA "CIS Kubernetes 5.2 · Pod Security Standards" "Los contenedores impiden la escalada de privilegios" \
  "Falta allowPrivilegeEscalation: false en algún contenedor de k8s/" -- manifiestos_sin_escalada
comprobar SEC-05 ALTA "CIS Kubernetes 5.4 · ISO 27001 A.8.6" "Todos los contenedores declaran límites de CPU y memoria" \
  "Falta resources.limits en algún contenedor de k8s/" -- manifiestos_con_limites
comprobar SEC-06 ALTA "CIS Kubernetes 5.7 · Pod Security Standards" "El namespace exige el perfil de seguridad 'restricted'" \
  "k8s/namespace.yaml no tiene pod-security.kubernetes.io/enforce: restricted" -- grep -q 'pod-security.kubernetes.io/enforce: restricted' k8s/namespace.yaml
comprobar SEC-07 MEDIA "CIS Kubernetes 5.3" "Existe una NetworkPolicy que limita el acceso a la base de datos" \
  "No se encontró k8s/networkpolicy.yaml con kind NetworkPolicy" -- grep -q 'kind: NetworkPolicy' k8s/networkpolicy.yaml
comprobar SEC-08 MEDIA "CIS Docker 4.6 · ISO 27001 A.8.9" "Los manifiestos no usan imágenes con la etiqueta :latest" \
  "Se usa :latest en k8s/ o docker-compose.yml" -- manifiestos_sin_latest

comprobar CAL-01 ALTA "ISO/IEC 25010 · NIST SSDF PW.8" "La cobertura mínima de pruebas exigida es al menos 80 %" \
  "jacoco.minimo.lineas en pom.xml es menor que 0.80 o no existe" -- cobertura_minima_ok
comprobar CAL-02 ALTA "NIST SSDF PW.7 · OWASP SAMM" "El pipeline bloquea ante vulnerabilidades altas/críticas y no construye si fallan pruebas o seguridad" \
  "ci-cd.yml no define los umbrales de Snyk o la dependencia entre etapas" -- pipeline_con_bloqueos
comprobar CAL-03 MEDIA "NIST SSDF PO.5 · ISO 27001 A.8.2" "El pipeline declara permisos mínimos para el token" \
  "ci-cd.yml no declara 'permissions:' a nivel de workflow o usa write-all" -- pipeline_permisos_minimos
comprobar CAL-06 ALTA "OWASP CI/CD-SEC-3 · NIST SSDF PS.1" "Las acciones de terceros del pipeline están fijadas por hash de commit" \
  "Hay una acción de terceros referenciada por etiqueta (@vX) en lugar de su hash SHA" -- acciones_fijadas_por_sha
comprobar CAL-04 MEDIA "ISO 27001 A.8.15/A.8.16" "Monitoreo configurado: métricas, probes, dashboard y logs" \
  "Falta el registro Prometheus, la anotación de scraping, las probes o el dashboard" -- observabilidad_configurada
comprobar CAL-05 BAJA "ISO 27001 A.5.37" "Existe documentación de contribución y actualización automática de dependencias" \
  "Falta CONTRIBUTING.md o .github/dependabot.yml" -- sh -c 'test -f CONTRIBUTING.md && test -f .github/dependabot.yml'

# --- Controles sobre GitHub (protección de ramas) --------------------------------------------------------

auditar_rama() {
  local rama=$1 pref=$2 info proteccion
  info=$(gh api "repos/${REPO}/branches/${rama}" 2>&1) || {
    registrar "${pref}-01" ALTA "ISO 27001 A.8.32" "La rama ${rama} existe y se puede consultar" SKIP "no se pudo leer: ${info:0:80}"
    return
  }
  if ! printf '%s' "$info" | grep -qE '"protected":[[:space:]]*true'; then
    registrar "${pref}-01" CRÍTICA "ISO 27001 A.8.32 · NIST SSDF PO.3" "La rama ${rama} tiene protección activada" FAIL "sin branch protection: se puede hacer push directo"
    return
  fi
  registrar "${pref}-01" CRÍTICA "ISO 27001 A.8.32 · NIST SSDF PO.3" "La rama ${rama} tiene protección activada" PASS

  proteccion=$(gh api "repos/${REPO}/branches/${rama}/protection" 2>&1) || {
    registrar "${pref}-02" ALTA "ISO 27001 A.8.32" "Detalle de reglas de ${rama} (revisiones y checks)" SKIP "el token no tiene permisos de administrador"
    return
  }
  local compacto
  compacto=$(printf '%s' "$proteccion" | tr -d '[:space:]')
  case "$compacto" in
    *'"required_pull_request_reviews"'*) registrar "${pref}-02" ALTA "ISO 27001 A.5.3 · NIST SSDF PS.1" "${rama}: exige pull request con revisión antes del merge" PASS ;;
    *) registrar "${pref}-02" ALTA "ISO 27001 A.5.3 · NIST SSDF PS.1" "${rama}: exige pull request con revisión antes del merge" FAIL "falta required_pull_request_reviews" ;;
  esac
  case "$compacto" in
    *'"required_status_checks"'*'"contexts":['*'Análisisdeseguridad'*) registrar "${pref}-03" ALTA "NIST SSDF PW.7" "${rama}: exige que el pipeline (pruebas y seguridad) pase antes del merge" PASS ;;
    *'"required_status_checks"'*'"checks":[{'*) registrar "${pref}-03" ALTA "NIST SSDF PW.7" "${rama}: exige que el pipeline (pruebas y seguridad) pase antes del merge" PASS ;;
    *) registrar "${pref}-03" ALTA "NIST SSDF PW.7" "${rama}: exige que el pipeline (pruebas y seguridad) pase antes del merge" FAIL "faltan los checks requeridos" ;;
  esac
  case "$compacto" in
    *'"allow_force_pushes":{"enabled":false}'*) registrar "${pref}-04" MEDIA "ISO 27001 A.8.15" "${rama}: prohíbe force push (se conserva el historial)" PASS ;;
    *) registrar "${pref}-04" MEDIA "ISO 27001 A.8.15" "${rama}: prohíbe force push (se conserva el historial)" FAIL "force push permitido" ;;
  esac
}

if [ "$CONSULTAR_GITHUB" = true ]; then
  if command -v gh >/dev/null 2>&1; then
    REPO="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null || true)}"
    if [ -n "$REPO" ]; then
      auditar_rama main GH-MAIN
      auditar_rama develop GH-DEV
    else
      registrar GH-00 ALTA "ISO 27001 A.8.32" "Protección de ramas en GitHub" SKIP "no se pudo determinar el repositorio (define REPO=dueño/repo)"
    fi
  else
    registrar GH-00 ALTA "ISO 27001 A.8.32" "Protección de ramas en GitHub" SKIP "la CLI gh no está instalada"
  fi
fi

# --- Informe -------------------------------------------------------------------------------------------------

{
  echo "## Auditoría de cumplimiento"
  echo
  echo "| ID | Severidad | Norma de referencia | Control | Resultado | Detalle |"
  echo "|----|-----------|---------------------|---------|-----------|---------|"
  cat "$FILAS"
  echo
  echo "**Resumen:** ${PASS}/${TOTAL} controles cumplidos · ${BLOQUEANTES} fallas bloqueantes (críticas/altas) · ${FALLOS_MENORES} fallas menores."
  if [ "$BLOQUEANTES" -gt 0 ]; then
    echo
    echo "**El pipeline se detiene:** hay controles críticos o altos sin cumplir."
  fi
} > "$INFORME"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$INFORME" >> "$GITHUB_STEP_SUMMARY"
rm -f "$FILAS"

echo
echo "Resumen: ${PASS}/${TOTAL} cumplidos · ${BLOQUEANTES} bloqueantes · ${FALLOS_MENORES} menores. Informe: ${INFORME}"
if [ "$BLOQUEANTES" -gt 0 ]; then
  echo "::error title=Auditoría de cumplimiento::${BLOQUEANTES} control(es) crítico(s) o alto(s) no cumplen la política; el pipeline se detiene"
  exit 1
fi
