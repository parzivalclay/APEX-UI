#!/usr/bin/env bash
# Patches /opt/poke-bridge/server.py to serve SSE (GET /sse, POST /messages/) and Streamable HTTP (/mcp, /), accepts the token via Authorization header or ?token= query param, restarts poke-bridge, verifies locally, prints the Poke URL. Rolls back on failure.
set -Eeuo pipefail

BRIDGE_USER="berke"
BRIDGE_DIR="/opt/poke-bridge"
SERVICE_NAME="poke-bridge"
ENV_FILE="$BRIDGE_DIR/.env"
SERVER_PY="$BRIDGE_DIR/server.py"
VENV_PY="$BRIDGE_DIR/venv/bin/python"
VENV_PIP="$BRIDGE_DIR/venv/bin/pip"
TUNNEL_FILE="$BRIDGE_DIR/tunnel-url"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

BACKUP=""
TMP_DIR=""
cleanup() { if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then rm -rf "$TMP_DIR"; fi; }
trap cleanup EXIT

if [[ "$(id -u)" -eq 0 ]]; then
  SUDO=""
else
  command -v sudo >/dev/null 2>&1 || die "Run as root or install sudo first."
  SUDO="sudo"
fi

rollback() {
  warn "Restoring previous server.py and restarting $SERVICE_NAME"
  if [[ -n "$BACKUP" ]] && $SUDO test -f "$BACKUP"; then
    $SUDO install -o "$BRIDGE_USER" -g "$BRIDGE_USER" -m 0644 "$BACKUP" "$SERVER_PY" || warn "Could not restore backup $BACKUP"
    $SUDO systemctl restart "$SERVICE_NAME" || warn "Restart after rollback failed"
  fi
}

fail() {
  rollback
  die "$*"
}

log "Preflight checks"
[[ -d "$BRIDGE_DIR" ]] || die "$BRIDGE_DIR does not exist. Run install-bridge.sh first."
$SUDO test -f "$SERVER_PY" || die "$SERVER_PY not found. Run install-bridge.sh first."
[[ -x "$VENV_PY" ]] || die "Virtualenv python not found at $VENV_PY."
command -v curl >/dev/null 2>&1 || die "curl is required for local verification."
command -v systemctl >/dev/null 2>&1 || die "systemd is required."
$SUDO test -s "$ENV_FILE" || die "$ENV_FILE is missing or empty."

TOKEN_LINE="$($SUDO grep -m1 '^POKE_BRIDGE_TOKEN=' "$ENV_FILE" || true)"
TOKEN="${TOKEN_LINE#POKE_BRIDGE_TOKEN=}"
[[ -n "$TOKEN" ]] || die "POKE_BRIDGE_TOKEN not found in $ENV_FILE."
PORT_LINE="$($SUDO grep -m1 '^POKE_BRIDGE_PORT=' "$ENV_FILE" || true)"
PORT="${PORT_LINE#POKE_BRIDGE_PORT=}"
PORT="${PORT:-8787}"

log "Ensuring mcp<2 and uvicorn are installed in the venv"
if ! $SUDO "$VENV_PY" -c 'import mcp.server.sse, mcp.server.fastmcp, uvicorn' >/dev/null 2>&1; then
  $SUDO "$VENV_PIP" install -q 'mcp<2' uvicorn || die "pip install failed."
fi
$SUDO "$VENV_PY" -c 'import mcp.server.sse, mcp.server.fastmcp, uvicorn' >/dev/null 2>&1 || die "Required MCP modules still missing after install."

