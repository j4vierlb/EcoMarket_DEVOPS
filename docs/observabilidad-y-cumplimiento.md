# Observabilidad y cumplimiento — Evaluación Parcial 3

Este documento describe cómo el pipeline CI/CD de EcoMarket incorpora monitoreo, métricas, dashboards y validación de cumplimiento, y dónde está cada pieza en el repositorio.

## 1. Mapa de la pauta

| Indicador | Qué se pide | Dónde está |
|-----------|-------------|------------|
| IE1 | Monitoreo de logs, métricas, errores y disponibilidad | [`k8s/observabilidad/`](../k8s/observabilidad) (Prometheus, Loki, Alloy), [`application.properties`](../src/main/resources/application.properties) |
| IE2 | Despliegue orquestado con monitoreo automatizado | Job `despliegue-produccion` de [`ci-cd.yml`](../.github/workflows/ci-cd.yml), [`k8s/app.yaml`](../k8s/app.yaml) |
| IE3 | Dashboard con métricas del pipeline y del sistema | [`k8s/observabilidad/dashboards/ecomarket.json`](../k8s/observabilidad/dashboards/ecomarket.json), [`scripts/publicar-metricas-ci.sh`](../scripts/publicar-metricas-ci.sh) |
| IE4 | Documentar la integración y la toma de decisiones | Este documento (secciones 4 y 6) |
| IE5 | Políticas de cumplimiento automatizadas | [`scripts/auditoria-cumplimiento.sh`](../scripts/auditoria-cumplimiento.sh), JaCoCo, Snyk, SonarQube Cloud, protección de ramas |
| IE6 | El pipeline se detiene ante fallas críticas | Sección 7 de este documento |

## 2. Arquitectura

```mermaid
flowchart LR
    subgraph CI["GitHub Actions"]
        T[Pruebas + JaCoCo + SonarQube Cloud] --> I[Imagen]
        S[Snyk] --> I
        C[Auditoría de cumplimiento] --> I
        I --> D[Despliegue en Kubernetes]
    end
    D -->|publica tiempo de despliegue,<br/>cobertura y pruebas| PG[Pushgateway]
    subgraph K8S["Clúster Kubernetes"]
        subgraph ECO["namespace ecomarket"]
            A[API EcoMarket x2..5<br/>/actuator/prometheus] --- DB[(MySQL)]
        end
        subgraph MON["namespace monitoreo"]
            P[Prometheus<br/>reglas de alerta] --> G[Grafana<br/>dashboard]
            PG --> P
            AL[Alloy] --> L[Loki] --> G
        end
        A -->|métricas cada 15 s| P
        A -->|logs JSON vía API de Kubernetes| AL
    end
    P -->|puerta de calidad post-despliegue| D
```

## 3. Monitoreo (IE1)

### Qué se mide y de dónde sale

| Señal | Fuente | Métrica / consulta | Dónde se ve |
|-------|--------|--------------------|-------------|
| Disponibilidad | Prometheus (`up`) | `up{job="ecomarket"}` | Panel "Instancias activas", "Disponibilidad (1 h)", "Estado por instancia" |
| Uso de la API | Micrometer | `http_server_requests_seconds_count` por endpoint y método | "Peticiones por segundo", "Peticiones por endpoint" |
| Errores HTTP | Micrometer | mismo contador, filtrado por `status=~"4.."` / `"5.."` | "Tasa de errores 5xx", "Respuestas 4xx / 5xx" |
| Latencia | Micrometer | `http_server_requests_seconds_bucket` (histograma) | "Latencia p95 y p99" |
| CPU y memoria | Micrometer (JVM) | `process_cpu_usage`, `jvm_memory_used_bytes` | "CPU por instancia", "Memoria heap por instancia" |
| Hilos y conexiones a BD | Micrometer | `jvm_threads_live_threads`, `hikaricp_connections_*` | "Hilos de la JVM", "Conexiones a la base de datos" |
| Errores registrados | Logback + Micrometer | `logback_events_total{level="error"}` | "Errores y advertencias registrados en logs" |
| Logs | Alloy → Loki | `{namespace="ecomarket", app="ecomarket"}` | Sección "Logs de la aplicación" |

Los logs de la API en Kubernetes se emiten en JSON (formato ECS, variable `LOGGING_STRUCTURED_FORMAT_CONSOLE` en [`configmap.yaml`](../k8s/configmap.yaml)), de modo que Loki puede filtrar por nivel (`| json | log_level="ERROR"`).

