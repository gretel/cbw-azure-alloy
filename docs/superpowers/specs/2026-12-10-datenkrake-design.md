# azad — Azure observability teaching module

**Status:** buildable · **Context:** AZ-104 grown-up education · **Not** a product.
**Region:** `germanywestcentral` · **Tooling:** OpenTofu 1.13.11, azurerm 5.16.0 (current maximum)
**Naming:** the module is **azad**; the application it deploys is **datenkrake** and every
resource carries that prefix (`datenkrake-rg`, `datenkrake-lb`, `datenkrake-obs`, …).
*datenkrake* is German for **data octopus**, the word for a company that hoovers up
personal data — which is exactly what this API does, deliberately, before Alloy hides
it again. The name is the joke and the warning. The two names are not interchangeable:
`azad` is what the class enrols in, `datenkrake` is what shows up in the Azure portal.

Every fact marked *(verified)* below was checked on 2026-12-10 against the live
subscription, the live Grafana instance, the published package indexes, or the
provider binary. The implementation lives in `infra/`, `app/`, `dashboard/` and
`scripts/`.

## What this is

An OpenTofu-deployed environment, azad, that a class can build, break, and destroy.

1. **datenkrake-obs** — self-managed Loki + Prometheus + Caddy from distro packages
   (no container runtime, no rootless plumbing), Caddy holding the only public
   listeners, basic auth in front of both.
2. **datenkrake-app1 / datenkrake-app2** — identical application VMs behind an Azure Standard
   Load Balancer, each running a small HTTP API, Alloy, and node_exporter.
3. **`grafana-team-strassow`** — the class's existing Azure Managed Grafana, in
   `rg-team-shared`. **Not created, not destroyed, not in tofu state.** A script adds
   two datasources, one dashboard and one role assignment to it.
4. **Azure Monitor, the native half** — a Log Analytics workspace, one diagnostic
   setting on the load balancer, one metric alert with an action group. This is the
   AZ-104 monitoring domain, and it needs no agent and almost no money.
5. The class `GET`s and `POST`s to the load balancer. Every request carries
   identifying material — session cookie, JWT, card number, submitted email — and an
   Alloy `loki.process` pipeline replaces each with a **salted hash** before Loki
   stores it.
6. **Tracing without a trace backend** — every request carries a W3C `traceparent`,
   the log line records `trace_id`, `span_id`, `parent_span_id`, phase durations and
   `trace_ok`, and the clickable link carries the trace onward, so one `trace_id`
   appears on both backends.

## Why

Show what an observability pipeline is when you assemble it by hand: collection,
pseudonymisation, transport, storage, query, dashboard, and correlation. The load
balancer makes three things visible that one VM cannot: requests landing on more than
one backend, a backend dying while the URL keeps working, and a single trace id
straddling both backends. Then show the same question answered by the platform — a
metric alert that mails you when a VM disappears.

Redaction is the part Tom verifies personally: the same request raw on the VM, and
pseudonymised in Grafana.

## Deliverables

1. **Working stack + operator runbook** — `tofu apply` builds it, one script wires
   AMG, every acceptance step passes, `tofu destroy` removes everything this repo
   created.
2. **Student worksheet** — the exact `curl` commands, which panel to look at, and the
   questions to answer: what did your email become, why are the two hashes equal,
   why is a salted hash still not anonymous, what does the pattern list miss, what
   happened to the trace id when the load balancer chose the other backend, and why
   did a malformed `traceparent` not produce an error.
3. **Instructor notes** — timings, and the three staged failures: stop a backend
   service (dashboard only), stop a whole VM (dashboard + alert mail), and post a
   secret no pattern covers.
4. **QA** — `scripts/qa-local.sh`, 42 offline checks that fail loudly on the silent
   breakages (NSG rules, stage order, uid drift, exporter pin), plus
   `docs/qa/azad-qa-plan.md` covering the eight test levels and the 5-minute
   pre-class runbook.

## Known boundary

**`tofu destroy` must never touch `rg-team-shared`.** Everything this repo owns lives
in `datenkrake-rg`. The Managed Grafana instance, its resource group, and the student's
other resources are read-only to this project except for four objects the bootstrap
script creates on it: two datasources, one dashboard, one role assignment. The script
is idempotent and removes only what it created; the README states plainly that
running it modifies a resource this repo does not own.

## Non-goals

- TLS in front of the LB, DNS names, certificates. Plain HTTP; the LB forwards TCP.
  Caddy terminates no TLS either — see Risks for that trade.
- Creating or destroying a Grafana instance of any kind.
- AMG as a data store — it stores nothing; Loki and Prometheus remain ours.
- Azure Monitor Logs as the **request-log** store. It *is* used for platform
  diagnostics and alerts (deliverable 4), which is a different job.
- Grafana Cloud, self-hosted Grafana, Tempo, and any trace backend. Tracing here is
  W3C Trace Context carried inside the existing log line — no spans exported to a
  store, no OTel SDK, no sampling. See Rejected for why that is the right boundary.
- Multi-tenancy, Windows, Kubernetes, CI, peering, Bastion, private endpoints.
- Anything reuse-safe. See Anti-goals.

## Anti-goals

- **Deliberately insecure, and the README says so first.** The API logs raw
  `Cookie`, `Referer`, `User-Agent` and accepts unauthenticated `POST`s from the
  internet. Reusing this outside a throwaway subscription is a misreading.
