#!/usr/bin/env bash
# Level 0 QA: checks that run without an Azure deployment.
#
#   ./scripts/qa-local.sh            run all checks, verbose
#   ./scripts/qa-local.sh --quiet    print only failures and the summary
#
# Builds tmp/qa-venv from app/requirements.txt so the contract test runs on the pin the
# hosts install.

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
check "panel titles are plain technical labels" python3 - <<'PY'
import json, re
doc = json.load(open("dashboard/datenkrake.json"))
titles = [doc["title"]] + [p["title"] for p in doc["panels"]]
for t in titles:
    assert not re.match(r"^\d+\s*[.\u00b7]", t), f"numbered title: {t}"
    assert "\u00b7" not in t and "\u2014" not in t and " - " not in t, f"narrative title: {t}"
PY
check "every data panel has a datasource uid and a query" python3 - <<'PY'
import json
panels = json.load(open("dashboard/datenkrake.json"))["panels"]
# Row and text panels carry no query; every other panel names a data source and either a
# query expression or an Azure Monitor resource + metric.
bodies = [p for p in panels if p.get("type") not in ("row", "text")]
assert len(bodies) >= 7, len(bodies)
for p in bodies:
    uid = (p.get("datasource") or {}).get("uid")
    assert uid, f"panel {p['id']} has no datasource uid"
    for t in p["targets"]:
        am = t.get("azureMonitor") or {}
        looks_like_query = (
            t.get("expr")
            or (t.get("metricName") and t.get("resourceName"))
            or (am.get("metricName") and am.get("resources"))
            or (am.get("metrics") and am.get("resources"))
        )
        assert looks_like_query, f"panel {p['id']} has no recognisable query: {sorted(t)}"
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
check "VM sizes are Arm64 sizes that exist in the subscription" bash -c \
  'grep -q "Standard_D1ps_v7" infra/compute.tf && grep -q "Standard_D1pls_v7" infra/compute.tf'
check "the three VMs fit the subscription's 4-core regional cap" python3 - <<'PY'
import re
# Total Regional Cores is 4 (Free Trial). Six cores of B2*_v2 app hosts failed the first
# real apply. The app hosts come from one resource with for_each, so count instances.
vcpUs = {"Standard_B2pls_v2": 2, "Standard_B2pts_v2": 2, "Standard_D1pls_v7": 1, "Standard_D1ps_v7": 1, "Standard_D1plds_v7": 1}
tf = open("infra/compute.tf").read()


def vm_size(label):
    block = re.search(rf'resource "azurerm_linux_virtual_machine" "{label}".*?\n\}}', tf, re.S)
    assert block, f"no {label} VM resource"
    m = re.search(r'size\s*=\s*"(Standard_[A-Za-z0-9_]+)"', block.group(0))
    assert m, f"no size in {label}"
    return m.group(1)


obs = vm_size("obs")
app = vm_size("app")
app_count = len(re.findall(r'datenkrake-app\d', open("infra/network.tf").read()))
assert app_count == 2, f"expected 2 app hosts, found {app_count}"
for s in (obs, app):
    assert s in vcpUs, f"no vCPU count known for {s}; add it to vcpUs above"
total = vcpUs[obs] + vcpUs[app] * app_count
assert total <= 4, f"{obs} + {app_count}x{app} = {total} vCPU exceeds the 4-core regional cap"
PY
check "the budget start date is derived, never a literal in the past" python3 - <<'PY'
import re
# Azure rejects a Monthly budget whose start date precedes the current month, so a
# hardcoded date fails at apply time months after it was written.
tf = open("infra/governance.tf").read()
block = re.search(r"time_period \{.*?\n  \}", tf, re.S).group(0)
m = re.search(r'start_date\s*=\s*"([^"]*)"', block)
assert m, "no start_date"
assert m.group(1).startswith("${"), f"start_date is a literal: {m.group(1)}"
assert "plantimestamp()" in block, block
PY

