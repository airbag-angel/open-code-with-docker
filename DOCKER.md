# Ecosistema Docker — Arquitectura y funcionamiento

Este documento explica en profundidad como funcionan el `Dockerfile`, `docker-compose.yml` y `.env`
de este proyecto, como interactuan entre si, las decisiones de diseno detras de cada configuracion,
y el estado de las mejoras implementadas y las deudas tecnicas pendientes.

---

## Indice

1. [Vision general del ecosistema](#1-vision-general-del-ecosistema)
2. [Flujo de construccion y ejecucion](#2-flujo-de-construccion-y-ejecucion)
3. [Dockerfile — analisis por stage](#3-dockerfile--analisis-por-stage)
4. [docker-compose.yml — analisis seccion a seccion](#4-docker-composeyml--analisis-seccion-a-seccion)
5. [.env — variables y su ciclo de vida](#5-env--variables-y-su-ciclo-de-vida)
6. [Modelo de seguridad](#6-modelo-de-seguridad)
7. [Ventajas del diseno actual](#7-ventajas-del-diseno-actual)
8. [Mejoras implementadas y deudas tecnicas](#8-mejoras-implementadas-y-deudas-tecnicas)

---

## 1. Vision general del ecosistema

El proyecto usa cinco archivos que cumplen roles distintos y complementarios:

```text
setup.sh              -> Detecta usuario host y escribe HOST_USERNAME/UID/GID en .env
    |
    v
.env                  -> Define variables para build-time y runtime
    |
    v
Dockerfile            -> Build multi-stage: builder (NVM+Node) + runtime (imagen limpia)
    |
    v
docker-compose.yml    -> Orquesta la ejecucion: mounts, env, recursos, seguridad
    |
    v
workspace/            -> Unico directorio visible para el agente en /workspace
```

La separacion de responsabilidades es intencional:

| Archivo             | Responsabilidad                                          |
| ------------------- | -------------------------------------------------------- |
| `setup.sh`          | Configuracion inicial de identidad del usuario host      |
| `.env`              | Valores de configuracion (build-time y runtime)          |
| `Dockerfile`        | Imagen reproducible e inmutable (multi-stage)            |
| `docker-compose.yml`| Configuracion de ejecucion: volumenes, red, recursos     |
| `Makefile`          | Comandos comunes abreviados (make run, make build, etc.) |

---

## 2. Flujo de construccion y ejecucion

### Paso 0 — Setup inicial (`bash setup.sh`)

Obligatorio la primera vez. El script detecta la identidad del usuario en el host y la escribe en `.env`:

```text
Sistema operativo host
 |- $(id -un)  -> HOST_USERNAME=Mateo
 |- $(id -u)   -> HOST_UID=1001
 `- $(id -g)   -> HOST_GID=1001
                    |
                    v
               .env (upsert)
```

Esto garantiza que el usuario creado dentro del contenedor tenga el mismo UID/GID
que el usuario del host. Sin este paso, los archivos creados por el agente en
`workspace/` tendrian un propietario diferente al del host, causando conflictos
de permisos en git y editores.

### Fase 1 — Build (`docker compose build` o `make build`)

```text
.env
 |- HOST_USERNAME, HOST_UID, HOST_GID  --+
 |- NVM_VERSION=0.40.2                  |
 |- NODE_ALIAS=lts/iron                 |  -> build.args
 `- OPENCODE_VERSION=latest             |
                                        v
docker-compose.yml (build.args)
 |- HOST_USERNAME: ${HOST_USERNAME:-devuser}
 |- HOST_UID:      ${HOST_UID:-1000}
 |- HOST_GID:      ${HOST_GID:-1000}
 |- NVM_VERSION:   ${NVM_VERSION:-0.40.2}
 |- NODE_ALIAS:    ${NODE_ALIAS:-lts/iron}
 `- OPENCODE_VERSION: ${OPENCODE_VERSION:-latest}
                                        |
                                        v
Dockerfile — Stage 1 (builder)
 1. ubuntu:24.04 base
 2. Instala: curl, ca-certificates, bash
 3. Crea usuario con HOST_UID/HOST_GID
 4. Instala NVM v${NVM_VERSION}
 5. Instala Node.js ${NODE_ALIAS} via NVM
 6. Instala opencode-ai@${OPENCODE_VERSION} globalmente
                                        |
                                        v
Dockerfile — Stage 2 (runtime)
 1. ubuntu:24.04 base (sin curl)
 2. Instala: ca-certificates, git, openssh-client, bash
 3. Crea mismo usuario con mismo HOST_UID/HOST_GID
 4. COPY --from=builder ~/.nvm (Node + opencode-ai)
 5. Agrega NVM source a .bashrc
 6. Define HEALTHCHECK
 7. Define ENTRYPOINT + CMD
                                        |
                                        v
imagen: opencode-bedrock:latest
```

### Fase 2 — Runtime (`docker compose run --rm opencode` o `make run`)

```text
.env (env_file)
 |- AWS_BEARER_TOKEN_BEDROCK  --+
 |- AWS_REGION                 |  -> env vars del proceso (no archivo en /workspace)
 |- CONTAINER_MEMORY           |
 `- CONTAINER_CPUS             |
                               v
docker-compose.yml (runtime)
 |- volume: ${PWD}/workspace -> /workspace   (lectura/escritura)
 |- read_only: true                          (resto del filesystem, inmutable)
 |- tmpfs: /tmp, ~/.cache, ~/.local, etc.   (escritura temporal)
 |- stdin_open + tty                        (terminal interactivo)
 |- cap_drop ALL + cap_add selectivo
 |- memory + CPU limits
 `- no-new-privileges: true
                               |
                               v
ENTRYPOINT: source $NVM_DIR/nvm.sh && exec opencode
 `- opencode lee /workspace/opencode.json
     `- carga /workspace/instructions.md
```

### Por que build y run son fases separadas

La imagen se construye **una sola vez** y se reutiliza en cada ejecucion:

- Reproducibilidad: todos ejecutan exactamente el mismo entorno
- Velocidad: no se reinstala Node ni opencode-ai en cada sesion
- Inmutabilidad: el runtime no puede modificar la imagen base

---

## 3. Dockerfile — analisis por stage

### Stage 0: ARGs globales

```dockerfile
ARG HOST_USERNAME=devuser
ARG HOST_UID=1000
ARG HOST_GID=1000
ARG NVM_VERSION=0.40.2
ARG NODE_ALIAS=lts/iron
ARG OPENCODE_VERSION=latest
```

Los ARGs declarados **antes del primer FROM** son globales: disponibles en todos los stages
si se re-declaran dentro de cada uno. Los valores llegan desde `docker-compose build.args`,
que los lee de `.env`. Los defaults (`:-`) garantizan que el proyecto arranque
incluso sin `.env` configurado.

### Stage 1: builder

```dockerfile
FROM ubuntu:24.04 AS builder
ARG HOST_USERNAME
ARG HOST_UID
ARG HOST_GID
ARG NVM_VERSION
ARG NODE_ALIAS
ARG OPENCODE_VERSION
```

Re-declarar los ARGs en cada stage es obligatorio en Docker multi-stage.
Sin la re-declaracion, el stage no puede acceder al valor.

```dockerfile
ENV NVM_DIR=/home/${HOST_USERNAME}/.nvm
```

La variable `HOST_USERNAME` es un ARG resuelto en build-time. Docker sustituye
el valor real (ej. `Marcos`) al construir la imagen, bakeando `/home/Marcos/.nvm`
como valor permanente del ENV. Este path se usa en el ENTRYPOINT de runtime.

```dockerfile
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates bash \
    && rm -rf /var/lib/apt/lists/*
```

El builder instala `curl` (necesario para el script de NVM) pero **no instala git ni openssh-client**
porque no se necesitan para el build. Esos van en el stage runtime. El `rm -rf /var/lib/apt/lists/*`
en el mismo `RUN` garantiza que el indice no quede en la capa de la imagen.

```dockerfile
RUN groupadd -g ${HOST_GID} ${HOST_USERNAME} \
    && useradd -m -u ${HOST_UID} -g ${HOST_GID} -s /bin/bash ${HOST_USERNAME}
```

Se crea el usuario con el UID/GID exacto del host. Esto es el nucleo del
mecanismo de paridad de usuario — ver seccion 6.

### Stage 2: runtime

```dockerfile
FROM ubuntu:24.04
ARG HOST_USERNAME
ARG HOST_UID
ARG HOST_GID
ARG NODE_ALIAS
ARG NVM_VERSION
```

Nuevo stage limpio. `curl` no esta presente. Cada ARG debe re-declararse para
estar disponible en este stage.

```dockerfile
ENV HISTFILE=/tmp/.bash_history
```

Con `read_only: true` activo en runtime, bash no puede escribir el historial en
`~/.bash_history` (filesystem inmutable). Este ENV redirige el historial a `/tmp`,
que es un tmpfs escribible. Sin esto, bash emite un error al cerrar la sesion.

```dockerfile
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates git openssh-client bash \
    && rm -rf /var/lib/apt/lists/*
```

Runtime solo instala lo necesario para el agente: `git` y `openssh-client`
para trabajar con repositorios. `curl` no esta — superficie de ataque reducida.

```dockerfile
RUN groupadd -g ${HOST_GID} ${HOST_USERNAME} \
    && useradd -m -u ${HOST_UID} -g ${HOST_GID} -s /bin/bash ${HOST_USERNAME} \
    && mkdir -p /workspace \
    && chown ${HOST_USERNAME}:${HOST_USERNAME} /workspace
```

El mismo usuario con el mismo UID/GID se crea en el stage runtime.
`/workspace` se crea y se le asigna propiedad al usuario.

```dockerfile
COPY --from=builder --chown=${HOST_USERNAME}:${HOST_USERNAME} \
    /home/${HOST_USERNAME}/.nvm \
    /home/${HOST_USERNAME}/.nvm
```

Copia el directorio `.nvm` completo del builder al runtime. Este directorio
contiene Node.js, npm y opencode-ai (instalados globalmente). El `--chown`
garantiza que el usuario del runtime puede ejecutar los binarios.

**Por que esto funciona sin reinstalar nada:**
NVM instala Node en `~/.nvm/versions/node/<version>/bin/`. Al copiar `.nvm`,
todos esos binarios estan disponibles. El ENTRYPOINT los activa via
`source $NVM_DIR/nvm.sh` que modifica el PATH del proceso.

```dockerfile
RUN echo 'source "$NVM_DIR/nvm.sh"' >> /home/${HOST_USERNAME}/.bashrc
```

Agrega la activacion de NVM al `.bashrc` del usuario en el runtime stage.
Esto permite que `docker exec container bash` (sin pasar por el ENTRYPOINT)
tambien tenga Node disponible.

```dockerfile
HEALTHCHECK --interval=30s --timeout=10s --retries=3 \
    CMD bash -c "source $NVM_DIR/nvm.sh && opencode --version" || exit 1
```

Verifica que el binario `opencode` es ejecutable. Solo aplica a contenedores
de larga vida (`docker compose up`), no a `docker compose run --rm`.

```dockerfile
ENTRYPOINT ["bash", "-c", "source $NVM_DIR/nvm.sh && exec \"$@\"", "--"]
CMD ["opencode"]
```

El `exec "$@"` reemplaza el proceso bash con el comando real (`opencode`
por defecto). Esto garantiza que SIGTERM/SIGINT lleguen directamente
al proceso opencode y no se pierdan en el wrapper bash.

---

## 4. docker-compose.yml — analisis seccion a seccion

### Build args — identidad del usuario

```yaml
build:
  args:
    HOST_USERNAME: ${HOST_USERNAME:-devuser}
    HOST_UID: ${HOST_UID:-1000}
    HOST_GID: ${HOST_GID:-1000}
    NVM_VERSION: ${NVM_VERSION:-0.40.2}
    NODE_ALIAS: ${NODE_ALIAS:-lts/iron}
    OPENCODE_VERSION: ${OPENCODE_VERSION:-latest}
```

Los tres primeros (`HOST_*`) son los que permiten la paridad de usuario.
Sin ellos el Dockerfile usaria `devuser` con UID=1000, que probablemente
no coincide con el usuario real del host.

### Volumen — aislamiento del filesystem

```yaml
volumes:
  - ${PWD}/workspace:/workspace
```

Solo `workspace/` se monta. El agente no puede acceder a `.env`,
`Dockerfile` ni `docker-compose.yml`.

### Filesystem read-only + tmpfs

```yaml
read_only: true
tmpfs:
  - /tmp:mode=1777
  - /home/${HOST_USERNAME:-devuser}/.cache:mode=0755
  - /home/${HOST_USERNAME:-devuser}/.local:mode=0755
  - /home/${HOST_USERNAME:-devuser}/.npm:mode=0755
  - /home/${HOST_USERNAME:-devuser}/.config:mode=0755
```

`read_only: true` hace el filesystem del contenedor completamente inmutable,
excepto los volumenes montados y los tmpfs declarados.

Los tmpfs son montajes en memoria que permiten escritura temporal sin
persistencia. Se usan para los directorios donde opencode-ai y Node.js
escriben en runtime:

| Ruta tmpfs      | Que escribe ahi                              |
| --------------- | -------------------------------------------- |
| `/tmp`          | Archivos temporales del sistema y Node.js    |
| `~/.cache`      | Cache de opencode-ai y otras herramientas    |
| `~/.local`      | Datos de aplicaciones (XDG Base Dir spec)    |
| `~/.npm`        | Cache de npm (si se invoca npm en runtime)   |
| `~/.config`     | Configuracion de aplicaciones                |

> Si opencode falla con `read-only file system`, identificar el path en el log
> y agregar una entrada en la seccion `tmpfs:` de `docker-compose.yml`.

### Variables de entorno en runtime

```yaml
env_file:
  - .env
```

Diferencia clave entre `build.args` y `env_file`:

| Caracteristica       | `build.args`                         | `env_file`                      |
| -------------------- | ------------------------------------ | ------------------------------- |
| Disponibilidad       | Solo durante el build                | Solo durante el runtime         |
| Visible en imagen    | Si (en docker history)               | No                              |
| Acceso desde agente  | No                                   | Si (via printenv en el proceso) |
| Uso en este proyecto | HOST_*, NVM_VERSION, OPENCODE_VERSION| Credenciales AWS, recursos      |

El `.env` no se monta como archivo. Las variables se inyectan como env vars
del proceso — el archivo fisico no existe dentro del contenedor.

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

`cap_drop: ALL` elimina todas las Linux capabilities del contenedor.
`cap_add` restaura solo las tres necesarias:

| Capability | Motivo                                              |
| ---------- | --------------------------------------------------- |
| `CHOWN`    | Cambiar ownership de archivos en `/workspace`       |
| `SETUID`   | Operaciones de NVM al configurar el entorno Node    |
| `SETGID`   | Idem para grupos                                    |

`no-new-privileges: true` bloquea la escalada de privilegios via binarios SUID.

---

## 5. .env — variables y su ciclo de vida

```ini
# Identidad del usuario host (auto-completado por setup.sh)
HOST_USERNAME=Marcos
HOST_UID=1001
HOST_GID=1001

# Build-time: van al Dockerfile via docker-compose build.args
NODE_ALIAS=lts/iron
NVM_VERSION=0.40.2
OPENCODE_VERSION=latest

# Runtime: configuracion del contenedor (interpolacion en docker-compose.yml)
CONTAINER_MEMORY=8G
CONTAINER_CPUS=6.0

# Runtime: credenciales AWS (van al proceso via env_file)
AWS_BEARER_TOKEN_BEDROCK=<token>
AWS_REGION=us-east-1
```

### Ciclo de vida de cada grupo de variables

```text
HOST_USERNAME, HOST_UID, HOST_GID
    .env (escrito por setup.sh)
     `-> docker-compose build.args
          `-> Dockerfile ARG (build-time)
               `-> useradd -u ${HOST_UID} (bakeado en imagen)
                    `-> ENV NVM_DIR=/home/${HOST_USERNAME}/.nvm (bakeado)

NODE_ALIAS, NVM_VERSION, OPENCODE_VERSION
    .env
     `-> docker-compose build.args
          `-> Dockerfile ARG -> ENV (persiste en imagen)

CONTAINER_MEMORY, CONTAINER_CPUS
    .env
     `-> docker-compose (interpolacion en deploy.resources.limits)
          `-> configuracion del contenedor (NO es env var del proceso)

AWS_BEARER_TOKEN_BEDROCK, AWS_REGION
    .env
     `-> docker-compose env_file
          `-> proceso del contenedor (env var del proceso, no archivo)
               `-> opencode-ai lo usa para autenticarse con Bedrock
```

### Por que las credenciales NO van en build.args

Si `AWS_BEARER_TOKEN_BEDROCK` se pasara como `ARG`, quedaria en el historial de la imagen:

```bash
# Esto revelaria el token:
docker history opencode-bedrock:latest --no-trunc
```

Las variables de `env_file` nunca tocan la imagen. Existen solo en la memoria del proceso.

---

## 6. Modelo de seguridad

El diseno aplica defensa en profundidad con multiples capas independientes:

```text
Capa 1 — Imagen inmutable
  `- Credenciales nunca bakeadas en la imagen
  `- curl ausente del stage runtime (superficie reducida)

Capa 2 — Filesystem aislado
  `- Solo workspace/ montado: .env, Dockerfile, docker-compose.yml inaccesibles
  `- read_only: true — el agente no puede modificar binarios ni instalar software
  `- tmpfs para directorios de escritura temporal (sin persistencia)

Capa 3 — Paridad de usuario host/contenedor
  `- HOST_UID/GID iguales al host: ownership de archivos en workspace es correcto
  `- Sin conflictos de permisos en git, editores y herramientas del host

Capa 4 — Proceso restringido
  `- cap_drop ALL + cap_add minimo (CHOWN, SETUID, SETGID)
  `- no-new-privileges: true
  `- Usuario HOST_USERNAME (no root)

Capa 5 — Credenciales inyectadas, no almacenadas
  `- env_file inyecta vars al proceso, no monta el archivo .env
  `- .env nunca existe como ruta accesible dentro del contenedor

Capa 6 — Control de comportamiento del agente
  `- instructions.md prohibe leer env vars y archivos del sistema
  `- Respuesta estandar ante solicitudes que violen la politica
```

### Problema de paridad UID/GID — explicacion detallada

Cuando Docker monta un volumen, los archivos del host son visibles en el contenedor
con su UID/GID original. Si el usuario del host tiene UID=1001 pero el contenedor
tiene un usuario con UID=1000, ocurre esto:

```text
Host:                              Contenedor:
Marcos (UID=1001)                   devuser (UID=1000)
workspace/archivo.ts (owner=1001)  /workspace/archivo.ts (owner=1001 = ???)
                                   -> devuser (1000) NO puede escribir
                                   -> git commit falla
                                   -> editor no puede guardar
```

Con paridad UID/GID (via `setup.sh`):

```text
Host:                              Contenedor:
Marcos (UID=1001)                   Marcos (UID=1001)
workspace/archivo.ts (owner=1001)  /workspace/archivo.ts (owner=1001 = Marcos)
                                   -> escritura permitida
                                   -> git funciona correctamente
                                   -> editores del host pueden modificar
```

---

## 7. Ventajas del diseno actual

### Reproducibilidad total

`bash setup.sh && make build && make run` produce el mismo entorno en cualquier
maquina con Docker. No hay dependencias del sistema host mas alla de Docker,
Docker Compose y make.

### Paridad de usuario — sin fricciones de permisos

Los archivos que el agente crea en `workspace/` tienen el mismo propietario que
el usuario del host. git, editores y herramientas del host pueden modificarlos
sin conflictos.

### Build multi-stage — imagen runtime limpia

`curl` y los artefactos de instalacion de NVM solo existen en el stage builder.
La imagen runtime solo contiene lo necesario para ejecutar opencode-ai.

### Version fijable de opencode-ai

`OPENCODE_VERSION` en `.env` permite fijar la version exacta de opencode-ai.
El equipo controla cuando actualizar, evitando breaking changes silenciosos.

### Filesystem read-only

El agente no puede modificar su propio entorno de ejecucion, instalar software
ni alterar binarios del sistema. Cualquier escritura fuera de `/workspace` y
los tmpfs declarados falla de forma explicita.

### Separacion build-time / runtime

Las variables de build son fijas por imagen. Las de runtime pueden cambiar
sin reconstruir. El token AWS puede rotarse sin invalidar el cache de Docker.

### CLI interactivo de primera clase

`stdin_open + tty` garantizan que opencode funciona exactamente igual que
si se ejecutara localmente.

---

## 8. Mejoras implementadas y deudas tecnicas

### Implementadas

#### `.dockerignore` (era 8.1)

Excluye `.git/`, `*.md`, `.vscode/`, `.env`, `workspace/` y otros archivos
innecesarios del build context. El daemon de Docker recibe solo el `Dockerfile`.

#### Build multi-stage (era 8.2)

Stage `builder` instala curl + NVM + Node + opencode-ai.
Stage `runtime` copia solo `.nvm` desde builder. `curl` no llega a la imagen final.

#### Soporte multi-plataforma ARM64 (era 8.3)

Target `make build-multiplatform` ejecuta:

```bash
docker buildx build \
    --platform linux/amd64,linux/arm64 \
    --build-arg HOST_USERNAME=$(id -un) \
    --build-arg HOST_UID=$(id -u) \
    --build-arg HOST_GID=$(id -g) \
    -t opencode-bedrock:latest --load .
```

Requiere `docker buildx` configurado. Para uso diario se sigue usando `make build`.

#### Pin de version de opencode-ai (era 8.4)

`OPENCODE_VERSION` en `.env` se pasa como ARG al Dockerfile:

```dockerfile
RUN bash -c "source $NVM_DIR/nvm.sh && npm install -g opencode-ai@${OPENCODE_VERSION}"
```

Para fijar: cambiar `OPENCODE_VERSION=latest` a `OPENCODE_VERSION=0.3.2` en `.env`
y reconstruir.

#### Filesystem read-only con tmpfs (era 8.6)

`read_only: true` en docker-compose + tmpfs para `/tmp`, `~/.cache`, `~/.local`,
`~/.npm` y `~/.config`. Ver seccion 4 para detalles de cada ruta.

#### Health check (era 8.8)

```dockerfile
HEALTHCHECK --interval=30s --timeout=10s --retries=3 \
    CMD bash -c "source $NVM_DIR/nvm.sh && opencode --version" || exit 1
```

Disponible en el Dockerfile stage runtime.

#### Makefile (era 8.9)

```bash
make setup    # Configurar .env con identidad del host
make build    # Construir imagen
make run      # Lanzar agente
make shell    # Shell de debug
make rebuild  # Reconstruir sin cache
make clean    # Limpiar imagen y contenedores
make logs     # Ver logs
make build-multiplatform  # Build ARM64 + AMD64
```

#### Paridad de usuario host/contenedor (nuevo)

`setup.sh` detecta `$(id -un)`, `$(id -u)`, `$(id -g)` y los escribe en `.env`.
El Dockerfile usa `ARG HOST_USERNAME/UID/GID` para crear el usuario del contenedor
con la misma identidad que el host, eliminando conflictos de permisos en `workspace/`.

---

### Deudas tecnicas

#### Docker secrets / gestor de secretos (8.5)

**Problema:** `env_file` inyecta el token como variable de entorno del proceso.
Un proceso con acceso al PID puede leerlo via `/proc/self/environ`.

**Solucion propuesta:**

```bash
# Inyectar desde gestor local (pass, 1password, keychain)
AWS_BEARER_TOKEN_BEDROCK=$(pass opencode/bedrock) \
  docker compose run --rm -e AWS_BEARER_TOKEN_BEDROCK opencode
```

Combinado con eliminar `AWS_BEARER_TOKEN_BEDROCK` del `.env`.

**Impacto:** el token nunca toca el disco. Maxima proteccion para la credencial mas sensible.

---

#### Restriccion de red (8.7)

**Problema:** el contenedor tiene acceso de red completo. El agente podria conectarse
a cualquier endpoint externo.

**Solucion propuesta:**

```yaml
networks:
  bedrock_only:
    driver: bridge

services:
  opencode:
    networks:
      - bedrock_only
```

Combinado con reglas `iptables`/`nftables` en el host que limiten el egress
a los rangos IP de AWS Bedrock en la region configurada.

**Impacto:** impide exfiltracion de datos por red.
**Complejidad:** alta — los rangos IP de AWS cambian y requieren mantenimiento.

---

#### Base Debian slim (8.10)

**Problema:** `ubuntu:24.04` pesa ~77MB comprimida.

**Solucion propuesta:** `debian:12-slim` (~30MB) mantiene `glibc` (compatible con NVM)
y reduce el tamano.

```dockerfile
FROM debian:12-slim
```

**Impacto:** imagen ~40-50MB mas pequena.
**Complejidad:** alta — requiere pruebas exhaustivas de compatibilidad con NVM y opencode-ai.

---

### Tabla resumen

| Mejora                         | Estado        | Dificultad | Impacto seguridad | Impacto tamano/velocidad |
| ------------------------------ | ------------- | ---------- | ----------------- | ------------------------ |
| `.dockerignore`                | Implementada  | Baja       | Ninguno           | Alto (build context)     |
| Multi-stage build              | Implementada  | Alta       | Bajo              | Medio (imagen)           |
| Multi-plataforma ARM64         | Implementada  | Media      | Ninguno           | Alto (Apple Silicon)     |
| Pin version opencode-ai        | Implementada  | Baja       | Medio             | Ninguno                  |
| Filesystem read-only + tmpfs   | Implementada  | Media      | Alto              | Ninguno                  |
| Health check                   | Implementada  | Baja       | Ninguno           | Ninguno                  |
| Makefile                       | Implementada  | Baja       | Ninguno           | Ninguno                  |
| Paridad usuario host/contenedor| Implementada  | Media      | Medio             | Ninguno                  |
| Docker secrets / gestor        | Deuda tecnica | Media      | Alto              | Ninguno                  |
| Restriccion de red             | Deuda tecnica | Alta       | Alto              | Ninguno                  |
| Base Debian slim               | Deuda tecnica | Alta       | Bajo              | Medio (imagen)           |
