#!/usr/bin/env bash
# setup.sh — Configura .env con la identidad del usuario host.
# Ejecutar UNA VEZ antes de `docker compose build`.
set -euo pipefail

HOST_USERNAME=$(id -un)
HOST_UID=$(id -u)
HOST_GID=$(id -g)

echo ""
echo "╔═══════════════════════════════════════════╗"
echo "║      OpenCode + AWS Bedrock — Setup       ║"
echo "╚═══════════════════════════════════════════╝"
echo ""
echo "Usuario detectado: ${HOST_USERNAME} (UID=${HOST_UID}, GID=${HOST_GID})"
echo ""

# Escribe o actualiza una clave=valor en un archivo .env
_upsert() {
    local file="$1" key="$2" value="$3"
    if grep -q "^${key}=" "${file}" 2>/dev/null; then
        sed -i "s|^${key}=.*|${key}=${value}|" "${file}"
    else
        echo "${key}=${value}" >> "${file}"
    fi
}

if [[ -f .env ]]; then
    echo "⚠  .env existente detectado."
    echo "   Actualizando solo identidad del usuario (HOST_USERNAME / HOST_UID / HOST_GID)."
else
    if [[ ! -f .env.example ]]; then
        echo "ERROR: .env.example no encontrado. Ejecuta desde la raíz del proyecto."
        exit 1
    fi
    cp .env.example .env
    echo "✓ .env creado desde .env.example"
fi

_upsert .env HOST_USERNAME "${HOST_USERNAME}"
_upsert .env HOST_UID      "${HOST_UID}"
_upsert .env HOST_GID      "${HOST_GID}"

echo ""
echo "✓ Identidad configurada en .env:"
echo "   HOST_USERNAME = ${HOST_USERNAME}"
echo "   HOST_UID      = ${HOST_UID}"
echo "   HOST_GID      = ${HOST_GID}"
echo ""
echo "─────────────────────────────────────────────"
echo "Próximos pasos:"
echo ""
echo "  1. Edita .env y establece tu token de AWS Bedrock:"
echo "       AWS_BEARER_TOKEN_BEDROCK=<tu-bearer-token>"
echo ""
echo "  2. Construye la imagen:"
echo "       docker compose build   (o: make build)"
echo ""
echo "  3. Lanza el agente:"
echo "       docker compose run --rm opencode   (o: make run)"
echo "─────────────────────────────────────────────"
echo ""
