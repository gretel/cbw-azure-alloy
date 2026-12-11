#!/usr/bin/env bash
# Creates or updates exactly four objects in grafana-team-strassow and removes only
# those four: two data sources, one dashboard, one role assignment.
#
#   ./scripts/bootstrap-amg.sh apply           # after tofu apply
#   ./scripts/bootstrap-amg.sh remove          # before/after tofu destroy
#
# Roles needed by the caller:
#   * Grafana Admin on the instance        (data sources)
#   * Owner or User Access Administrator   (Grafana Viewer for the student group)
# Grafana Editor cannot create data sources; Contributor cannot create role assignments.

set -euo pipefail

INSTANCE="${AMG_INSTANCE:-grafana-team-strassow}"
RG="${AMG_RG:-rg-team-shared}"
ROLE="${AMG_STUDENT_ROLE:-Grafana Viewer}"
DS_LOKI="datenkrake-loki"
DS_PROM="datenkrake-prom"
DASHBOARD="datenkrake-azad"
STATE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TOFU_DIR="$STATE_DIR/infra"
DASHBOARD_FILE="$STATE_DIR/dashboard/datenkrake.json"

OBS_IP=""

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
}

for arg in "$@"; do
  case "$arg" in
    apply|remove) ACTION="$arg" ;;
    --obs-ip=*) OBS_IP="${arg#*=}" ;;
    -h|--help) usage ;;
    *) die "unknown argument: $arg" ;;
  esac
done
ACTION="${ACTION:-}"
[ -n "$ACTION" ] || usage

command -v az >/dev/null || die "az not found"
az extension show --name amg >/dev/null 2>&1 || die "az extension add --name amg"

GRAFANA_ID=$(az grafana show -n "$INSTANCE" -g "$RG" --query id -o tsv)
ENDPOINT=$(az grafana show -n "$INSTANCE" -g "$RG" --query properties.endpoint -o tsv)
ME=$(az account show --query user.name -o tsv)
[ -n "$GRAFANA_ID" ] || die "instance $INSTANCE not found in $RG"

say "instance: $INSTANCE"
say "endpoint: $ENDPOINT"
say "caller:   $ME"

have_role_at() {
  local role="$1" scope="$2" count
  count=$(az role assignment list --scope "$scope" --assignee "$ME" --include-inherited \
    --query "[?roleDefinitionName=='$role'] | length(@)" -o tsv)
  # Reads the count into a variable rather than piping into `grep -qx`: with pipefail,
  # grep exiting on its first match kills the producer with SIGPIPE and the pipeline
  # reports failure.
  [ "${count:-0}" -ge 1 ]
}

ds_exists() {
  az grafana data-source show -n "$INSTANCE" -g "$RG" --data-source "$1" >/dev/null 2>&1
}

dashboard_exists() {
  az grafana dashboard show -n "$INSTANCE" -g "$RG" --dashboard "$DASHBOARD" >/dev/null 2>&1
}

role_assignment_id() {
  az role assignment list --scope "$GRAFANA_ID" --role "$ROLE" \
    --query "[].id" -o tsv | head -1
}

write_datasource() {
  local name="$1" uid="$2" definition="$3"
  if ds_exists "$uid"; then
    az grafana data-source update -n "$INSTANCE" -g "$RG" --data-source "$uid" \
      --definition "$definition" -o none
    say "updated data source $name ($uid)"
  else
    az grafana data-source create -n "$INSTANCE" -g "$RG" \
      --definition "$definition" -o none
    say "created data source $name ($uid)"
  fi
}

apply() {
  [ -n "$OBS_IP" ] || OBS_IP=$(tofu -chdir="$TOFU_DIR" output -raw obs_ip)
  have_role_at "Grafana Admin" "$GRAFANA_ID" || die \
    "the caller is not Grafana Admin on $INSTANCE, so data sources cannot be created.
Ask an owner to run:
  az role assignment create --role 'Grafana Admin' --assignee $ME --scope $GRAFANA_ID"

  local password
  password=$(tofu -chdir="$TOFU_DIR" output -raw amg_basic_auth_password)

  local loki_def prom_def
  loki_def=$(python3 -c '
import json, sys
obs_ip, pw = sys.argv[1], sys.argv[2]
print(json.dumps({
    "name": "datenkrake-loki", "uid": "datenkrake-loki", "type": "loki", "access": "proxy",
    "url": f"http://{obs_ip}:3100", "basicAuth": True, "basicAuthUser": "amg",
    "jsonData": {}, "secureJsonData": {"basicAuthPassword": pw},
    "isDefault": False, "readOnly": False,
}))' "$OBS_IP" "$password")
  prom_def=$(python3 -c '
import json, sys
obs_ip, pw = sys.argv[1], sys.argv[2]
print(json.dumps({
    "name": "datenkrake-prom", "uid": "datenkrake-prom", "type": "prometheus", "access": "proxy",
    "url": f"http://{obs_ip}:9090", "basicAuth": True, "basicAuthUser": "amg",
    "jsonData": {"httpMethod": "POST", "timeInterval": "15s", "prometheusType": "Prometheus"},
    "secureJsonData": {"basicAuthPassword": pw},
    "isDefault": False, "readOnly": False,
}))' "$OBS_IP" "$password")

  write_datasource "datenkrake-loki" "$DS_LOKI" "$loki_def"
  write_datasource "datenkrake-prom" "$DS_PROM" "$prom_def"

  az grafana dashboard create -n "$INSTANCE" -g "$RG" \
    --definition "$DASHBOARD_FILE" --overwrite true -o none
  say "dashboard $DASHBOARD imported (uid $DASHBOARD)"

  local group_id
  group_id="${STUDENT_GROUP_OBJECT_ID:-$(tofu -chdir="$TOFU_DIR" output -raw student_group_object_id 2>/dev/null || true)}"
  if [ -z "$group_id" ]; then
    say "no student group configured, skipping the role assignment"
    say "  pass STUDENT_GROUP_OBJECT_ID=... to grant $ROLE"
  elif [ -n "$(role_assignment_id)" ]; then
    say "role assignment $ROLE already present"
  else
    az role assignment create --role "$ROLE" --scope "$GRAFANA_ID" \
      --assignee-object-id "$group_id" --assignee-principal-type Group -o none
    say "granted $ROLE to group $group_id"
  fi

  say "verify: az grafana data-source list -n $INSTANCE -g $RG -o table"
}

remove() {
  if dashboard_exists; then
    az grafana dashboard delete -n "$INSTANCE" -g "$RG" --dashboard "$DASHBOARD" -o none
    say "deleted dashboard $DASHBOARD"
  else
    say "dashboard $DASHBOARD already absent"
  fi

  local uid
  for uid in "$DS_LOKI" "$DS_PROM"; do
    if ds_exists "$uid"; then
      az grafana data-source delete -n "$INSTANCE" -g "$RG" --data-source "$uid" -o none
      say "deleted data source $uid"
    else
      say "data source $uid already absent"
    fi
  done

  local ra
  ra=$(role_assignment_id)
  if [ -n "$ra" ]; then
    az role assignment delete --ids "$ra"
    say "removed role assignment $ra"
  else
    say "no $ROLE assignment on this scope"
  fi
}

case "$ACTION" in
  apply) apply ;;
  remove) remove ;;
esac
