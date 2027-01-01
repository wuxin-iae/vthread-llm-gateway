#!/usr/bin/env bash
set -euo pipefail

: "${DEPLOY_DIR:?DEPLOY_DIR is required}"
: "${REGISTRY_HOST:?REGISTRY_HOST is required}"
: "${REGISTRY_USERNAME:?REGISTRY_USERNAME is required}"
: "${REGISTRY_PASSWORD:?REGISTRY_PASSWORD is required}"
: "${IMAGE_TAG:?IMAGE_TAG is required}"
REGISTRY_NAMESPACE="${REGISTRY_NAMESPACE:-vthread}"

cd "$DEPLOY_DIR"

NEW_TAG="$IMAGE_TAG"
LAST_GOOD=""
if [ -f .last_good_tag ]; then
  LAST_GOOD="$(tr -d '[:space:]' < .last_good_tag || true)"
fi

echo "Logging into registry: ${REGISTRY_HOST}"
printf '%s' "$REGISTRY_PASSWORD" | docker login "$REGISTRY_HOST" -u "$REGISTRY_USERNAME" --password-stdin

export REGISTRY_HOST REGISTRY_NAMESPACE
export IMAGE_TAG="$NEW_TAG"

echo "Pulling application images for tag: ${NEW_TAG}"
docker compose pull gateway mock-llm

echo "Starting stack with tag: ${NEW_TAG}"
docker compose up -d --remove-orphans

healthy=false
for i in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:8081/actuator/health | grep -q '"status":"UP"'; then
    healthy=true
    break
  fi
  echo "Waiting for gateway health (${i}/30)..."
  sleep 2
done

if [ "$healthy" = "true" ]; then
  printf '%s\n' "$NEW_TAG" > .last_good_tag
  docker image prune -f
  echo "Deploy succeeded: ${NEW_TAG}"
  exit 0
fi

echo "Health check failed for ${NEW_TAG}. Recent gateway logs:"
docker compose logs --tail=60 gateway || true

if [ -n "$LAST_GOOD" ] && [ "$LAST_GOOD" != "$NEW_TAG" ]; then
  echo "Rolling back to last good tag: ${LAST_GOOD}"
  export IMAGE_TAG="$LAST_GOOD"
  docker compose up -d --remove-orphans
  for i in $(seq 1 20); do
    if curl -fsS http://127.0.0.1:8081/actuator/health | grep -q '"status":"UP"'; then
      echo "Rollback to ${LAST_GOOD} recovered health."
      break
    fi
    sleep 2
  done
else
  echo "No previous .last_good_tag available for rollback."
fi

exit 1
