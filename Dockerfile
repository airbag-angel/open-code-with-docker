# ─── Global build args ────────────────────────────────────────────────────────
# Declarados ANTES del primer FROM para ser accesibles en todos los stages.
# Reciben sus valores de docker-compose build.args (leído desde .env).
ARG HOST_USERNAME=devuser
ARG HOST_UID=1000
ARG HOST_GID=1000
ARG NVM_VERSION=0.40.2
ARG NODE_ALIAS=lts/iron
ARG OPENCODE_VERSION=latest

# ─── Stage 1: builder ─────────────────────────────────────────────────────────
# Instala NVM, Node.js y opencode-ai. Incluye curl (solo necesario en build).
# El resultado (.nvm/) se copia al stage runtime — curl no llega a la imagen final.
FROM ubuntu:24.04 AS builder

# Re-declarar args para que estén disponibles en este stage
ARG HOST_USERNAME
ARG HOST_UID
ARG HOST_GID
ARG NVM_VERSION
ARG NODE_ALIAS
ARG OPENCODE_VERSION

ENV DEBIAN_FRONTEND=noninteractive
# NVM_DIR se resuelve en build-time con el valor real de HOST_USERNAME
ENV NVM_DIR=/home/${HOST_USERNAME}/.nvm
ENV NODE_ALIAS=${NODE_ALIAS}

# Solo lo necesario para instalar NVM + Node (curl no va al runtime)
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates bash \
    && rm -rf /var/lib/apt/lists/*

# Crear usuario con UID/GID del host para que el ownership de /workspace coincida.
# Si el GID/UID ya existe en la imagen base (ubuntu:24.04 trae uid=1000 "ubuntu"),
# se renombra el grupo/usuario existente en lugar de crear uno nuevo.
RUN existing_group=$(getent group ${HOST_GID} | cut -d: -f1 || true); \
    if [ -n "$existing_group" ] && [ "$existing_group" != "${HOST_USERNAME}" ]; then \
        groupmod -n ${HOST_USERNAME} "$existing_group"; \
    elif [ -z "$existing_group" ]; then \
        groupadd -g ${HOST_GID} ${HOST_USERNAME}; \
    fi; \
    existing_user=$(getent passwd ${HOST_UID} | cut -d: -f1 || true); \
    if [ -n "$existing_user" ] && [ "$existing_user" != "${HOST_USERNAME}" ]; then \
        usermod -l ${HOST_USERNAME} -d /home/${HOST_USERNAME} -m "$existing_user"; \
    elif [ -z "$existing_user" ]; then \
        useradd -m -u ${HOST_UID} -g ${HOST_GID} -s /bin/bash ${HOST_USERNAME}; \
    fi

USER ${HOST_USERNAME}
WORKDIR /home/${HOST_USERNAME}

# Instalar NVM
RUN curl -o- \
    https://raw.githubusercontent.com/nvm-sh/nvm/v${NVM_VERSION}/install.sh \
    | bash

# Instalar Node.js via NVM y verificar versiones
RUN bash -c "\
    source $NVM_DIR/nvm.sh && \
    nvm install ${NODE_ALIAS} && \
    nvm alias default ${NODE_ALIAS} && \
    nvm use default && \
    node --version && npm --version"

# Instalar opencode-ai globalmente — versión fijada via ARG para builds reproducibles
RUN bash -c "source $NVM_DIR/nvm.sh && npm install -g opencode-ai@${OPENCODE_VERSION}"

# ─── Stage 2: runtime ─────────────────────────────────────────────────────────
# Imagen final: ubuntu base + dependencias de runtime + .nvm copiado del builder.
# curl NO está presente aquí (reducción de superficie de ataque).
FROM ubuntu:24.04

# Re-declarar args necesarios en este stage
ARG HOST_USERNAME
ARG HOST_UID
ARG HOST_GID
ARG NODE_ALIAS
ARG NVM_VERSION

LABEL description="OpenCode AI + AWS Bedrock | NVM configurable via .env"

ENV DEBIAN_FRONTEND=noninteractive
# NVM_DIR bakeado en build-time con el username real del host
ENV NVM_DIR=/home/${HOST_USERNAME}/.nvm
ENV NODE_ALIAS=${NODE_ALIAS}
ENV NVM_VERSION=${NVM_VERSION}
# Redirige historial de bash a /tmp (tmpfs en runtime) para compatibilidad con filesystem read-only
ENV HISTFILE=/tmp/.bash_history

# Dependencias de runtime: git y openssh-client los necesita el agente para trabajar con repos
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates git openssh-client bash \
    && rm -rf /var/lib/apt/lists/*

# Crear usuario con mismo UID/GID que el host — garantiza ownership correcto en /workspace.
# Mismo mecanismo que el stage builder: renombra si el GID/UID ya existe.
RUN existing_group=$(getent group ${HOST_GID} | cut -d: -f1 || true); \
    if [ -n "$existing_group" ] && [ "$existing_group" != "${HOST_USERNAME}" ]; then \
        groupmod -n ${HOST_USERNAME} "$existing_group"; \
    elif [ -z "$existing_group" ]; then \
        groupadd -g ${HOST_GID} ${HOST_USERNAME}; \
    fi; \
    existing_user=$(getent passwd ${HOST_UID} | cut -d: -f1 || true); \
    if [ -n "$existing_user" ] && [ "$existing_user" != "${HOST_USERNAME}" ]; then \
        usermod -l ${HOST_USERNAME} -d /home/${HOST_USERNAME} -m "$existing_user"; \
    elif [ -z "$existing_user" ]; then \
        useradd -m -u ${HOST_UID} -g ${HOST_GID} -s /bin/bash ${HOST_USERNAME}; \
    fi; \
    mkdir -p /workspace; \
    chown ${HOST_USERNAME}:${HOST_USERNAME} /workspace

# Copiar .nvm completo desde builder (incluye Node.js, npm y opencode-ai)
# --chown garantiza que el usuario del runtime pueda ejecutar los binarios
COPY --from=builder --chown=${HOST_USERNAME}:${HOST_USERNAME} \
    /home/${HOST_USERNAME}/.nvm \
    /home/${HOST_USERNAME}/.nvm

# Agregar source de NVM a .bashrc para que `docker exec` y shells interactivos
# también tengan Node en PATH (sin depender del ENTRYPOINT)
RUN echo 'source "$NVM_DIR/nvm.sh"' >> /home/${HOST_USERNAME}/.bashrc

USER ${HOST_USERNAME}
WORKDIR /workspace

# Health check: verifica que opencode-ai esté operativo
# Nota: solo aplica a contenedores de larga vida (docker compose up), no a `run --rm`
HEALTHCHECK --interval=30s --timeout=10s --retries=3 \
    CMD bash -c "source $NVM_DIR/nvm.sh && opencode --version" || exit 1

# ENTRYPOINT sourcea NVM antes de ejecutar cualquier comando.
# `exec "$@"` reemplaza el proceso bash con el comando real — señales (SIGTERM/SIGINT)
# llegan directamente a opencode, no se pierden en el wrapper.
ENTRYPOINT ["bash", "-c", "source $NVM_DIR/nvm.sh && exec \"$@\"", "--"]
CMD ["opencode"]