log "Writing patched server.py to a temp file and compiling it"
TMP_DIR="$(mktemp -d)"
NEW_PY="$TMP_DIR/server.py"
cat > "$NEW_PY" <<'PYEOF'
#!/usr/bin/env python3
"""Poke MCP Bridge: token-protected FastMCP server exposing shell, file, and service tools.

Transports:
  SSE:              GET /sse (event stream), POST /messages/ (JSON-RPC, session_id query)
  Streamable HTTP:  POST/GET /mcp, and POST / (POST /sse is routed to streamable)
Auth: Authorization: Bearer <token>  OR  ?token=<token>.
      Messages posts carrying a valid SSE session_id query param are accepted without a token.
Unauthenticated: OPTIONS (CORS preflight) and GET / (status probe, no tools exposed).
"""
import hmac
import json
import os
import platform
import re
import shutil
import subprocess
import time
import urllib.parse
from pathlib import Path
from typing import Optional

import uvicorn
from mcp.server.fastmcp import FastMCP
from mcp.server.sse import SseServerTransport

HOST = os.environ.get("POKE_BRIDGE_HOST", "127.0.0.1")
PORT = int(os.environ.get("POKE_BRIDGE_PORT", "8787"))
TOKEN = os.environ.get("POKE_BRIDGE_TOKEN", "")
MAX_OUTPUT = 200000
SERVICE_RE = re.compile(r"^[A-Za-z0-9@_.:-]+$")
ALLOWED_ACTIONS = {"start", "stop", "restart", "reload", "status"}

mcp = FastMCP("poke-bridge", stateless_http=True, json_response=True, host=HOST, port=PORT)


def _clip(text: str) -> str:
    if len(text) > MAX_OUTPUT:
        return text[:MAX_OUTPUT] + "\n...[truncated %d chars]" % (len(text) - MAX_OUTPUT)
    return text


@mcp.tool()
def execute_command(command: str, timeout: int = 60, cwd: Optional[str] = None) -> dict:
    """Run a bash command on the server. Returns exit code, stdout, and stderr."""
    timeout = max(1, min(int(timeout), 3600))
    try:
        proc = subprocess.run(
            command,
            shell=True,
            executable="/bin/bash",
            capture_output=True,
            text=True,
            timeout=timeout,
            cwd=cwd or None,
        )
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "timed out after %ds" % timeout}
    except OSError as exc:
        return {"ok": False, "error": str(exc)}
    return {
        "ok": proc.returncode == 0,
        "returncode": proc.returncode,
        "stdout": _clip(proc.stdout),
        "stderr": _clip(proc.stderr),
    }


@mcp.tool()
def read_file(path: str) -> str:
    """Read a text file from the server."""
    p = Path(path).expanduser()
    if not p.is_file():
        return "ERROR: not a file: %s" % p
    return _clip(p.read_text(encoding="utf-8", errors="replace"))


@mcp.tool()
def write_file(path: str, content: str, append: bool = False) -> str:
    """Write text to a file on the server, creating parent directories. Set append=True to append."""
    p = Path(path).expanduser()
    p.parent.mkdir(parents=True, exist_ok=True)
    mode = "a" if append else "w"
    with p.open(mode, encoding="utf-8") as fh:
        fh.write(content)
    return "%s %d characters to %s" % ("Appended" if append else "Wrote", len(content), p)


@mcp.tool()
def list_directory(path: str = "/") -> dict:
    """List entries in a directory on the server."""
    p = Path(path).expanduser()
    if not p.is_dir():
        return {"error": "not a directory: %s" % p}
    entries = []
    for child in sorted(p.iterdir(), key=lambda c: c.name)[:1000]:
        try:
            size = child.stat().st_size if child.is_file() else None
        except OSError:
            size = None
        kind = "dir" if child.is_dir() else "file" if child.is_file() else "other"
        entries.append({"name": child.name, "type": kind, "size": size})
    return {"path": str(p), "entries": entries}


