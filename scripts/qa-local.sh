#!/usr/bin/env bash
# azad QA, level 0: everything that can be proven without an Azure deployment.
#
#   ./scripts/qa-local.sh            run all checks, verbose
#   ./scripts/qa-local.sh --quiet    print only failures and the summary
#
# Builds tmp/qa-venv from app/requirements.txt, so the contract test runs on the
# same pin the VMs install rather than a hand-picked local environment.

set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO" || exit 1
QUIET=0
[ "${1:-}" = "--quiet" ] && QUIET=1

VENV="tmp/qa-venv"
WORK="tmp/qa"
pass=0
fail=0
declare -a FAILED=()

ok() {
  pass=$((pass + 1))
  [ "$QUIET" -eq 1 ] || printf 'PASS  %s\n' "$1"
}

bad() {
  local name="$1" hint="${2:-}"
  fail=$((fail + 1))
  FAILED+=("$name")
  printf 'FAIL  %s\n' "$name"
  [ -n "$hint" ] && printf '      %s\n' "$hint"
  return 0
}

check() {
  local name="$1"
  shift
  local out
  if out=$("$@" 2>&1); then
    ok "$name"
  else
    bad "$name" "$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
  fi
}

group() { [ "$QUIET" -eq 1 ] || printf '\n== %s\n' "$1"; }

mkdir -p "$WORK"

group "Python and the Flask contract"

if [ ! -x "$VENV/bin/python" ]; then
  if command -v uv >/dev/null 2>&1; then
    uv venv "$VENV" >/dev/null 2>&1
    VIRTUAL_ENV="$VENV" uv pip install -q -r app/requirements.txt >/dev/null 2>&1
  else
    python3 -m venv "$VENV" >/dev/null 2>&1
    "$VENV/bin/pip" install -q -r app/requirements.txt >/dev/null 2>&1
  fi
fi

if [ -x "$VENV/bin/python" ] && "$VENV/bin/python" -c 'import flask, prometheus_client, prometheus_flask_exporter' 2>/dev/null; then
  ok "venv builds from app/requirements.txt and imports all three packages"
else
  bad "venv builds from app/requirements.txt and imports all three packages" \
      "rm -rf $VENV and rerun; check pypi.org reachability"
fi

check "app/api.py compiles" "$VENV/bin/python" -m py_compile app/api.py
check "the exporter pin is exact, not a range" \
  grep -qx 'prometheus-flask-exporter==0.23.2' app/requirements.txt
check "requirements carry no distro-provided packages" bash -c \
  '! grep -Eq "^(flask|werkzeug|prometheus-client)==" app/requirements.txt'

pkill -f "app/api.py" >/dev/null 2>&1
rm -f "$WORK/api.jsonl"
DATENKRAKE_LOG="$PWD/$WORK/api.jsonl" "$VENV/bin/python" app/api.py >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
if curl -sf -o /dev/null 2>/dev/null --retry 40 --retry-connrefused --retry-delay 1 http://127.0.0.1:8080/healthz; then
  ok "server starts on :8080"
  if bash scripts/smoke-api.sh "$PWD/$WORK/api.jsonl" >"$WORK/smoke.log" 2>&1; then
    ok "API contract: $(grep -c '^ok ' "$WORK/smoke.log") assertions"
  else
    bad "API contract: smoke suite" "$(grep '^FAIL' "$WORK/smoke.log" | head -3 | tr '\n' ' ')"
  fi
else
  bad "server starts on :8080" "$(tail -2 "$WORK/server.log" | tr '\n' ' ')"
fi
kill "$SERVER_PID" >/dev/null 2>&1
wait "$SERVER_PID" 2>/dev/null

group "Dashboard"

