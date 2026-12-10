# azad

One OpenTofu apply builds the AZ-104 observability module: two app VMs running a
Flask API behind a Standard Load Balancer, one observability VM running Loki,
Prometheus and Caddy, and a small Azure Monitor half. Alloy pseudonymises cookies,
JWTs, emails and cards on the app hosts before Loki stores them. A script wires the
class's existing Managed Grafana in `rg-team-shared` to it and removes only what it
created.

Run the steps in order. Every `pass:` line is the output that means the step worked.

## Prerequisites

- `az` 2.90+ with the `amg` extension, `tofu` 1.13+, `ssh`, `curl`, `rg`, `ruby`.
- An SSH key, and `ssh-add -l` listing it (Bitwarden's agent holds `github_sign`).

**Who can run step 5.** Azure role names lie here, so this was measured on 2026-12-10, not assumed:

| Fact | Evidence |
|---|---|
| Tom is Contributor on the subscription and Grafana Editor on the instance | `az role assignment list --all --include-groups` → two rows, no Owner, no User Access Administrator |
| Contributor cannot assign roles | permissions API at subscription **and** instance scope lists no `Microsoft.Authorization/roleAssignments/write` |
| Editor cannot create data sources | `az grafana data-source create …` → `403 … Permissions needed: datasources:create` |
| Editor **can** create and delete dashboards | probe dashboard created and deleted cleanly |
| Self-elevation is not available | PIM eligibility API → `AadPremiumLicenseRequired`: the tenant has no Entra ID P2 or Governance |

So three of the four Grafana objects — both data sources and the Viewer assignment — need **Grafana Admin** on the instance plus **Owner** or **User Access Administrator**, which only the instance owner holds. The dashboard is Tom's to manage. That is a circular restriction, not an oversight: you cannot grant yourself the role that lets you grant roles.

### What to send the instance owner

Send this block unchanged. `chris_strassow.com#EXT#…` runs it as himself; nothing else is needed from him.

```bash
az login --tenant f00d535f-6099-4be1-90d7-b3a4f819d83b
az account set --subscription f1f11574-58c7-45d7-90bc-2fafbc08b5e1

AMG=/subscriptions/f1f11574-58c7-45d7-90bc-2fafbc08b5e1/resourceGroups/rg-team-shared/providers/Microsoft.Dashboard/grafana/grafana-team-strassow

az role assignment create --role 'Grafana Admin' \
  --assignee tom@strassow.de --assignee-principal-type User --scope "$AMG"
az role assignment create --role 'User Access Administrator' \
  --assignee tom@strassow.de --assignee-principal-type User --scope "$AMG"

az role assignment list --scope "$AMG" --assignee tom@strassow.de -o table   # expect two rows
```

Both grants stop at the Grafana resource. Grafana Admin carries `actions: []` and one data action (`ActAsGrafanaAdmin`), so it confers no control-plane rights; User Access Administrator carries `Microsoft.Authorization/*` at that scope only, which is enough to create the class's Viewer assignment and nothing wider. Allow a minute for propagation; if `data-source create` still returns 403, sign out of the portal and back in.

If he prefers to grant nothing, he can run step 5 himself once — he already holds both roles — but every later `apply` and the teardown `remove` would then need him again.

```bash
export TF_VAR_subscription_id=<subscription-id>
export TF_VAR_operator_ip_cidr=$(curl -4 -s https://ifconfig.me)/32   # -4 matters: the public IP is v4
export TF_VAR_ssh_public_key="$(cat ~/.ssh/id_ed25519.pub)"
export TF_VAR_alert_email=<your-address>
export TF_VAR_student_group_object_id=<entra-group-object-id>
```

## 0. Offline pre-flight

```bash
./scripts/qa-local.sh
```

`pass:` `42 passed, 0 failed` and `level 0 QA passed`, exit 0. This checks the API
contract against a live Flask server, plus the rules that fail silently later: the
two NSG ports the pipeline needs, Alloy stage order, the Luhn delimiter, dashboard
uid agreement, cloud-init ordering and the exporter pin.

## 1. Apply

```bash
tofu -chdir=infra init
tofu -chdir=infra plan -out=/tmp/azad.tfplan
tofu -chdir=infra apply /tmp/azad.tfplan
tofu -chdir=infra output
```

`pass:` `Plan: 31 to add, 0 to change, 0 to destroy`, then
`Apply complete! Resources: 31 added`. Outputs carry `lb_url`, `lb_ip`, `obs_ip`,
`ssh_obs`, `ssh_jump`, `bootstrap_amg`, and two sensitive values
(`amg_basic_auth_password`, `hash_salt`).

## 2. Nothing shared is managed

```bash
tofu -chdir=infra state list | rg '^azurerm_dashboard_grafana'
```

`pass:` no output. (`grep rg-team-shared` would pass even if it were managed — the
lookup happens in the shell script, not in state.)

## 3. Observability host

```bash
OBS=$(tofu -chdir=infra output -raw obs_ip)
ssh datenkrake@$OBS 'cloud-init status --long; grep -c FAIL /var/log/cloud-init-output.log'
ssh datenkrake@$OBS 'sudo loki -config.file /etc/loki/datenkrake.yml -verify-config && echo LOKI-OK'
ssh datenkrake@$OBS 'promtool check config /etc/prometheus/datenkrake.yml'
ssh datenkrake@$OBS 'sudo caddy validate --config /etc/caddy/Caddyfile'
ssh datenkrake@$OBS 'curl -s localhost:3101/ready; curl -so /dev/null -w "%{http_code}\n" localhost:3100/ready; curl -so /dev/null -w "%{http_code}\n" localhost:9090/ready'
```

`pass:` `status: done`, `0`, `LOKI-OK`, `SUCCESS`, `Valid configuration`,
`ready`, then `401` and `401` — Caddy refuses without credentials.

## 4. Application hosts

```bash
OBS=$(tofu -chdir=infra output -raw obs_ip)
ssh -J datenkrake@$OBS datenkrake@10.20.2.4 'cloud-init status --long; systemctl is-active datenkrake-api alloy prometheus-node-exporter'
ssh -J datenkrake@$OBS datenkrake@10.20.2.4 '/opt/datenkrake/venv/bin/python -c "import flask, prometheus_flask_exporter"; /opt/datenkrake/venv/bin/pip freeze | grep -x "prometheus-flask-exporter==0.23.2"'
ssh -J datenkrake@$OBS datenkrake@10.20.2.4 'curl -s localhost:8080/healthz; curl -s localhost:8080/metrics | grep -cE "^(flask_http_request_total|datenkrake_actions_total)"'
```

`pass:` `status: done`, three `active` lines, no import error, the pin matches,
`{"ok": true, "host": "datenkrake-app1"}`, and a count ≥ 2.

Repeat against `10.20.2.5`. Then hit `/healthz` five times and confirm
`flask_http_request_total{method="GET",status="200"}` does not move — the probe is
excluded with `do_not_track()`.

## 5. Wire the shared Grafana instance

Needs the two roles above. Without them the first command exits with the 403 and the remedy, before writing anything.

```bash
scripts/bootstrap-amg.sh apply
scripts/bootstrap-amg.sh apply          # must be identical: four lines, no duplicates
az grafana data-source list -n grafana-team-strassow -g rg-team-shared -o table
```

`pass:` four `created`/`imported` lines twice, then exactly `datenkrake-loki` and
`datenkrake-prom` as `isDefault: false` beside the built-in `Azure Monitor`. In the
portal both data sources must report a working **Save & test**; a data source can be
written with credentials Grafana only rejects at query time.

While waiting for the owner, the dashboard alone can be iterated as Grafana Editor:

```bash
az grafana dashboard create -n grafana-team-strassow -g rg-team-shared \
  --definition dashboard/datenkrake.json --overwrite true
```

Its panels stay empty until the data sources exist.

## 6. Pipeline, redaction and tracing

```bash
LB=$(tofu -chdir=infra output -raw lb_ip)
for i in 1 2 3 4 5 6; do curl -s http://$LB/healthz | rg -o '"host": "[^"]+"'; done
curl -s -X POST http://$LB/act -H 'Content-Type: application/json' \
  -d '{"email":"anna.beispiel@example.com","note":"row 3","card":"4242-4242-4242-4242"}'
```

`pass:` the six `host` values are not all the same backend; the POST returns `200`
with a `trace_id`.

In Grafana, within 5 s:

1. Panel 1 shows the row with `<email:…>` and `<card:**REDACTED**>` and a `link`.
2. Panel 3 increments for email and card.
3. Click the `link`. Within 10 s a new row appears whose `id_in` is the clicked
   `id_out`, with the **same `trace_id`** and `parent_span_id` equal to the clicked
   `span_id`. If the host differs, the trace survived the load balancer.
4. On the serving VM `tail -3 /var/log/datenkrake/api.jsonl` shows the email and card
   in clear — what *would* have been stored.
5. POST the same email twice: the two `<email:…>` hashes are identical.
   Pseudonymised, **not** anonymised — the salt is on two VMs the class can read.
6. `curl -si -X POST http://$LB/act -H 'traceparent: nope' -H 'Content-Type: application/json' -d '{}'`
   returns `200` with `trace_ok: false` and a new trace id (RFC 1.0 ignores an
   invalid header; it defines no error).
7. Send 8 KiB of JSON: `413`, and a `"rejected"` line appears in panel 1.

## 7. Azure Monitor half

```bash
az vm stop -g datenkrake-rg -n datenkrake-app2      # alert mail within 5 min
az monitor metrics list --resource datenkrake-app2 --metric VmAvailabilityMetric -o table
az vm start -g datenkrake-rg -n datenkrake-app2     # series returns to 1
az consumption budget list -g datenkrake-rg -o table
```

`pass:` the action group mails `TF_VAR_alert_email`, the metric drops below 1 and
recovers, and `datenkrake-budget` is listed. In AMG Explore on the workspace,
`AzureDiagnostics | where Category == 'LoadBalancerHealthEvent' | take 20` returns
rows. Creating an untagged resource in `datenkrake-rg` is denied by the policy
assignment.

## 8. Failure drills

```bash
ssh -J datenkrake@$OBS datenkrake@10.20.2.4 'sudo systemctl stop datenkrake-api'
# panel 6 shows it down within a minute, panel 2 shifts, /healthz keeps succeeding,
# and no alert mail arrives: the VM is alive, only the service is not.
ssh -J datenkrake@$OBS datenkrake@10.20.2.4 'sudo systemctl start datenkrake-api'
```

Then post a secret no pattern covers — a space-separated card, a phone number — and
confirm it survives redaction in clear. That is the closing lesson, not a defect.

## 9. Teardown

```bash
scripts/bootstrap-amg.sh remove
scripts/bootstrap-amg.sh remove      # four "already absent" lines, exit 0
tofu -chdir=infra destroy
az group exists -n datenkrake-rg     # false
tofu -chdir=infra plan               # recreatable: 31 to add
```

`pass:` the dashboard, both data sources and the Viewer assignment are gone;
`rg-team-shared` holds nothing this repo created; `Destroy complete! Resources: 31 destroyed`.

## 10. Before each class (5 minutes)

1. `tofu -chdir=infra plan` → no changes. Drift means re-apply first.
2. `curl -4 -s https://ifconfig.me` matches `TF_VAR_operator_ip_cidr`, or SSH fails.
3. `curl -s http://<lb-ip>/healthz` twice → two `200`s.
4. `az grafana data-source list -n grafana-team-strassow -g rg-team-shared` shows both
   `datenkrake-*` entries; run step 5 if not.
5. One POST, row visible in panel 1 within 5 s. This single check exercises auth,
   NSG, Caddy, Alloy, Loki and the dashboard at once.
6. `az consumption budget list -g datenkrake-rg` still lists the budget.
7. Check the AMG seat count before the invoice does.

## Reference

| Host | Size | Runs | Ports |
|---|---|---|---|
| `datenkrake-obs` 10.20.1.4 | `B2pls_v2` 2/4 GiB | `loki`, `caddy`, `prometheus`, `prometheus-node-exporter` | 3100, 9090 public via Caddy; 3101, 9091, 9100 internal |
| `datenkrake-app1` 10.20.2.4 | `B2pts_v2` 2/1 GiB | `datenkrake-api`, `alloy`, `prometheus-node-exporter` | 8080, 9100, 12345 |
| `datenkrake-app2` 10.20.2.5 | same | same | same |

Image `Canonical:ubuntu-26_04-lts:server-arm64`. Grafana objects created in
`rg-team-shared`: data sources `datenkrake-loki`, `datenkrake-prom`, dashboard
`datenkrake-azad`, role `Grafana Viewer` on the instance.

Cost ≈ $75/month (≈$70) for the 31 resources, plus $6 per active student seat on the
already-running AMG Standard unit. A budget alert covers `datenkrake-rg` and cannot
cover the AMG unit in `rg-team-shared`.

Accepted risks, all deliberate: basic auth over plain HTTP to two open datasource
ports; an unauthenticated public POST that logs whatever it is given (bounded by
4 KiB, 72 h retention, 32 GiB); Flask's development server as the web server; first
boot depends on `pypi.org` for one 40 kB wheel; a span id that is all digits and
Luhn-valid (about 1 in 18,000) is redacted as a card and breaks that one trace.
