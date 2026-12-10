# azad QA plan

**Subject:** azad, the AZ-104 observability module, and the datenkrake application it deploys.
**Spec:** `docs/superpowers/specs/2026-12-10-datenkrake-design.md` · **Build plan:** `docs/superpowers/plans/2026-12-10-azad.md`
**Status:** level 0 automated and green (42/42). Levels 1–7 require an Azure deployment and are pending.

## What this plan is for

Three audiences, one document:

1. **Before the first apply** — prove the repository is internally consistent without spending money. This half is a script.
2. **After the first apply** — prove the deployed stack does what the spec claims, with evidence for each claim.
3. **Before each class** — a short runbook that catches the three things that rot: expired operator IP, a destroyed resource group, drifted Grafana objects.

QA here means "would a student hit this". The interesting failures in azad are **silent**: `tofu apply` goes green while panels stay empty, or the pipeline works while quietly redacting a trace id. Each case below names the silent failure it catches.

## Scope

| In scope | Out of scope |
|---|---|
| The repo's consistency and the API contract, offline | Load, performance, concurrency beyond ~20 browsers |
| Every acceptance criterion in the spec | Azure Monitor's own correctness |
| The four objects created in `rg-team-shared` | Anything else in `rg-team-shared` |
| Teardown, twice, and re-apply | Multi-region, HA, private endpoints |
| The three staged failure demos | Windows, Kubernetes, CI |

## Levels

| Level | What | Where | Automated | Time |
|---|---|---|---|---|
| **L0** | Repo consistency, API contract, redaction stage order, NSG rules, cloud-init, dashboard wiring | Laptop, no Azure | `./scripts/qa-local.sh` | 1 min |
| **L1** | Deploy: 31 resources, three hosts boot, assert scripts pass | Subscription | manual + `tofu` | 15 min |
| **L2** | Pipeline: request → redaction → Loki → Grafana → click → trace continues | Browser + ssh | manual | 20 min |
| **L3** | Metrics: exporter defaults, application counter, probe exclusion | Browser + curl | manual | 10 min |
| **L4** | Azure Monitor: diagnostic setting, metric alert, KQL, policy | Portal + `az` | manual | 15 min |
| **L5** | Shared instance: bootstrap apply ×2, remove ×2, Viewer visibility | `rg-team-shared` | `scripts/bootstrap-amg.sh` | 15 min |
| **L6** | Failure drills: the three things the class watches break | Browser + ssh | manual | 15 min |
| **L7** | Teardown and re-apply | Subscription | `tofu` | 15 min |

Total for a full first pass: about 1h 45m. Every later pass is L0 + the L8 runbook, about 5 minutes.

---

## L0 — offline QA (automated)

```bash
./scripts/qa-local.sh          # verbose
./scripts/qa-local.sh --quiet  # failures and summary only
```

Exits non-zero if anything fails. It builds `tmp/qa-venv` from `app/requirements.txt`, so the API contract is tested on the same pin the VMs install, not on a hand-picked local environment.

**Current result: 42 passed, 0 failed.**

