#!/usr/bin/env bash
# Poke MCP Bridge installer for Ubuntu/Debian. Installs a token-protected FastMCP server, a systemd service, sudoers rules, and cloudflared.
set -Eeuo pipefail

BRIDGE_USER="berke"
BRIDGE_DIR="/opt/poke-bridge"
BRIDGE_PORT="8787"
SERVICE_NAME="poke-bridge"
ENV_FILE="$BRIDGE_DIR/.env"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
trap 'die "Installation failed at line $LINENO. Review the output above."' ERR

if [[ "$(id -u)" -eq 0 ]]; then
  SUDO=""
else
  command -v sudo >/dev/null 2>&1 || die "Run this as root or install sudo first."
  SUDO="sudo"
fi

command -v apt-get >/dev/null 2>&1 || die "This installer requires an apt-based system (Ubuntu or Debian)."
command -v systemctl >/dev/null 2>&1 || die "systemd is required."

log "Installing system packages"
export DEBIAN_FRONTEND=noninteractive
$SUDO apt-get update -y
$SUDO apt-get install -y python3 python3-venv curl openssl ca-certificates

if ! id "$BRIDGE_USER" >/dev/null 2>&1; then
  log "Creating user $BRIDGE_USER"
  $SUDO useradd --create-home --shell /bin/bash "$BRIDGE_USER"
fi

log "Creating $BRIDGE_DIR"
$SUDO mkdir -p "$BRIDGE_DIR"

log "Setting up Python virtual environment"
if [[ ! -x "$BRIDGE_DIR/venv/bin/python" ]]; then
  $SUDO python3 -m venv "$BRIDGE_DIR/venv"
fi
$SUDO "$BRIDGE_DIR/venv/bin/pip" install -q --upgrade pip
# mcp 2.x renamed FastMCP to MCPServer; server.py uses the 1.x API, so pin mcp<2.
# Re-running this installer also downgrades an existing mcp 2.x install in the venv.
$SUDO "$BRIDGE_DIR/venv/bin/pip" install -q --upgrade 'mcp<2' uvicorn

log "Writing $BRIDGE_DIR/server.py"
$SUDO tee "$BRIDGE_DIR/server.py" >/dev/null <<'PYEOF'
#!/usr/bin/env python3
"""Poke MCP Bridge: token-protected FastMCP server exposing shell, file, and service tools."""
import hmac
import os
import platform
import re
import shutil
import subprocess
import time
from pathlib import Path
from typing import Optional

import uvicorn
from mcp.server.fastmcp import FastMCP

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


class BearerAuthMiddleware:
    """Rejects HTTP requests that do not carry the correct Authorization: Bearer token."""

    def __init__(self, app, token: str):
        self.app = app
        self.expected = ("Bearer " + token).encode()

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        supplied = dict(scope.get("headers", [])).get(b"authorization", b"")
        if not hmac.compare_digest(supplied, self.expected):
            body = b'{"error":"unauthorized"}'
            await send({
                "type": "http.response.start",
                "status": 401,
                "headers": [
                    (b"content-type", b"application/json"),
                    (b"content-length", str(len(body)).encode()),
                    (b"www-authenticate", b"Bearer"),
                ],
            })
            await send({"type": "http.response.body", "body": body})
            return
        await self.app(scope, receive, send)


if __name__ == "__main__":
    if not TOKEN:
        raise SystemExit("POKE_BRIDGE_TOKEN is not set. Check /opt/poke-bridge/.env")
    application = BearerAuthMiddleware(mcp.streamable_http_app(), TOKEN)
    uvicorn.run(application, host=HOST, port=PORT, log_level="info")
PYEOF

log "Ensuring access token in $ENV_FILE"
if [[ -s "$ENV_FILE" ]] && grep -q '^POKE_BRIDGE_TOKEN=' "$ENV_FILE"; then
  TOKEN="$(grep '^POKE_BRIDGE_TOKEN=' "$ENV_FILE" | head -n1 | cut -d= -f2-)"
  log "Existing token kept"