- **Do not teach that pipeline redaction is the first answer.** The first answer is
  not logging the cookie. Redaction in the collector is the safety net for logging
  you cannot remove.
- No real personal data. `example.com` emails, documented test cards, synthesised
  JWTs and cookies.
- No marketing surface.

## Verified constraints

| Constraint | Value | Source |
|---|---|---|
| Existing instance | `grafana-team-strassow`, Grafana 12.4.13, `germanywestcentral`, `rg-team-shared`, SystemAssigned identity, `deterministicOutboundIP: Disabled`, `publicNetworkAccess: Enabled`, `apiKey: Disabled` | `az grafana show` *(verified)* |
| Instance endpoint | `https://grafana-team-strassow-asb0azapchenf6fn.wcde.grafana.azure.com` | `az grafana show` *(verified)* |
| Built-in datasource | `Azure Monitor`, uid `azure-monitor-oob`, `azureAuthType: msi`, `isDefault: true` — platform metrics and KQL work with **zero** setup | `az grafana data-source list` *(verified)* |
| Caller's roles | tom@strassow.de = **Contributor** (subscription) + **Grafana Editor** (instance). Owner and Grafana Admin are held by `chris_strassow.com#EXT#…` | `az role assignment list` *(verified)* |
| `az grafana` surface | data-source `create/update/show/list/delete`, dashboard `create/import/update/show/list/delete`; data-plane calls use the logged-in user by default | `az grafana -h` *(verified)* |
| AMG billing | Standard Unit $0.0445/h (≈$32.49/mo) plus $6/user/month active users — already running, seats are the only incremental cost | Retail Prices API |
| Alloy → Azure Monitor | no `otelcol.exporter.azuremonitor` (404); Azure Monitor Logs ingests DCR JSON, not raw OTLP | Alloy component reference |
| Alloy `Hash` | **Sha3-256, 64 hex digits.** Signature is `Hash(salt, input)`, so the template form is `{{ .Value \| Hash "salt" }}` | Alloy `stages/template.go` *(verified)* |
| `stage.replace` | `expression` + `replace`; `replace` is a Go template over `.Value`, using sprig plus `Hash`, `Sha2Hash`, `regexReplaceAll` | Alloy `loki.process` docs *(verified)* |
| `stage.luhn` | fields are `delimiters`, `min_length`, `replacement`, `skip_regex`; default `min_length` 13; upstream example uses `delimiters = "-"` | Alloy docs + `loki.process.md` *(verified)* |
| Standard LB price | $0.025/h first 5 rules, $0.01/rule/h above, $0.005/GB processed | Retail Prices API |
| **Default outbound access** | retired 30 Sept 2025 — needs NAT Gateway, LB outbound rule, or public IP | Azure retirement notice |
| VM availability | `Standard_B2pls_v2` (2/4 GiB) and `Standard_B2pts_v2` (2/1 GiB), **Arm64**, offered in `germanywestcentral` for this subscription | `az vm list-sizes` *(verified)* |
| Image | `Canonical:ubuntu-26_04-lts:server-arm64:latest` ("resolute", released 2026-04-23; published Arm64 tags through `26.04.202612070`) | `az vm image list` + archive `Release` *(verified)* |
| `loki` package | `loki_3.7.11_arm64.deb`, ships `/usr/bin/loki`, `/etc/loki/config.yml`, `loki.service` with `User=loki`, `ExecStart=/usr/bin/loki -config.file /etc/loki/config.yml` | package index + `.deb` contents *(verified)* |
| `alloy` package | `alloy-1.22.0-1.arm64.deb`, `User=alloy`, `ExecStart=/usr/lib/alloy/alloy-wrapper`, config `/etc/alloy/config.alloy` | package index + `.deb` contents *(verified)* |
| `caddy` package | 2.11.9 arm64 from `dl.cloudsmith.io` | package index *(verified)* |
| `prometheus` + `prometheus-node-exporter` | 2.53.5 / 1.10.2, arm64, Ubuntu **resolute** universe; unit at `/usr/lib/systemd/system/prometheus.service`, `ExecStart=/usr/bin/prometheus $ARGS`, `User=prometheus`, ships `/var/lib/prometheus` and `/etc/default/prometheus`; `promtool` is a separate package and a `Depends` | package index + `.deb` contents *(verified)* |
| Third-party debs on 26.04 | `loki` 3.7.11, `alloy` 1.22.0 and `caddy` 2.11.9 declare **no `Depends:` at all** — static Go binaries, so no glibc or library coupling to a release | `.deb` control files *(verified)* |
| Prometheus own basic auth | `--web.config.file` is still marked **[EXPERIMENTAL]** — that is why Caddy fronts it | Prometheus CLI docs *(verified)* |
| Policy definition | "Require a tag on resources" = `871b6d14-10aa-478d-b590-94f262ecfa99` | `az policy definition list` *(verified)* |
| Log Analytics price | ingestion $2.99/GB, retention $0.13/GB/month beyond 30 days (germanywestcentral) | Retail Prices API *(verified)* |
| Metric alert price | ≈$0.10 per rule/month | Retail Prices API *(verified)* |
| `azurerm_monitor_diagnostic_setting` | azurerm 5.16 takes `enabled_log {}` and **`enabled_metric {}`**; `metric {}` is rejected | `tofu validate` *(verified)* |
| W3C trace context | invalid `traceparent` is ignored and a new trace starts — the RFC defines no error response | RFC 1.0 §3.2 |
| Alloy `stage.luhn` vs trace ids | an all-zero 16-digit parent id is Luhn-valid and is rewritten as a card; the API therefore emits `null` for a root parent | local run of the pipeline regexes over a real log line *(verified)* |
| Whole configuration | `tofu validate` and `tofu plan` both succeed against azurerm 5.16.0 and the live subscription (31 resources) | `tofu plan` *(verified)* |
| API behaviour | 22 assertions pass against a live server: trace continuation, invalid-header restart, 302 + cookie, query-parameter propagation, 413 + rejection logging, no cookie label in metrics, raw values present in the log | `tmp/smoke-api.sh` *(verified)* |
| Web stack | `python3-flask` 3.1.3, `python3-werkzeug` 3.1.5 and `python3-prometheus-client` 0.21.1 in **resolute main**; `python3-venv` 3.14.3, so the base interpreter is Python 3.14 | package index *(verified)* |
| `prometheus-flask-exporter` | 0.23.2 (2025-03-11), pure-Python wheel `py3-none-any`, `Requires-Dist: flask, prometheus_client`, no `Requires-Python` ceiling; installed and ran the full suite on Python **3.15** locally | PyPI JSON + local run *(verified)* |
| Metric shapes from the exporter | `datenkrake_actions_total{method}` (declared with `@metrics.counter`), `flask_http_request_total{method,status}`, `flask_http_request_duration_seconds`, `datenkrake_info{version}`; `/healthz` excluded with `@metrics.do_not_track()`; no `cookie` label anywhere | live `/metrics` scrape *(verified)* |