@mcp.tool()
def get_system_status() -> dict:
    """Return hostname, OS, uptime, load, memory, disk, and time information."""
    status = {
        "hostname": platform.node(),
        "os": platform.platform(),
        "python": platform.python_version(),
        "server_time_epoch": int(time.time()),
    }
    try:
        with open("/proc/uptime") as fh:
            status["uptime_seconds"] = int(float(fh.read().split()[0]))
    except OSError:
        pass
    try:
        with open("/proc/loadavg") as fh:
            status["load_average"] = fh.read().split()[:3]
    except OSError:
        pass
    try:
        mem = {}
        with open("/proc/meminfo") as fh:
            for line in fh:
                key, _, rest = line.partition(":")
                mem[key] = int(rest.split()[0]) * 1024
        status["memory_total_bytes"] = mem.get("MemTotal")
        status["memory_available_bytes"] = mem.get("MemAvailable")
    except (OSError, ValueError, IndexError):
        pass
    usage = shutil.disk_usage("/")
    status["disk_root"] = {"total_bytes": usage.total, "used_bytes": usage.used, "free_bytes": usage.free}
    return status


@mcp.tool()
def restart_service(name: str, action: str = "restart") -> dict:
    """Run systemctl start, stop, restart, reload, or status on a systemd service."""
    if not SERVICE_RE.match(name):
        return {"ok": False, "error": "invalid service name"}
    if action not in ALLOWED_ACTIONS:
        return {"ok": False, "error": "action must be one of: %s" % ", ".join(sorted(ALLOWED_ACTIONS))}
    try:
        proc = subprocess.run(
            ["sudo", "-n", "systemctl", action, name],
            capture_output=True,
            text=True,
            timeout=120,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"ok": False, "error": str(exc)}
    return {
        "ok": proc.returncode == 0,
        "returncode": proc.returncode,
        "stdout": _clip(proc.stdout),
        "stderr": _clip(proc.stderr),
    }


# Transports. Both share the same FastMCP low-level server.
_STREAMABLE_APP = mcp.streamable_http_app()  # created eagerly so lifespan (session manager) runs at startup
_SSE = SseServerTransport("/messages/")

CORS_HEADERS = [
    (b"access-control-allow-origin", b"*"),
    (b"access-control-allow-methods", b"GET, POST, DELETE, OPTIONS"),
    (b"access-control-allow-headers", b"*"),
    (b"access-control-max-age", b"86400"),
]


async def _send_response(send, status: int, payload=None, extra_headers=()):
    body = b"" if payload is None else json.dumps(payload).encode()
    headers = list(extra_headers)
    if payload is not None:
        headers.append((b"content-type", b"application/json"))
    headers.append((b"content-length", str(len(body)).encode()))
    await send({"type": "http.response.start", "status": status, "headers": headers})
    await send({"type": "http.response.body", "body": body})


def _query(scope) -> dict:
    return urllib.parse.parse_qs(scope.get("query_string", b"").decode("latin-1"))


def _token_ok(candidate: str) -> bool:
    return hmac.compare_digest(candidate.encode(), TOKEN.encode())


def _is_authorized(scope) -> bool:
    headers = dict(scope.get("headers", []))
    auth = headers.get(b"authorization", b"").decode("latin-1")
    if auth.startswith("Bearer ") and _token_ok(auth[len("Bearer "):].strip()):
        return True
    for candidate in _query(scope).get("token", []):
        if _token_ok(candidate):
            return True
    return False


def _has_session_id(scope) -> bool:
    return bool(_query(scope).get("session_id"))


async def _forward_streamable(scope, receive, send):
    inner = dict(scope)
    inner["path"] = "/mcp"
    inner["raw_path"] = b"/mcp"
    await _STREAMABLE_APP(inner, receive, send)


async def _handle_sse_stream(scope, receive, send):
    async with _SSE.connect_sse(scope, receive, send) as (read_stream, write_stream):
        await mcp._mcp_server.run(
            read_stream,
            write_stream,
            mcp._mcp_server.create_initialization_options(),
        )


