#!/bin/sh
# Checks an application host after first boot. Any FAIL line exits non-zero, which
# makes cloud-init report the boot as failed.
set -u
fail=0

note() { echo "FAIL: $*"; fail=1; }

systemctl is-active --quiet datenkrake-api || note "datenkrake-api.service not active"
systemctl is-active --quiet alloy || note "alloy.service not active"
systemctl is-active --quiet prometheus-node-exporter || note "node_exporter not active"

curl -fsS --retry 10 --retry-connrefused --retry-delay 2 http://127.0.0.1:8080/healthz | grep -q '"ok":true' || note "api /healthz did not answer"

curl -fsS http://127.0.0.1:12345/metrics >/dev/null || note "alloy self-metrics not on 12345"
curl -fsS http://127.0.0.1:9100/metrics >/dev/null || note "node_exporter not on 9100"

# The exporter is the point of the Flask migration: prove the pin and the defaults.
[ -x /opt/datenkrake/venv/bin/python ] || note "venv missing"
/opt/datenkrake/venv/bin/python -c 'import flask, prometheus_flask_exporter' \
  || note "flask or prometheus_flask_exporter not importable"

# importlib.metadata, not `pip freeze | grep`: pip prints the normalized name
# (prometheus_flask_exporter), so a grep for prometheus-flask-exporter never matches.
/opt/datenkrake/venv/bin/python -c 'import importlib.metadata as m, sys
sys.exit(0 if m.version("prometheus-flask-exporter") == "0.23.2" else 1)' \
  || note "prometheus-flask-exporter not at the pinned 0.23.2"

[ -f /etc/alloy/config.alloy ] || note "/etc/alloy/config.alloy missing"
grep -q 'datenkrake_sess=' /etc/alloy/config.alloy || note "alloy config has no cookie stage"

# One tracked request before the metric assertions: /healthz is do_not_track()-ed, so
# flask_http_request_total and datenkrake_actions_total do not exist yet at first boot.
curl -fsS -X POST http://127.0.0.1:8080/act -H 'Content-Type: application/json' \
  -H 'traceparent: 00-11111111111111111111111111111111-2222222222222222-01' \
  -d '{"note":"boot self-test"}' >/dev/null || note "self-test POST failed"

curl -fsS http://127.0.0.1:8080/metrics | grep -q '^flask_http_request_total' \
  || note "exporter default metrics missing"
curl -fsS http://127.0.0.1:8080/metrics | grep -q '^datenkrake_actions_total' \
  || note "application counter missing"

# The request above must produce one log line carrying the W3C trace id it was given.
grep -q '"trace_id":"11111111111111111111111111111111"' /var/log/datenkrake/api.jsonl \
  || note "trace id did not reach the log line"
grep -q '"trace_ok":true' /var/log/datenkrake/api.jsonl || note "trace_ok not recorded"

if [ "$fail" -ne 0 ]; then
  echo "datenkrake app assertions failed"
  exit 1
fi
echo "datenkrake app assertions passed"
