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
