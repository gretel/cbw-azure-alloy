#!/usr/bin/env bash
# Local smoke test for app/api.py. Runs against a server on :8080 and inspects
# the JSON lines it wrote. Not shipped to the VMs; used to prove the tracing
# logic before cloud-init ever sees it.
set -uo pipefail
BASE=http://127.0.0.1:8080
LOG="${1:?path to the api.jsonl under test}"
fails=0

check() { # check <description> <condition-exit-code>
  if [ "$2" -eq 0 ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; fails=$((fails+1)); fi
}

# 1. POST with no traceparent starts a root trace
body=$(curl -s -D tmp/h1 -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -d '{"email":"anna.beispiel@example.com","note":"row 3","card":"4242-4242-4242-4242"}')
grep -qi '^traceparent: 00-' tmp/h1; check "no-header: response carries traceparent" $?
echo "$body" | grep -Eq '"ok": *true'; check "no-header: 200 body" $?

# 2. Valid inbound traceparent is continued
curl -s -o /dev/null -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -H 'traceparent: 00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01' \
  -d '{"note":"continued"}'
grep -q '"trace_ok":true,"id_in"' "$LOG" 2>/dev/null || true
tail -1 "$LOG" | grep -q '"trace_id":"4bf92f3577b34da6a3ce929d0e0e4736"'; check "valid header: trace id continued" $?
tail -1 "$LOG" | grep -q '"parent_span_id":"00f067aa0ba902b7"'; check "valid header: parent span adopted" $?

# 3. Malformed traceparent is ignored, new trace, flag set, still 200
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -H 'traceparent: 00-nothex-nothex-01' -d '{"note":"bad header"}')
[ "$code" = "200" ]; check "malformed header: still 200 (RFC ignores it)" $?
tail -1 "$LOG" | grep -q '"trace_ok":false'; check "malformed header: trace_ok false" $?
tail -1 "$LOG" | grep -q '"trace_id":"4bf92f3577b34da6a3ce929d0e0e4736"'; [ $? -ne 0 ]
check "malformed header: trace id restarted" $?

# 4. All-zero trace id is invalid
curl -s -o /dev/null -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -H 'traceparent: 00-00000000000000000000000000000000-00f067aa0ba902b7-01' -d '{}'
tail -1 "$LOG" | grep -q '"trace_ok":false'; check "all-zero trace id: rejected as invalid" $?

# 5. First GET hands out a cookie and redirects
code=$(curl -s -o /dev/null -w '%{http_code}' -D tmp/h5 "$BASE/act?id=start")
[ "$code" = "302" ]; check "first GET: 302" $?
grep -qi '^set-cookie: datenkrake_sess=' tmp/h5; check "first GET: Set-Cookie" $?
grep -qi '^location: /act?id=start' tmp/h5; check "first GET: redirect keeps the id" $?

# 6. GET with a cookie logs a row and links onward with the trace
curl -s -o tmp/b6 -H 'Cookie: datenkrake_sess=Zm9vYmFyLXNlc3Npb24tNDIyN2FiY2Rl' "$BASE/act?id=abcd1234"
python3 - "$LOG" <<'PY'
import json, sys
last = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
assert last["method"] == "GET", last
assert last["id_in"] == "abcd1234", last
assert last["link"].startswith("http://"), last
assert "traceparent=00-" in last["link"], last
assert last["parent_span_id"] is None, last  # link clicked, no header sent
assert isinstance(last["spans"], list) and last["spans"], last
assert last["dur_us"] >= 0, last
print("ok   cookie GET: link carries the trace, spans recorded")
PY
check "cookie GET: log fields" $?

# 7. The query form of traceparent is honoured (what the clickable link uses)
curl -s -o /dev/null -H 'Cookie: datenkrake_sess=Zm9vYmFyLXNlc3Npb24tNDIyN2FiY2Rl' \
  "$BASE/act?id=9f8e7d6c&traceparent=00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01"
tail -1 "$LOG" | grep -q '"trace_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"'
check "query traceparent: continued like a header" $?

# 8. Oversized body is refused and still traced
big=$(python3 -c 'print("{\"note\":\"" + "x"*5000 + "\"}")')
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/act" -H 'Content-Type: application/json' -d "$big")
[ "$code" = "413" ]; check "oversized body: 413" $?
tail -1 "$LOG" | grep -q '"rejected":"body over 4096 bytes"'; check "oversized body: rejection logged" $?

# 9. Probe and metrics
curl -sf "$BASE/healthz" | grep -Eq '"ok": *true'; check "healthz" $?
curl -sf "$BASE/metrics" | grep -q '^datenkrake_log_write_seconds'; check "metrics: log write histogram present" $?
curl -sf "$BASE/metrics" | grep -q 'datenkrake_actions_total{method="POST"}'; check "metrics: actions labelled by method only" $?
curl -sf "$BASE/metrics" | grep -q 'cookie='; [ $? -ne 0 ]; check "metrics: no cookie label anywhere" $?

# 10. Nothing that should be redacted is absent from the raw log
grep -q 'anna.beispiel@example.com' "$LOG"; check "raw log: email in clear (by design)" $?
grep -q '4242-4242-4242-4242' "$LOG"; check "raw log: card in clear (by design)" $?

printf '\n%s failure(s)\n' "$fails"
exit $((fails > 0))
