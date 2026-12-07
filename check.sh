#!/usr/bin/env bash
# Diagnostics for poke-bridge: service status, local HTTP checks, recent logs, port listener.

echo "== 1. poke-bridge service status =="
systemctl is-active poke-bridge

echo
echo "== 2. curl http://127.0.0.1:8787/sse =="
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8787/sse

echo
echo "== 3. curl http://127.0.0.1:8787/ =="
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8787/

echo
echo "== 4. last 15 journal lines for poke-bridge =="
journalctl -u poke-bridge -n 15 --no-pager

echo
echo "== 5. listeners on port 8787 =="
ss -tulpn | grep 8787