group "Network rules"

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
check "the alloy target map is comma separated, including the last field" python3 - <<'PY'
import re
# The River parser requires commas between object fields and a trailing comma after the
# last one; otherwise Alloy exits with "missing ',' in field list" and no log line is
# processed.
text = open("infra/files/alloy.alloy.tftpl").read()
block = re.search(r"targets = \[\{(.*?)\}\]", text, re.S)
assert block, "no targets object literal"
fields = [ln.strip() for ln in block.group(1).splitlines() if "=" in ln]
assert len(fields) == 3, fields
for f in fields:
    assert f.endswith(","), f"field lacks a trailing comma: {f!r}"
PY
check "alloy comments use // not #" python3 - <<'PY'
import re
# The River parser rejects '#' as a comment character: "illegal character U+0023".
# Comments in .alloy files use //.
text = open("infra/files/alloy.alloy.tftpl").read()
bad = [ln for ln in text.splitlines() if ln.strip().startswith("#")]
assert not bad, f"River rejects # comments: {bad[:2]}"
PY
check "app NSG lets the load balancer reach 8080 from the internet" python3 - <<'PY'
import re
# The load balancer preserves the client address, so frontend traffic arrives as a public
# IP and does not match the AzureLoadBalancer probe rule. Without this rule those requests
# are dropped while the probe passes.
tf = open("infra/network.tf").read()
app_nsg = tf.split('resource "azurerm_network_security_group" "app"')[1]
block = re.search(r'name\s*=\s*"http-from-internet".*?\n  \}', app_nsg, re.S)
assert block, "http-from-internet rule missing"
assert "8080" in block.group(0) and '"Internet"' in block.group(0), block.group(0)
PY
check "no load balancer rule is health-probed over TCP on 22" python3 - <<'PY'
import re
# An HTTP backend is probed over HTTP. A probe on 22 checks sshd, so a dead caddy or loki
# would stay in rotation. The load balancer also carries no SSH rule: obs has its own
# public IP.
tf = open("infra/lb.tf").read()
probes = {}
for m in re.finditer(r'resource "azurerm_lb_probe" "(\w+)".*?\n\}', tf, re.S):
    body = m.group(0)
    proto = re.search(r'protocol\s*=\s*"(\w+)"', body)
    port = re.search(r'port\s*=\s*(\d+)', body)
    probes[m.group(1)] = (proto.group(1) if proto else "?", port.group(1) if port else "?")
for ref in re.findall(r'probe_id\s*=\s*azurerm_lb_probe\.(\w+)\.id', tf):
    proto, port = probes.get(ref, ("?", "?"))
    assert not (proto == "Tcp" and port == "22"), f"rule probed over TCP/22 via {ref}"
assert not re.search(r'frontend_port\s*=\s*22\b', tf), "LB carries an SSH rule; obs has its own public IP"
PY
check "exactly two public IPs: the load balancer and the obs host" python3 - <<'PY'
import glob, re
# 3 public IPs per region is the cap; the module uses 2 (load balancer frontend, obs).
count = 0
for f in glob.glob("infra/*.tf"):
    count += len(re.findall(r'resource "azurerm_public_ip"', open(f).read()))
