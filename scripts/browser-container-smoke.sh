#!/usr/bin/env bash
# Smoke opcional do navegador em container (E25.1): roda de verdade um
# container do navegador e confere, via `docker inspect`, que o ambiente
# dele não tem nenhuma variável da instância (segredos do vault).
# Sem DONKEY_BROWSER_IMAGE (a imagem do navegador), sai 0 pulando — como
# o teste do Ergo (scripts/irc-ergo-test.sh).
set -u
IMAGE="${DONKEY_BROWSER_IMAGE:-}"
RUNTIME="${DONKEY_BROWSER_RUNTIME:-docker}"
if [ -z "$IMAGE" ]; then
  echo "SKIP: DONKEY_BROWSER_IMAGE não definida (imagem do navegador)"
  exit 0
fi
NAME="donkey-browser-smoke-$$"
PORT="${DONKEY_BROWSER_SMOKE_PORT:-19322}"
cleanup() { "$RUNTIME" rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup
"$RUNTIME" run -d --rm --name "$NAME" \
  --publish "127.0.0.1:$PORT:9222" \
  "$IMAGE" serve --host 0.0.0.0 --port 9222 >/dev/null || {
  echo "FAIL: container não subiu com a imagem $IMAGE"; exit 1; }
sleep 2
ENV_OUT="$("$RUNTIME" inspect -f '{{json .Config.Env}}' "$NAME")"
echo "container env: $ENV_OUT"
case "$ENV_OUT" in
  *SECRET*|*TOKEN*|*API_KEY*|*PASSWORD*)
    echo "FAIL: variável de segredo no ambiente do container"; exit 1 ;;
esac
# CDP responde em loopback?
if curl -s -m 3 "http://127.0.0.1:$PORT/json/list" >/dev/null 2>&1; then
  echo "OK: CDP em 127.0.0.1:$PORT e ambiente limpo"
else
  echo "WARN: CDP não respondeu em 127.0.0.1:$PORT (backend pode não ser Lightpanda)"
fi
