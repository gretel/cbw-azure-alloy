# datenkrake

API for the observability exercise. A request is written to a log file in clear text on the server
that handled it, then masked before it reaches the log store. Both copies can be inspected.

## Try it

```sh
curl -sS http://4.223.131.190/act -H 'Content-Type: application/json' \
  -d '{"note":"hi","email":"anna@example.com","card":"4242-4242-4242-4242"}'
```

The reply contains `host` (the server that answered), `id_out`, `trace_id`, `span_id`, and a
`traceparent` header.

## Endpoints

| Endpoint | Returns |
|---|---|
| `GET /` | this list, the `curl` above, documentation links |
| `GET /act` | same as `POST`, from a link or a browser |
| `POST /act` | appends one log line; JSON fields `id`, `note`, `email`, `card`, `token` |
| `GET /rows` | last 5 log lines of the answering host, unredacted; a browser gets a view that refreshes every 2 s |
| `GET /healthz` | `{"ok":true,"host":…}`, the load balancer probe |
| `GET /metrics` | Prometheus exposition; `datenkrake_actions_total` counts `/act` calls |

## Where your request ends up

| Copy | Where | Contents |
|---|---|---|
| clear text | `/rows`, and `/var/log/datenkrake/api.jsonl` on that host | `"email":"anna@example.com"` |
| masked | Loki, read through Grafana | `email="<email:5cee86dc…>"`, `card="<card:**REDACTED**>"` |

The masking runs in Grafana Alloy on the app host, between the two copies. The application does not
mask anything.

Two app servers (`datenkrake-app1`, `datenkrake-app2`) sit behind one load balancer and take turns,
so `/act` and `/rows` can answer from different hosts. `/rows` only ever shows its own host's file.

## Documentation

- [W3C Trace Context](https://www.w3.org/TR/trace-context/)
- [Grafana Alloy: loki.process](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.process/)
- [Grafana Loki](https://grafana.com/docs/loki/latest/)
- [Prometheus exposition formats](https://prometheus.io/docs/instrumenting/exposition_formats/)

## Deploying it yourself

Requirements: an Azure subscription, OpenTofu (`tofu`), the Azure CLI (`az`, logged in), an SSH
key pair, and a quota of 4 regional cores and 3 public IPs in `swedencentral`. The module creates
three VMs (3 cores) and 2 public IPs in resource group `datenkrake-rg`.

1. Create `infra/terraform.tfvars` (not in git):

   ```hcl
   subscription_id         = "00000000-0000-0000-0000-000000000000"
   operator_ip_cidr        = "203.0.113.7/32"   # your address, allows SSH
   student_group_object_id = "…"                # Entra group for the Grafana grant
   ssh_public_key          = "ssh-ed25519 AAAA… you@host"
   alert_email             = "you@example.com"
   ```

2. Create the stack. This takes about 3 minutes and both app hosts run their own boot checks:

   ```sh
   az login
   tofu -chdir=infra init
   tofu -chdir=infra apply
   ```

3. Read the outputs. `lb_url` is the address from the section above; `obs_ip` serves Loki and
   Prometheus behind basic auth (`amg_basic_auth_password`); `bootstrap_amg` is the command to run
   for step 4; `ssh_jump` and `ssh_obs` are the two SSH forms.

4. Connect Grafana (optional, needs a role you probably do not have):

   ```sh
   scripts/bootstrap-amg.sh --obs-ip=$(tofu -chdir=infra output -raw obs_ip) apply
   ```

   This creates two data sources and imports `dashboard/datenkrake.json` into the shared Azure
   Managed Grafana instance. It requires **Grafana Admin** on that instance plus **Owner** or
   **User Access Administrator** to grant the student group its role. Run it twice; the second run
   must print the same four lines.

5. Verify, with no Azure access needed:

   ```sh
   ./scripts/qa-local.sh          # 60 offline checks
   ```

Tear down with `tofu -chdir=infra destroy`. Anything under `app/`, `infra/files/` or
`infra/cloud-init/` becomes the VMs' `custom_data`, so editing those files makes the next `tofu
apply` replace the VMs; that includes the observability host and its stored logs.
