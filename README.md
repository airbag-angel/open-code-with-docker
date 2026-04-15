# OpenCode + AWS Bedrock

Agente de IA en terminal basado en [OpenCode](https://opencode.ai) corriendo sobre **AWS Bedrock** (modelo GLM-5), dockerizado y listo para montar sobre cualquier workspace local.

---

## Requisitos previos

| Herramienta              | Versión mínima      |
| ------------------------ | ------------------- |
| Docker                   | 24+                 |
| Docker Compose           | v2 (plugin)         |
| Credenciales AWS Bedrock | Bearer token activo |

> **AWS Bedrock:** necesitas acceso habilitado al modelo `amazon-bedrock/zai.glm-5` en la región configurada (`us-east-1` por defecto). El acceso se gestiona desde la consola de AWS → Bedrock → Model Access.

---

## Modelo de seguridad

El agente tiene acceso de lectura/escritura al directorio que se monta en `/workspace` dentro del contenedor. Para evitar que el agente pueda acceder al token de AWS Bedrock y otros archivos de configuración sensibles, **solo se monta el subdirectorio `workspace/`** — nunca la raíz del proyecto.

```text
open-code/          <- raiz del proyecto (el agente NO tiene acceso)
├── .env            ← credenciales AWS, NUNCA entra al contenedor
├── docker-compose.yml
├── dockerfile
└── workspace/      ← lo único que se monta en /workspace
    ├── opencode.json
    ├── instructions.md
    └── <tus proyectos aquí>
```

El token `AWS_BEARER_TOKEN_BEDROCK` se inyecta como variable de entorno del proceso vía `env_file`, pero el **archivo** `.env` nunca es accesible desde dentro del contenedor.

---

## Configuración inicial

### 1. Copiar variables de entorno

```bash
cp .env.example .env
```

Edita `.env` con tus valores reales:

```ini
# Versión de Node (build-time)
NODE_ALIAS=lts/iron        # lts/iron = Node 20 | lts/jod = Node 22
NVM_VERSION=0.40.2

# Recursos del contenedor
CONTAINER_MEMORY=8G        # Ajusta según RAM disponible
CONTAINER_CPUS=6.0         # Ajusta según núcleos disponibles

# Credenciales AWS Bedrock
AWS_BEARER_TOKEN_BEDROCK=<tu-bearer-token>
AWS_REGION=us-east-1       # GLM-5 disponible en: us-east-1 | us-west-2 | eu-west-1
```

> `.env` está en `.gitignore`. Nunca lo versiones ni lo copies dentro de `workspace/`.

### 2. Construir la imagen

```bash
docker compose build
```

La imagen instala Ubuntu 24.04 + NVM + Node.js + `opencode-ai` globalmente. El build solo se necesita la primera vez o al cambiar `NODE_ALIAS`/`NVM_VERSION`.

---

## Levantar el agente

### Opción A — Terminal directo

```bash
# Lanzar agente OpenCode interactivo
docker compose run --rm opencode

# Entrar al shell del contenedor (debug / exploración)
docker compose run --rm opencode bash
```

### Opción B — VS Code Tasks

Tres formas de ejecutar una tarea desde VS Code:

#### 1. Paleta de comandos

`Ctrl+Shift+P` → escribe `Tasks: Run Task` → selecciona la tarea del menú.

#### 2. Atajo directo (default build task)

```text
Ctrl+Shift+B
```

Ejecuta `OpenCode: Lanzar agente` directamente, sin menú. Es la tarea marcada como `isDefault` en `.vscode/tasks.json`.

#### 3. Menú Terminal

`Terminal` → `Run Task...` → selecciona la tarea.

---

Tareas disponibles (`.vscode/tasks.json`):

| Tarea                            | Descripción                                          |
| -------------------------------- | ---------------------------------------------------- |
| `OpenCode: Lanzar agente`        | Agente interactivo (default: `Ctrl+Shift+B`)            |
| `OpenCode: Shell del contenedor` | Abre bash dentro del contenedor                      |
| `OpenCode: Reconstruir imagen`   | Rebuild sin cache                                    |

> Todas las tareas abren un panel de terminal nuevo con foco automático, el agente queda interactivo de inmediato.

### Opción C — Terminal integrado de VS Code

El perfil `OpenCode Docker` está preconfigurado. Al abrir una terminal nueva en VS Code, selecciona ese perfil y lanza el agente directamente.

---

## Reconstruir la imagen

Necesario al cambiar `Dockerfile`, `NODE_ALIAS` o `NVM_VERSION`:

```bash
docker compose build --no-cache
```

---

## Configuración del agente (`workspace/opencode.json`)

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

- **`model`** — cambia aquí para usar otro modelo Bedrock disponible.
- **`instructions`** — apunta a `workspace/instructions.md`, el system prompt del agente.
- **`region`** — debe coincidir con `AWS_REGION` en `.env`.

---

## Estructura del proyecto

```text
open-code/
├── dockerfile           # Imagen Ubuntu + NVM + opencode-ai
├── docker-compose.yml   # Monta solo workspace/, no la raíz
├── .env.example         # Plantilla de variables (sin valores reales)
├── .env                 # Credenciales reales — NUNCA versionar
├── .gitignore
├── .vscode/
│   ├── tasks.json       # Tasks preconfiguradas
│   ├── settings.json    # Terminal profile + schema JSON
│   └── extensions.json  # Extensión recomendada: sst-dev.opencode
└── workspace/           # ← ÚNICO directorio montado en /workspace
    ├── opencode.json    # Config del agente (modelo, provider, instrucciones)
    ├── instructions.md  # System prompt del agente (rol, protocolo, seguridad)
    └── <proyectos/>     # Aquí van los proyectos en los que trabaja el agente
```

> El agente tiene acceso completo a `workspace/`. Todo lo que esté fuera de ese directorio es invisible para él.

---

## Trabajar con proyectos dentro del agente

Los proyectos sobre los que quieres que trabaje el agente deben estar dentro de `workspace/`:

```bash
# Clonar un proyecto en el workspace
git clone <repo> workspace/mi-proyecto

# El agente lo verá en /workspace/mi-proyecto al iniciar
docker compose run --rm opencode
```

---

## Comandos de referencia rápida

```bash
# Primera vez
cp .env.example .env && docker compose build

# Uso diario
docker compose run --rm opencode

# Debug / explorar contenedor
docker compose run --rm opencode bash

# Reconstruir tras cambios en Dockerfile o .env de build
docker compose build --no-cache

# Ver logs del último contenedor
docker compose logs

# Limpiar contenedores detenidos
docker compose down --remove-orphans
```

---

## Seguridad

| Capa | Mecanismo | Qué protege |
| ---- | --------- | ----------- |
| Filesystem | Solo `workspace/` montado en el contenedor | `.env`, `dockerfile`, `docker-compose.yml` inaccesibles para el agente |
| Proceso | `env_file` inyecta vars sin exponer el archivo | El token existe en el proceso, no como archivo legible |
| Capabilities | Solo `CHOWN`, `SETUID`, `SETGID` | Superficie de escalada de privilegios reducida |
| Privileges | `no-new-privileges: true` | El proceso no puede adquirir más privilegios en runtime |
| Usuario | Corre como `devuser` (no root) | Daño contenido si hay escape de sandbox |
| Git | `.env` y variantes en `.gitignore` | Credenciales nunca llegan al repositorio |
| System prompt | `instructions.md` prohíbe leer env vars y archivos fuera de `/workspace` | Control de comportamiento del agente ante solicitudes maliciosas |

---

## Documentación oficial

| Recurso                           | URL                                                                                    |
| --------------------------------- | -------------------------------------------------------------------------------------- |
| OpenCode docs                     | <https://opencode.ai/docs>                                                             |
| OpenCode GitHub                   | <https://github.com/sst/opencode>                                                      |
| VS Code Extension                 | <https://marketplace.visualstudio.com/items?itemName=sst-dev.opencode>                 |
| AWS Bedrock — Model Access        | <https://docs.aws.amazon.com/bedrock/latest/userguide/model-access.html>               |
| AWS Bedrock — modelos disponibles | <https://docs.aws.amazon.com/bedrock/latest/userguide/models-supported.html>           |
| NVM                               | <https://github.com/nvm-sh/nvm>                                                        |
