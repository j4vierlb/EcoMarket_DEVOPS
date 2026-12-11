#!/usr/bin/env bash
# Exige APROBACIÓN MANUAL antes de desplegar en producción (GitHub Environments).
# Cada despliegue a "production" queda en espera hasta que un revisor autorizado lo apruebe en la pestaña Actions,
# y solo puede desplegarse desde ramas protegidas (main). Deja registro de quién aprobó y cuándo.
#
# Requiere: gh autenticado con permisos de administrador del repositorio.
# Uso:    scripts/proteger-entornos.sh [--dry-run]
#   REVISORES="usuario1 usuario2"   (por defecto, quien ejecuta el script)
set -euo pipefail

DRY_RUN=false
[ "${1:-}" = "--dry-run" ] && DRY_RUN=true

REPO="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
REVISORES="${REVISORES:-$(gh api user --jq .login)}"

IDS=""
for usuario in $REVISORES; do
  id=$(gh api "users/$usuario" --jq .id)
  IDS="${IDS:+$IDS,}{\"type\":\"User\",\"id\":$id}"
done

# prevent_self_review=false: en un equipo de una persona, quien despliega también debe poder aprobar.
# Con más integrantes conviene ponerlo en true para que nadie apruebe su propio despliegue.
PAYLOAD=$(cat <<JSON
{
  "reviewers": [${IDS}],
  "prevent_self_review": false,
  "deployment_branch_policy": { "protected_branches": true, "custom_branch_policies": false }
}
JSON
)

echo "Entorno production en ${REPO}: revisores = ${REVISORES}"
if [ "$DRY_RUN" = true ]; then
  echo "$PAYLOAD"; echo "(simulación: no se cambió nada)"
else
  echo "$PAYLOAD" | gh api --method PUT "repos/${REPO}/environments/production" --input - \
    --jq '"configurado: reglas = " + ([.protection_rules[].type] | join(", "))'
  echo "Listo. El próximo despliegue a producción esperará aprobación en Actions."
fi