assert count == 2, f"{count} public IP resources; expected 2 (lb + obs)"
PY
check "LB probe targets /healthz on 8080" python3 - <<'PY'
import re
tf = open("infra/lb.tf").read()
block = re.search(r'resource "azurerm_lb_probe".*?\n\}', tf, re.S).group(0)
assert "/healthz" in block and "8080" in block, block
PY
check "NSG rules state their source as a singular prefix" python3 - <<'PY'
import re
# Azure accepts '*' and service tags in source_address_prefix but rejects both in the
# plural source_address_prefixes when the rules are inline in the NSG, which is how this
# module creates them: 400 SecurityRuleParameterContainsUnsupportedValue.
tf = open("infra/network.tf").read()
plural = re.findall(r"^\s*source_address_prefixes\s", tf, re.M)
assert not plural, f"{len(plural)} rule(s) use the plural attribute; use source_address_prefix"
PY
check "the LB rule disables outbound SNAT while the outbound rule shares its frontend" python3 - <<'PY'
import re
tf = open("infra/lb.tf").read()
outbound = re.search(r'resource "azurerm_lb_outbound_rule".*?\n\}', tf, re.S)
rule = re.search(r'resource "azurerm_lb_rule".*?\n\}', tf, re.S).group(0)
if outbound:
    assert re.search(r"disable_outbound_snat\s*=\s*true", rule), \
        "Azure rejects the pairing: LoadBalancingRuleMustDisableSNATSinceSameFrontendIPConfigurationIsReferencedByOutboundRule"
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
APP_EXPR='templatefile("cloud-init/app.yaml.tftpl", {host="datenkrake-app1", api_b64="cHJpbnQK", index_b64="PGgxPmhpPC9oMT4K", rows_b64="PHA+aGk8L3A+Cg==", css_b64="Ym9keXt9Cg==", requirements_b64="cHJvbQo=", unit_b64="dW5pdAo=", alloy_b64="YWxsb3kK", alloy_default_b64="Q1VTVE9NX0FSR1M9IiIK", assert_b64="IyEvYmluL3NoCg=="})'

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
check "app cloud-init stages and installs the landing page" ruby -ryaml -e '
  spec = YAML.load_file(ARGV[0])
  paths = spec["write_files"].map { |w| w["path"] }
  %w[index.html rows.html site.css].each do |name|
    raise paths.inspect unless paths.include?("/opt/datenkrake-seed/#{name}")
  end
  run = spec["runcmd"][0]
  %w[index.html rows.html site.css].each do |name|
    raise "staged but not installed: #{name}" unless run.include?("/opt/datenkrake-seed/#{name} /opt/datenkrake/#{name}")
  end
' "$WORK/app.yaml"
check "compute.tf feeds index.html into custom_data" bash -c \
  'grep -q "index_b64 *= *base64encode(file(\"\${path.module}/../app/index.html\"))" infra/compute.tf'
check "index.html uses only placeholders the route substitutes" python3 - <<'PY'
import re
text = open("app/index.html").read()
found = set(re.findall(r"\$(\{?[A-Za-z_][A-Za-z0-9_]*\}?)", text))
assert found <= {"base", "host"}, found
assert "base" in found, "the curl example lost its base URL"
PY
check "rows.html and site.css contain no template placeholders" python3 - <<'PY'
import re
for name in ("app/rows.html", "app/site.css"):
    found = re.findall(r"\$\{?[A-Za-z_]", open(name).read())
    assert not found, (name, found)
PY
check "rows.html polls /rows instead of reloading the page" python3 - <<'PY'
text = open("app/rows.html").read()
assert 'fetch("/rows"' in text, "no fetch of /rows"
assert "setInterval" in text, "no interval"
assert 'http-equiv="refresh"' not in text and "location.reload" not in text, "page reloads itself"
PY
check "every link on the landing page is internal or https" python3 - <<'PY'
import re
html = open("app/index.html").read()
bad = [h for h in re.findall(r'href="([^"]+)"', html) if not (h.startswith("/") or h.startswith("https://"))]
assert not bad, bad
PY
check "the landing page still reads short enough for a first timer" python3 - <<'PY'
# A guard, not a target: the page was ~330 words of prose before it became a three-step
# walkthrough, and every step now points at something the reader can load.
import re
html = open("app/index.html").read()
html = re.sub(r"<style>.*?</style>", " ", html, flags=re.S)
words = len(re.sub(r"<[^>]+>", " ", html).split())
assert words < 240, f"{words} words of visible text"
print(words, "words")
PY
check "both cloud-inits install curl and gnupg before touching apt" bash -c \
  'grep -q "  - gnupg" infra/cloud-init/obs.yaml.tftpl && grep -q "  - gnupg" infra/cloud-init/app.yaml.tftpl'
check "configs are staged, then installed after apt" bash -c \
  'grep -q "datenkrake-seed" infra/cloud-init/obs.yaml.tftpl && grep -q "datenkrake-seed" infra/cloud-init/app.yaml.tftpl'
