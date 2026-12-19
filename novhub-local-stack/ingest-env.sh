#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  cat <<'USAGE'
Prepare or tear down the cloud environment used by cloud-ingest.sh.
This script does not ingest or remove synthetic data; it prints those
commands after successful setup.

Usage:
  ./ingest-env.sh [up|down] [--env dev|test] [--robot-id ID]

Actions:
  up       (default) Log in to AWS, validate the selected account and
           bastion key, configure /etc/hosts, open the DB and OpenSearch
           tunnels, run connectivity checks, then print copy-ready ingest,
           removal, tunnel-status, and teardown commands.
  down     Remove the selected environment's /etc/hosts entry, close its
           tunnels, verify their status, and print the command to bring
           that same environment back up.

Options:
  --env NAME       Select dev or test. INGEST_ENV is used if omitted;
                   defaults to dev.
  --robot-id ID    Numeric target robot ID. INGEST_ROBOT_ID is used if
                   omitted, then DEV_/TEST_INGEST_ROBOT_ID in cloud-env.env
                   (same default cloud-ingest.sh itself uses); required for
                   up if none of those resolve to a value.
  -h, --help       Show this help and exit.

Environment variables:
  INGEST_ENV       dev or test (default: dev)
  INGEST_ROBOT_ID  Numeric robot ID (default: DEV_/TEST_INGEST_ROBOT_ID in
                   cloud-env.env; required for up if that's also empty)
  INGEST_TEMPLATE  Hermit V2 sample file used in printed ingest commands.
                   Defaults to ~/dev/opensearch-ingester/internal/parser/
                   testdata/hermit_v2_3_sample.json.

Examples:
  ./ingest-env.sh up
  ./ingest-env.sh up --env test --robot-id 1555
  ./ingest-env.sh down --env test
  INGEST_ENV=test INGEST_ROBOT_ID=1555 ./ingest-env.sh up

Run from any directory; script commands are resolved from this repository.
USAGE
  exit 0
fi

ENV_NAME="${INGEST_ENV:-dev}"
ROBOT_ID="${INGEST_ROBOT_ID:-}"
ACTION=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    up|down)
      if [[ -n "$ACTION" ]]; then
        error "Action was specified more than once"
        exit 1
      fi
      ACTION="$1"
      shift
      ;;
    --env)
      [[ $# -ge 2 ]] || { error "--env requires dev or test"; exit 1; }
      ENV_NAME="$2"
      shift 2
      ;;
    --robot-id)
      [[ $# -ge 2 ]] || { error "--robot-id requires a numeric robot ID"; exit 1; }
      ROBOT_ID="$2"
      shift 2
      ;;
    *)
      error "Unknown argument: $1"
      error "Run ./ingest-env.sh --help for usage"
      exit 1
      ;;
  esac
done

ACTION="${ACTION:-up}"

cd "$SCRIPT_DIR"
ensure_cloud_env_config >/dev/null
ENV_PREFIX="$(printf '%s' "$ENV_NAME" | tr '[:lower:]' '[:upper:]')"

# Same source of truth as cloud-ingest.sh's own --robot-id default: an explicit --robot-id/
# INGEST_ROBOT_ID always wins, otherwise fall back to cloud-env.env - never a hardcoded robot id
# here, so the two scripts can't silently drift apart if DEV_/TEST_INGEST_ROBOT_ID changes.
if [[ -z "$ROBOT_ID" ]]; then
  ROBOT_ID="$(cloud_env_get "${ENV_PREFIX}_INGEST_ROBOT_ID")"
fi

case "$ENV_NAME" in
  dev)
    EXPECTED_ACCOUNT="905418409424"
    ;;
  test)
    EXPECTED_ACCOUNT="978364618948"
    ;;
  *)
    error "Unsupported environment: '$ENV_NAME'. Use dev or test"
    exit 1
    ;;
esac

if [[ "$ACTION" == "up" && -z "$ROBOT_ID" ]]; then
  error "no ${ENV_PREFIX}_INGEST_ROBOT_ID configured in $CLOUD_ENV_CONFIG_FILE"
  error "Set INGEST_ROBOT_ID or pass --robot-id"
  exit 1