class PokeBridgeASGI:
    """Routes SSE and Streamable HTTP requests and enforces token auth (header or query param)."""

    def __init__(self, token: str):
        self.token = token

    async def __call__(self, scope, receive, send):
        if scope["type"] == "lifespan":
            await _STREAMABLE_APP(scope, receive, send)
            return
        if scope["type"] != "http":
            return

        method = scope["method"].upper()
        path = scope.get("path", "/") or "/"
        if len(path) > 1:
            path = path.rstrip("/")

        if method == "OPTIONS":
            await _send_response(send, 204, None, CORS_HEADERS)
            return

        if method in ("GET", "HEAD") and path == "/" and not _is_authorized(scope):
            await _send_response(send, 200, {
                "name": "poke-bridge",
                "status": "ok",
                "transports": {"sse": "/sse", "streamable_http": "/mcp"},
                "auth": "Authorization: Bearer <token> or ?token=<token>",
            }, CORS_HEADERS)
            return

        session_ok = path.startswith("/messages") and _has_session_id(scope)
        if not (_is_authorized(scope) or session_ok):
            await _send_response(send, 401, {"error": "unauthorized"}, [
                (b"www-authenticate", b"Bearer"),
            ] + CORS_HEADERS)
            return

        if path == "/sse":
            if method == "GET":
                await _handle_sse_stream(scope, receive, send)
            else:
                # Some clients POST JSON-RPC straight to /sse: serve it via Streamable HTTP.
                await _forward_streamable(scope, receive, send)
            return

        if path.startswith("/messages"):
            if method == "POST":
                await _SSE.handle_post_message(scope, receive, send)
            else:
                await _send_response(send, 405, {"error": "method not allowed"})
            return

        if path in ("", "/", "/mcp"):
            await _forward_streamable(scope, receive, send)
            return

        await _send_response(send, 404, {"error": "not found"})


if __name__ == "__main__":
    if not TOKEN:
        raise SystemExit("POKE_BRIDGE_TOKEN is not set. Check /opt/poke-bridge/.env")
    application = PokeBridgeASGI(TOKEN)
    uvicorn.run(application, host=HOST, port=PORT, log_level="info")
PYEOF
"$VENV_PY" -m py_compile "$NEW_PY" || die "Patched server.py failed to compile. Nothing was changed."

log "Backing up current server.py and installing the patch"
BACKUP="$BRIDGE_DIR/server.py.bak.$(date +%Y%m%d-%H%M%S)"
$SUDO cp -p "$SERVER_PY" "$BACKUP"
$SUDO install -o "$BRIDGE_USER" -g "$BRIDGE_USER" -m 0644 "$NEW_PY" "$SERVER_PY"
echo "Backup: $BACKUP"

log "Restarting $SERVICE_NAME"
$SUDO systemctl restart "$SERVICE_NAME" || fail "systemctl restart failed."
sleep 3
if ! $SUDO systemctl is-active --quiet "$SERVICE_NAME"; then
  $SUDO journalctl -u "$SERVICE_NAME" -n 40 --no-pager || true
  fail "$SERVICE_NAME is not active after restart."
fi

BASE="http://127.0.0.1:$PORT"
log "Waiting for $BASE to accept connections"
UP=0
for _ in $(seq 1 20); do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$BASE/" || true)"
  if [[ -n "$code" && "$code" != "000" ]]; then UP=1; break; fi
  sleep 1
done
[[ "$UP" -eq 1 ]] || fail "Bridge never answered on $BASE."

FAILURES=0
status() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" || true; }
check() {
  local desc="$1" pattern="$2" actual="$3"
  if [[ "$actual" =~ $pattern ]]; then
    printf '  ok    %s (HTTP %s)\n' "$desc" "$actual"
  else
    printf '  FAIL  %s (got %s, expected %s)\n' "$desc" "$actual" "$pattern" >&2
    FAILURES=$((FAILURES + 1))
  fi
}
INIT_BODY='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"patch-bridge-check","version":"1.0"}}}'
ACCEPT='Accept: application/json, text/event-stream'
CT='Content-Type: application/json'
AUTH="Authorization: Bearer $TOKEN"