## Rejected approaches

| Rejected | Why |
|---|---|
| Creating our own AMG via the Claranet module | $32.49/mo plus seats for a UI the subscription already runs. The module also manages no datasources or dashboards. |
| `terraform import` of the student's instance | Makes `tofu destroy` responsible for deleting a shared resource group. Never. |
| **AMA + DCR replacing the obs VM** | It would delete a third of this design: the obs VM, Caddy, two open ports, the bootstrap script's data sources, ~$32/mo. Rejected because redaction must happen *before* the log crosses the wire — that is the lesson — and because DCR ingestion-time transforms cover a KQL subset whose ability to do a salted hash (`hash_sha256`) is unproven. Revisit if the lesson ever becomes "use the platform". |
| Alloy kept, Azure Monitor as the sink | Alloy has no Azure Monitor logs exporter and Azure Monitor Logs takes DCR JSON. No path from `loki.process` into it. |
| Self-hosted Grafana container | $0 in licence and ~200 MB, but it puts the UI back in the blast radius and teaches nothing about Azure RBAC. Fallback if the shared instance disappears. |
| Rootless Podman + quadlet for Loki/Prometheus/Caddy | Three containers bought nothing the debs do not: it added subuid/subgid, `enable-linger`, quadlet unit syntax, cgroup memory bounding under rootless, `host.containers.internal`, and a documented "likeliest thing to break". The Azure lesson is identical either way. |
| `loki.secretfilter` | Gitleaks corpus; Grafana's own reference says PII is out of scope. Catches no email, no card, no internal cookie format. |
| OTTL `replace_pattern` | Same RE2 work but needs `otelcol.receiver.filelog` (public preview) → `transform` → `exporter.loki` → `loki.write`, with doubly-escaped strings. |
| Deleting values (`****`) | Throws away the cardinality you need. Salted hashes stay correlatable. |
| Docker anywhere | dockerd + containerd is ~150–200 MB before the first container starts. |
| Traffic Manager instead of the LB | $0.50/mo instead of $18.25, but DNS-only: needs a DNS name and public IPs on both VMs anyway. |
| Availability zones / availability sets now | HA is out of scope. Availability *sets* are not offered for Arm64 sizes; zones would work but add a capability check for no lesson the probe does not already give. The staged failures teach the same thing. |
| A VM Scale Set instead of two standalone VMs | Same price and it would teach the scale-set objective, but it renames the hosts to `datenkrake-app000000`, and "ssh in and tail the file on *this* VM" is a better classroom prop. |
| Resource lock on `datenkrake-rg` | `CanNotDelete` would fail `tofu destroy`, which is an acceptance step. A tag policy teaches the same governance point without breaking teardown. |
| OTel SDK → Alloy → Tempo for tracing | The app hosts already run Alloy, which can receive OTLP, so this is the textbook path — and it still lost. It needs a Tempo service on obs, `opentelemetry-sdk` plus transitive deps on both app hosts, sampling and shutdown-flush decisions, and it creates a second redaction surface: span attributes (`http.url`, `enduser.email`, cookies) never pass through `loki.process`, so azad would leak exactly what it claims to hide. W3C trace context in the existing log line teaches propagation and span timing with zero new services and one redaction path. |
| Python `http.server` with a hand-rolled `/metrics` | The first cut of this API. It worked, and every student had to read 250 lines of `BaseHTTPRequestHandler` to find the request path. Flask plus the exporter gives them a framework they will meet again and an exposition endpoint that is three lines; the cost is one PyPI wheel and a venv. |
| `gunicorn` or `waitress` in front of Flask | A production WSGI server for twenty concurrent students is a second dependency and a second unit for no measured gain. `app.run(threaded=True)` is honest about being a class server. |
| Answering a malformed `traceparent` with `400` | Tempting and wrong: RFC 1.0 says the receiver ignores an invalid header and starts a new trace. azad records `trace_ok: false` instead, so the lesson stays correct. |

