#!/bin/sh
# Checks the observability host after first boot. Any FAIL line exits non-zero, which
# makes cloud-init report the boot as failed.
set -u
fail=0

note() { echo "FAIL: $*"; fail=1; }

systemctl is-active --quiet loki || note "loki.service not active"
systemctl is-active --quiet prometheus || note "prometheus.service not active"
systemctl is-active --quiet caddy || note "caddy.service not active"

# loki answers "Ingester not ready" and exits non-zero for roughly its first 15 seconds.
ready=0
for _ in $(seq 1 20); do
  if curl -fsS http://127.0.0.1:3101/ready 2>/dev/null | grep -q ready; then
    ready=1
    break
  fi
  sleep 3
done
[ "$ready" -eq 1 ] || note "loki /ready did not answer"

code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3100/ready || true)
[ "$code" = "401" ] || note "caddy on :3100 returned $code, expected 401 without credentials"

code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:9090/-/ready || true)
[ "$code" = "401" ] || note "caddy on :9090 returned $code, expected 401 without credentials"

curl -fsS http://127.0.0.1:9100/metrics >/dev/null || note "node_exporter not answering on 9100"
curl -fsS http://127.0.0.1:9091/-/ready | grep -q Ready || note "prometheus not ready on 9091"

if [ "$fail" -ne 0 ]; then
  echo "datenkrake obs assertions failed"
  exit 1
fi
echo "datenkrake obs assertions passed"
