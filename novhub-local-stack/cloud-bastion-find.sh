#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-bastion-find.sh --env dev|test

HUB-106: read-only look, with the env's own AWS profile (cloud-env.env), for a
host that can reach that env's Aurora cluster and OpenSearch domain. Prints:
  1. the VPC and security groups of the Aurora cluster(s) and OpenSearch domain(s)
  2. every EC2 instance: name, state, VPC, subnet, public IP, key pair, security groups
  3. instances managed by SSM (an SSM route is an alternative to a bastion)
A candidate bastion is a running instance in the same VPC as the database, with a
public IP and a key pair. Nothing is created, changed or deleted. Run
'aws sso login --profile <profile>' first.

  --env dev|test   which environment's account to look at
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
  dev) ENV_PREFIX=DEV ;;
  test) ENV_PREFIX=TEST ;;
  *) error "--env dev|test is required"; exit 1 ;;
esac

ensure_cloud_env_config >/dev/null
REGION="$(cloud_env_get "${ENV_PREFIX}_AWS_REGION")"
PROFILE="$(cloud_env_get "${ENV_PREFIX}_AWS_PROFILE")"
[ -n "$REGION" ] || { error "${ENV_PREFIX}_AWS_REGION is empty in $CLOUD_ENV_CONFIG_FILE"; exit 1; }
[ -n "$PROFILE" ] || { error "${ENV_PREFIX}_AWS_PROFILE is empty in $CLOUD_ENV_CONFIG_FILE"; exit 1; }

aws_ro() { aws --profile "$PROFILE" --region "$REGION" --output table "$@"; }

log "env '$ENV_NAME', profile '$PROFILE', region '$REGION'"
log "identity:"
aws --profile "$PROFILE" --region "$REGION" sts get-caller-identity --query Arn --output text

log "1a. Aurora clusters: VPC security groups and subnet group"
aws_ro rds describe-db-clusters --query \
  'DBClusters[].{Cluster:DBClusterIdentifier,SubnetGroup:DBSubnetGroup,Groups:VpcSecurityGroups[].VpcSecurityGroupId|join(`,`,@)}'

log "1b. subnet groups: VPC"
aws_ro rds describe-db-subnet-groups --query \
  'DBSubnetGroups[].{SubnetGroup:DBSubnetGroupName,Vpc:VpcId}'

log "1c. OpenSearch domains: VPC, subnets, security groups"
for d in $(aws --profile "$PROFILE" --region "$REGION" opensearch list-domain-names \
    --query 'DomainNames[].DomainName' --output text); do
  aws_ro opensearch describe-domain --domain-name "$d" --query \
    'DomainStatus.{Domain:DomainName,Vpc:VPCOptions.VPCId,Subnets:VPCOptions.SubnetIds|join(`,`,@),Groups:VPCOptions.SecurityGroupIds|join(`,`,@)}'
done

log "2. EC2 instances (all states)"
aws_ro ec2 describe-instances --query \
  'Reservations[].Instances[].{Name:Tags[?Key==`Name`]|[0].Value,Id:InstanceId,State:State.Name,Vpc:VpcId,Subnet:SubnetId,PublicIp:PublicIpAddress,Key:KeyName,Groups:SecurityGroups[].GroupId|join(`,`,@)}'

log "3. SSM-managed instances"
aws_ro ssm describe-instance-information --query \
  'InstanceInformationList[].{Id:InstanceId,Ping:PingStatus,Platform:PlatformName,Name:ComputerName}'
