#!/usr/bin/env bash
# live-check.sh - diagnose the poke-bridge cloudflare quick tunnel and its service logs
# Set POKE_TOKEN in the environment before running, e.g.: POKE_TOKEN=... ./live-check.sh
set -u

TOKEN="${POKE_TOKEN:-}"

echo "== 1. cloudflared processes =="
pgrep -a cloudflared || echo "No cloudflared process running"
echo

echo "== 2. current quick tunnel URL (/tmp/tunnel.log) =="
TUNNEL_URL=$(grep -o 'https://[a-zA-Z0-9.-]*\.trycloudflare\.com' /tmp/tunnel.log 2>/dev/null | tail -n 1)
if [ -z "$TUNNEL_URL" ]; then
  echo "No trycloudflare URL found in /tmp/tunnel.log"
fi
echo "Tunnel base URL: ${TUNNEL_URL:-none}"
echo

echo "== 3. direct curl to tunnel /sse?token=... =="
if [ -n "$TUNNEL_URL" ]; then
  if [ -z "$TOKEN" ]; then
    echo "POKE_TOKEN not set; curling without token"
  fi
  HTTP_CODE=$(curl -s -o /tmp/live-check-body.txt -w '%{http_code}' --max-time 15 "${TUNNEL_URL}/sse?token=${TOKEN}")
  echo "HTTP status: ${HTTP_CODE}"
  echo "Body (first 300 chars):"
  head -c 300 /tmp/live-check-body.txt 2>/dev/null
  echo
  case "$HTTP_CODE" in
    200) echo "Result: 200 OK - tunnel reachable";;
    404) echo "Result: 404 - tunnel up but path/token not matched";;
    530|1033) echo "Result: ${HTTP_CODE} - Cloudflare tunnel error (tunnel down or not connected)";;
    000) echo "Result: no response - connection failed or timed out";;
    *) echo "Result: unexpected status ${HTTP_CODE}";;
  esac
else
  echo "Skipped: no tunnel URL to test"
fi
echo

echo "== 4. poke-bridge journal (last 15 lines) =="
sudo journalctl -u poke-bridge -n 15 --no-pager
echo

echo "== 5. current tunnel URL and token =="
echo "URL:   ${TUNNEL_URL:-none}"
echo "Token: ${TOKEN:-<POKE_TOKEN not set>}"
echo "Full:  ${TUNNEL_URL:-none}/sse?token=${TOKEN}"
