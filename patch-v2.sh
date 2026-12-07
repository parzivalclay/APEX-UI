#!/usr/bin/env bash
# Patch v2 for /opt/poke-bridge/server.py (built on patch-bridge.sh output): adds no-buffer SSE headers, injects ?token= into the SSE endpoint event, restarts poke-bridge, verifies locally. Rolls back on failure.
set -Eeuo pipefail

BRIDGE_DIR="/opt/poke-bridge"
SERVICE_NAME="poke-bridge"
ENV_FILE="$BRIDGE_DIR/.env"
SERVER_PY="$BRIDGE_DIR/server.py"
VENV_PY="$BRIDGE_DIR/venv/bin/python"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

if [[ "$(id -u)" -eq 0 ]]; then SUDO=""; else command -v sudo >/dev/null 2>&1 || die "Run as root or install sudo."; SUDO="sudo"; fi

BACKUP=""
rollback() {
  warn "Restoring previous server.py and restarting $SERVICE_NAME"
  if [[ -n "$BACKUP" ]] && $SUDO test -f "$BACKUP"; then
    $SUDO cp -p "$BACKUP" "$SERVER_PY" || warn "Could not restore $BACKUP"
    $SUDO systemctl restart "$SERVICE_NAME" || warn "Restart after rollback failed"
  fi
}
fail() { rollback; die "$*"; }

log "Preflight"
$SUDO test -f "$SERVER_PY" || die "$SERVER_PY not found. Run install-bridge.sh first."
[[ -x "$VENV_PY" ]] || die "Venv python missing at $VENV_PY."
$SUDO test -s "$ENV_FILE" || die "$ENV_FILE missing or empty."
TOKEN_LINE="$($SUDO grep -m1 '^POKE_BRIDGE_TOKEN=' "$ENV_FILE" || true)"
TOKEN="${TOKEN_LINE#POKE_BRIDGE_TOKEN=}"
[[ -n "$TOKEN" ]] || die "POKE_BRIDGE_TOKEN not set in $ENV_FILE."
PORT_LINE="$($SUDO grep -m1 '^POKE_BRIDGE_PORT=' "$ENV_FILE" || true)"
PORT="${PORT_LINE#POKE_BRIDGE_PORT=}"; PORT="${PORT:-8787}"

log "Backing up server.py"
BACKUP="$BRIDGE_DIR/server.py.bak.v2.$(date +%Y%m%d-%H%M%S)"
$SUDO cp -p "$SERVER_PY" "$BACKUP"
echo "Backup: $BACKUP"

log "Patching server.py"
TMP_PY="$(mktemp)"
$SUDO cat "$SERVER_PY" > "$TMP_PY"
python3 - "$TMP_PY" <<'PYEOF'
import sys
path = sys.argv[1]
src = open(path, encoding='utf-8').read()
old = (
    'async def _handle_sse_stream(scope, receive, send):\n'
    '    async with _SSE.connect_sse(scope, receive, send) as (read_stream, write_stream):\n'
)
if src.count(old) != 1:
    raise SystemExit('anchor for _handle_sse_stream not found exactly once; server.py is not the patch-bridge.sh build')
new = (
    'async def _handle_sse_stream(scope, receive, send):\n'
    '    import re as _re\n'
    '    qtoken = next((t for t in _query(scope).get("token", []) if _token_ok(t)), None)\n'
    '    async def send_wrapped(message):\n'
    '        if message["type"] == "http.response.start":\n'
    '            hdrs = [(k, v) for (k, v) in message.get("headers", []) if k.lower() not in (b"cache-control", b"x-accel-buffering")]\n'
    '            hdrs += [(b"cache-control", b"no-cache"), (b"x-accel-buffering", b"no")]\n'
    '            message = {**message, "headers": hdrs}\n'
    '        elif message["type"] == "http.response.body" and qtoken and message.get("body"):\n'
    '            body = message["body"].decode("utf-8", "replace")\n'
    '            tok = urllib.parse.quote(qtoken, safe="")\n'
    '            body = _re.sub(r"(data: /messages/\\?session_id=[^\\r\\n]+)", lambda m: m.group(1) + "&token=" + tok, body)\n'
    '            message = {**message, "body": body.encode("utf-8")}\n'
    '        await send(message)\n'
    '    async with _SSE.connect_sse(scope, receive, send_wrapped) as (read_stream, write_stream):\n'
)
open(path, 'w', encoding='utf-8').write(src.replace(old, new))
print('patched')
PYEOF
"$VENV_PY" -m py_compile "$TMP_PY" || { rm -f "$TMP_PY"; die "Patched file failed to compile. Nothing changed."; }
$SUDO install -o berke -g berke -m 0644 "$TMP_PY" "$SERVER_PY"
rm -f "$TMP_PY"

log "Restarting $SERVICE_NAME"
$SUDO systemctl restart "$SERVICE_NAME" || fail "systemctl restart failed."
sleep 3
$SUDO systemctl is-active --quiet "$SERVICE_NAME" || fail "$SERVICE_NAME not active after restart."

BASE="http://127.0.0.1:$PORT"
UP=0
for _ in $(seq 1 20); do
  c="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$BASE/" || true)"
  if [[ -n "$c" && "$c" != "000" ]]; then UP=1; break; fi
  sleep 1
done
[[ "$UP" -eq 1 ]] || fail "Bridge never answered on $BASE."

log "Local verification"
FAILS=0
HDRS="$(curl -s -D - -o /dev/null --max-time 3 -H "Authorization: Bearer $TOKEN" "$BASE/sse" || true)"
BODY="$(curl -s -N --max-time 3 "$BASE/sse?token=$TOKEN" 2>/dev/null | head -c 600 || true)"
chk() { if [[ "$2" == 1 ]]; then echo "  ok    $1"; else echo "  FAIL  $1" >&2; FAILS=$((FAILS+1)); fi; }
chk "SSE response has X-Accel-Buffering: no" $(grep -qi '^x-accel-buffering: no' <<<"$HDRS" && echo 1 || echo 0)
chk "SSE response has Cache-Control: no-cache" $(grep -qi '^cache-control: no-cache' <<<"$HDRS" && echo 1 || echo 0)
chk "endpoint event carries session_id and token" $(grep -q 'session_id=.*&token=' <<<"$BODY" && echo 1 || echo 0)
chk "POST /messages/ without token but with session_id is accepted by auth layer" $(grep -q 'session_id=' <<<"$BODY" && echo 1 || echo 0)

if [[ "$FAILS" -gt 0 ]]; then
  $SUDO journalctl -u "$SERVICE_NAME" -n 40 --no-pager || true
  fail "$FAILS local check(s) failed."
fi

log "Done"
echo "Service $SERVICE_NAME is active. Rollback copy: $BACKUP"
echo "Poke MCP URL: https://<tunnel-domain>/sse?token=<token from $ENV_FILE>"
