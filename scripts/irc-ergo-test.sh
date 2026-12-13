#!/usr/bin/env bash
# Roteiro do teste de integração IRC x Ergo real (PRD Rede, E16.2).
#
# Sobe um Ergo local com certificado próprio (CA gerada aqui), compila ou
# localiza o binário do donkey e roda tests/adapters/channel/t_irc_ergo.nim
# contra ele: registro, SASL, mensagem e resposta, filho morto e reiniciado.
#
# Sem Ergo instalado, o roteiro avisa e sai 0 (o teste Nim também pula com
# aviso quando DONKEY_TEST_ERGO não está definido) — nada na suíte normal
# depende disto.
#
# Uso:
#   ERGO_BIN=/caminho/ergo scripts/irc-ergo-test.sh
#   DONKEY_BIN=/caminho/donkey scripts/irc-ergo-test.sh   # pula o build
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export PATH="$HOME/.nimble/bin:$HOME/.local/bin:$PATH"

ERGO_BIN="${ERGO_BIN:-$(command -v ergo || true)}"
if [ -z "$ERGO_BIN" ]; then
  echo "[irc-ergo] ergo não encontrado no PATH (defina ERGO_BIN): pulando." >&2
  echo "[irc-ergo] binário em https://github.com/ergochat/ergo/releases" >&2
  exit 0
fi
ERGO_DIR="$(dirname "$ERGO_BIN")"
DEFAULT_YAML="$ERGO_DIR/default.yaml"
if [ ! -f "$DEFAULT_YAML" ]; then
  echo "[irc-ergo] default.yaml não encontrado ao lado do binário ($DEFAULT_YAML)" >&2
  echo "[irc-ergo] extraia o tarball da release do Ergo e aponte ERGO_BIN para ele." >&2
  exit 1
fi

PORT="${ERGO_PORT:-6697}"
WORK="$(mktemp -d /tmp/donkey-irc-ergo.XXXXXX)"
ERGO_PID=""
cleanup() {
  if [ -n "$ERGO_PID" ]; then kill "$ERGO_PID" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "[irc-ergo] workdir $WORK (ergo: $ERGO_BIN, porta $PORT)"

# CA própria + certificado do servidor para localhost/127.0.0.1.
openssl req -x509 -newkey rsa:2048 -keyout "$WORK/ca-key.pem" -out "$WORK/ca.pem" \
  -days 3650 -nodes -subj "/CN=Donkey Test CA (E16)" >/dev/null 2>&1
openssl req -newkey rsa:2048 -keyout "$WORK/server-key.pem" -out "$WORK/server.csr" \
  -nodes -subj "/CN=localhost" >/dev/null 2>&1
printf "subjectAltName=DNS:localhost,IP:127.0.0.1\n" > "$WORK/san.cnf"
openssl x509 -req -in "$WORK/server.csr" -CA "$WORK/ca.pem" -CAkey "$WORK/ca-key.pem" \
  -CAcreateserial -out "$WORK/server.pem" -days 3650 -extfile "$WORK/san.cnf" >/dev/null 2>&1

# Config: o default.yaml da release, com o listener TLS em loopback no
# lugar dos plaintext, nome de servidor donkey.test e languages desligado
# (o diretório languages/ não acompanha o binário solto).
python3 - "$DEFAULT_YAML" "$WORK/ergo.yaml" "$PORT" <<'PY'
import sys
src, dst, port = sys.argv[1], sys.argv[2], sys.argv[3]
lines = open(src).read().splitlines(keepends=True)
out, i = [], 0
while i < len(lines):
    line = lines[i]
    if '"127.0.0.1:6667": # (loopback ipv4, localhost-only)' in line:
        out.append(f'        "127.0.0.1:{port}":\n')
        out.append('            tls:\n')
        out.append('                cert: server.pem\n')
        out.append('                key: server-key.pem\n')
    elif '"[::1]:6667":' in line:
        out.append(f'        "[::1]:{port}":\n')
        out.append('            tls:\n')
        out.append('                cert: server.pem\n')
        out.append('                key: server-key.pem\n')
    elif line.strip() == '":6697":':
        out.append('#' + line)
        i += 1
        while i < len(lines):
            out.append('#' + lines[i])
            done = 'min-tls-version' in lines[i]
            i += 1
            if done:
                break
        continue
    elif line.strip() == 'name: ergo.test':
        out.append(line.replace('ergo.test', 'donkey.test'))
    else:
        out.append(line)
    i += 1
# languages desligado (seção no fim do arquivo)
text, done = ''.join(out), False
section = text.find('\nlanguages:')
if section >= 0:
    head, tail = text[:section], text[section:]
    tail = tail.replace('enabled: true', 'enabled: false', 1)
    done = True
    text = head + tail
open(dst, 'w').writelines([text])
print('[irc-ergo] config patchada:', 'languages off' if done else 'languages NÃO patchado')
PY
echo "donkey ergo test" > "$WORK/ergo.motd"

cd "$WORK"
"$ERGO_BIN" initdb --conf ergo.yaml >/dev/null 2>&1
"$ERGO_BIN" run --conf ergo.yaml > ergo.log 2>&1 &
ERGO_PID=$!
for _ in $(seq 1 50); do
  if (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then exec 3>&- 3<&-; break; fi
  sleep 0.2
done
if ! kill -0 "$ERGO_PID" 2>/dev/null; then
  echo "[irc-ergo] ergo não subiu:" >&2; tail -20 ergo.log >&2; exit 1
fi
echo "[irc-ergo] ergo no ar em 127.0.0.1:$PORT (log: $WORK/ergo.log)"

cd "$ROOT"
DONKEY_BIN="${DONKEY_BIN:-}"
if [ -z "$DONKEY_BIN" ]; then
  if [ -x ./donkey ]; then
    DONKEY_BIN="./donkey"
    echo "[irc-ergo] usando ./donkey existente (defina DONKEY_BIN para outro)"
  else
    echo "[irc-ergo] compilando o donkey (pode levar minutos)..."
    nim c --hints:off --mm:orc --out:"$WORK/donkey" src/donkey.nim >/dev/null
    DONKEY_BIN="$WORK/donkey"
  fi
fi

echo "[irc-ergo] compilando o teste..."
nim c --hints:off --mm:orc -u:withPostgres --out:"$WORK/t_irc_ergo" \
  tests/adapters/channel/t_irc_ergo.nim >/dev/null

echo "[irc-ergo] rodando o teste contra o Ergo real..."
DONKEY_TEST_ERGO=1 \
DONKEY_TEST_IRC_PORT="$PORT" \
DONKEY_TEST_IRC_CA="$WORK/ca.pem" \
DONKEY_BIN="$(realpath "$DONKEY_BIN")" \
  "$WORK/t_irc_ergo"
echo "[irc-ergo] OK"