### Alertas

Definidas en el ConfigMap `prometheus-config` ([`prometheus.yaml`](../k8s/observabilidad/prometheus.yaml)). No hay Alertmanager: las alertas se ven en Prometheus (pestaña *Alerts*) y en el panel "Alertas activas".

| Alerta | Condición | Severidad |
|--------|-----------|-----------|
| `EcoMarketInstanciaCaida` | Una instancia sin responder 1 min | critical |
| `EcoMarketSinInstancias` | Ninguna instancia disponible 1 min | critical |
| `EcoMarketTasaErrores5xxAlta` | Más de 5 % de respuestas 5xx durante 2 min | critical |
| `EcoMarketErroresEnLogs` | Líneas ERROR en los últimos 5 min | warning |
| `EcoMarketLatenciaP95Alta` | p95 mayor a 1 s durante 5 min | warning |
| `EcoMarketCPUAlta` | CPU media mayor a 80 % durante 5 min | warning |
| `EcoMarketMemoriaHeapAlta` | Heap mayor a 90 % del máximo durante 5 min | warning |

### Seguridad del monitoreo

- El endpoint `/actuator/prometheus` es accesible solo dentro del clúster; en staging, nginx lo bloquea hacia el exterior ([`nginx.conf`](../docker/nginx/nginx.conf)).
- Prometheus y Alloy solo tienen permiso (Role) para leer pods del namespace `ecomarket`, no del clúster completo.
- Grafana exige usuario y contraseña; la contraseña se genera aleatoriamente en cada despliegue del pipeline.
- Los errores inesperados devuelven un 500 sin detalles internos y se registran con nivel ERROR ([`GlobalExceptionHandler`](../src/main/java/com/grupo3/EcoMarket/exception/GlobalExceptionHandler.java)).

## 4. Despliegue orquestado e integración en el pipeline (IE2, IE4)

El job `despliegue-produccion` crea un clúster Kubernetes efímero con kind y ejecuta, en este orden:

| Paso | Qué hace | Aporte a la observabilidad |
|------|----------|----------------------------|
| 1 | Crea el clúster y `metrics-server` | Permite al HPA leer CPU |
| 2 | Despliega el stack de `k8s/observabilidad/` y espera a que esté listo | El monitoreo existe **antes** que la API, así que ve el primer pod |
| 3 | Despliega la versión anterior y luego actualiza a la nueva (rolling update) | Prometheus descubre cada pod por su anotación `prometheus.io/scrape` |
| 4 | Verifica el despliegue: rollout, prueba de humo y **puerta de calidad con datos de Prometheus** ([`verificar-slo.sh`](../scripts/verificar-slo.sh)) | Si falta una réplica o hay errores 5xx, se revierte automáticamente |
| 5 | Mide el tiempo de despliegue | Métrica `ecomarket_ci_deploy_duration_seconds` |
| 6 | Prueba de carga y autoescalado | Genera datos reales de CPU, latencia y réplicas |
| 7 | Publica las métricas del pipeline en el Pushgateway y genera el reporte ([`reporte-observabilidad.sh`](../scripts/reporte-observabilidad.sh)) | Verifica que Prometheus lee la API, que el dashboard se cargó y que Loki recibe logs |

Resultados de cada ejecución: la pestaña *Summary* del run (tablas de despliegue y observabilidad) y el artefacto `observabilidad-<commit>` (consultas, reglas de alerta, targets y el JSON del dashboard cargado en Grafana).

### Herramienta → dato → decisión

| Herramienta | Dato que produce | Decisión que habilita |
|-------------|------------------|-----------------------|
| JaCoCo | Cobertura de líneas | Menos de 80 %: el pipeline se detiene; no se construye imagen |
| SonarQube Cloud | Bugs, vulnerabilidades, duplicación, Quality Gate | Quality Gate en rojo: el pipeline se detiene |
| Snyk (dependencias, código, imagen) | Vulnerabilidades por severidad | Alta o crítica: el pipeline se detiene |
| Auditoría de cumplimiento | Estado de cada control de política | Control crítico o alto incumplido: el pipeline se detiene |
| Prometheus (`verificar-slo.sh`) | Réplicas vivas y errores 5xx tras el despliegue | Falla: rollback automático |
| Prometheus (alertas) | CPU, memoria, latencia, errores | Orientan si escalar, revertir o investigar |
| HPA + métricas de CPU | Réplicas bajo carga | Confirma que el autoescalado cumple su objetivo (70 % de CPU) |
| Dashboard (tiempo de despliegue) | Segundos por despliegue | Un aumento entre versiones indica problemas de arranque o de probes |

