#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-bastion-key.sh --env test

HUB-106: gives you SSH access to the test bastion without its original key.
  1. Creates a new ed25519 key at NOVAI_TEST_BASTION_KEY (bashrc/.functions), mode 0600,
     if that file does not exist yet; prints 'already exists' otherwise.
  2. Adds the matching PUBLIC key to the bastion's authorized_keys through SSM
     send-command (no SSH login, no plugin), using the env's AWS profile from
     cloud-env.env. Prints 'already authorized' or 'created'.
The private key never leaves this machine. Run 'aws sso login --profile <profile>' first.

  --env test   only the test bastion is supported; dev keeps its own key
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

ENV_NAME=""
while [ $# -gt 0 ]; do
  case "$1" in
    --env) ENV_NAME="$2"; shift 2 ;;
    *) error "Unknown argument: $1"; exit 1 ;;
  esac
done
[ "$ENV_NAME" = "test" ] || { error "--env test is required"; exit 1; }

ensure_cloud_env_config >/dev/null
REGION="$(cloud_env_get TEST_AWS_REGION)"
PROFILE="$(cloud_env_get TEST_AWS_PROFILE)"
[ -n "$REGION" ] || { error "TEST_AWS_REGION is empty in $CLOUD_ENV_CONFIG_FILE"; exit 1; }
[ -n "$PROFILE" ] || { error "TEST_AWS_PROFILE is empty in $CLOUD_ENV_CONFIG_FILE"; exit 1; }

resolve_bastion test || exit 1
[ -n "$BASTION_INSTANCE_ID" ] || { error "NOVAI_TEST_BASTION_INSTANCE_ID is empty in ${BASTION_FUNCTIONS:-bashrc/.functions}"; exit 1; }

if [ -f "$BASTION_KEY" ]; then
  log "already exists: $BASTION_KEY"
else
  ssh-keygen -q -t ed25519 -N "" -C "novai-test-bastion" -f "$BASTION_KEY"
  log "created: $BASTION_KEY"
fi
[ -f "$BASTION_KEY.pub" ] || ssh-keygen -y -f "$BASTION_KEY" >"$BASTION_KEY.pub"
PUBLIC_KEY="$(cat "$BASTION_KEY.pub")"

REMOTE_DIR="/home/$BASTION_USER/.ssh"
REMOTE_FILE="$REMOTE_DIR/authorized_keys"
PARAMS="$(REMOTE_DIR="$REMOTE_DIR" REMOTE_FILE="$REMOTE_FILE" BASTION_USER="$BASTION_USER" PUBLIC_KEY="$PUBLIC_KEY" python3 -I -c '
import json, os
e = os.environ
cmds = [
  "install -d -m 700 -o %(u)s -g %(u)s %(d)s" % {"u": e["BASTION_USER"], "d": e["REMOTE_DIR"]},
  "touch %s && chown %s:%s %s && chmod 600 %s" % (e["REMOTE_FILE"], e["BASTION_USER"], e["BASTION_USER"], e["REMOTE_FILE"], e["REMOTE_FILE"]),
  "if grep -qxF \"%s\" %s; then echo already authorized; else echo \"%s\" >> %s; echo created; fi" % (e["PUBLIC_KEY"], e["REMOTE_FILE"], e["PUBLIC_KEY"], e["REMOTE_FILE"]),
]
print(json.dumps({"commands": cmds}))
')"

AWS=(aws --profile "$PROFILE" --region "$REGION")
log "asking SSM to authorize the key on $BASTION_INSTANCE_ID"
COMMAND_ID="$("${AWS[@]}" ssm send-command --instance-ids "$BASTION_INSTANCE_ID" \
  --document-name AWS-RunShellScript --parameters "$PARAMS" \
  --query Command.CommandId --output text)"
"${AWS[@]}" ssm wait command-executed --command-id "$COMMAND_ID" --instance-id "$BASTION_INSTANCE_ID" \
  || { error "SSM command did not succeed: $("${AWS[@]}" ssm get-command-invocation --command-id "$COMMAND_ID" --instance-id "$BASTION_INSTANCE_ID" --query StandardErrorContent --output text)"; exit 1; }
"${AWS[@]}" ssm get-command-invocation --command-id "$COMMAND_ID" --instance-id "$BASTION_INSTANCE_ID" \
  --query StandardOutputContent --output text
