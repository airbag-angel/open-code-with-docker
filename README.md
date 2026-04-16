# OpenCode + AWS Bedrock

Agente de IA en terminal basado en [OpenCode](https://opencode.ai) corriendo sobre **AWS Bedrock** (modelo GLM-5), dockerizado y listo para montar sobre cualquier workspace local.

---

## Requisitos previos

| Herramienta              | Version minima      |
| ------------------------ | ------------------- |
| Docker                   | 24+                 |
| Docker Compose           | v2 (plugin)         |
| make                     | cualquiera          |
| Credenciales AWS Bedrock | Bearer token activo |

> **AWS Bedrock:** necesitas acceso habilitado al modelo `amazon-bedrock/zai.glm-5` en la region configurada (`us-east-1` por defecto). El acceso se gestiona desde la consola de AWS -> Bedrock -> Model Access.

---

## Modelo de seguridad

El agente tiene acceso de lectura/escritura al directorio que se monta en `/workspace` dentro del contenedor. Para evitar que el agente pueda acceder al token de AWS Bedrock y otros archivos de configuracion sensibles, **solo se monta el subdirectorio `workspace/`** — nunca la raiz del proyecto.

```text
open-code/          <- raiz del proyecto (el agente NO tiene acceso)
|-- .env            <- credenciales AWS, NUNCA entra al contenedor
|-- Dockerfile
|-- docker-compose.yml
`-- workspace/      <- lo unico que se monta en /workspace
    |-- opencode.json
    |-- instructions.md
    `-- <tus proyectos aqui>
```

El token `AWS_BEARER_TOKEN_BEDROCK` se inyecta como variable de entorno del proceso via `env_file`, pero el **archivo** `.env` nunca es accesible desde dentro del contenedor.

El filesystem del contenedor es **read-only** por defecto. El agente solo puede escribir en `/workspace` (volumen montado) y en directorios temporales definidos con `tmpfs`.

---

## Configuracion inicial

### Paso 1 — Ejecutar setup

```bash
bash setup.sh
```

El script detecta automaticamente tu usuario, UID y GID del host, y los escribe en `.env`. Esto garantiza que los archivos que el agente cree en `workspace/` tengan el mismo propietario que tu usuario en el host.

### Paso 2 — Completar credenciales AWS

Edita `.env` y agrega tu token de Bedrock:

```ini
AWS_BEARER_TOKEN_BEDROCK=<tu-bearer-token>
```

El resto de variables ya fue configurado por `setup.sh`. Revisa y ajusta los recursos si lo necesitas:

```ini
CONTAINER_MEMORY=8G    # Ajusta segun RAM disponible
CONTAINER_CPUS=6.0     # Ajusta segun nucleos disponibles
```

### Paso 3 — Construir la imagen

```bash
make build
# equivalente: docker compose build
```

La imagen usa un build multi-stage: el stage builder instala NVM + Node + opencode-ai; el stage runtime solo copia el resultado. `curl` no llega a la imagen final.

---

## Levantar el agente

### Opcion A — Terminal directo

```bash
# Lanzar agente OpenCode interactivo
docker compose run --rm opencode

# Entrar al shell del contenedor (debug)
# Nota: filesystem read-only — solo /workspace y /tmp son escribibles
docker compose run --rm opencode bash
```

### Opcion B — make

```bash
make run      # Agente interactivo
make shell    # Shell bash para debug
make rebuild  # Rebuild sin cache
make clean    # Eliminar imagen y contenedores
make logs     # Ver logs del ultimo contenedor
```

### Opcion C — VS Code Tasks

Tres formas de ejecutar una tarea desde VS Code:

#### 1. Paleta de comandos

`Ctrl+Shift+P` -> escribe `Tasks: Run Task` -> selecciona la tarea del menu.

#### 2. Atajo directo (default build task)

```text
Ctrl+Shift+B
```

Ejecuta `OpenCode: Lanzar agente` directamente, sin menu. Es la tarea marcada como `isDefault` en `.vscode/tasks.json`.

#### 3. Menu Terminal

`Terminal` -> `Run Task...` -> selecciona la tarea.

---

Tareas disponibles (`.vscode/tasks.json`):

| Tarea                            | Descripcion                                          |
| -------------------------------- | ---------------------------------------------------- |
| `OpenCode: Lanzar agente`        | Agente interactivo (default: `Ctrl+Shift+B`)         |
| `OpenCode: Shell del contenedor` | Shell bash dentro del contenedor                     |
| `OpenCode: Reconstruir imagen`   | Rebuild sin cache                                    |

> Todas las tareas abren un panel de terminal nuevo con foco automatico.

### Opcion D — Terminal integrado de VS Code

El perfil `OpenCode Docker` esta preconfigurado. Al abrir una terminal nueva en VS Code, selecciona ese perfil y lanza el agente directamente.

---

## Reconstruir la imagen

Necesario al cambiar `Dockerfile`, `NODE_ALIAS`, `NVM_VERSION` u `OPENCODE_VERSION`:

```bash
make rebuild
# equivalente: docker compose build --no-cache
```

---

## Configuracion del agente (`workspace/opencode.json`)

```json
{
  "provider": {
    "amazon-bedrock": {
      "options": {
        "region": "us-east-1"
      }
    }
  },
  "model": "amazon-bedrock/zai.glm-5",
  "instructions": ["./instructions.md"]
}
```

- **`model`** — cambia aqui para usar otro modelo Bedrock disponible.
- **`instructions`** — apunta a `workspace/instructions.md`, el system prompt del agente.
- **`region`** — debe coincidir con `AWS_REGION` en `.env`.

---

## Estructura del proyecto

```text
open-code/
|-- Dockerfile           # Build multi-stage: builder + runtime
|-- docker-compose.yml   # Monta solo workspace/, read-only filesystem
|-- Makefile             # Comandos comunes (make run, make build, etc.)
|-- setup.sh             # Configura .env con identidad del usuario host
|-- .dockerignore        # Excluye archivos innecesarios del build context
|-- .env.example         # Plantilla de variables (sin valores reales)
|-- .env                 # Credenciales reales — NUNCA versionar
|-- .gitignore
|-- .vscode/
|   |-- tasks.json       # Tasks preconfiguradas
|   |-- settings.json    # Terminal profile + schema JSON
|   `-- extensions.json  # Extension recomendada: sst-dev.opencode
`-- workspace/           # <- UNICO directorio montado en /workspace
    |-- opencode.json    # Config del agente (modelo, provider, instrucciones)
    |-- instructions.md  # System prompt del agente (rol, protocolo, seguridad)
    `-- <proyectos/>     # Aqui van los proyectos en los que trabaja el agente
```

> El agente tiene acceso completo a `workspace/`. Todo lo que este fuera de ese directorio es invisible para el.

---

## Trabajar con proyectos dentro del agente

Los proyectos sobre los que quieres que trabaje el agente deben estar dentro de `workspace/`:

```bash
# Clonar un proyecto en el workspace
git clone <repo> workspace/mi-proyecto

# El agente lo vera en /workspace/mi-proyecto al iniciar
make run
```

---

## Comandos de referencia rapida

```bash
# Primera vez (obligatorio)
bash setup.sh

# Editar credenciales y luego construir
# (editar .env manualmente con AWS_BEARER_TOKEN_BEDROCK)
make build

# Uso diario
make run

# Debug / explorar contenedor
make shell

# Reconstruir tras cambios en Dockerfile o variables de build
make rebuild

# Limpiar
make clean

# Ver logs
make logs
```

---

## Seguridad

| Capa | Mecanismo | Que protege |
| ---- | --------- | ----------- |
| Filesystem | Solo `workspace/` montado | `.env`, `Dockerfile`, `docker-compose.yml` inaccesibles para el agente |
| Read-only | `read_only: true` + tmpfs selectivo | El agente no puede modificar la imagen ni instalar software |
| Proceso | `env_file` inyecta vars sin exponer el archivo | Token existe en el proceso, no como archivo legible |
| UID/GID | `HOST_UID/GID` iguales al host | Archivos en workspace tienen propietario correcto — sin conflictos de permisos |
| Capabilities | Solo `CHOWN`, `SETUID`, `SETGID` | Superficie de escalada de privilegios reducida |
| Privileges | `no-new-privileges: true` | El proceso no puede adquirir mas privilegios en runtime |
| Usuario | Corre como `HOST_USERNAME` (no root) | Dano contenido si hay escape de sandbox |
| Git | `.env` y variantes en `.gitignore` | Credenciales nunca llegan al repositorio |
| System prompt | `instructions.md` prohibe leer env vars | Control de comportamiento del agente |

> Si opencode falla con error `read-only file system`, identifica el path en el log y agrega
> una entrada en la seccion `tmpfs:` de `docker-compose.yml`. Ver `DOCKER.md` para detalles.

---

## Documentacion oficial

| Recurso                           | URL                                                                                    |
| --------------------------------- | -------------------------------------------------------------------------------------- |
| OpenCode docs                     | <https://opencode.ai/docs>                                                             |
| OpenCode GitHub                   | <https://github.com/sst/opencode>                                                      |
| VS Code Extension                 | <https://marketplace.visualstudio.com/items?itemName=sst-dev.opencode>                 |
| AWS Bedrock — Model Access        | <https://docs.aws.amazon.com/bedrock/latest/userguide/model-access.html>               |
| AWS Bedrock — modelos disponibles | <https://docs.aws.amazon.com/bedrock/latest/userguide/models-supported.html>           |
| NVM                               | <https://github.com/nvm-sh/nvm>                                                        |