## Topology

```text
                Internet (class)
                     |
        +------------+-------------+
        |                          |
  datenkrake-pip-lb:80          datenkrake-pip-obs:22 / :3100 / :9090
        |                          |
+---------------------+    +---------------------------+
| datenkrake-lb (Standard) |    | datenkrake-obs  10.20.1.4      |
|  frontend: public IP|    | B2pls_v2  2 vCPU / 4 GiB  |
|  probe GET /healthz |    |  caddy      :3100, :9090  |
|  outbound rule      |    |  loki       :3101         |
+---------------------+    |  prometheus :9091 (local) |
   |              |        |  node_exp   :9100         |
 pool :8080    pool :8080  +---------------------------+
   v              v
+-------+   +-------+
| app1  |   | app2  |      10.20.2.4 / 10.20.2.5
|B2pts_v2| |B2pts_v2|     datenkrake-api :8080
|alloy  |   |alloy  |--> push logs --> obs:3101
|node   |   |node   |     (:9100, :12345)
+-------+   +-------+

grafana-team-strassow (rg-team-shared, not in state)
  reads obs:3100 and obs:9090 with basic auth
  reads platform metrics through its own MSI data source
```

## Network

- `datenkrake-rg`, VNet `datenkrake-vnet` `10.20.0.0/16`.
  `snet-obs 10.20.1.0/24` holds obs; `snet-app 10.20.2.0/24` holds both app VMs.
- Static private IPs exactly as drawn, so config files hold literals.
- Public IPs: two. One on the LB frontend, one on `datenkrake-obs`. App VMs have none.
- **Outbound for the app VMs is the LB's outbound rule** — required, not stylistic:
  default outbound access retired 30 Sept 2025 and the VMs need `apt` at boot.
- SSH: obs from the operator IP; both app VMs from `snet-obs` only, so
  `ssh -J datenkrake@<obs-ip> datenkrake@10.20.2.4`.
- Operator IP from `TF_VAR_operator_ip_cidr` — **use `curl -4`**, because
  `ifconfig.me` answers with IPv6 on a dual-stack laptop and the Standard public IP
  is IPv4.
- NSG `datenkrake-nsg-obs`: 22 from operator IP; 3100 and 9090 from
  `var.amg_outbound_cidrs` (default `["*"]`); **3101 from `10.20.2.0/24`** — without
  that rule Alloy's pushes are dropped and every panel stays empty.
- NSG `datenkrake-nsg-app`: 8080 from `AzureLoadBalancer`; **8080, 9100 and 12345 from
  `10.20.1.0/24`** — Prometheus on obs reaches the API and both exporters from its
  own subnet, not through the load balancer.
- Health probe: `GET /healthz`, port 8080, 15 s interval, 2 failures.

### Why the datasource ports are open by default

`grafana-team-strassow` has `deterministicOutboundIP: Disabled`, so Azure allocates
no fixed egress range and its queries can arrive from anywhere in the region. NSG
pinning therefore requires changing a property on a resource this repo does not own.

The README documents the optional hardening: enable deterministic outbound IP on the
instance, read the addresses, put them in `amg_outbound_cidrs`, apply again. Until
then the only control in front of Loki and Prometheus is Caddy's basic-auth
credential.

## What runs where

| Host | Size | Packages | Ports |
|---|---|---|---|
| obs | `B2pls_v2` 2 vCPU / 4 GiB | `loki`, `caddy`, `prometheus`, `prometheus-node-exporter` | 3100/9090 public via Caddy, 3101 Loki, 9091 Prometheus (loopback), 9100 |
| app1 | `B2pts_v2` 2 vCPU / 1 GiB | `alloy`, `prometheus-node-exporter`, `python3`, `python3-venv`, `python3-flask`, `python3-prometheus-client`, plus `prometheus-flask-exporter` in `/opt/datenkrake/venv` | 8080 API, 9100, 12345 |
| app2 | same | same | same |

4 GiB on obs is deliberate: Loki + Prometheus + Caddy would fit in 1 GiB, but not
with margin for a live class, and the saving was $21. Buy the headroom.

Package install is staged: cloud-init writes every config to `/opt/datenkrake-seed/`,
installs the packages, then `install`s the configs into place. That ordering is not
decoration — dpkg would otherwise be free to drop its own conffile on top of ours.

Configs:

- `/etc/loki/datenkrake.yml`, `auth_enabled: false`, tsdb v13 on the filesystem, 72 h
  retention enforced by the compactor, listens `0.0.0.0:3101`. Unit override changes
  only `ExecStart`.
- `/etc/prometheus/datenkrake.yml`, 72 h retention, three static jobs. Unit override
  replaces `ExecStart` to point at it, bind `127.0.0.1:9091` and set retention.
- `/etc/caddy/Caddyfile`, `:3100` and `:9090`, each `basic_auth` then `reverse_proxy`
  to loopback. The user is `amg`; the hash is `random_password.amg.bcrypt_hash`, so
  no `caddy hash-password` call and no shell quoting is needed at boot.
- `/etc/alloy/config.alloy` on each app host, rendered per host by `templatefile()`
  so the `host` label is a literal.

## The API