| Group | Checks | Silent failure it catches |
|---|---|---|
| Python and the Flask contract | venv builds from `app/requirements.txt` and imports all three packages; `api.py` compiles; the pin is `==0.23.2` not a range; requirements carry no distro packages; server starts; **22-assertion smoke suite** | An exporter upgrade that changes metric names, or a Flask change that turns `413` into `500`. The smoke suite pins the log-line shape, the `traceparent` rules, the cookie, the `413` + rejection line, and the absence of a cookie label |
| Dashboard | JSON parses; uid equals the bootstrap script's `DASHBOARD`; 7 panels each with a datasource uid and a query; job names are all `datenkrake-*` | A dashboard that imports fine and shows *No data* because a datasource uid or job label was renamed on one side only |
| Shell | `bash -n` / `sh -n` on the bootstrap script, the smoke suite, both boot asserts, this script; `apply`/`remove` dispatch present; the Grafana Admin precondition exists | A bootstrap script that dies halfway through on a 403 without saying why |
| OpenTofu | `tofu fmt` clean; `tofu validate`; no resource label still carries the old name; both VMs on `ubuntu-26_04-lts:server-arm64`; both Arm64 v2 SKUs | A configuration that validates but plans against a distro the debs were not verified for |
| **Network rules** | `loki-push-from-apps` = 3101 from `10.20.2.0/24`; `scrape-to-prometheus-obs` = 8080 from `10.20.1.0/24`; 9100 and 12345 from `10.20.1.0/24`; probe `/healthz` on 8080 | **The two rules that were missing in the first draft**: without them every panel is empty and `tofu apply` still reports success |
| Redaction pipeline | cookie stage before jwt stage; `luhn` delimiter is `-` only; alloy pushes to 3101; no metric carries a cookie label; no `ZERO_SPAN` in the API | Stage order swapping one marker for another; a space delimiter defeating the card checksum; sixteen zeros being redacted as a card and destroying trace context |
| Cloud-init | Both templates render through `tofu console` and parse as YAML; the venv is built from `pip-requirements.txt` with `--system-site-packages`; requirements staged; `gnupg`/`curl` declared in `packages:`; configs staged then installed; unit runs the venv interpreter; the boot assert proves the pin | A first boot that fails at the apt-repo step because `gpg` is missing, or a dpkg conffile silently replacing our Loki config |
| Docs | The spec and plan use only `azad` and `datenkrake`; the plan's spec path exists; the tracing and Flask acceptance sections exist; this QA plan exists | A spec that describes a system the code no longer implements |

## L1 — deploy

| ID | Case | Steps | Expected | Evidence |
|---|---|---|---|---|
| Q1.1 | Empty state applies | `export TF_VAR_…` then `tofu -chdir=infra init && plan -out=…` | `Plan: 31 to add` | plan output |
| Q1.2 | Apply completes | `tofu -chdir=infra apply …` | `Apply complete! Resources: 31 added` | apply output |
| Q1.3 | Nothing shared is managed | `tofu -chdir=infra state list \| rg '^azurerm_dashboard_grafana'` | no output | empty output |
| Q1.4 | obs boots | `ssh datenkrake@<obs-ip> cloud-init status --long` | `status: done` | status output |
| Q1.5 | obs self-check | `grep -c FAIL /var/log/cloud-init-output.log` | `0` | log tail |
| Q1.6 | Both app hosts boot | same `cloud-init status` via `ssh -J` on `10.20.2.4` and `.5` | `done` on both | status output |
| Q1.7 | API and pipeline are up | `systemctl is-active datenkrake-api alloy prometheus-node-exporter` | three `active` | output |
| Q1.8 | The exporter is the pinned one | `/opt/datenkrake/venv/bin/pip freeze \| grep -x 'prometheus-flask-exporter==0.23.2'` | matches | output |

**Silent failure caught:** cloud-init reports `done` even when a `runcmd` step failed; only the assert script's `FAIL:` lines and `is-active` reveal it. Q1.5 and Q1.7 are the real gate.

## L2 — pipeline and redaction

| ID | Case | Steps | Expected | Evidence |
|---|---|---|---|---|
| Q2.1 | Load balancer distributes | `for i in 1..6; curl http://<lb-ip>/healthz` | `host` is not always the same backend | 6 responses |
| Q2.2 | A request is stored | POST with `email`, `card`, `note` | `200`, row in panel 1 within 5 s | screenshot |
| Q2.3 | Redaction happened | panel 1 shows `<email:…>` and `<card:**REDACTED**>` | no raw email or card in Loki | screenshot |
| Q2.4 | The raw file still has them | `tail -3 /var/log/datenkrake/api.jsonl` on the serving VM | email and card in clear text | tail output |
| Q2.5 | Pseudonyms are stable | POST the same email twice | identical `<email:…>` hashes | screenshot |
| Q2.6 | Redaction and tracing coexist | same row | `trace_id`, `span_id`, `link` intact next to the markers | log line |
| Q2.7 | The closed loop continues the trace | click the `link` in a panel 1 row | new row within 10 s, `id_in` = clicked `id_out`, same `trace_id`, `parent_span_id` = clicked `span_id` | two log lines |
| Q2.8 | A malformed header is not an error | POST with `-H 'traceparent: nope'` | `200`, `trace_ok: false`, new `trace_id` | log line |
| Q2.9 | Panel 3 counts classes | after Q2.2 | cookie / jwt / email / card series move | screenshot |

