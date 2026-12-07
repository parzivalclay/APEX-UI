#!/usr/bin/env bash
# Post-patch fix for /opt/poke-bridge/server.py: rewrites the Host header to localhost (stops 421 Invalid Host from FastMCP DNS-rebinding checks behind cloudflared) and answers /.well-known/* and /register with 404 (stops Poke's OAuth discovery from treating the bridge as an OAuth server). Idempotent; rolls back on failure.
set -Eeuo pipefail

BRIDGE_USER="berke"
BRIDGE_DIR="/opt/poke-bridge"
SERVICE_NAME="poke-bridge"
ENV_FILE="$BRIDGE_DIR/.env"
SERVER_PY="$BRIDGE_DIR/server.py"
VENV_PY="$BRIDGE_DIR/venv/bin/python"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

if [[ "$(id -u)" -eq 0 ]]; then SUDO=""; else
  command -v sudo >/dev/null 2>&1 || die "Run as root or install sudo first."
  SUDO="sudo"
fi

log "Preflight checks"
$SUDO test -f "$SERVER_PY" || die "$SERVER_PY not found. Run patch-bridge.sh first."
[[ -x "$VENV_PY" ]] || die "Virtualenv python not found at $VENV_PY."
command -v curl >/dev/null 2>&1 || die "curl is required."
TOKEN="$($SUDO grep -m1 '^POKE_BRIDGE_TOKEN=' "$ENV_FILE" | cut -d= -f2-)"
[[ -n "$TOKEN" ]] || die "POKE_BRIDGE_TOKEN missing in $ENV_FILE."
PORT="$($SUDO grep -m1 '^POKE_BRIDGE_PORT=' "$ENV_FILE" | cut -d= -f2- || true)"
PORT="${PORT:-8787}"
BASE="http://127.0.0.1:$PORT"

BACKUP="$BRIDGE_DIR/server.py.prefix-bak.$(date +%Y%m%d-%H%M%S)"
rollback() {
  warn "Restoring $BACKUP and restarting $SERVICE_NAME"
  $SUDO install -o "$BRIDGE_USER" -g "$BRIDGE_USER" -m 0644 "$BACKUP" "$SERVER_PY" || warn "restore failed"
  $SUDO systemctl restart "$SERVICE_NAME" || warn "restart after rollback failed"
}
fail() { rollback; die "$*"; }

if $SUDO grep -q 'FixHostASGI' "$SERVER_PY"; then
  log "Fix already present in server.py; re-verifying only"
else
  log "Backing up server.py and patching it"
  $SUDO cp -p "$SERVER_PY" "$BACKUP"
  TMP="$(mktemp)"
  $SUDO cat "$SERVER_PY" > "$TMP"
  "$VENV_PY" - "$TMP" <<'PYEOF'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
cls = '''
class FixHostASGI:
    """Wraps the bridge: rewrites Host to localhost (avoids FastMCP 421 Invalid Host behind cloudflared) and returns 404 for OAuth discovery paths so clients stop probing for OAuth."""

    def __init__(self, app, port):
        self.app = app
        self.host_value = ("127.0.0.1:%d" % port).encode()

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            path = scope.get("path", "") or ""
            if path.startswith("/.well-known/") or path.rstrip("/") == "/register":
                await _send_response(send, 404, {"error": "not found"}, CORS_HEADERS)
                return
            scope["headers"] = [
                (n, self.host_value) if n.lower() == b"host" else (n, v)
                for n, v in scope.get("headers", [])
            ]
            if path == "/sse" or path.startswith("/sse/") or path.startswith("/sse?"):
                inner_send = send
                async def send(message, _inner=inner_send):
                    if message["type"] == "http.response.start":
                        drop = (b"x-accel-buffering", b"cache-control")
                        hdrs = [(k, v) for k, v in message.get("headers", []) if k.lower() not in drop]
                        hdrs += [(b"x-accel-buffering", b"no"), (b"cache-control", b"no-cache")]
                        message = {**message, "headers": hdrs}
                    await _inner(message)
        await self.app(scope, receive, send)


'''
marker = 'if __name__ == "__main__":'
old = "uvicorn.run(application, host=HOST, port=PORT, log_level=\"info\")"
assert src.count(marker) == 1, "main marker not found"
assert src.count(old) == 1, "uvicorn.run line not found"
src = src.replace(marker, cls + marker, 1)
src = src.replace(old, 'uvicorn.run(FixHostASGI(application, PORT), host=HOST, port=PORT, log_level="info")', 1)
open(path, "w", encoding="utf-8").write(src)
print("patched")
PYEOF
  "$VENV_PY" -m py_compile "$TMP" || { rm -f "$TMP"; die "Patched server.py does not compile; nothing changed."; }
  $SUDO install -o "$BRIDGE_USER" -g "$BRIDGE_USER" -m 0644 "$TMP" "$SERVER_PY"
  rm -f "$TMP"
  log "Restarting $SERVICE_NAME"
  $SUDO systemctl restart "$SERVICE_NAME" || fail "restart failed"
  sleep 3
  $SUDO systemctl is-active --quiet "$SERVICE_NAME" || fail "$SERVICE_NAME not active"
fi

log "Verification"
FAILS=0
check() {
  local desc="$1" pattern="$2" actual="$3"
  if [[ "$actual" =~ $pattern ]]; then printf '  ok    %s (HTTP %s)\n' "$desc" "$actual"
  else printf '  FAIL  %s (got %s)\n' "$desc" "$actual" >&2; FAILS=$((FAILS+1)); fi
}
st() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" || true; }
AUTH="Authorization: Bearer $TOKEN"
INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"fix-check","version":"1.0"}}}'
ACC='Accept: application/json, text/event-stream'
CT='Content-Type: application/json'
check "well-known oauth-protected-resource is 404" '^404$' "$(st "$BASE/.well-known/oauth-protected-resource")"
check "well-known oauth-protected-resource/sse is 404" '^404$' "$(st "$BASE/.well-known/oauth-protected-resource/sse?token=$TOKEN")"
check "well-known openid-configuration is 404" '^404$' "$(st "$BASE/.well-known/openid-configuration")"
check "POST /register is 404" '^404$' "$(st -X POST "$BASE/register")"
check "POST /mcp with tunnel Host header is not 421" '^200$' "$(st -X POST -H "Host: example.trycloudflare.com" -H "$AUTH" -H "$ACC" -H "$CT" -d "$INIT" "$BASE/mcp")"
check "GET /sse with token opens stream" '^200$' "$(st -N --max-time 3 "$BASE/sse?token=$TOKEN")"
SSE_HDRS="$(curl -s -o /dev/null -D - --max-time 3 "$BASE/sse?token=$TOKEN" || true)"
if grep -qi "^x-accel-buffering: no" <<<"$SSE_HDRS" && grep -qi "^cache-control: no-cache" <<<"$SSE_HDRS"; then
  printf '  ok    /sse has X-Accel-Buffering and Cache-Control headers\n'
else
  printf '  FAIL  /sse missing X-Accel-Buffering or Cache-Control headers\n' >&2; FAILS=$((FAILS+1))
fi
check "POST /mcp without token still 401" '^401$' "$(st -X POST -H "$CT" -d "$INIT" "$BASE/mcp")"
if [[ "$FAILS" -gt 0 ]]; then
  $SUDO journalctl -u "$SERVICE_NAME" -n 40 --no-pager || true
  fail "$FAILS verification check(s) failed."
fi
log "fix-bridge applied and verified locally. Backup: $BACKUP"
