#!/usr/bin/env python3
"""datenkrake demo API (Flask).

Deliberately naive: logs whatever it is given, in clear text, including the
Cookie, Referer and User-Agent headers. That is the subject of azad. Alloy
on the same host pseudonymises the values before Loki stores them.

Tracing is W3C Trace Context (RFC 1.0):
  * `traceparent` is read from the header, or from the query string, because a
    link click cannot set headers. The query form is azad's crutch.
  * A valid inbound `traceparent` is continued: same trace-id, new span-id,
    parent = the caller's span-id. That is what survives the load balancer.
  * An invalid one is ignored and a new trace starts, per RFC 1.0 section 3.2.
    The line records `trace_ok: false`, so the class can see the restart
    instead of being taught a 400 the standard does not define.
  * The response carries our `traceparent`, and the logged `link` carries it
    too, so clicking a row continues the same trace on the other backend.

Metrics come from prometheus_flask_exporter: `/metrics`, the `flask_*` request
metrics, and one application counter declared with its decorator. Flask and
prometheus_client are distro packages; only the exporter itself is installed
from PyPI into /opt/datenkrake/venv.

Routes
    GET  /act        the closed-loop action, reached by clicking a logged link
    POST /act        what students use
    GET  /healthz    load balancer probe (excluded from the request metrics)
    GET  /metrics    Prometheus exposition, from the exporter
"""

import hashlib
import itertools
import json
import logging
import os
import socket
import threading
import time

from flask import Flask, jsonify, redirect, request
from prometheus_client import Histogram
from prometheus_flask_exporter import PrometheusMetrics
from werkzeug.exceptions import RequestEntityTooLarge

LOG_PATH = os.environ.get("DATENKRAKE_LOG", "/var/log/datenkrake/api.jsonl")
HOST_LABEL = socket.gethostname()
BODY_LIMIT = 4096
HEX = frozenset("0123456789abcdef")
COUNTER = itertools.count(1)
LOG_LOCK = threading.Lock()

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = BODY_LIMIT
# The JSON line is the record. Keep the console quiet so journald stays readable.
app.logger.setLevel(logging.WARNING)
logging.getLogger("werkzeug").setLevel(logging.WARNING)

metrics = PrometheusMetrics(app)
metrics.info("datenkrake_info", "datenkrake demo API", version="2.0")

# No label carries request content. A cookie label would put the plaintext
# secret into Prometheus, which is exactly what the pipeline exists to prevent.
LOG_WRITE = Histogram("datenkrake_log_write_seconds", "Time spent appending the log line")


def parse_traceparent(value):
    """Return (trace_id, parent_span_id) for a valid header, otherwise None.

    Kept close to RFC 1.0 section 3.2.2: version 00 has exactly four fields,
    version ff is invalid, ids are lowercase hex and must not be all zeros.
    """
    if not value:
        return None
    fields = value.strip().lower().split("-")
    if len(fields) < 4:
        return None
    version, trace_id, span_id, flags = fields[:4]
    if len(fields) > 4 and version == "00":
        return None
    if len(version) != 2 or version == "ff" or len(flags) != 2:
        return None
    if len(trace_id) != 32 or len(span_id) != 16:
        return None
    if not set(trace_id + span_id + version + flags) <= HEX:
        return None
    if set(trace_id) == {"0"} or set(span_id) == {"0"}:
        return None
    return trace_id, span_id