**Silent failure caught:** Q2.6 and Q2.7. A pipeline can redact everything and destroy the trace id in the process, or keep the trace and stop redacting after an ordering change.

## L3 — metrics

| ID | Case | Steps | Expected | Evidence |
|---|---|---|---|---|
| Q3.1 | Exporter is answering | `curl -s http://<lb-ip>/metrics` (through the API) | `flask_http_request_total`, `flask_http_request_duration_seconds`, `datenkrake_info` present | scrape |
| Q3.2 | The application counter moved | after one POST | `datenkrake_actions_total{method="POST"} ≥ 1` | scrape |
| Q3.3 | No secret reaches Prometheus | whole scrape | no `cookie` label, no `datenkrake_sess` value | `rg cookie` empty |
| Q3.4 | The probe is excluded | read `flask_http_request_total{method="GET",status="200"}`, call `/healthz` 5×, read again | unchanged | two scrapes |
| Q3.5 | Prometheus sees all three hosts | panel 5 | three `instance` series | screenshot |
| Q3.6 | Latency panel renders | panel 7 | two non-zero p95 series | screenshot |

**Silent failure caught:** Q3.3. A `cookie` label would put the plaintext session into the one store the redaction pipeline cannot reach, and every other test would still pass.

## L4 — Azure Monitor half

| ID | Case | Steps | Expected | Evidence |
|---|---|---|---|---|
| Q4.1 | Alert fires on a dead VM | `az vm stop -g datenkrake-rg -n datenkrake-app2` | alert mail to `alert_email` within 5 min; `VmAvailabilityMetric` drops | mail + metric |
| Q4.2 | Alert clears | `az vm start …` | series back to 1 | metric |
| Q4.3 | Diagnostic setting lands | AMG Explore → workspace → `AzureDiagnostics \| where Category == 'LoadBalancerHealthEvent' \| take 20` | rows exist | screenshot |
| Q4.4 | Policy denies an untagged resource | `az resource create` in `datenkrake-rg` without the `purpose` tag | denied by policy | error text |
| Q4.5 | Budget exists | `az consumption budget list -g datenkrake-rg -o table` | `datenkrake-budget` | table |

**Silent failure caught:** Q4.1. `VmAvailabilityMetric` is a platform metric with a 1-minute granularity and a 5-minute window; an alert scoped to the wrong resource id looks configured and never fires.

## L5 — shared instance

Requires **Grafana Admin** for the data sources and **Owner / User Access Administrator** for the role assignment. Tom holds Editor + Contributor, so this level runs as the instance owner or after the documented `az role assignment create`.

| ID | Case | Steps | Expected | Evidence |
|---|---|---|---|---|
| Q5.1 | Precondition is explained, not hit | run as Tom without Grafana Admin | script exits with the exact `az role assignment create` line, no partial writes | stderr |
| Q5.2 | Apply creates four objects | `scripts/bootstrap-amg.sh apply` | four `created` / `imported` lines | output |
| Q5.3 | Apply is idempotent | run `apply` again | same four lines, no duplicate data sources | output + `data-source list` |
| Q5.4 | Data sources work | portal → each data source → Save & test | both green | screenshot |
| Q5.5 | Students see, cannot edit | sign in as a group member | dashboard readable, edit blocked | screenshot |
| Q5.6 | Remove is complete | `scripts/bootstrap-amg.sh remove` | four deleted lines; `data-source list` shows only the built-in `Azure Monitor` | output |
| Q5.7 | Remove is idempotent | run `remove` again | four `already absent` lines, exit 0 | output |
| Q5.8 | Nothing else was touched | `az grafana dashboard list`, `data-source list` | only pre-existing objects remain | listing |

