#!/usr/bin/env bash
# Actualiza y relanza MS3 en la máquina de despliegue. Lo llama GitHub Actions por SSH:
#
#   echo "$TOKEN_DEL_REGISTRO" | ssh deploy@servidor "REGISTRY_USER=usuario /opt/ms3/deploy.sh sha-abc1234"
#
# 1. Inicia sesión en el registro (si recibe un token por stdin).
# 2. Descarga las imágenes de la versión pedida y levanta el stack con docker compose.
# 3. Espera a que /health responda. Si no responde, vuelve a la versión anterior y falla.
set -euo pipefail

cd "$(dirname "$0")"

TAG="${1:?Uso: deploy.sh <tag-de-la-imagen>}"
REGISTRY="${REGISTRY:-ghcr.io}"
HEALTH_URL="${HEALTH_URL:-http://localhost:8080/health}"
COMPOSE=(docker compose -f docker-compose.prod.yml)

log() { echo "[deploy $(date -u +%H:%M:%S)] $*"; }

TOKEN=""
if [ ! -t 0 ]; then
	TOKEN="$(cat)"
fi
if [ -n "$TOKEN" ]; then
	log "Login en $REGISTRY"
	echo "$TOKEN" | docker login "$REGISTRY" -u "${REGISTRY_USER:-github-actions}" --password-stdin >/dev/null
	trap 'docker logout "$REGISTRY" >/dev/null 2>&1 || true' EXIT
fi

PREVIOUS_TAG="$(cat .current-tag 2>/dev/null || true)"
log "Versión actual: ${PREVIOUS_TAG:-ninguna} -> nueva: $TAG"

export MS3_TAG="$TAG"
log "Descargando imágenes"
"${COMPOSE[@]}" pull api worker

log "Levantando el stack"
"${COMPOSE[@]}" up -d --remove-orphans || log "docker compose up terminó con error; se verifica la salud igual"

healthy() {
	for _ in $(seq 1 45); do
		if curl -fsS --max-time 3 "$HEALTH_URL" >/dev/null 2>&1; then
			return 0
		fi
		sleep 2
	done
	return 1
}

if healthy; then
	echo "$TAG" >.current-tag
	log "MS3 $TAG responde en $HEALTH_URL"
	"${COMPOSE[@]}" ps
	docker image prune -f >/dev/null
	exit 0
fi

log "ERROR: MS3 $TAG no respondió a tiempo. Últimos logs de la API:"
"${COMPOSE[@]}" logs --tail 40 api || true

if [ -n "$PREVIOUS_TAG" ] && [ "$PREVIOUS_TAG" != "$TAG" ]; then
	log "Volviendo a la versión anterior $PREVIOUS_TAG"
	export MS3_TAG="$PREVIOUS_TAG"
	"${COMPOSE[@]}" up -d --remove-orphans || true
	healthy && log "Rollback a $PREVIOUS_TAG listo" || log "El rollback tampoco responde"
fi
exit 1
