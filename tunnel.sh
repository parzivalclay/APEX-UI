#!/usr/bin/env bash
set -u

# Kill any existing cloudflared processes/quick tunnels
pkill -f cloudflared || true

# Start a new quick tunnel to the local service
nohup cloudflared tunnel --url http://127.0.0.1:8787 > /tmp/tunnel.log 2>&1 &

# Give cloudflared time to start and register the tunnel
sleep 4

# Extract the trycloudflare.com URL, retrying for up to 10 seconds
LINK=""
for i in $(seq 1 10); do
  LINK=$(grep -o 'https://[a-zA-Z0-9.-]*\.trycloudflare\.com' /tmp/tunnel.log 2>/dev/null | head -n 1)
  if [ -n "$LINK" ]; then
    break
  fi
  sleep 1
done

if [ -n "$LINK" ]; then
  echo "TUNNEL LINK: $LINK"
else
  echo "TUNNEL LINK: not found after retries. Log output:"
  cat /tmp/tunnel.log 2>/dev/null
  exit 1
fi