fi

if [[ -n "$ROBOT_ID" && ! "$ROBOT_ID" =~ ^[0-9]+$ ]]; then
  error "Robot ID must be numeric; got '$ROBOT_ID'"
  exit 1
fi

AWS_REGION=""
AWS_PROFILE=""
if [[ "$ACTION" == "up" ]]; then
  AWS_REGION="$(cloud_env_get "${ENV_PREFIX}_AWS_REGION")"
  AWS_PROFILE="$(cloud_env_get "${ENV_PREFIX}_AWS_PROFILE")"
  [ -n "$AWS_REGION" ] || { error "${ENV_PREFIX}_AWS_REGION is empty in $CLOUD_ENV_CONFIG_FILE"; exit 1; }
  [ -n "$AWS_PROFILE" ] || { error "${ENV_PREFIX}_AWS_PROFILE is empty in $CLOUD_ENV_CONFIG_FILE"; exit 1; }
  require_aws_credentials_file_0600
fi

log "============================================================"
log "Environment ingest control"
log "Environment: $ENV_NAME"
if [[ "$ACTION" == "up" ]]; then
  log "AWS region:  $AWS_REGION"
  log "AWS profile: $AWS_PROFILE"
fi
log "Robot ID:    ${ROBOT_ID:-not required for $ACTION}"
log "Action:      $ACTION"
log "============================================================"