`app/api.py`, Flask plus `prometheus_flask_exporter`. User `datenkrake`, systemd unit
`datenkrake-api.service`, `LogsDirectory=datenkrake` (so `/var/log/datenkrake` is created 0755 and
Alloy can read files inside it), log file 0644.

Packaging is deliberately split: `python3-flask` and `python3-prometheus-client`
come from the distro, and only `prometheus-flask-exporter==0.23.2` is installed from
PyPI into `/opt/datenkrake/venv`, created with `--system-site-packages` so the venv
sees the apt packages. The unit runs `/opt/datenkrake/venv/bin/python`. One pinned
wheel, no version drift, and the pin is asserted at first boot.

| Route | Purpose |
|---|---|
| `GET /act?id=…` | the closed-loop action; first visit answers `302` with `Set-Cookie` and redirects to itself |
| `POST /act` | what students use |
| `GET /healthz` | LB probe; returns `{"ok":true,"host":"datenkrake-app1"}` and is excluded from the request metrics with `@metrics.do_not_track()` so probe traffic does not dominate the graphs |
| `GET /metrics` | `datenkrake_actions_total{method}` and `datenkrake_log_write_seconds`, plus the exporter's `flask_http_request_total{method,status}`, `flask_http_request_duration_seconds` and `datenkrake_info` |

`POST` handling — minimal and firm: `Content-Type: application/json` required, body
capped at 4 KiB by `MAX_CONTENT_LENGTH`, JSON object required, `400` on anything
else, `413` over the cap (Werkzeug raises, and the handler logs it).
Values are echoed into the log line verbatim. That is the point. Nothing is stored,
validated or executed. A refusal is itself an event: rejected requests are logged
with `"rejected": "<reason>"`, because a 400 that leaves no trace is an
observability hole, not a security feature.

Both routes write one JSON line:

```json
{"ts":"2026-12-10T18:00:00Z","host":"datenkrake-app1","method":"POST",
 "trace_id":"4bf92f3577b34da6a3ce929d0e0e4736","span_id":"00f067aa0ba902b7",
 "parent_span_id":"a3ce929d0e0e4736","trace_ok":true,
 "id_in":"start","id_out":"9f8e7d6c","path":"/act",
 "dur_us":1420,"spans":[{"n":"parse","d_us":38},{"n":"validate","d_us":11}],
 "ua":"curl/8.5.0","referer":"","note":"row 3",
 "email":"anna.beispiel@example.com","card":"4242-4242-4242-4242",
 "token":"eyJhbGciOi…","cookie":"datenkrake_sess=Zm9vYmFyLXNlc3Npb24tNDIyN2FiY2Rl",
 "link":"http://20.79.x.x/act?id=9f8e7d6c&traceparent=00-4bf92f35…-00f067aa…-01"}
```

`id_out = sha256(id_in + host + counter)[:8]`, so each backend extends its own chain.
`link` is built from the request's own `Host` header, so the VM needs no knowledge of
the load balancer's address and tofu has no circular dependency.

### Tracing rules

- **W3C Trace Context, RFC 1.0.** `traceparent` is `00-<32 hex trace-id>-<16 hex
  parent-id>-<2 hex flags>`. Version `ff`, all-zero ids, wrong lengths, non-hex and
  a version-`00` header with extra fields are all invalid.
- **An invalid header is ignored, not rejected.** The RFC says the receiver starts a
  new trace; it does not define an error. The line records `trace_ok: false` and the
  `trace_id` visibly changes — same lesson, correct rule, and no 400 a student could
  quote wrongly in an exam.
- **The header is also accepted as a query parameter**, because a plain link click
  cannot set headers. That is azad's crutch and the reason the closed loop keeps
  its trace across backends.
- **A root span records `parent_span_id: null`, never sixteen zeros.** Sixteen zeros
  is a Luhn-valid number, so `stage.luhn` would rewrite it as a redacted card and
  destroy the trace for every root span. This was caught by running the pipeline's
  regexes over a real log line, and it is the cleanest example in azad of two
  observability features interfering.
- The response carries our own `traceparent`, so `curl -i` shows the trace the class
  just created.

**The counter label is `method` and nothing else.** Labelling a metric with the
session cookie would put the plaintext secret into Prometheus — the one place the
pipeline cannot reach — and no panel selects it anyway.

The 302 exists so the browser is given a cookie rather than having one fabricated.
No seed unit is needed: the worksheet's first `curl` creates the first row.

## The redaction pipeline

Identical content on both app hosts, `/etc/alloy/config.alloy`:

```alloy
loki.source.file "app" {
  targets = [{
    __path__ = "/var/log/datenkrake/api.jsonl"
    job      = "datenkrake-api"
    host     = "datenkrake-app1"
  }]
  forward_to = [loki.process.redact.receiver]
}

loki.process "redact" {
  // Named value first: the cookie carries a name prefix, a JWT does not.
  stage.replace {
    expression = `datenkrake_sess=([A-Za-z0-9._-]{16,})`
    replace    = `<cookie:{{ .Value | Hash "SALT" }}>`
  }
  stage.replace {
    expression = `(eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)`
    replace    = `<jwt:{{ .Value | Hash "SALT" }}>`
  }
  stage.replace {
    expression = `([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})`
    replace    = `<email:{{ .Value | Hash "SALT" }}>`
  }
  // Checksum beats a digit-count guess. Delimiter is "-" only: a space would let
  // the number swallow the next field and defeat its own checksum.
  stage.luhn {
    delimiters  = "-"
    min_length  = 13
    replacement = "<card:**REDACTED**>"
  }
  forward_to = [loki.write.obs.receiver]
}

loki.write "obs" {
  endpoint { url = "http://10.20.1.4:3101/loki/api/v1/push" }
}
```