### Justificación técnica

Elegí Prometheus y Grafana porque son gratis, se pueden usar en cualquier lado y no me obligan a depender de AWS, como pasaría con CloudWatch, que además se paga. Prometheus va anotando cada 15 segundos cómo está funcionando la aplicación, otra herramienta guarda los registros de lo que pasa, y Grafana lo muestra todo en una pantalla fácil de leer. Para los datos del proceso de despliegue, como cuánto demoró y qué tanto del código se probó, usé un lugar donde se guardan, porque ese proceso dura pocos minutos y se apaga antes de que Prometheus alcance a mirarlo. Con esos datos se toman decisiones: si se prueba menos del 80 % del código, no se sigue adelante, y después de publicar una versión, se revisa que esté funcionando bien, y si no, se vuelve sola a la anterior.

Prefería que las reglas las revisara el sistema solo y no una persona, porque uno se cansa o se olvida y el sistema siempre revisa igual. Usé herramientas distintas para cada cosa: una mide cuánto código está probado, otra revisa la calidad, otra busca fallas de seguridad y otra revisa que no se suba nada sin pasar los controles. Esto se vio en la práctica, porque la herramienta de seguridad frenó todo por 4 fallas graves en Spring y se arregló actualizando la versión, y la de calidad frenó develop porque unas piezas externas no estaban fijadas de forma segura.

## 5. Dashboard (IE3)

Archivo: [`ecomarket.json`](../k8s/observabilidad/dashboards/ecomarket.json). Se publica como ConfigMap y Grafana lo carga solo al arrancar (*provisioning*), por lo que cada despliegue del pipeline deja el dashboard operativo sin pasos manuales.

| Sección | Paneles |
|---------|---------|
| Disponibilidad | Instancias activas, disponibilidad 1 h, tiempo en línea, alertas activas, estado por instancia |
| Tráfico y errores | Peticiones por segundo por código, tasa 5xx, latencia p95/p99, errores en logs, respuestas 4xx/5xx, peticiones por endpoint |
| Uso de recursos | CPU, memoria heap, réplicas, hilos, conexiones a BD |
| Pipeline CI/CD | Resultado, **tiempo de despliegue**, **cobertura de pruebas**, pruebas ejecutadas y fallidas, último despliegue, versión desplegada (commit, ejecución, autor) |
| Logs | Líneas por nivel y visor de logs (Loki) |

Cada panel incluye una descripción (ícono de información) que indica qué decisión apoya.

**Cómo verlo:**

```bash
scripts/observabilidad-local.sh subir    # clúster kind local con la API y el monitoreo (requiere Docker y kind)
scripts/observabilidad-local.sh abrir    # Grafana en http://localhost:3000 (admin / admin)
scripts/observabilidad-local.sh carga    # 3 minutos de tráfico: CPU, latencia y autoescalado
scripts/observabilidad-local.sh error    # errores 4xx/5xx para ver logs y alertas
scripts/observabilidad-local.sh bajar    # elimina el clúster
```

## 6. Políticas de cumplimiento (IE5)

| Política | Herramienta | Dónde se aplica | Acción |
|----------|-------------|-----------------|--------|
| Cobertura mínima de 80 % | JaCoCo (`pom.xml`) | Job `pruebas` | Falla el build |
| Quality Gate de calidad | SonarQube Cloud | Job `pruebas` | Falla el job si el gate no se cumple |
| Sin vulnerabilidades altas/críticas | Snyk (dependencias, código, imagen) | Jobs `seguridad` e `imagen` | Falla el job |
| Políticas de seguridad y configuración | [`auditoria-cumplimiento.sh`](../scripts/auditoria-cumplimiento.sh) | Job `cumplimiento` | Falla si hay controles críticos o altos incumplidos |
| Ramas `main` y `develop` protegidas | Branch protection (GitHub) | Repositorio | Impide push directo; exige PR, revisión y pipeline en verde |
| Dependencias actualizadas | Dependabot | Repositorio | Abre PRs semanales |
| Secretos fuera del código | Secret scanning + control SEC-02 | Repositorio y job `cumplimiento` | Bloquea el push / falla la auditoría |
| Procedencia de la imagen | SBOM y atestaciones firmadas | Job `imagen` | Trazabilidad commit → imagen |