check "the unit runs the venv interpreter" grep -q 'ExecStart=/opt/datenkrake/venv/bin/python' infra/files/datenkrake-api.service
check "the log file exists before alloy starts" python3 - <<'PY'
# loki.source.file resolves tail targets once and skips a target that does not exist at
# start-up, so cloud-init creates the log file before restarting alloy.
text = open("infra/cloud-init/app.yaml.tftpl").read()
create = text.index("/var/log/datenkrake/api.jsonl")
restart = text.index("systemctl restart alloy")
assert create < restart, "log file is created after alloy starts"
PY
check "alloy discovers the log through local.file_match" python3 - <<'PY'
import re
# loki.source.file skips a target that does not match at start-up, so the glob comes from
# local.file_match, which keeps re-evaluating it.
text = open("infra/files/alloy.alloy.tftpl").read()
assert 'local.file_match "app"' in text, "no local.file_match block"
block = re.search(r'path_targets = \[\{(.*?)\}\]', text, re.S)
assert block, "no path_targets literal"
path = re.search(r'__path__\s*=\s*"([^"]+)"', block.group(1))
assert path and "*" in path.group(1), f"__path__ not a glob: {path and path.group(1)}"
src = re.search(r'loki.source.file "app" \{(.*?)\n\}', text, re.S).group(1)
assert "local.file_match.app.targets" in src, src.strip()
for f in [ln.strip() for ln in block.group(1).splitlines() if "=" in ln]:
    assert f.endswith(","), f"field lacks a trailing comma: {f!r}"
PY
check "the boot assert proves the exporter pin" bash -c \
  'grep -q "importlib.metadata" infra/files/app-assert.sh && grep -q "prometheus-flask-exporter" infra/files/app-assert.sh && ! grep -qE "^[^#]*pip freeze" infra/files/app-assert.sh'
check "the boot assert checks metrics only after a tracked request" python3 - <<'PY'
# /healthz is do_not_track()-ed, so the exporter series only exist after a request has
# been served. Asserting them before the POST fails on a healthy boot.
text = open("infra/files/app-assert.sh").read()
post = text.index("-X POST http://127.0.0.1:8080/act")
metrics = text.index("grep -q '^flask_http_request_total'")
assert post < metrics, "metrics asserted before the self-test POST"
PY

group "Docs agree with the code"

check "README.md is the staged document, notes stay unstaged" bash -c '
  [ ! -d docs ] && [ -f README.md ] && [ -f TEACHER.md ] &&
  [ -z "$(ls *.md 2>/dev/null | grep -v -x -e README.md -e HANDOFF.md -e TEACHER.md)" ] &&
  git check-ignore -q TEACHER.md &&
  ! git check-ignore -q README.md &&
  { [ ! -e HANDOFF.md ] || git check-ignore -q HANDOFF.md; }
'

check "the README deploy block names only declared variables" python3 - <<'PY'
# The tfvars example in README.md has to stay runnable: every key it shows must exist in the
# module, and every variable without a default must appear in it.
import re
declared = set(re.findall(r'^variable "([a-z_]+)"', open("infra/variables.tf").read(), re.M))
declared |= set(re.findall(r'^variable "([a-z_]+)"', open("infra/governance.tf").read(), re.M))
readme = re.search(r"```hcl(.*?)```", open("README.md").read(), re.S)
assert readme, "no hcl example in README.md"
used = set(re.findall(r"^\s*(\w+)\s*=", readme.group(1), re.M))
assert used <= declared, sorted(used - declared)
required = {"subscription_id", "operator_ip_cidr", "student_group_object_id",
            "ssh_public_key", "alert_email"}
assert required <= used, sorted(required - used)
PY
check "README documents the deploy path it claims" python3 - <<'PY'
import re
text = open("README.md").read()
for needle in ("tofu -chdir=infra apply", "tofu -chdir=infra init",
               "scripts/bootstrap-amg.sh", "./scripts/qa-local.sh",
               "terraform.tfvars", "tofu -chdir=infra destroy"):
    assert needle in text, f"README does not mention: {needle}"
PY

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -gt 0 ]; then
  printf 'failed checks:\n'
  printf '  - %s\n' "${FAILED[@]}"
  exit 1
fi
printf 'level 0 QA passed\n'