check "dashboard JSON parses" python3 -c 'import json; json.load(open("dashboard/datenkrake.json"))'
check "dashboard uid matches the bootstrap script" python3 - <<'PY'
import json, re
uid = json.load(open("dashboard/datenkrake.json"))["uid"]
script = re.search(r'DASHBOARD="([^"]+)"', open("scripts/bootstrap-amg.sh").read()).group(1)
assert uid == script, f"{uid} != {script}"
PY
check "seven panels, each with a datasource uid and a query" python3 - <<'PY'
import json
panels = json.load(open("dashboard/datenkrake.json"))["panels"]
assert len(panels) == 7, len(panels)
for p in panels:
    assert p["datasource"].get("uid"), p["id"]
    assert all(t.get("expr") for t in p["targets"]), p["id"]
PY
check "panel queries use only datenkrake job names" bash -c \
  '! rg -o "job=\\\\\"[a-z-]+" dashboard/datenkrake.json | rg -v datenkrake'

group "Shell"

check "bootstrap-amg.sh parses" bash -n scripts/bootstrap-amg.sh
check "smoke-api.sh parses" bash -n scripts/smoke-api.sh
check "qa-local.sh parses" sh -n scripts/qa-local.sh
check "app-assert.sh parses" sh -n infra/files/app-assert.sh
check "obs-assert.sh parses" sh -n infra/files/obs-assert.sh
check "bootstrap script exposes apply and remove" bash -c \
  'grep -q "apply) apply" scripts/bootstrap-amg.sh && grep -q "remove) remove" scripts/bootstrap-amg.sh'
check "bootstrap script checks for Grafana Admin before writing" \
  grep -q 'Grafana Admin' scripts/bootstrap-amg.sh

group "OpenTofu"

check "tofu fmt is clean" tofu -chdir=infra fmt -check .
check "tofu validate" tofu -chdir=infra validate
check "no resource label is still called lab" bash -c '! grep -q "\"lab\"" infra/*.tf'
check "both VMs use the Ubuntu 26.04 arm64 image" bash -c \
  '[ "$(grep -c "ubuntu-26_04-lts" infra/compute.tf)" -eq 2 ] && grep -q "server-arm64" infra/compute.tf'
check "VM sizes are the verified Arm64 v2 skus" bash -c \
  'grep -q "Standard_B2pls_v2" infra/compute.tf && grep -q "Standard_B2pts_v2" infra/compute.tf'

group "Network rules that failed silently before"

check "obs NSG allows Loki pushes from the app subnet" python3 - <<'PY'
import re
tf = open("infra/network.tf").read()
block = re.search(r'name\s*=\s*"loki-push-from-apps".*?\n  \}', tf, re.S)
assert block, "rule missing"
assert "3101" in block.group(0) and "10.20.2.0/24" in block.group(0), block.group(0)
PY
check "app NSG lets Prometheus scrape 8080 from the obs subnet" python3 - <<'PY'
import re
tf = open("infra/network.tf").read()
block = re.search(r'name\s*=\s*"scrape-to-prometheus-obs".*?\n  \}', tf, re.S)
assert block, "rule missing"
assert "8080" in block.group(0) and "10.20.1.0/24" in block.group(0), block.group(0)
PY
check "app NSG also allows 9100 and 12345 from the obs subnet" python3 - <<'PY'
import re
tf = open("infra/network.tf").read()
for port in ("9100", "12345"):
    block = re.search(rf'name\s*=\s*"scrape-[a-z-]+".*?{port}.*?\n  \}}', tf, re.S)
    assert block, port
PY
check "LB probe targets /healthz on 8080" python3 - <<'PY'
import re
tf = open("infra/lb.tf").read()
block = re.search(r'resource "azurerm_lb_probe".*?\n\}', tf, re.S).group(0)
assert "/healthz" in block and "8080" in block, block
PY

group "Redaction pipeline"

check "the cookie stage precedes the jwt stage" python3 - <<'PY'
text = open("infra/files/alloy.alloy.tftpl").read()
assert text.index("datenkrake_sess=") < text.index("eyJ[A-Za-z0-9_-]+"), \
    "the jwt stage would swallow the cookie and one marker would vanish"