### Controles de la auditoría

Cada control declara severidad y una norma de referencia (OWASP, CIS Docker/Kubernetes, ISO/IEC 27001:2022 Anexo A, NIST SSDF). Son referencias de buenas prácticas: el script no certifica cumplimiento normativo.

| ID | Severidad | Control |
|----|-----------|---------|
| SEC-01 | Crítica | La imagen Docker no se ejecuta como root |
| SEC-02 | Crítica | No hay secretos, claves privadas ni `.env` en el código versionado |
| SEC-03 | Alta | Las imágenes base usan versión fija |
| SEC-04 | Alta | Los contenedores impiden la escalada de privilegios |
| SEC-05 | Alta | Todos los contenedores declaran límites de CPU y memoria |
| SEC-06 | Alta | El namespace exige el perfil Pod Security `restricted` |
| SEC-07 | Media | Existe NetworkPolicy para la base de datos |
| SEC-08 | Media | Los manifiestos no usan `:latest` |
| CAL-01 | Alta | La cobertura mínima exigida es al menos 80 % |
| CAL-02 | Alta | El pipeline bloquea por vulnerabilidades y encadena las etapas |
| CAL-03 | Media | El pipeline declara permisos mínimos |
| CAL-04 | Media | Monitoreo configurado (métricas, probes, dashboard) |
| CAL-05 | Baja | Existe guía de contribución y Dependabot |
| CAL-06 | Alta | Las acciones de terceros del pipeline están fijadas por hash de commit (cadena de suministro) |
| GH-MAIN-01 / GH-DEV-01 | Crítica | `main` y `develop` tienen protección de rama |
| GH-*-02..04 | Alta/Media | Exigen PR con revisión, checks del pipeline y prohíben force push (requiere `AUDIT_TOKEN`) |

Se puede ejecutar a mano: `scripts/auditoria-cumplimiento.sh` (agrega `--sin-github` para omitir la consulta a GitHub).

### Configuración necesaria (una sola vez)