class Span:
    """Wall-clock phase timer. Durations are microseconds, whole numbers."""

    def __init__(self, name, sink):
        self.name = name
        self.sink = sink

    def __enter__(self):
        self.started = time.perf_counter_ns()
        return self

    def __exit__(self, *exc):
        self.sink.append(
            {"n": self.name, "d_us": (time.perf_counter_ns() - self.started) // 1000}
        )
        return False


def new_trace():
    """Continue a valid inbound trace, or start one."""
    raw = request.headers.get("traceparent") or request.args.get("traceparent", "")
    parsed = parse_traceparent(raw)
    if parsed:
        trace_id, parent_span_id = parsed
        # Absent header is a root span, not an invalid one.
        ok = True
    else:
        # A root span records parent_span_id: null, never sixteen zeros.
        # Sixteen zeros is Luhn-valid and stage.luhn would redact it as a card.
        trace_id, parent_span_id = os.urandom(16).hex(), None
        ok = not raw
    return {
        "trace_id": trace_id,
        "span_id": os.urandom(8).hex(),
        "parent_span_id": parent_span_id,
        "trace_ok": ok,
    }


def outbound_traceparent(trace):
    return f"00-{trace['trace_id']}-{trace['span_id']}-01"


def write_line(record):
    line = json.dumps(record, separators=(",", ":"), ensure_ascii=False)
    with LOG_LOCK:
        fd = os.open(LOG_PATH, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
        try:
            os.write(fd, (line + "\n").encode())
        finally:
            os.close(fd)


def log_record(trace, method, id_in, note, email, card, token, spans, dur_us):
    """Write one line and return (id_out, outbound traceparent)."""
    n = next(COUNTER)
    id_out = hashlib.sha256(f"{id_in}{HOST_LABEL}{n}".encode()).hexdigest()[:8]
    outbound = outbound_traceparent(trace)
    started = time.perf_counter_ns()
    write_line(
        {
            "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "host": HOST_LABEL,
            "method": method,
            "trace_id": trace["trace_id"],
            "span_id": trace["span_id"],
            "parent_span_id": trace["parent_span_id"],
            "trace_ok": trace["trace_ok"],
            "id_in": id_in,
            "id_out": id_out,
            "path": request.path,
            "dur_us": dur_us,
            "spans": spans,
            "ua": request.headers.get("User-Agent", ""),
            "referer": request.headers.get("Referer", ""),
            "note": note,
            "email": email,
            "card": card,
            "token": token,
            "cookie": request.headers.get("Cookie", ""),
            "link": f"{request.host_url.rstrip('/')}/act?id={id_out}"
            f"&traceparent={outbound}",
        }
    )
    LOG_WRITE.observe((time.perf_counter_ns() - started) / 1e9)
    return id_out, outbound


def reject(code, reason, trace, method, spans, started):
    """A refusal is still an event: without this line a 400 leaves no trace."""
    write_line(
        {
            "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "host": HOST_LABEL,
            "method": method,
            "trace_id": trace["trace_id"],
            "span_id": trace["span_id"],
            "parent_span_id": trace["parent_span_id"],
            "trace_ok": trace["trace_ok"],
            "rejected": reason,
            "path": request.path,
            "dur_us": (time.perf_counter_ns() - started) // 1000,
            "spans": spans,
            "ua": request.headers.get("User-Agent", ""),
            "referer": request.headers.get("Referer", ""),
            "cookie": request.headers.get("Cookie", ""),
        }
    )
    response = jsonify(error=reason)
    response.status_code = code
    response.headers["traceparent"] = outbound_traceparent(trace)
    return response


@app.get("/healthz")
@metrics.do_not_track()
def healthz():
    return jsonify(ok=True, host=HOST_LABEL)


@app.route("/act", methods=["GET", "POST"])
@metrics.counter(
    "datenkrake_actions_total",
    "Requests the demo API served",
    labels={"method": lambda: request.method},
)
def act():
    if request.method == "POST":
        return _act_post()
    return _act_get()


def _act_get():
    # First visit: hand the browser a cookie so the next request carries one it
    # was given, then redirect to the same id and the same trace.
    if "datenkrake_sess=" not in (request.headers.get("Cookie") or ""):
        trace = new_trace()
        response = redirect(f"/act?{request.query_string.decode() or 'id=start'}")
        response.set_cookie(
            "datenkrake_sess", os.urandom(18).hex(), path="/", httponly=True
        )
        response.headers["traceparent"] = outbound_traceparent(trace)
        return response

    started = time.perf_counter_ns()
    spans = []
    with Span("parse", spans):
        id_in = (request.args.get("id") or "start")[:64]
        note = (request.args.get("note") or "")[:200]
        email = (request.args.get("email") or "")[:120]
        card = (request.args.get("card") or "")[:40]
        token = (request.args.get("token") or "")[:512]
    trace = new_trace()
    id_out, outbound = log_record(
        trace, "GET", id_in, note, email, card, token, spans,
        (time.perf_counter_ns() - started) // 1000,
    )
    return jsonify(
        ok=True, host=HOST_LABEL, id_in=id_in, id_out=id_out,
        trace_id=trace["trace_id"], span_id=trace["span_id"],
    ), 200, {"traceparent": outbound}


def _act_post():
    started = time.perf_counter_ns()
    spans = []
    trace = new_trace()

    with Span("parse", spans):
        content_type = (request.headers.get("Content-Type") or "").split(";")[0].strip()
    with Span("validate", spans):
        if content_type != "application/json":
            return reject(400, "Content-Type must be application/json",
                          trace, "POST", spans, started)
        try:
            payload = json.loads(request.get_data() or b"{}")
        except RequestEntityTooLarge:
            return reject(413, f"body over {BODY_LIMIT} bytes",
                          trace, "POST", spans, started)
        except json.JSONDecodeError:
            return reject(400, "body is not JSON", trace, "POST", spans, started)
        if not isinstance(payload, dict):
            return reject(400, "body must be a JSON object", trace, "POST", spans, started)

    id_out, outbound = log_record(
        trace,
        "POST",
        str(payload.get("id", "start"))[:64],
        str(payload.get("note", ""))[:200],
        str(payload.get("email", ""))[:120],
        str(payload.get("card", ""))[:40],
        str(payload.get("token", ""))[:512],
        spans,
        (time.perf_counter_ns() - started) // 1000,
    )
    return jsonify(
        ok=True, host=HOST_LABEL, id_out=id_out,
        trace_id=trace["trace_id"], span_id=trace["span_id"],
    ), 200, {"traceparent": outbound}


if __name__ == "__main__":
    os.makedirs(os.path.dirname(LOG_PATH), exist_ok=True)
    app.run(host="0.0.0.0", port=8080, threaded=True, use_reloader=False)
