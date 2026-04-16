.PHONY: setup build run shell rebuild clean logs build-multiplatform

## setup — Configura .env con la identidad del usuario host (primer paso obligatorio)
setup:
	@bash setup.sh

## build — Construye la imagen Docker
build:
	docker compose build

## run — Lanza el agente OpenCode interactivo
run:
	docker compose run --rm opencode

## shell — Abre bash dentro del contenedor (modo debug)
##         Nota: filesystem es read-only; solo /workspace y /tmp son escribibles.
shell:
	docker compose run --rm opencode bash

## rebuild — Reconstruye la imagen desde cero sin usar cache
rebuild:
	docker compose build --no-cache

## logs — Muestra logs del contenedor más reciente
logs:
	docker compose logs

## clean — Elimina contenedores detenidos e imagen local
clean:
	docker compose down --remove-orphans
	docker image rm opencode-bedrock:latest 2>/dev/null || true

## build-multiplatform — Build para linux/amd64 + linux/arm64 (requiere docker buildx)
build-multiplatform:
	docker buildx build \
		--platform linux/amd64,linux/arm64 \
		--build-arg HOST_USERNAME=$$(id -un) \
		--build-arg HOST_UID=$$(id -u) \
		--build-arg HOST_GID=$$(id -g) \
		-t opencode-bedrock:latest \
		--load \
		.

help:
	@grep -E '^## ' Makefile | sed 's/^## //'