**Silent failure caught:** Q5.4 and Q5.5. Datasources can be created with credentials that Grafana accepts at write time and rejects at query time, and the dashboard can be visible while the role assignment is missing.

## L6 — failure drills

| ID | Drill | Expected |
|---|---|---|
| Q6.1 | `systemctl stop datenkrake-api` on one backend | panel 6 shows it down within a minute, panel 2 shifts to the survivor, requests keep succeeding, **no alert mail** (the VM is alive) |
| Q6.2 | `systemctl start` again | it returns to rotation without intervention |
| Q6.3 | POST a secret no pattern covers (a space-separated card, a phone number) | it survives redaction, in clear, in Grafana — the point of the exercise |
| Q6.4 | POST 8 KiB of JSON | `413`, and a `"rejected"` line appears in Loki |
| Q6.5 | POST with `Content-Type: text/plain` | `400`, rejection logged |

## L7 — teardown

| ID | Case | Expected |
|---|---|---|
| Q7.1 | `bootstrap-amg.sh remove` then `tofu destroy` | `Destroy complete! Resources: 31 destroyed` |
| Q7.2 | Resource group gone | `az group exists -n datenkrake-rg` → `false` |
| Q7.3 | Shared instance clean | only the built-in `Azure Monitor` data source remains |
| Q7.4 | Re-apply from empty | `31 to add` again, L1 cases pass a second time |
| Q7.5 | Destroy again | clean, and the budget/policy do not block it (no `CanNotDelete` lock) |

## L8 — pre-class runbook (5 minutes, every time)

1. `tofu -chdir=infra plan` → **no changes**. Anything else means drift; re-apply before the class.
2. `curl -4 -s https://ifconfig.me` → matches `TF_VAR_operator_ip_cidr`. Home connections change this; SSH will fail otherwise.
3. `curl -s http://<lb-ip>/healthz` twice → two `200`s.
4. `az grafana data-source list -n grafana-team-strassow -g rg-team-shared` → `datenkrake-loki` and `datenkrake-prom` present. Run `bootstrap-amg.sh apply` if not.
5. One POST, confirm the row appears in panel 1 within 5 s. This single check exercises auth, NSG, Caddy, Alloy, Loki and the dashboard at once.
6. `az consumption budget list -g datenkrake-rg` → budget still there.
7. Seat count: `az grafana show … --query sku` and the active-user count, so the invoice is not a surprise.

## Defect severity

| Sev | Meaning | Action |
|---|---|---|
| 1 | Class cannot run: no data, no dashboard, no login | stop, fix, re-run L0 + the failing level |
| 2 | A demo is wrong but the class proceeds: redaction leaks, alert silent, trace broken | fix before the session, or drop the demo from the worksheet and say why |
| 3 | Cosmetic: panel title, wrong unit, stale doc line | fix when convenient; log it |
| 4 | Suggestion | backlog |

## Exit criteria

- L0: 42/42, exit 0 — **already met**.
- Every L1–L7 case executed once with evidence filed under `tmp/qa-evidence/<date>/`.
- No open severity 1 or 2 defects.
- L8 runbook rehearsed once end to end, timed under 5 minutes.
- Two consecutive full passes (L1 → L7 → L1) with no manual repair in between.

## Evidence pack

Per session, keep: `cloud-init status --long` from all three hosts, one `/metrics` scrape, one raw log line and the matching Grafana row, the alert mail, `tofu state list`, and the bootstrap script's output for `apply` and `remove`. Four files and two screenshots are enough to reconstruct any claim later.

## Known limits (accepted, not defects)

- A generated span id that is all digits and Luhn-valid (about 1 in 18,000) is redacted as a card, and that row's trace breaks. The deterministic sixteen-zero case is fixed at source. This is a teaching point, not a bug.
- Flask's development server is the web server: one process, threaded, no TLS. Fine for a class, wrong elsewhere.
- A malformed `traceparent` returns `200` by design; RFC 1.0 defines no error.
- Datasource ports 3100/9090 are open to `*` until the shared instance has a deterministic outbound IP.
- Basic auth over plain HTTP: the credential crosses the internet in cleartext. Documented, five-minute fix, deliberately not applied.