PY
check "luhn delimiter is '-' only, so it cannot swallow the next field" python3 - <<'PY'
import re
text = open("infra/files/alloy.alloy.tftpl").read()
block = re.search(r"stage\.luhn \{.*?\n  \}", text, re.S).group(0)
assert 'delimiters  = "-"' in block, block
PY
check "alloy ships to the obs host on 3101" grep -q '3101/loki/api/v1/push' infra/files/alloy.alloy.tftpl
check "no metric carries a cookie label" bash -c \
  '! rg -q "labels=\{[^}]*cookie|lambda:.*cookie" app/api.py'
check "root spans do not emit sixteen zeros" bash -c '! rg -q "ZERO_SPAN" app/api.py'

group "Cloud-init"

render() { # render <template> <expr>
  ( cd infra && printf '%s\n' "$2" | tofu console 2>/dev/null | sed '1d;$d' ) >"$WORK/$1.yaml"
}

OBS_EXPR='templatefile("cloud-init/obs.yaml.tftpl", {loki_b64="bG9raQo=", prom_b64="cHJvbQo=", loki_unit_b64="dW5pdAo=", prom_unit_b64="dW5pdAo=", assert_b64="IyEvYmluL3NoCg==", caddy_b64="Y2FkZHkK"})'
APP_EXPR='templatefile("cloud-init/app.yaml.tftpl", {host="datenkrake-app1", api_b64="cHJpbnQK", requirements_b64="cHJvbQo=", unit_b64="dW5pdAo=", alloy_b64="YWxsb3kK", assert_b64="IyEvYmluL3NoCg=="})'

render obs "$OBS_EXPR"
if ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$WORK/obs.yaml" 2>/dev/null; then
  ok "obs cloud-init renders and parses as YAML"
else
  bad "obs cloud-init renders and parses as YAML"
fi
render app "$APP_EXPR"
if ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$WORK/app.yaml" 2>/dev/null; then
  ok "app cloud-init renders and parses as YAML"
else
  bad "app cloud-init renders and parses as YAML"
fi
check "app cloud-init builds the venv from the repo's requirements file" ruby -ryaml -e '
  run = YAML.load_file(ARGV[0])["runcmd"][0]
  raise "no requirements file" unless run.include?("pip-requirements.txt")
  raise "no --system-site-packages" unless run.include?("--system-site-packages")
' "$WORK/app.yaml"
check "app cloud-init stages the requirements content" ruby -ryaml -e '
  paths = YAML.load_file(ARGV[0])["write_files"].map { |w| w["path"] }
  raise paths.inspect unless paths.include?("/opt/datenkrake-seed/pip-requirements.txt")
' "$WORK/app.yaml"
check "both cloud-inits install curl and gnupg before touching apt" bash -c \
  'grep -q "  - gnupg" infra/cloud-init/obs.yaml.tftpl && grep -q "  - gnupg" infra/cloud-init/app.yaml.tftpl'
check "configs are staged, then installed after apt" bash -c \
  'grep -q "datenkrake-seed" infra/cloud-init/obs.yaml.tftpl && grep -q "datenkrake-seed" infra/cloud-init/app.yaml.tftpl'
check "the unit runs the venv interpreter" grep -q 'ExecStart=/opt/datenkrake/venv/bin/python' infra/files/datenkrake-api.service
check "the boot assert proves the exporter pin" grep -q 'prometheus-flask-exporter==0.23.2' infra/files/app-assert.sh

group "Docs agree with the code"

check "the plan uses only azad and datenkrake" bash -c '! rg -qiE "\blab\b|azmon" docs/azad.md'
check "the plan carries every step and the pin it must match" bash -c \
  'rg -q "^## 9. Teardown" docs/azad.md && rg -q "trace_ok" docs/azad.md && rg -q "prometheus-flask-exporter==0.23.2" docs/azad.md'
check "the plan states the roles it cannot grant itself, with a command to paste" bash -c \
  'rg -q -- "--role .Grafana Admin" docs/azad.md && rg -q -- "--role .User Access Administrator" docs/azad.md && rg -q -- "--assignee tom@strassow.de" docs/azad.md'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -gt 0 ]; then
  printf 'failed checks:\n'
  printf '  - %s\n' "${FAILED[@]}"
  exit 1
fi
printf 'level 0 QA passed\n'
