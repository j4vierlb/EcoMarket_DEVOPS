#!/usr/bin/env bash
# Aplica las reglas de protección de ramas (branch protection) a main y develop con la CLI de GitHub.
# Requiere: gh autenticado con permisos de administrador del repositorio.
# Uso:    scripts/aplicar-proteccion-ramas.sh [--dry-run]
# Opciones por variable de entorno:
#   REPO=dueño/repo             (por defecto, el repositorio del directorio actual)
#   ENFORCE_ADMINS=true         (por defecto false: el dueño puede saltarse las reglas en una emergencia)
#   APROBACIONES=1              (revisiones requeridas en cada pull request)
set -euo pipefail

DRY_RUN=false
[ "${1:-}" = "--dry-run" ] && DRY_RUN=true

REPO="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
ENFORCE_ADMINS="${ENFORCE_ADMINS:-false}"
APROBACIONES="${APROBACIONES:-1}"

# Nombres exactos de los jobs del pipeline (.github/workflows/ci-cd.yml) que deben pasar antes de hacer merge
CHECKS='[
  "Pruebas unitarias, integración y cobertura",
  "Análisis de seguridad (Snyk)",
  "Auditoría de cumplimiento y políticas",
  "Construir, probar y escanear imagen Docker"
]'

PAYLOAD=$(cat <<JSON
{
  "required_status_checks": { "strict": true, "contexts": ${CHECKS} },
  "enforce_admins": ${ENFORCE_ADMINS},
  "required_pull_request_reviews": {
    "required_approving_review_count": ${APROBACIONES},
    "dismiss_stale_reviews": true,
    "require_code_owner_reviews": false
  },
  "restrictions": null,
  "required_conversation_resolution": true,
  "allow_force_pushes": false,
  "allow_deletions": false
}
JSON
)

for RAMA in main develop; do
  echo "== ${REPO} · rama ${RAMA}"
  if [ "$DRY_RUN" = true ]; then
    echo "$PAYLOAD"
  else
    echo "$PAYLOAD" | gh api --method PUT "repos/${REPO}/branches/${RAMA}/protection" --input - --jq '"protegida: " + .url'
  fi
done

[ "$DRY_RUN" = true ] && echo "(simulación: no se cambió nada)" || echo "Listo. Verifica con: scripts/auditoria-cumplimiento.sh"