Three mechanisms: RE2 capture groups, Go templating over the captured value, and a
checksum. `SALT` is `random_password.hash_salt.result`, injected by `templatefile()`.

Ordering decisions that matter:

- **Cookie before JWT.** A cookie value that is JWT-shaped would be claimed by the JWT
  stage first, replacing one marker with another and hiding the ordering lesson.
- **Specific before general**, always.
- **`delimiters = "-"`.** The `ts` field is the proof: `2026-12-10T18:00:00Z` yields
  digit runs of at most 8, under `min_length` 13, so timestamps and the 8-hex
  `id_in`/`id_out` survive untouched.

`Hash` is Sha3-256 with a fixed salt, so identical inputs collapse to identical
pseudonyms and two hosts produce the same pseudonym for the same email. **This is
pseudonymisation, not anonymisation.** The salt lives in a config file on two VMs the
class can log into and the value space (email addresses) is small, so anyone holding
both recovers the original by brute force. Say that out loud in the worksheet — it is
the most useful sentence in azad.

## Prometheus and Caddy

```yaml
scrape_configs:
  - job_name: datenkrake-apps
    static_configs: [{ targets: ["10.20.2.4:8080", "10.20.2.5:8080"] }]
  - job_name: node
    static_configs: [{ targets: ["10.20.2.4:9100", "10.20.2.5:9100",
                                 "10.20.1.4:9100"] }]
  - job_name: alloy
    static_configs: [{ targets: ["10.20.2.4:12345", "10.20.2.5:12345"] }]
```

`10.20.1.4:9100` is the obs host scraping its own exporter over its private address —
one literal instead of a container-specific host name.

Caddy owns both public ports and fronts the loopback listeners, so the credential is
configured in one place and Loki/Prometheus never listen publicly:

```caddy
:3100 {
  basic_auth { amg <bcrypt-hash> }
  reverse_proxy 127.0.0.1:3101
}
:9090 {
  basic_auth { amg <bcrypt-hash> }
  reverse_proxy 127.0.0.1:9091
}
```

## Azure Monitor, the native half

`infra/monitoring.tf`, all agentless:

- `azurerm_log_analytics_workspace` `datenkrake-law`, 30 day retention, PerGB2018.
- `azurerm_monitor_diagnostic_setting` on the LB: `LoadBalancerHealthEvent` logs plus
  `AllMetrics` metrics, into that workspace. One object, one table, one KQL query.
- `azurerm_monitor_action_group` with one email receiver.
- `azurerm_monitor_metric_alert` on `Microsoft.Compute/virtualMachines`
  `VmAvailabilityMetric`, `Average < 1` for 5 minutes, scoped to both app VMs, firing
  the action group. It cannot see `systemctl stop datenkrake-api` — the VM is still up —
  which is exactly the distinction between "service down" and "resource down" the
  class should learn.

## Governance

- Every resource carries `project`, `owner`, `purpose`, `ephemeral` tags.
- One policy assignment scoped to `datenkrake-rg`: *Require a tag on resources*, tag name
  `purpose`. Creating an untagged resource in the group now fails, which is a
  two-minute demo.
- One consumption budget on `datenkrake-rg` with notifications at 50% actual and 100%
  forecast.
- No resource lock, because `CanNotDelete` would fail `tofu destroy`.

## Bootstrap on the shared instance

`scripts/bootstrap-amg.sh apply` and `scripts/bootstrap-amg.sh remove`.

**Preconditions, verified against the live tenant on 2026-12-10:**

| Step | Permission | Who has it |
|---|---|---|
| create/update/delete datasources | **Grafana Admin** on the instance | `chris_strassow.com#EXT#…` only |
| import/delete dashboard | Grafana Editor or better | Tom |
| grant Grafana Viewer to the class group | Owner or User Access Administrator | `chris_strassow.com#EXT#…` |

Tom's verified roles are Contributor (subscription) and Grafana Editor (instance), so
**two of the four objects need the instance owner**. The script checks and prints the
exact command instead of failing with a 403 halfway through:

```bash
az role assignment create --role 'Grafana Admin' \
  --assignee tom@strassow.de --scope <amg-resource-id>
```

What it creates, exactly, by fixed uid so re-runs update instead of duplicating:

| Object | Identifier | Contents |
|---|---|---|
| data source | `datenkrake-loki` | type `loki`, url `http://<obs-ip>:3100`, basic auth user `amg` |
| data source | `datenkrake-prom` | type `prometheus`, url `http://<obs-ip>:9090`, basic auth user `amg` |
| dashboard | `datenkrake-azad` | `dashboard/datenkrake.json`, imported verbatim |
| role assignment | `Grafana Viewer` | scope = the instance, assignee = the student group |

The dashboard needs **no** address substitution: panel 1 renders the `link` field the
API already logged, and every other panel queries a data source by uid. That removes
the "LB IP without a sed" problem entirely.

`remove` deletes those four and nothing else; running it twice is a no-op.

## Panels

