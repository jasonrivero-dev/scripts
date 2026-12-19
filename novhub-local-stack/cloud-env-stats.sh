#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-env-stats.sh [--env dev|test]

Read-only: prints the OpenSearch domain and RDS instance sizing for one
environment, or both side by side (default), straight from the AWS control
plane (list-domain-names/describe-domain, describe-db-instances) - no
tunnel, no secrets file, nothing written anywhere. For comparing dev vs
test sizing when one looks slower than the other.

Region/profile come from cloud-env.env (git-ignored), same as every other
cloud-*.sh script - never the ambient shell environment.

  --env dev|test   only this environment (default: both)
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
case "$ENV_NAME" in
  dev | test | "") ;;
  *) error "--env must be dev or test"; exit 1 ;;
esac
ENVS=("dev" "test")
[ -z "$ENV_NAME" ] || ENVS=("$ENV_NAME")

ensure_cloud_env_config
require_aws_credentials_file_0600

print_env_stats() {
  local env="$1" prefix region profile domains domain name
  prefix="$(echo "$env" | tr '[:lower:]' '[:upper:]')"
  region="$(cloud_env_get "${prefix}_AWS_REGION")"
  profile="$(cloud_env_get "${prefix}_AWS_PROFILE")"
  [ -n "$region" ] && [ -n "$profile" ] || { error "no AWS region/profile configured for '$env' in $CLOUD_ENV_CONFIG_FILE"; return 1; }

  echo "== $env (profile=$profile region=$region) =="

  echo "-- OpenSearch domain(s) --"
  domains="$(aws opensearch list-domain-names --profile "$profile" --region "$region" \
    --query 'DomainNames[].DomainName' --output text 2>&1)" || { error "$env: list-domain-names failed: $domains"; return 1; }
  if [ -z "$domains" ]; then
    echo "(none found)"
  else
    for domain in $domains; do
      aws opensearch describe-domain --profile "$profile" --region "$region" --domain-name "$domain" \
        --query '{domain:DomainStatus.DomainName,version:DomainStatus.EngineVersion,data_instance_type:DomainStatus.ClusterConfig.InstanceType,data_instance_count:DomainStatus.ClusterConfig.InstanceCount,dedicated_master:DomainStatus.ClusterConfig.DedicatedMasterEnabled,master_type:DomainStatus.ClusterConfig.DedicatedMasterType,master_count:DomainStatus.ClusterConfig.DedicatedMasterCount,warm_enabled:DomainStatus.ClusterConfig.WarmEnabled,volume_type:DomainStatus.EBSOptions.VolumeType,volume_size_gb:DomainStatus.EBSOptions.VolumeSize,iops:DomainStatus.EBSOptions.Iops}' \
        --output table
    done
  fi

  echo "-- RDS instance(s) --"
  aws rds describe-db-instances --profile "$profile" --region "$region" \
    --query 'DBInstances[].{id:DBInstanceIdentifier,class:DBInstanceClass,engine:Engine,version:EngineVersion,storage_gb:AllocatedStorage,storage_type:StorageType,iops:Iops,multi_az:MultiAZ}' \
    --output table
  echo
}

status=0
for env in "${ENVS[@]}"; do
  print_env_stats "$env" || status=1
done
exit "$status"
