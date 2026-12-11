#!/usr/bin/env bash
# Smoke test for app/api.py against a server on :8080. Reads the JSON lines the server
# wrote. Local only; not installed on the hosts.
set -uo pipefail
BASE=http://127.0.0.1:8080
LOG="${1:?path to the api.jsonl under test}"
fails=0

ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

# check <description> <exit-code>: for a command, not for a test expression.
check() {
  if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi
}

# The assertions read from a here-string or a file rather than piping into grep: under
# pipefail a `cmd | grep -q` pipeline fails when grep exits on its first match and the
# producer is killed by SIGPIPE.
eq() { # eq <description> <want> <got>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$2', got '$3')"; fi
}

matches() { # matches <description> <regex> <text>
  if grep -Eq -- "$2" <<< "$3"; then ok "$1"; else bad "$1 (no match: $2)"; fi
}

absent() { # absent <description> <regex> <text>
  if grep -Eq -- "$2" <<< "$3"; then bad "$1 (unwanted match: $2)"; else ok "$1"; fi
}

matches_file() { # matches_file <description> <regex> <file>
  if grep -Eqi -- "$2" "$3"; then ok "$1"; else bad "$1 (no match: $2)"; fi
}

last_line() { tail -n 1 "$LOG"; }

matches_last() { # matches_last <description> <regex>
  matches "$1" "$2" "$(last_line)"
}

absent_last() { # absent_last <description> <regex>
  absent "$1" "$2" "$(last_line)"
}

# 1. POST with no traceparent starts a root trace
body=$(curl -s -D tmp/h1 -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -d '{"email":"anna.beispiel@example.com","note":"row 3","card":"4242-4242-4242-4242"}')
matches_file "no-header: response carries traceparent" '^traceparent: 00-' tmp/h1
matches "no-header: 200 body" '"ok": *true' "$body"

# 2. Valid inbound traceparent is continued
curl -s -o /dev/null -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -H 'traceparent: 00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01' \
  -d '{"note":"continued"}'
matches_last "valid header: trace id continued" '"trace_id":"4bf92f3577b34da6a3ce929d0e0e4736"'
matches_last "valid header: parent span adopted" '"parent_span_id":"00f067aa0ba902b7"'

# 3. Malformed traceparent is ignored: new trace, trace_ok false, status 200
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -H 'traceparent: 00-nothex-nothex-01' -d '{"note":"bad header"}')
eq "malformed header: still 200 (RFC ignores it)" "200" "$code"
matches_last "malformed header: trace_ok false" '"trace_ok":false'
absent_last "malformed header: trace id restarted" '"trace_id":"4bf92f3577b34da6a3ce929d0e0e4736"'

# 4. All-zero trace id is invalid
curl -s -o /dev/null -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -H 'traceparent: 00-00000000000000000000000000000000-00f067aa0ba902b7-01' -d '{}'
matches_last "all-zero trace id: rejected as invalid" '"trace_ok":false'

# 5. First GET hands out a cookie and redirects
code=$(curl -s -o /dev/null -w '%{http_code}' -D tmp/h5 "$BASE/act?id=start")
eq "first GET: 302" "302" "$code"
matches_file "first GET: Set-Cookie" '^set-cookie: datenkrake_sess=' tmp/h5
matches_file "first GET: redirect keeps the id" '^location: /act\?id=start' tmp/h5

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

# 7. traceparent in the query string behaves like the header (used by the links in logged rows)
curl -s -o /dev/null -H 'Cookie: datenkrake_sess=Zm9vYmFyLXNlc3Npb24tNDIyN2FiY2Rl' \
  "$BASE/act?id=9f8e7d6c&traceparent=00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01"
matches_last "query traceparent: continued like a header" '"trace_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"'

# 8. Oversized body is refused and still traced
big=$(python3 -c 'print("{\"note\":\"" + "x"*5000 + "\"}")')
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/act" -H 'Content-Type: application/json' -d "$big")
eq "oversized body: 413" "413" "$code"
matches_last "oversized body: rejection logged" '"rejected":"body over 4096 bytes"'

# 9. Probe, landing page and metrics
matches "healthz" '"ok": *true' "$(curl -sf "$BASE/healthz")"
page=$(curl -s "$BASE/")
eq "index: / no longer 404" "200" "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/")"
matches "index: links the probe" 'href="/healthz"' "$page"
matches "index: links the raw rows view" 'href="/rows"' "$page"
matches "index: links the app container" 'href="/act' "$page"
matches "index: links the Loki docs" 'grafana.com/docs/loki/' "$page"
text=$(curl -sf "$BASE/metrics")
matches "metrics: log write histogram present" '^datenkrake_log_write_seconds' "$text"
matches "metrics: actions labelled by method only" 'datenkrake_actions_total\{method="POST"\}' "$text"
absent "metrics: no cookie label anywhere" 'cookie=' "$text"

# 10. /rows serves this host's own raw log lines in both modes
# Posted here, not earlier: only the last 5 lines are returned, so an earlier request has
# already been pushed out by the intervening tests.
curl -s -o /dev/null -X POST "$BASE/act" -H 'Content-Type: application/json' \
  -d '{"note":"rows probe","email":"rows.probe@example.com","card":"4242-4242-4242-4242"}'
rows=$(curl -sf "$BASE/rows")
matches "rows: text mode names the host and the file" 'unredacted' "$rows"
matches "rows: text mode has the email in clear" 'rows\.probe@example\.com' "$rows"
matches "rows: text mode has the card in clear" '4242-4242-4242-4242' "$rows"
lines=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')
[ "$lines" -le 8 ] && bounded=1 || bounded=0
eq "rows: bounded to 5 lines plus the header" "1" "$bounded"
rowpage=$(curl -sf -H 'Accept: text/html' "$BASE/rows")
matches "rows: browser mode returns the polling view" 'Last fetch' "$rowpage"
absent "rows: browser mode does not inline log lines" 'rows.probe@example.com' "$rowpage"
matches "rows: view loads the shared stylesheet" 'href="/site.css"' "$rowpage"
css=$(curl -sf -o /dev/null -w '%{http_code}' "$BASE/site.css")
eq "site.css: served" "200" "$css"

# 11. /rows is do_not_track()-ed: it must never appear as a metric path
absent "rows: excluded from the request metrics" 'path="/rows"' "$(curl -sf "$BASE/metrics")"

# 12. The raw log still contains the unredacted values (redaction is Alloy's job)
matches_file "raw log: email in clear (by design)" 'anna.beispiel@example.com' "$LOG"
matches_file "raw log: card in clear (by design)" '4242-4242-4242-4242' "$LOG"
printf '\n%s failure(s)\n' "$fails"
exit $((fails > 0))