log "Local verification"
check "GET / status probe, no token" '^200$' "$(status "$BASE/")"
check "GET /mcp without token rejected" '^401$' "$(status "$BASE/mcp")"
check "GET /sse without token rejected" '^401$' "$(status "$BASE/sse")"
check "POST /mcp without token rejected" '^401$' "$(status -X POST -H "$CT" -d "$INIT_BODY" "$BASE/mcp")"
check "OPTIONS /mcp preflight, no token" '^204$' "$(status -X OPTIONS "$BASE/mcp")"
check "OPTIONS /sse preflight, no token" '^204$' "$(status -X OPTIONS "$BASE/sse")"
check "POST /mcp initialize with Bearer header" '^200$' "$(status -X POST -H "$AUTH" -H "$ACCEPT" -H "$CT" -d "$INIT_BODY" "$BASE/mcp")"
check "POST / initialize with Bearer header" '^200$' "$(status -X POST -H "$AUTH" -H "$ACCEPT" -H "$CT" -d "$INIT_BODY" "$BASE/")"
check "POST /mcp initialize with ?token= query param" '^200$' "$(status -X POST -H "$ACCEPT" -H "$CT" -d "$INIT_BODY" "$BASE/mcp?token=$TOKEN")"
check "POST /sse JSON-RPC routed to streamable with Bearer" '^200$' "$(status -X POST -H "$AUTH" -H "$ACCEPT" -H "$CT" -d "$INIT_BODY" "$BASE/sse")"
check "GET /sse with Bearer header opens stream" '^200$' "$(status -N --max-time 3 -H "$AUTH" "$BASE/sse")"
check "GET /sse with ?token= opens stream" '^200$' "$(status -N --max-time 3 "$BASE/sse?token=$TOKEN")"
SSE_HEAD="$(curl -s -N --max-time 3 -H "$AUTH" "$BASE/sse" 2>/dev/null | head -c 400 || true)"
check "SSE stream sends endpoint event" 'event: endpoint' "$SSE_HEAD"
check "Unknown path returns 404 with token" '^404$' "$(status -H "$AUTH" "$BASE/nope")"

if [[ "$FAILURES" -gt 0 ]]; then
  $SUDO journalctl -u "$SERVICE_NAME" -n 40 --no-pager || true
  fail "$FAILURES local check(s) failed. Previous server.py was restored."
fi

log "Patch applied and verified locally"
echo "Service: $SERVICE_NAME is active on $BASE"
echo "Rollback copy: $BACKUP"

TUNNEL_URL="${POKE_TUNNEL_URL:-}"
if [[ -z "$TUNNEL_URL" ]] && $SUDO test -s "$TUNNEL_FILE"; then
  TUNNEL_URL="$($SUDO head -n1 "$TUNNEL_FILE" | tr -d '[:space:]')"
fi
TUNNEL_URL="${TUNNEL_URL%/}"

echo
echo "============================================================"
if [[ -n "$TUNNEL_URL" ]]; then
  echo "Enter this URL in Poke (custom MCP integration):"
  echo "  ${TUNNEL_URL}/sse?token=${TOKEN}"
  echo
  echo "Streamable HTTP alternative: ${TUNNEL_URL}/mcp?token=${TOKEN}"
else
  echo "Enter this URL in Poke (custom MCP integration), after replacing <tunnel-domain>:"
  echo "  https://<tunnel-domain>/sse?token=${TOKEN}"
  echo
  echo "<tunnel-domain> is the public host cloudflared prints (for example xyz.trycloudflare.com)."
  echo "To print the full URL, re-run with: POKE_TUNNEL_URL=https://xyz.trycloudflare.com bash patch-bridge.sh"
  echo "Streamable HTTP alternative: https://<tunnel-domain>/mcp?token=${TOKEN}"
fi
echo
echo "Keep the token secret. It is stored in $ENV_FILE."
echo "============================================================"