print_up_next_steps() {
  local template_path="${INGEST_TEMPLATE:-$HOME/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json}"
  local quoted_template
  printf -v quoted_template '%q' "$template_path"

  log "NEXT COMMANDS: Environment '$ENV_NAME', robot '$ROBOT_ID'"
  cat <<COMMANDS
Follow docs/dev_cloud_synthetic_data_ingest_runbook.md for the full workflow and verification criteria.
Run these commands from:
  cd "$SCRIPT_DIR"

INGESTION COMMANDS
Dry-run audit (writes nothing):
  ./cloud-ingest.sh --env "$ENV_NAME" --robot-id "$ROBOT_ID" --probe --dry-run

1. Ingest and verify the required one-run probe:
  ./cloud-ingest.sh --env "$ENV_NAME" --robot-id "$ROBOT_ID" --probe --template $quoted_template

2. Remove the probe before starting a larger batch:
  ./cloud-ingest.sh --env "$ENV_NAME" --robot-id "$ROBOT_ID" --remove --confirm-delete

3. Optional 50-run stepping stone (or replace 50 with the desired run count):
  ./cloud-ingest.sh --env "$ENV_NAME" --robot-id "$ROBOT_ID" --runs 50 --template $quoted_template

REMOVAL COMMANDS
Remove the entire synthetic batch:
  ./cloud-ingest.sh --env "$ENV_NAME" --robot-id "$ROBOT_ID" --remove --confirm-delete

Remove only the N most recently added synthetic runs (replace N with a number):
  ./cloud-ingest.sh --env "$ENV_NAME" --robot-id "$ROBOT_ID" --remove --count N --confirm-delete

TUNNEL STATUS AND TEARDOWN
Check this environment's DB and OpenSearch tunnel status:
  ./cloud-tunnel.sh status --env "$ENV_NAME"

Recommended teardown (also removes this environment's /etc/hosts entry):
  ./ingest-env.sh down --env "$ENV_NAME"
COMMANDS
}

case "$ACTION" in
  up)
    log "[STEP 1/6] Verify AWS SSO login for $ENV_NAME"
    aws sso login --profile "$AWS_PROFILE" --region "$AWS_REGION"
    log "[DONE  1/6] AWS SSO login completed for $AWS_PROFILE"

    log "[STEP 2/6] Verify caller identity for $ENV_NAME"
    AWS=(aws --profile "$AWS_PROFILE" --region "$AWS_REGION")
    CALLER_ACCOUNT="$("${AWS[@]}" sts get-caller-identity --query Account --output text)"
    CALLER_ARN="$("${AWS[@]}" sts get-caller-identity --query Arn --output text)"
    log "[INFO  2/6] Caller account: $CALLER_ACCOUNT"
    if [[ "$CALLER_ACCOUNT" != "$EXPECTED_ACCOUNT" || "$CALLER_ARN" != "arn:aws:sts::${EXPECTED_ACCOUNT}:assumed-role/AWSReservedSSO_AdministratorAccess_"* ]]; then
      error "Unexpected AWS identity for $ENV_NAME; expected account $EXPECTED_ACCOUNT and AWSReservedSSO_AdministratorAccess"
      exit 1
    fi
    log "[DONE  2/6] Caller identity is valid for $ENV_NAME"

    log "[STEP 3/6] Verify $ENV_NAME bastion configuration"
    resolve_bastion "$ENV_NAME" || exit 1
    require_owner_and_0600 "$BASTION_KEY" "$ENV_NAME bastion key"
    log "[DONE  3/6] $ENV_NAME bastion configuration and key are valid"

    log "[STEP 4/6] Prepare $ENV_NAME /etc/hosts entry"
    SECRET_FILE="$(perf_secret_file_for_target "$ENV_NAME")"
    if [[ -f "$SECRET_FILE" ]]; then
      require_owner_and_0600 "$SECRET_FILE" "$ENV_NAME secret file"
      log "[INFO  4/6] Found secret file with owner and mode 0600"
    fi
    ./cloud-hosts.sh add --env "$ENV_NAME"
    log "[DONE  4/6] $ENV_NAME /etc/hosts entry is configured"

    log "[STEP 5/6] Open and verify $ENV_NAME tunnels"
    ./cloud-tunnel.sh open --env "$ENV_NAME"
    ./cloud-tunnel.sh status --env "$ENV_NAME"
    if ! is_running "cloud-tunnel-${ENV_NAME}-db" || ! is_running "cloud-tunnel-${ENV_NAME}-es"; then
      error "$ENV_NAME tunnels did not reach open state"
      exit 1
    fi
    log "[DONE  5/6] $ENV_NAME DB and OpenSearch tunnels are open"

    log "[STEP 6/6] Run $ENV_NAME connectivity checks"
    ./cloud-check.sh --env "$ENV_NAME"
    log "[DONE  6/6] $ENV_NAME setup completed successfully"
    print_up_next_steps
    ;;
  down)
    log "[STEP 1/3] Remove $ENV_NAME /etc/hosts entry"
    ./cloud-hosts.sh remove --env "$ENV_NAME"
    log "[DONE  1/3] $ENV_NAME /etc/hosts entry removed"

    log "[STEP 2/3] Close $ENV_NAME DB and OpenSearch tunnels"
    ./cloud-tunnel.sh close --env "$ENV_NAME"
    log "[DONE  2/3] $ENV_NAME tunnels closed"

    log "[STEP 3/3] Verify $ENV_NAME tunnel status"
    ./cloud-tunnel.sh status --env "$ENV_NAME"
    if is_running "cloud-tunnel-${ENV_NAME}-db" || is_running "cloud-tunnel-${ENV_NAME}-es"; then
      error "$ENV_NAME teardown incomplete: at least one tracked tunnel is still running"
      exit 1
    fi
    log "[DONE  3/3] $ENV_NAME teardown completed"
    log "RESULT: '$ENV_NAME' tunnels are closed and its /etc/hosts entry was removed"
    log "See docs/dev_cloud_synthetic_data_ingest_runbook.md for the complete workflow."
    printf 'To prepare this environment again:\n  ./ingest-env.sh up --env %s' "$ENV_NAME"
    if [[ "$ENV_NAME" == "test" ]]; then
      if [[ -n "$ROBOT_ID" ]]; then
        printf ' --robot-id %s' "$ROBOT_ID"
      else
        printf ' --robot-id TEST_ROBOT_ID  # replace with the target test robot ID'
      fi
    fi
    printf '\n'
    ;;
  *)
    error "Invalid action '$ACTION'. Use up or down"
    exit 1
    ;;
esac
