# Estrategia de ramificación y flujo de trabajo

## 1. Modelos de ramificación

| Modelo | Cómo funciona | Ramas | Cuándo conviene | Desventaja |
|--------|---------------|-------|-----------------|------------|
| **Git Flow** | Una rama de integración (`develop`) recibe las funcionalidades; `main` solo contiene lo que está en producción. Las correcciones urgentes salen de `main`. | `main`, `develop`, `feature/*`, `hotfix/*` (y `release/*`) | Equipos con entornos separados (staging y producción) y versiones que se publican de forma controlada | Más ramas y más fusiones que gestionar |
| **GitHub Flow** | Existe una sola rama estable (`main`); cada cambio va en una rama corta que se fusiona por pull request y se despliega. | `main`, ramas cortas | Aplicaciones web con despliegue continuo y un único entorno | No distingue entre "listo para probar" y "listo para producción" |
| **Trunk-based** | Todos integran en `main` varias veces al día, con ramas de horas de vida o directamente, apoyándose en banderas de funcionalidad y en pruebas muy completas. | `main` (tronco) | Equipos grandes y maduros con pruebas automatizadas muy sólidas | Exige disciplina y cobertura alta; un error llega rápido a producción |

### Justificación de la elección

> **Pendiente (IE2):** explicar con tus palabras por qué este proyecto usa Git Flow frente a los otros dos modelos. Según la pauta, la justificación técnica debe ser redactada por ti.
>
> _[ESCRIBIR AQUÍ]_

## 2. Propósito de cada rama de este repositorio

| Rama | Propósito | Se crea desde | Se fusiona a | Protección |
|------|-----------|---------------|--------------|------------|
| `main` | Código en producción. Cada fusión despliega a producción. | — | — | Pull request, 1 revisión y pipeline en verde |
| `develop` | Integración: reúne lo terminado. Cada fusión despliega a staging. | `main` | `main` (versión candidata) | Pull request, 1 revisión y pipeline en verde |
| `feature/<nombre>` | Una funcionalidad nueva. | `develop` | `develop` por pull request | — |
| `hotfix/<nombre>` | Corrección urgente de un error en producción. | `main` | `main` y luego `develop` | — |
| `docs/<nombre>`, `fix/<nombre>` | Documentación y correcciones no urgentes. | `develop` | `develop` | — |
| `dependabot/*` | Actualizaciones automáticas de dependencias. | `develop` | `develop` | Pasa por el mismo pipeline |

## 3. Flujo de una funcionalidad (feature)

```bash
git clone https://github.com/j4vierlb/EcoMarket_DEVOPS.git && cd EcoMarket_DEVOPS
git checkout develop && git pull
git checkout -b feature/observabilidad           # 1. rama desde develop
# ... cambios ...
git add <archivos> && git commit -m "feat(observabilidad): exponer métricas Prometheus"   # 2. commits pequeños
git push -u origin feature/observabilidad        # 3. publicar la rama
gh pr create --base develop                      # 4. pull request hacia develop
# 5. el pipeline corre (pruebas, Sonar, Snyk, auditoría, imagen); 6. se fusiona con merge commit
```

Ejemplos reales: [#2 pipeline CI/CD](https://github.com/j4vierlb/EcoMarket_DEVOPS/pull/2), [#9 mejoras del pipeline](https://github.com/j4vierlb/EcoMarket_DEVOPS/pull/9), [#18 observabilidad](https://github.com/j4vierlb/EcoMarket_DEVOPS/pull/18).

## 4. Flujo de un hotfix

```bash
git checkout main && git pull
git checkout -b hotfix/<nombre>                  # 1. rama desde main (producción)
# ... corrección mínima ...
git commit -am "fix(...): describir el error y la corrección"
git push -u origin hotfix/<nombre>
gh pr create --base main                         # 2. pull request hacia main (se despliega a producción)
# 3. tras fusionar a main, sincronizar develop para no perder la corrección:
git checkout develop && git pull
git merge main                                   # o un pull request main -> develop
git push
```

## 5. Convenciones

**Commits** (estilo convencional): `feat`, `fix`, `docs`, `chore`, `refactor`, `test`, con alcance entre paréntesis y un mensaje que explique el *qué* y el *por qué*. Ejemplo: `fix(deps): actualizar Spring Boot a 4.1.3 para corregir 4 vulnerabilidades altas detectadas por Snyk`.

**Pull requests:** título claro, descripción con el problema y los cambios, y la verificación realizada. No se fusiona si el pipeline falla.

**Revisión y fusión:** `main` y `develop` exigen pull request, una aprobación y los cuatro controles del pipeline en verde (pruebas y cobertura, seguridad, auditoría de cumplimiento e imagen). Se prohíbe el force push. Las reglas se aplican con `scripts/aplicar-proteccion-ramas.sh` y se verifican con `scripts/auditoria-cumplimiento.sh`.

**Trazabilidad:** cada imagen se etiqueta con el commit (`sha-<commit>`), el despliegue en Kubernetes registra commit, ejecución y autor, y el historial de *Environments* de GitHub muestra qué se desplegó y cuándo.

**Trabajo ágil:** ramas pequeñas y de vida corta, integración frecuente a `develop`, entrega incremental y retroalimentación automática del pipeline en cada pull request.