1. **Protección de ramas** (requiere ser administrador del repositorio): `scripts/aplicar-proteccion-ramas.sh --dry-run` muestra las reglas; sin `--dry-run` las aplica a `main` y `develop`. Hacerlo **antes** de abrir el pull request: la auditoría falla mientras las ramas estén sin protección.
2. **SonarQube Cloud**: iniciar sesión en [sonarcloud.io](https://sonarcloud.io) con GitHub, importar el repositorio, desactivar *Automatic Analysis* (el análisis lo hace el pipeline) y guardar el token como secret `SONAR_TOKEN`. Si el proyecto o la organización tienen otro nombre, definir las variables del repositorio `SONAR_ORGANIZATION` y `SONAR_PROJECT_KEY`.
3. **(Opcional) `AUDIT_TOKEN`**: token fine-grained con permiso *Administration: read* para auditar también el detalle de las reglas de protección.

## 7. El pipeline se detiene ante fallas críticas (IE6)

Barreras automáticas:

| Falla | Barrera | Resultado |
|-------|---------|-----------|
| Cobertura bajo 80 % | JaCoCo `check` | `pruebas` falla; no hay imagen ni despliegue |
| Quality Gate de Sonar en rojo | `sonar:sonar` con `qualitygate.wait=true` | `pruebas` falla |
| Vulnerabilidad alta o crítica | Snyk con `--severity-threshold` | `seguridad` o `imagen` fallan |
| Política incumplida (p. ej. contenedor como root, secreto en el código, rama sin protección) | `auditoria-cumplimiento.sh` | `cumplimiento` falla |
| Versión desplegada no sana | `verificar-slo.sh` + prueba de humo | Rollback automático y el job termina en rojo |

Como `imagen` depende de `pruebas`, `seguridad` y `cumplimiento`, **ninguna falla llega a producción**.

### Cómo demostrarlo

En *Actions › EcoMarket CI/CD › Run workflow* (rama `main` o cualquier otra), el campo **demo_falla** inyecta una falla **solo en el runner** (el repositorio no cambia) y no permite construir ni publicar imágenes:

| `demo_falla` | Qué se inyecta | Job que debe fallar |
|--------------|----------------|---------------------|
| `cobertura` | Se eliminan las pruebas del runner | `Pruebas unitarias, integración y cobertura` |
| `vulnerabilidad` | Se agrega `log4j-core 2.14.1` (CVE-2021-44228) | `Análisis de seguridad (Snyk)` |
| `auditoria` | El Dockerfile pasa a `USER root` | `Auditoría de cumplimiento y políticas` |
| *(casilla `simular_fallo`)* | Se despliega una imagen inexistente | Rollback automático en producción |

En los tres primeros casos los jobs siguientes (`imagen` y los despliegues) quedan omitidos.

### Evidencias

**Demostraciones con falla inyectada** (ejecución manual en `main`; en todas, `imagen` y los despliegues quedaron omitidos):

| Demostración | Ejecución | Job que falló |
|--------------|-----------|---------------|
| `demo_falla = cobertura` | [https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46195570564](https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46195570564) | Pruebas unitarias, integración y cobertura (JaCoCo bajo 80 %) |
| `demo_falla = vulnerabilidad` | [https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46195674691](https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46195674691) | Análisis de seguridad (Snyk) |
| `demo_falla = auditoria` | [https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46195846585](https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46195846585) | Auditoría de cumplimiento y políticas |
| `simular_fallo` (rollback) | [https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46195998624](https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46195998624) | Despliegue en producción: la versión defectuosa no pasa la verificación y se revierte a la versión `61acbf6`, que vuelve a responder (el job termina en rojo a propósito) |

**Bloqueos reales durante el desarrollo** (no fueron simulados):

| Qué ocurrió | Ejecución | Cómo se resolvió |
|-------------|-----------|------------------|
| Snyk detuvo el pull request #18 por 4 vulnerabilidades altas en Spring 7.0.10 | [https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46176852280](https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46176852280) | Actualización a Spring Boot 4.1.3 |
| El Quality Gate de SonarQube Cloud detuvo `develop`: 10 avisos de seguridad por acciones de GitHub sin fijar por hash (nota C, se exige A) | [https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46181615770](https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46181615770) | PR #19: acciones de terceros fijadas por hash y control de auditoría CAL-06 |

**Despliegue exitoso a producción con monitoreo:** [https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46191257090](https://github.com/j4vierlb/EcoMarket_DEVOPS/actions/runs/46191257090). En su *Summary* y en el artefacto `observabilidad-*` quedan las mediciones reales: 5 de 5 instancias leídas por Prometheus, autoescalado de 2 a 5 réplicas, 9.712 peticiones con 0 errores 5xx, 25 paneles de dashboard cargados, 256 líneas de log recibidas en Loki y 33 s de tiempo de despliegue.

#### Capturas

SonarQube Cloud detiene el pipeline (Quality Gate fallido por la condición *Security Rating*):

![Quality Gate fallido](evidencias/sonar-quality-gate-fallido.png)

Causa: avisos de seguridad por acciones de terceros sin fijar por hash de commit:

![Avisos de seguridad de Sonar](evidencias/sonar-avisos-seguridad.png)

Dashboard de Grafana, disponibilidad e instancias:

![Disponibilidad](evidencias/grafana-disponibilidad.png)

Dashboard de Grafana bajo carga: tráfico por código HTTP y por endpoint, latencia p95/p99 y 5 instancias activas tras el autoescalado:

![Tráfico y errores bajo carga](evidencias/grafana-trafico-y-errores.png)

Dashboard de Grafana, recursos y sección del pipeline. **Nota:** en el entorno local, la sección "Pipeline CI/CD" muestra valores de ejemplo que publica `scripts/observabilidad-local.sh`; los valores reales de cada ejecución están en el reporte del pipeline citado arriba.

![Recursos y pipeline](evidencias/grafana-recursos-y-pipeline.png)

SonarQube Cloud en `main`: Quality Gate aprobado (cobertura 87 %, duplicación 0 %). El gate evalúa el código nuevo; el panel de código completo mostraba además 7 avisos de seguridad abiertos (6 por recibir entidades de base de datos como cuerpo de las peticiones y 1 por CORS abierto a cualquier origen). Se corrigieron con objetos de solicitud (DTO) que impiden fijar el `id` desde el cliente y con CORS restringido a orígenes configurables (`ECOMARKET_CORS_ALLOWED_ORIGINS`), con pruebas en `SeguridadApiIT`:

![Quality Gate aprobado](evidencias/sonar-quality-gate-aprobado.png)

Protección de ramas en GitHub (*Settings › Branches*): reglas activas en `main` y `develop`:

![Protección de ramas](evidencias/github-proteccion-ramas.png)

Prometheus evaluando las reglas de alerta con datos reales: `EcoMarketLatenciaP95Alta` en estado *pending* (p95 de 3,14 s durante la prueba de carga; pasa a *firing* tras 5 minutos sostenidos):

![Alerta de latencia en Prometheus](evidencias/prometheus-alerta-latencia.png)

## 8. Limitaciones conocidas

- El clúster de producción es **kind efímero dentro del runner**: simula un entorno cloud, pero desaparece al terminar el job. Por eso el dashboard "en vivo" se ve con `scripts/observabilidad-local.sh` y, para cada ejecución del pipeline, queda el reporte y el JSON como artefacto. Los manifiestos de `k8s/` son los mismos que se usarían en un clúster cloud real.
- Prometheus, Loki y Grafana guardan sus datos en `emptyDir` (retención de 2 días): no sobreviven a un reinicio del pod.
- No hay Alertmanager: las alertas no envían correos ni mensajes.
- El Pushgateway conserva solo el último valor de cada métrica del pipeline; no hay histórico entre ejecuciones.
- Alloy envía a Loki los logs de todos los pods del namespace `ecomarket`, incluido MySQL.
- La configuración de Alloy, Loki y Grafana fue validada solo en forma estática (renderizado de Kustomize y pruebas de los scripts contra servidores simulados); su funcionamiento real se comprueba en la primera ejecución del pipeline o con el script local.

## 9. Uso de inteligencia artificial

Declaración exigida por la pauta (revisar y completar por el equipo):

- **Herramienta:** Claude Code (Anthropic, modelo Claude Sonnet 5.5).
- **Cómo se aplicó:** generación de borradores de manifiestos de Kubernetes, configuración de Prometheus/Loki/Alloy/Grafana, el JSON del dashboard, los scripts de `scripts/`, las pruebas `ObservabilidadIT` y el borrador de este documento; también depuración de errores durante la implementación.
- **Validación:** No acepté lo que armó la IA sin probarlo. Lo ejecuté y comprobé que funcionara de verdad: hice una prueba con mucha gente entrando a la vez en mi computador y vi que el sistema llegó a 5 copias; en la prueba del pipeline pasó de 2 a 5 copias, con 9.712 peticiones y ningún error grave. También comprobé que el sistema volvía solo a la versión anterior cuando algo salía mal, y revisé que los bloqueos fueran problemas reales.

  Referencia (formato APA 7): Anthropic. (2026). *Claude Code* (Claude Sonnet 5.5) [Modelo de lenguaje de gran tamaño]. https://www.anthropic.com.
- Las justificaciones técnicas, las conclusiones y las reflexiones individuales **no** fueron redactadas con IA.

## 10. Conclusiones

### Reflexión personal

Aprendí que todo el sistema está conectado, y que no sirve tener cada parte por separado. Por ejemplo, el control que revisa si una versión está sana necesita los datos de medición, por eso había que instalar eso primero. También entendí que es mucho mejor que el proceso se detenga a tiempo a que solo avise cuando ya es tarde.

Lo que más me costó fue una prueba que se quedaba pegada y nunca terminaba. Pensé que el problema estaba en la aplicación, pero con ayuda de la IA vimos que era una instrucción que esperaba algo que nunca iba a terminar. Se corrigió y recién ahí pude probar bien que el sistema crecía cuando había mucha gente. Mi aporte fue probar que todo funcionara de verdad y resolver, con ayuda de la IA, los problemas que fueron saliendo.

### Conclusiones

Logré que se pueda ver cómo está funcionando todo en una sola pantalla, que las versiones se publiquen de forma ordenada y que, si algo sale mal, se vuelva sola a la anterior. Además, las reglas se revisan solas y el proceso se detiene si algo importante falla, como pasó con las fallas de seguridad y con lo de la calidad. Si tuviera que mejorar algo, agregaría avisos automáticos para enterarme de los problemas sin tener que estar mirando la pantalla, y dejaría la prueba con mucha gente corriendo sola cada vez, no solo cuando yo me acuerde.
