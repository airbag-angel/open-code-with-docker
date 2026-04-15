# Ecosistema Docker — Arquitectura y funcionamiento

Este documento explica en profundidad cómo funcionan el `dockerfile`, `docker-compose.yml` y `.env` de este proyecto, cómo interactúan entre sí, las decisiones de diseño detrás de cada configuración, y los puntos de mejora identificados para futuras contribuciones.

---

## Índice

1. [Visión general del ecosistema](#1-visión-general-del-ecosistema)
2. [Flujo de construcción y ejecución](#2-flujo-de-construcción-y-ejecución)
3. [dockerfile — análisis línea a línea](#3-dockerfile--análisis-línea-a-línea)
4. [docker-compose.yml — análisis sección a sección](#4-docker-composeyml--análisis-sección-a-sección)
5. [.env — variables y su ciclo de vida](#5-env--variables-y-su-ciclo-de-vida)
6. [Modelo de seguridad](#6-modelo-de-seguridad)
7. [Ventajas del diseño actual](#7-ventajas-del-diseño-actual)
8. [Puntos de mejora para contribuciones](#8-puntos-de-mejora-para-contribuciones)

---

## 1. Visión general del ecosistema

El proyecto usa tres archivos que cumplen roles distintos y complementarios:

```text
.env                  → Define variables para build-time y runtime
    |
    v
dockerfile            → Construye la imagen con Node.js + opencode-ai
    |
    v
docker-compose.yml    → Orquesta la ejecución: mounts, env, recursos, seguridad
    |
    v
workspace/            → Único directorio visible para el agente en /workspace
```

La separación de responsabilidades es intencional:

| Archivo             | Responsabilidad                                      |
| ------------------- | ---------------------------------------------------- |
| `.env`              | Valores de configuración (build-time y runtime)      |
| `dockerfile`        | Imagen reproducible e inmutable                      |
| `docker-compose.yml`| Configuración de ejecución: volúmenes, red, recursos |

Esta separación permite cambiar la configuración de ejecución (`.env`, `docker-compose.yml`) sin reconstruir la imagen, y cambiar la imagen (`dockerfile`) sin tocar la orquestación.

---

## 2. Flujo de construcción y ejecución

### Fase 1 — Build (`docker compose build`)

```text
.env
 ├─ NVM_VERSION=0.40.2   ──┐
 └─ NODE_ALIAS=lts/iron  ──┤
                           ▼
docker-compose.yml (build.args)
 ├─ NVM_VERSION: ${NVM_VERSION:-0.40.2}
 └─ NODE_ALIAS:  ${NODE_ALIAS:-lts/iron}
                            │
                            ▼
dockerfile (ARG → ENV → RUN)
 1. ubuntu:24.04 como base
 2. Instala: curl, ca-certificates, git, openssh-client, bash
 3. Crea usuario sin privilegios: devuser
 4. Instala NVM v${NVM_VERSION}
 5. Instala Node.js ${NODE_ALIAS} via NVM
 6. Instala opencode-ai globalmente via npm
                            │
                            ▼
imagen: opencode-bedrock:latest
```

### Fase 2 — Runtime (`docker compose run --rm opencode`)

```text
.env (env_file)
 ├─ AWS_BEARER_TOKEN_BEDROCK  ──┐
 ├─ AWS_REGION                ──┤  inyectados como env vars del proceso
 ├─ CONTAINER_MEMORY          ──┤
 └─ CONTAINER_CPUS            ──┘
                                │
                                ▼
docker-compose.yml (runtime)
 ├─ volume: ${PWD}/workspace → /workspace
 ├─ stdin_open + tty (terminal interactivo)
 ├─ cap_drop ALL + cap_add selectivo
 ├─ memory + CPU limits
 └─ no-new-privileges: true
                                │
                                ▼
ENTRYPOINT: bash -c "source $NVM_DIR/nvm.sh && exec opencode"
 └─ opencode lee /workspace/opencode.json
     └─ carga /workspace/instructions.md
```

### Por qué `build` y `run` son fases separadas

La imagen se construye **una sola vez** y se reutiliza en cada ejecución. Esto garantiza:

- Reproducibilidad: todos ejecutan exactamente el mismo entorno
- Velocidad: no se reinstala Node ni opencode-ai en cada sesión
- Inmutabilidad: el runtime no puede modificar la imagen base

---

## 3. dockerfile — análisis línea a línea

### Base e imagen

```dockerfile
FROM ubuntu:24.04
```

Se eligió Ubuntu 24.04 LTS sobre alternativas como Alpine o Debian slim por compatibilidad con NVM y con las dependencias del sistema que opencode-ai puede requerir en runtime. Alpine usa `musl libc` en lugar de `glibc`, lo que puede causar problemas con ciertos binarios de Node.js.

```dockerfile
LABEL description="OpenCode AI + AWS Bedrock Bearer Token | NVM configurable via .env"
```

Metadato de la imagen. Visible con `docker inspect opencode-bedrock:latest`.

---

### Build args y variables de entorno

```dockerfile
ARG NVM_VERSION=0.40.2
ARG NODE_ALIAS=lts/iron
```

Los `ARG` son variables que existen **solo durante el build**. No persisten en la imagen final ni son accesibles en runtime. Reciben sus valores desde `docker-compose.yml → build.args`, que a su vez los lee del `.env`.

```dockerfile
ENV DEBIAN_FRONTEND=noninteractive
ENV NVM_DIR=/home/devuser/.nvm
ENV NODE_ALIAS=${NODE_ALIAS}
ENV NVM_VERSION=${NVM_VERSION}
```

Las `ENV` sí persisten en la imagen y están disponibles en runtime. Hay dos usos distintos aquí:

- `DEBIAN_FRONTEND=noninteractive`: evita que `apt-get` muestre prompts interactivos durante el build.
- `NVM_DIR`: path donde NVM se instala. Necesario en runtime porque el entrypoint lo usa para hacer `source`.
- `NODE_ALIAS` y `NVM_VERSION`: se propagan desde `ARG` a `ENV` para que el entrypoint pueda referenciarlos si es necesario.

> **Punto crítico:** los `ARG` con valores sensibles (tokens, passwords) quedan registrados en el historial de la imagen (`docker history`). Por eso las credenciales AWS van en `env_file` (runtime), **nunca** como `ARG`.

---

### Dependencias del sistema

```dockerfile
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates git openssh-client bash \
    && rm -rf /var/lib/apt/lists/*
```

Tres decisiones de optimización en una sola capa:

1. **`--no-install-recommends`**: instala solo los paquetes listados, sin dependencias recomendadas adicionales. Reduce el tamaño de imagen significativamente.

2. **`rm -rf /var/lib/apt/lists/*`**: elimina el índice de paquetes de apt después de instalar. Ese índice puede ocupar decenas de MB y no se necesita en runtime. Si no se hace en el mismo `RUN`, la capa que contiene los archivos ya quedó grabada y el `rm` posterior no reduce el tamaño.

3. **Una sola instrucción `RUN`**: cada `RUN` crea una capa en la imagen. Encadenar con `&&` garantiza que `apt-get update` y la instalación estén en la misma capa, evitando que Docker use un índice desactualizado del cache.

Paquetes instalados y por qué:

| Paquete          | Motivo                                               |
| ---------------- | ---------------------------------------------------- |
| `curl`           | Descargar el script de instalación de NVM            |
| `ca-certificates`| Validar certificados TLS en las descargas            |
| `git`            | opencode-ai necesita git para ciertas operaciones    |
| `openssh-client` | Permite al agente trabajar con repos via SSH         |
| `bash`           | Shell requerido por NVM y el entrypoint              |

---

### Usuario sin privilegios

```dockerfile
RUN useradd -m -s /bin/bash devuser \
    && mkdir -p /workspace \
    && chown devuser:devuser /workspace

USER devuser
WORKDIR /home/devuser
```

Correr como `root` dentro de un contenedor es un riesgo: si hay una vulnerabilidad en opencode-ai o en el modelo que ejecuta comandos, el atacante tendría privilegios de root sobre el filesystem del contenedor y potencialmente sobre el host (con volúmenes montados).

`devuser` es un usuario sin privilegios con UID/GID asignados automáticamente por el sistema. El directorio `/workspace` se crea y se le asigna propiedad a `devuser` para que el agente pueda leer y escribir archivos del proyecto.

---

### Instalación de NVM y Node.js

```dockerfile
RUN curl -o- \
    https://raw.githubusercontent.com/nvm-sh/nvm/v${NVM_VERSION}/install.sh \
    | bash
```

NVM (Node Version Manager) se instala descargando y ejecutando su script oficial. Se elige NVM sobre instalar Node directamente desde apt por tres razones:

1. **Flexibilidad de versión**: cambiar `NODE_ALIAS` en `.env` y reconstruir instala una versión diferente de Node sin modificar el dockerfile.
2. **Versiones LTS confiables**: `lts/iron` (Node 20) y `lts/jod` (Node 22) son aliases que apuntan siempre a la última versión del LTS respectivo.
3. **Sin sudo**: NVM instala Node en el directorio home del usuario, sin requerir permisos de sistema.

```dockerfile
RUN bash -c "\
    source $NVM_DIR/nvm.sh && \
    nvm install ${NODE_ALIAS} && \
    nvm alias default ${NODE_ALIAS} && \
    nvm use default && \
    node --version && npm --version"
```

NVM modifica el `PATH` vía `source`, no como un binario del sistema. Por eso cada `RUN` que necesita Node debe hacer `source $NVM_DIR/nvm.sh` antes. Las líneas `node --version && npm --version` al final sirven como validación en tiempo de build: si algo falló, el build falla aquí con un error claro.

---

### Instalación de opencode-ai

```dockerfile
RUN bash -c "source $NVM_DIR/nvm.sh && npm install -g opencode-ai"
```

Se instala globalmente (`-g`) para que el binario `opencode` esté disponible en el PATH del usuario. La instalación global de npm con NVM coloca el binario en `~/.nvm/versions/node/<version>/bin/opencode`, que NVM agrega al PATH al hacer `source nvm.sh`.

---

### Directorio de trabajo y punto de entrada

```dockerfile
WORKDIR /workspace
```

Cambia el directorio de trabajo al `/workspace`. Este es el directorio que se montará desde el host y donde opencode buscará su archivo de configuración `opencode.json`.

```dockerfile
ENTRYPOINT ["bash", "-c", "source $NVM_DIR/nvm.sh && exec \"$@\"", "--"]
CMD ["opencode"]
```

Esta es la parte más técnica de la configuración. Se descompone así:

**El problema de NVM en Docker:**
NVM no instala Node como un binario del sistema. Modifica el `PATH` del shell actual mediante `source`. Cuando Docker ejecuta un comando, lo hace sin un shell login completo, así que `~/.bashrc` y `~/.bash_profile` no se cargan. Sin `source $NVM_DIR/nvm.sh`, Node no existe en el PATH y `opencode` no arranca.

**La solución — ENTRYPOINT como wrapper:**

```bash
bash -c "source $NVM_DIR/nvm.sh && exec \"$@\"" -- opencode
```

- `bash -c "..."`: ejecuta el string como un comando bash.
- `source $NVM_DIR/nvm.sh`: carga NVM en el PATH de ese proceso bash.
- `exec "$@"`: reemplaza el proceso bash actual con el comando recibido como argumentos (`opencode` por defecto). El `exec` es clave: sustituye el proceso en lugar de crear un subproceso hijo, lo que garantiza que las señales del sistema (SIGTERM, SIGINT) lleguen directamente a `opencode` y no se pierdan en el proceso bash wrapper.
- `"--"`: separador que indica a bash que lo que sigue son argumentos posicionales, no flags.
- `CMD ["opencode"]`: el valor por defecto de `"$@"`. Se puede sobreescribir al llamar `docker compose run --rm opencode bash` para entrar al shell.

---

## 4. docker-compose.yml — análisis sección a sección

### Build

```yaml
build:
  context: .
  dockerfile: Dockerfile
  args:
    NVM_VERSION: ${NVM_VERSION:-0.40.2}
    NODE_ALIAS: ${NODE_ALIAS:-lts/iron}
```

- **`context: .`**: Docker envía el directorio raíz del proyecto al daemon para construir. Un `.dockerignore` bien configurado (ver sección de mejoras) puede reducir drásticamente lo que se envía.
- **`args`**: pasa las variables de build al dockerfile. La sintaxis `${VAR:-default}` establece un valor por defecto si la variable no está definida en `.env`, haciendo que el proyecto funcione incluso sin `.env` configurado (con valores seguros).

### Imagen y contenedor

```yaml
image: opencode-bedrock:latest
container_name: opencode_bedrock
```

- **`image`**: nombra la imagen construida localmente. Al hacer `docker compose build`, la imagen queda disponible como `opencode-bedrock:latest` en el daemon local.
- **`container_name`**: nombre fijo del contenedor. Útil para `docker logs opencode_bedrock` o `docker exec opencode_bedrock ...`. Sin este campo, Docker genera un nombre aleatorio en cada ejecución.

### Volumen — aislamiento del filesystem

```yaml
volumes:
  - ${PWD}/workspace:/workspace
```

El corazón del modelo de seguridad del filesystem. Solo el subdirectorio `workspace/` del host se monta en el contenedor. Todos los archivos fuera de `workspace/` (`.env`, `dockerfile`, `docker-compose.yml`) son completamente invisibles para el agente.

`${PWD}` se resuelve en el directorio desde donde se ejecuta `docker compose`, que debe ser siempre la raíz del proyecto. Esto hace el path del volumen portable entre máquinas.

### Variables de entorno en runtime

```yaml
env_file:
  - .env
```

Carga todas las variables del `.env` como variables de entorno del proceso principal del contenedor. Diferencia clave con `build.args`:

| Característica       | `build.args`                | `env_file`                     |
| -------------------  | -------------------------   | ------------------------------ |
| Disponibilidad       | Solo durante el build       | Solo durante el runtime        |
| Visible en imagen    | Sí (en historial)           | No                             |
| Acceso desde agente  | No                          | Sí (via `printenv` en proceso) |
| Uso en este proyecto | `NVM_VERSION`, `NODE_ALIAS` | Credenciales AWS, recursos     |

El `.env` **no** se monta como archivo. Las variables se inyectan directamente como variables de entorno del proceso, lo que significa que el archivo físico `.env` no existe en ningún path dentro del contenedor.

### Terminal interactivo

```yaml
stdin_open: true
tty: true
```

opencode-ai es una aplicación CLI interactiva que requiere una terminal real. Sin estas dos opciones el contenedor arrancaría y terminaría inmediatamente porque no hay entrada estándar. Equivalente a `docker run -it`.

### Límites de recursos

```yaml
deploy:
  resources:
    limits:
      memory: ${CONTAINER_MEMORY:-2G}
      cpus: '${CONTAINER_CPUS:-2.0}'
```

El agente de IA puede ser intensivo en CPU y memoria dependiendo de las tareas. Los límites evitan que un proceso descontrolado consuma todos los recursos del host. Los valores por defecto (2G RAM, 2 CPUs) son conservadores; el `.env.example` sugiere valores más altos para máquinas con más recursos.

### Política de reinicio

```yaml
restart: "no"
```

Un agente de IA interactivo no debe reiniciarse automáticamente. Si termina (por error, por el usuario, o porque el token expiró), debe reiniciarse manualmente con contexto consciente. `restart: always` o `restart: on-failure` tendría sentido para servicios de larga vida (APIs, workers), no para CLIs interactivos.

### Seguridad de capabilities

```yaml
cap_drop:
  - ALL
cap_add:
  - CHOWN
  - SETUID
  - SETGID
security_opt:
  - "no-new-privileges:true"
```

Linux capabilities son subdivisiones de los privilegios de root. Por defecto, Docker otorga un conjunto amplio a los contenedores. Este proyecto aplica el principio de mínimo privilegio:

**`cap_drop: ALL`** elimina todas las capabilities, incluyendo las que Docker asigna por defecto como `NET_BIND_SERVICE`, `DAC_OVERRIDE`, `KILL`, `NET_RAW`, entre otras.

**`cap_add`** restaura solo las tres necesarias para que NVM y npm funcionen correctamente con el usuario `devuser`:

| Capability | Por qué se necesita |
| ---------- | ------------------- |
| `CHOWN` | Cambiar la propiedad de archivos en `/workspace` |
| `SETUID` | Operaciones de NVM al configurar el entorno Node |
| `SETGID` | Ídem para grupos |

**`no-new-privileges: true`** previene que cualquier proceso dentro del contenedor adquiera más privilegios de los que tiene al arrancar, incluso mediante binarios SUID. Esto bloquea una clase completa de ataques de escalada de privilegios.

---

## 5. .env — variables y su ciclo de vida

```ini
# Build-time: van a dockerfile via docker-compose build.args
NODE_ALIAS=lts/iron
NVM_VERSION=0.40.2

# Runtime: van al proceso via env_file
CONTAINER_MEMORY=8G
CONTAINER_CPUS=6.0
AWS_BEARER_TOKEN_BEDROCK=<token>
AWS_REGION=us-east-1
```

### Ciclo de vida de cada variable

```text
NODE_ALIAS, NVM_VERSION
    .env
     └─> docker-compose build.args
          └─> dockerfile ARG
               └─> dockerfile ENV (persiste en imagen)
                    └─> runtime: disponible como $NODE_ALIAS, $NVM_VERSION

CONTAINER_MEMORY, CONTAINER_CPUS
    .env
     └─> docker-compose (interpolación en deploy.resources.limits)
          └─> configuración del contenedor (no es una env var del proceso)

AWS_BEARER_TOKEN_BEDROCK, AWS_REGION
    .env
     └─> docker-compose env_file
          └─> proceso del contenedor (env var del proceso, no un archivo)
               └─> opencode-ai lo lee al autenticarse con Bedrock
```

### Por qué las credenciales NO van en build args

Si `AWS_BEARER_TOKEN_BEDROCK` se pasara como `ARG` en el dockerfile, quedaría registrado en el historial de capas de la imagen:

```bash
# Esto revelaría el token:
docker history opencode-bedrock:latest --no-trunc
```

Las variables pasadas via `env_file` en runtime nunca tocan la imagen. Solo existen en la memoria del proceso durante la ejecución del contenedor.

---

## 6. Modelo de seguridad

El diseño aplica defensa en profundidad con múltiples capas independientes:

```text
Capa 1 — Imagen inmutable
  └─ Credenciales nunca bakeadas en la imagen
  └─ Node instalado como usuario sin privilegios

Capa 2 — Filesystem aislado
  └─ Solo workspace/ montado: .env, dockerfile, docker-compose.yml inaccesibles
  └─ El agente no puede leer su propia configuración de infraestructura

Capa 3 — Proceso restringido
  └─ cap_drop ALL + cap_add mínimo
  └─ no-new-privileges: true
  └─ Usuario devuser (sin root)

Capa 4 — Credenciales inyectadas, no almacenadas
  └─ env_file inyecta vars al proceso
  └─ Archivo .env nunca existe como ruta accesible en /workspace

Capa 5 — Control de comportamiento del agente
  └─ instructions.md prohíbe leer vars de entorno y archivos del sistema
  └─ Respuesta estándar ante solicitudes que violen la política
```

Ninguna capa es suficiente por sí sola. La combinación hace que comprometer el sistema requiera vulnerar múltiples controles independientes.

---

## 7. Ventajas del diseño actual

### Reproducibilidad total

El mismo `dockerfile` + `.env` produce el mismo entorno en cualquier máquina con Docker. No hay dependencias del sistema host más allá de Docker y Docker Compose. Un nuevo miembro del equipo ejecuta `cp .env.example .env && docker compose build && docker compose run --rm opencode` y tiene el agente funcionando.

### Versionado explícito de dependencias

`NVM_VERSION` y `NODE_ALIAS` están en `.env.example`, no hardcodeados en el dockerfile. Actualizar a una nueva versión de Node es un cambio en una variable.

### Separación build-time / runtime

Las variables de build (`NODE_ALIAS`, `NVM_VERSION`) son fijas por imagen construida. Las variables de runtime (`AWS_BEARER_TOKEN_BEDROCK`, recursos) pueden cambiar sin reconstruir. Esto es correcto: el token puede rotarse sin invalidar la imagen cacheada.

### Imagen pequeña y sin bloat

`--no-install-recommends` y `rm -rf /var/lib/apt/lists/*` mantienen la imagen liviana. Solo se instala lo estrictamente necesario.

### CLI interactivo de primera clase

`stdin_open + tty` garantizan que opencode funciona exactamente igual que si se ejecutara localmente. No hay diferencia de experiencia de usuario.

### Portabilidad del workspace

`${PWD}/workspace` resuelve el path absoluto en tiempo de ejecución. El proyecto puede vivir en cualquier directorio del host y el volumen se monta correctamente.

---

## 8. Puntos de mejora para contribuciones

### 8.1 Agregar `.dockerignore`

**Problema actual:** `build.context: .` envía todo el directorio raíz al daemon de Docker, incluyendo `.git/`, `README.md`, `DOCKER.md`, `.vscode/`, etc. Esto aumenta el tiempo de build y el build context innecesariamente.

**Solución:**

```dockerignore
# .dockerignore
.git/
.vscode/
*.md
.env
.env.*
workspace/
.pnotes/
```

**Impacto:** reducción del build context de MB a KB. Builds más rápidos. Sin efecto en la imagen resultante.

---

### 8.2 Multi-stage build para imagen más pequeña

**Problema actual:** las herramientas de build (curl, scripts de instalación) permanecen en la imagen final aunque no se usen en runtime.

**Solución:**

```dockerfile
# Stage 1: builder
FROM ubuntu:24.04 AS builder
# ... instalar NVM, Node, opencode-ai ...

# Stage 2: runtime (solo lo necesario)
FROM ubuntu:24.04
COPY --from=builder /home/devuser/.nvm /home/devuser/.nvm
COPY --from=builder /home/devuser/.npm /home/devuser/.npm
# Solo copiar los binarios, no las herramientas de instalación
```

**Impacto:** imagen runtime potencialmente 30-50% más pequeña. Mayor dificultad de mantenimiento del dockerfile.

---

### 8.3 Soporte multi-plataforma (ARM64 / Apple Silicon)

**Problema actual:** la imagen solo se construye para la arquitectura del host. En Apple Silicon (ARM64), Docker usa emulación para imágenes x86_64, lo que degrada el rendimiento.

**Solución:**

```yaml
# docker-compose.yml
build:
  platforms:
    - linux/amd64
    - linux/arm64
```

```bash
# Build multi-plataforma con buildx
docker buildx build --platform linux/amd64,linux/arm64 -t opencode-bedrock:latest .
```

**Impacto:** rendimiento nativo en Apple Silicon. Requiere buildx y un builder configurado.

---

### 8.4 Pin de versión de opencode-ai

**Problema actual:** `npm install -g opencode-ai` instala siempre la última versión. Un release con breaking changes puede romper el agente sin advertencia.

**Solución:**

```dockerfile
RUN bash -c "source $NVM_DIR/nvm.sh && npm install -g opencode-ai@0.x.x"
```

Con variable de build para flexibilidad:

```dockerfile
ARG OPENCODE_VERSION=latest
RUN bash -c "source $NVM_DIR/nvm.sh && npm install -g opencode-ai@${OPENCODE_VERSION}"
```

```ini
# .env.example
OPENCODE_VERSION=0.3.2
```

**Impacto:** builds reproducibles y predecibles. El equipo controla cuándo actualizar opencode-ai.

---

### 8.5 Docker secrets en lugar de env_file

**Problema actual:** `env_file` inyecta el token como variable de entorno del proceso. Cualquier proceso dentro del contenedor puede leerlo con `printenv` o `/proc/self/environ`.

**Solución con Docker secrets (requiere Swarm mode o solución externa):**

```yaml
# Alternativa práctica sin Swarm: wrapper script
# Ver README.md, Opción 2 — gestor de secretos del shell
```

**Solución más viable para este setup:**

```bash
# Script de lanzamiento que lee de pass/1password/keychain
AWS_BEARER_TOKEN_BEDROCK=$(pass opencode/bedrock) \
  docker compose run --rm -e AWS_BEARER_TOKEN_BEDROCK opencode
```

Combinado con eliminar `AWS_BEARER_TOKEN_BEDROCK` del `.env` (solo usar el placeholder vacío).

**Impacto:** el token nunca toca el disco. Máxima protección para la credencial más sensible.

---

### 8.6 Sistema de archivos de solo lectura con tmpfs selectivo

**Problema actual:** el contenedor tiene filesystem de lectura/escritura completo (excepto por lo que el mount excluye).

**Solución:**

```yaml
# docker-compose.yml
services:
  opencode:
    read_only: true
    tmpfs:
      - /tmp
      - /home/devuser/.npm/_logs
```

**Impacto:** cualquier escritura fuera de `/workspace` y los `tmpfs` definidos falla. Reduce la superficie de ataque en caso de compromiso del agente.

---

### 8.7 Restricción de red

**Problema actual:** el contenedor tiene acceso de red completo. El agente podría conectarse a cualquier endpoint externo.

**Solución:**

```yaml
# docker-compose.yml
networks:
  bedrock_only:
    driver: bridge

services:
  opencode:
    networks:
      - bedrock_only
```

Combinado con reglas de firewall del host (`iptables`/`nftables`) que limiten el egress del contenedor a los rangos IP de AWS Bedrock en la región configurada.

**Impacto:** impide exfiltración de datos por red. Requiere mantenimiento de rangos IP de AWS (que cambian).

---

### 8.8 Health check

**Problema actual:** Docker no sabe si el proceso opencode está realmente operativo o colgado.

**Solución:**

```dockerfile
HEALTHCHECK --interval=30s --timeout=10s --retries=3 \
  CMD bash -c "source $NVM_DIR/nvm.sh && opencode --version" || exit 1
```

**Impacto:** visibilidad del estado real del agente via `docker ps`. Útil si el contenedor se integra en un stack más grande.

---

### 8.9 Makefile para operaciones comunes

**Problema actual:** los comandos de docker compose son verbosos y fáciles de olvidar.

**Solución:**

```makefile
# Makefile
.PHONY: build run shell rebuild clean

build:
 docker compose build

run:
 docker compose run --rm opencode

shell:
 docker compose run --rm opencode bash

rebuild:
 docker compose build --no-cache

clean:
 docker compose down --remove-orphans
 docker image rm opencode-bedrock:latest 2>/dev/null || true
```

**Impacto:** DX (developer experience) mejorada. `make run` es más amigable que recordar flags.

---

### 8.10 Base Alpine o Debian slim

**Problema actual:** `ubuntu:24.04` pesa ~77MB comprimida. Una base más liviana reduciría el tamaño.

**Consideración:** Alpine usa `musl libc` que puede causar problemas con Node.js y NVM. `debian:12-slim` (~30MB) es una alternativa más segura que mantiene `glibc`.

```dockerfile
FROM debian:12-slim
```

**Impacto:** imagen ~40-50MB más pequeña. Requiere pruebas exhaustivas de compatibilidad con NVM y opencode-ai.

---

## Tabla resumen de mejoras

| Mejora | Dificultad | Impacto seguridad | Impacto rendimiento | Prioridad |
| ------ | ---------- | ----------------- | ------------------- | --------- |
| `.dockerignore` | Baja | Ninguno | Alto (build) | Alta |
| Pin de versión opencode-ai | Baja | Medio | Ninguno | Alta |
| Makefile | Baja | Ninguno | Ninguno | Media |
| Multi-plataforma ARM64 | Media | Ninguno | Alto (Apple Silicon) | Media |
| Docker secrets / gestor | Media | Alto | Ninguno | Alta |
| Filesystem read-only | Media | Alto | Ninguno | Media |
| Multi-stage build | Alta | Bajo | Medio (imagen) | Baja |
| Restriccion de red | Alta | Alto | Ninguno | Media |
| Health check | Baja | Ninguno | Ninguno | Baja |
| Base Alpine/Debian slim | Alta | Bajo | Medio (imagen) | Baja |