else
  TOKEN="$(openssl rand -hex 32)"
  printf 'POKE_BRIDGE_HOST=127.0.0.1\nPOKE_BRIDGE_PORT=%s\nPOKE_BRIDGE_TOKEN=%s\n' "$BRIDGE_PORT" "$TOKEN" | $SUDO tee "$ENV_FILE" >/dev/null
fi
[[ "${#TOKEN}" -eq 64 ]] || die "Token generation failed."

log "Writing systemd unit"
$SUDO tee "/etc/systemd/system/$SERVICE_NAME.service" >/dev/null <<UNITEOF
[Unit]
Description=Poke MCP Bridge
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$BRIDGE_USER
Group=$BRIDGE_USER
WorkingDirectory=$BRIDGE_DIR
EnvironmentFile=$ENV_FILE
ExecStart=$BRIDGE_DIR/venv/bin/python $BRIDGE_DIR/server.py
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNITEOF

log "Configuring sudoers for $BRIDGE_USER (systemctl and journalctl, no password)"
SYSTEMCTL_BIN="$(command -v systemctl)"
JOURNALCTL_BIN="$(command -v journalctl)"
TMP_SUDO="$(mktemp)"
printf '%s ALL=(root) NOPASSWD: %s, %s\n' "$BRIDGE_USER" "$SYSTEMCTL_BIN" "$JOURNALCTL_BIN" > "$TMP_SUDO"
$SUDO visudo -cf "$TMP_SUDO" >/dev/null || die "Generated sudoers rule failed validation."
$SUDO install -m 0440 -o root -g root "$TMP_SUDO" /etc/sudoers.d/poke-bridge
rm -f "$TMP_SUDO"

log "Fixing ownership and permissions"
$SUDO chown -R "$BRIDGE_USER:$BRIDGE_USER" "$BRIDGE_DIR"
$SUDO chmod 750 "$BRIDGE_DIR"
$SUDO chmod 600 "$ENV_FILE"

log "Enabling and starting $SERVICE_NAME.service"
$SUDO systemctl daemon-reload
$SUDO systemctl enable "$SERVICE_NAME.service"
$SUDO systemctl restart "$SERVICE_NAME.service"
sleep 3
if ! $SUDO systemctl is-active --quiet "$SERVICE_NAME.service"; then
  $SUDO journalctl -u "$SERVICE_NAME.service" -n 40 --no-pager || true
  die "$SERVICE_NAME.service is not running. See the journal output above."
fi

HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$BRIDGE_PORT/mcp" || true)"
if [[ "$HTTP_CODE" == "401" ]]; then
  log "Local check passed: server responds and rejects unauthenticated requests"
else
  warn "Unexpected local HTTP status '$HTTP_CODE' (expected 401). Check: sudo journalctl -u $SERVICE_NAME -n 50"
fi

log "Installing cloudflared if needed"
if command -v cloudflared >/dev/null 2>&1; then
  echo "cloudflared already installed: $(command -v cloudflared)"
else
  ARCH="$(dpkg --print-architecture)"
  case "$ARCH" in
    amd64|arm64|armhf) ;;
    *) die "Unsupported architecture for cloudflared: $ARCH" ;;
  esac
  TMP_DEB="$(mktemp --suffix=.deb)"
  curl -fsSL -o "$TMP_DEB" "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH.deb"
  $SUDO apt-get install -y "$TMP_DEB"
  rm -f "$TMP_DEB"
fi

cat <<DONE

============================================================
Poke MCP Bridge is installed and running on this server.

ACCESS TOKEN (keep this secret):
$TOKEN

Token file: $ENV_FILE
Local endpoint: http://127.0.0.1:$BRIDGE_PORT/mcp

NEXT STEP: expose the bridge through a Cloudflare tunnel.
Run this command and leave it running:

  cloudflared tunnel --url http://127.0.0.1:$BRIDGE_PORT --http-host-header 127.0.0.1:$BRIDGE_PORT

Cloudflared prints a public https://<random>.trycloudflare.com address.
Your MCP URL is that address followed by /mcp.
Every request must send the header:
  Authorization: Bearer $TOKEN

Quick tunnel addresses change when cloudflared restarts.

Useful commands:
  sudo systemctl status $SERVICE_NAME
  sudo journalctl -u $SERVICE_NAME -f
============================================================
DONE