| # | Panel | Query | Teaches |
|---|---|---|---|
| 1 | Rows as stored | `{job="datenkrake-api"}` | what Loki holds; the clickable `link` |
| 2 | Rows per backend per minute | `sum by (host) (count_over_time({job="datenkrake-api"}[1m]))` | the LB distributing |
| 3 | Redactions by class | four `count_over_time(… \|= "<class:" [5m])` | metric queries over logs |
| 4 | Actions by backend | `sum by (instance, method) (rate(datenkrake_actions_total[5m]))` | Prometheus scraping the API |
| 5 | OS CPU and memory | `node_*` by `instance` | node_exporter on all three VMs |
| 6 | Backend liveness | `up{job="datenkrake-apps"}` | a backend leaving rotation |
| 7 | Request duration p95 by backend | `quantile_over_time(0.95, {job="datenkrake-api"} | json | unwrap dur_us [5m]) by (host)` | `unwrap` on a JSON field, and that a duration you logged is queryable without a trace backend |

### The closed loop

1. `POST /act` writes a line containing `id_in`, `id_out`, `trace_id`, `span_id` and
   `link`. `link` carries our own `traceparent` in the query string.
2. Alloy rewrites the secrets, ships it, Grafana shows the row with a URL in it.
3. Click the URL. The browser navigates to the LB, so the request lands on whichever
   backend answers, and it carries a `Cookie`, a `Referer` and a `User-Agent`
   without being asked.
4. The API logs `id_in` = the previous `id_out`, the **same `trace_id`**, a new
   `span_id`, and `parent_span_id` = the span that was clicked.
5. Panel 1 refreshes at 5 s; the new pseudonymised row appears, labelled with the
   host that served it. Two rows sharing a `trace_id` and differing in `host` is the
   proof that context survived the load balancer — the thing a single VM cannot show.

If the log renderer does not make the URL clickable, the student copies it. That is a
degraded demo, not a broken one.

## Cost

USD, `germanywestcentral`, 730 h/month, list prices.

| Item | Unit | Monthly |
|---|---|---|
| obs `B2pls_v2` (2 vCPU / 4 GiB) | $0.0384/h | $28.03 |
| app ×2 `B2pts_v2` (2 vCPU / 1 GiB) | $0.0096/h | $14.02 |
| Standard LB, first 5 rules | $0.025/h | $18.25 |
| Standard static public IP ×2 | $0.005/h | $7.30 |
| StandardSSD E4 32 GiB ×3 | $2.40 | $7.20 |
| Log Analytics ingestion (well under 1 GB) | $2.99/GB | ~$0.30 |
| metric alert ×1 | ~$0.10/rule | $0.10 |
| **Total** | | **≈ $75 (≈ €70)** |
| per active student (AMG seat) | $6/month | **+$6 each** |

**Already paid by the subscription, not by this repo:** the AMG Standard Unit at
$0.0445/h ≈ $32.49/month. It is running today; azad adds seats to it and no
hardware. Say that in the README, because a reader who sees "$75" and then an AMG
bill will assume the numbers are wrong.

## Risks

- **The script modifies a resource this repo does not own.** Mitigations: it creates
  and updates only, never deletes anything it did not create; it is idempotent; the
  README names the four objects.
- **Two of the four bootstrap objects need the instance owner.** Documented as a
  precondition with the exact `az role assignment create` command.
- **Basic auth over plain HTTP to the internet.** The credential crosses the wire in
  cleartext on every query. Accepted for a throwaway class, stated in the README, and
  the five-minute fix is `tls internal` in Caddy plus `tlsSkipVerify` on the two data
  sources — not done here because it trades one documented risk for one unverified
  dashboard field.
- **The credential lives in three places** — tofu state, the Caddyfile on obs, the AMG
  data sources — so rotating it means all three.
- **Access is Entra RBAC on a group we do not own.** A student removed mid-session
  loses access; a deleted group breaks the script.
- **An unauthenticated public `POST` that logs whatever it is given** is a disk-fill
  and log-poisoning vector, bounded by the 4 KiB cap, 72 h retention and a 32 GiB disk.
- **The LB bills per rule-hour regardless of traffic** — $18.25 whether the class
  sends ten requests or a million.
- **`stage.replace` replacement is capture-group scoped.** The expression must capture
  *only* the value to replace. Verified per stage against a known line.
- **Cloud-init is not idempotent across re-apply.** `tofu apply -replace=…` is the
  documented update path.
- **First boot now needs PyPI, not just the apt mirrors.** One wheel, 40 kB, but if
  `pypi.org` is unreachable the API unit has no interpreter and the lab has no
  requests. The assert script fails loudly with `prometheus-flask-exporter not at the
  pinned 0.23.2`, and the remedy is one `pip install` by hand.
- **Flask's development server is the web server.** Threaded, single process, no
  TLS, no worker supervision. Correct for twenty students in a throwaway
  subscription, wrong for anything else — and the README says so.
- **Dependency on one shared instance.** If it disappears, the fallback is one
  self-hosted Grafana container and the same dashboard JSON.
- **`stage.luhn` cannot tell a card from a random id.** A generated span id that is
  all digits and happens to pass the checksum (about 1 in 18,000) will be redacted as
  a card, and that row's trace breaks. The deterministic case — sixteen zeros for a
  root span — is fixed at source; the residual is documented and is itself a good
  worksheet question about the limits of pattern-based redaction.
- **`traceparent` is accepted as a query parameter**, because a link click cannot set
  headers. That is an azad convenience, not a web standard; a student should notice it.

## Open questions for the builder

None that block `tofu apply`. Two runtime checks are deferred to first boot because
they cannot be run from a laptop and cost nothing to verify:

1. `promtool check config /etc/prometheus/datenkrake.yml` and
   `loki -config.file /etc/loki/datenkrake.yml -verify-config` must both exit 0.
2. `alloy fmt /etc/alloy/config.alloy` must exit 0 and `systemctl status alloy` must
   be active. If Alloy rejects a stage field, `journalctl -u alloy` names it.

## Acceptance

1. From empty state: `az login`, `export TF_VAR_…`, `tofu -chdir=infra init`,
   `tofu -chdir=infra apply`. Outputs print the LB URL, both IPs, the SSH commands
   and the bootstrap invocation.
2. `tofu -chdir=infra state list | grep -c '^azurerm_dashboard_grafana'` returns 0 —
   nothing shared is managed. (`grep rg-team-shared` would pass even if it were.)
3. `echo 'cloud-init status' | ssh datenkrake@<obs-ip>` reports `done`; each app host the
   same. `journalctl -u cloud-init` has no `FAIL:` line from the assertion script.
4. On obs: `curl -s localhost:3101/ready` → `ready`; `curl -so /dev/null -w '%{http_code}'
   localhost:3100/ready` → `401`; same for `:9090`.
5. On each app host: `systemctl is-active datenkrake-api alloy prometheus-node-exporter` →
   three `active`.
6. `scripts/bootstrap-amg.sh apply` succeeds as the owner. Both data sources report
   working in the instance, the dashboard appears, the student group sees it as Viewer
   and cannot edit.
7. Run `apply` again: output is identical and `az grafana data-source list` still
   shows exactly two `datenkrake-*` entries.
8. `curl http://<lb-ip>/healthz` several times — the `host` field is not always the
   same backend.
9. `curl -X POST http://<lb-ip>/act -H 'Content-Type: application/json' -d
   '{"email":"anna.beispiel@example.com","note":"row 3","card":"4242-4242-4242-4242"}'`
   returns `200`. Panel 1 shows the row within 5 s with `<email:…>` and
   `<card:**REDACTED**>`; panel 3 increments.
10. On the serving VM, `tail -3 /var/log/datenkrake/api.jsonl` shows the email and card in
    clear text — what *would* have been stored.
11. Post the same email twice: the two `<email:…>` hashes are identical. Say the
    sentence: pseudonymised, not anonymised.
12. Click the `link` in a panel 1 row. Within ~10 s a new row appears whose `id_in` is
    the clicked `id_out`, labelled with the backend that served it.
13. `systemctl stop datenkrake-api` on one backend: within a minute panel 6 shows it down,
    panel 2 shows the traffic on the survivor, and step 8 keeps succeeding. Start it
    again; it returns.
14. `az vm stop -g datenkrake-rg -n datenkrake-app2`: within five minutes the action group mails
    the alert address. `az monitor metrics list` shows `VmAvailabilityMetric` drop.
15. In the AMG explorer, run `AzureDiagnostics | where Category ==
    'LoadBalancerHealthEvent' | take 20` against the workspace; rows appear as probes
    fail and recover.
16. Attempt to create an untagged resource in `datenkrake-rg`: the policy assignment
    denies it.
17. `scripts/bootstrap-amg.sh remove`; the dashboard, both data sources and the role
    assignment are gone. Run it again: four "already absent" lines, exit 0.
18. `tofu -chdir=infra destroy`; `datenkrake-rg` is gone and `rg-team-shared` holds nothing
    azad created.

### Acceptance: tracing

T1. `curl -si -X POST http://<lb-ip>/act -H 'Content-Type: application/json' -d '{}'`
    returns a `traceparent:` response header in the form
    `00-<32 hex>-<16 hex>-01`.
T2. Send the same request twice with `-H 'traceparent: 00-<trace>-<span>-01'`: both
    log rows carry that `trace_id`, each with its own `span_id` and
    `parent_span_id` equal to the header's span id.
T3. Send one with `-H 'traceparent: nope'`: HTTP `200` (not an error), the row has
    `"trace_ok":false` and a freshly generated `trace_id`.
T4. Click a panel 1 link whose row came from `datenkrake-app1`: the new row shares the
    `trace_id`, differs in `host` (when the LB picks app2), and its
    `parent_span_id` is the clicked row's `span_id`.
T5. On the same row, confirm `<email:…>` and `<card:**REDACTED**>` are present while
    `trace_id`, `span_id` and `link` are intact — redaction and tracing coexist.
T6. Panel 7 draws two series, one per host, with a non-zero p95.

### Acceptance: Flask and the exporter

F1. `/opt/datenkrake/venv/bin/pip freeze | grep -x 'prometheus-flask-exporter==0.23.2'`
    matches, and `venv/bin/python -c 'import flask, prometheus_flask_exporter'` exits 0.
F2. `curl -s http://<lb-ip>/metrics` contains `flask_http_request_total{` and
    `flask_http_request_duration_seconds` — the exporter is answering, not just Flask.
F3. The same scrape contains `datenkrake_actions_total{method="POST"}` after one
    successful POST, and contains no `cookie` label anywhere.
F4. `/healthz` does not move the request metrics: read
    `flask_http_request_total{method="GET",status="200"}`, call `/healthz` five times,
    read it again — unchanged, because the endpoint is marked `do_not_track()`.
