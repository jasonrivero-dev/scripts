# shellcheck shell=bash
# Service-user AWS config setup & SSO login/logout.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/aws.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

# AWS calls of the product run as the service user, with its own home and credentials; the shell's AWS keys are unset.
service_aws() { as_service env "${UNSET_ARGS[@]}" HOME="$NOVARC_HOME" aws "$@"; }

aws_logged_in() { service_aws sts get-caller-identity --profile "$1" --query Account --output text >/dev/null 2>&1; }

aws_login_all() { # device-code login as the service user for each profile whose token is missing or expired
  local p profiles rc=0
  service_user_exists || { error "aws: user $SERVICE_USER does not exist yet (the package creates it)"; return 1; }
  profiles="$(sync_profiles)" || { error "cannot read the AWS profiles from $CATALOG_REPO/$SYNC_CONFIG"; return 1; }
  for p in $profiles; do
    if aws_logged_in "$p"; then log "aws $p: already logged in as $SERVICE_USER"; continue; fi
    log "aws $p: $SERVICE_USER is not logged in; confirm the code shown below in your browser"
    service_aws sso login --use-device-code --no-browser --profile "$p" >&2
    if aws_logged_in "$p"; then log "aws $p: logged in as $SERVICE_USER"; else error "aws $p: login failed"; rc=1; fi
  done
  return $rc
}

owner_block() { # header -> the block of that header in the owner's AWS config, trailing blank lines removed
  awk -v h="$1" '/^\[/ { p = ($0 == h) } p { buf[++n] = $0 } END { while (n > 0 && buf[n] == "") n--; for (i = 1; i <= n; i++) print buf[i] }' "$OWNER_AWS_CONFIG"
}

desired_aws_config() { # prints the novarc config: the SSO session and one block per profile, copied from the owner's config
  local h b p first=1 profiles
  profiles="$(sync_profiles)" || return 1
  for h in "[sso-session $SSO_SESSION]" $(for p in $profiles; do printf '%s\n' "[profile $p]"; done | tr ' ' '#'); do
    h="${h//#/ }"
    b="$(owner_block "$h")"
    [ -n "$b" ] || { error "aws: $h is not in $OWNER_AWS_CONFIG (run novhub-local-stack/aws-profiles-setup.sh first)" >&2; return 1; }
    [ "$first" -eq 1 ] || printf '\n'
    first=0; printf '%s\n' "$b"
  done
}

step_aws_setup() { # creates only NOVARC_HOME/NOVARC_AWS_DIR and its config; nothing else in NOVARC_HOME is touched
  local dir="$NOVARC_HOME/$NOVARC_AWS_DIR" cfg st m own want have rc=0 me
  me="$(id -un)"
  service_user_exists || { warn "aws: user $SERVICE_USER does not exist yet (the package creates it): credentials setup and login are deferred"; return 0; }
  prv_test -d "$NOVARC_HOME" || { error "aws: $NOVARC_HOME does not exist; it is not created by this script"; return 1; }
  st="$(prv_stat "$NOVARC_HOME")"; m="${st%% *}"; own="${st#* }"
  if trav_ok "$m" "${own%%:*}" "${own##*:}" service; then log "aws: $SERVICE_USER can traverse $NOVARC_HOME ($st)"
  else error "aws: $SERVICE_USER cannot traverse $NOVARC_HOME ($st); not changed by this script"; rc=1; fi
  if trav_ok "$m" "${own%%:*}" "${own##*:}" member; then log "aws: $me can traverse $NOVARC_HOME through the group"
  else error "aws: $me cannot traverse $NOVARC_HOME ($st); not changed by this script"; rc=1; fi
  [ "$rc" -eq 0 ] || return 1
  want="$(desired_aws_config)" || return 1
  if prv_test -L "$dir"; then error "aws: refusing: $dir is a symbolic link"; return 1; fi
  if prv_test -d "$dir"; then log "aws: $dir: already exists"
  else
    prv install -d -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m "$AWS_DIR_MODE" "$dir" || { error "aws: cannot create $dir"; return 1; }
    log "aws: $dir: created ($SERVICE_USER:$SERVICE_GROUP, mode $AWS_DIR_MODE)"
  fi
  cfg="$dir/config"
  have=""; prv_test -f "$cfg" && have="$(prv_read "$cfg")"
  if [ "$have" = "$want" ]; then log "aws: $cfg: already has the profiles"
  else
    private_tmp || return 1
    printf '%s\n' "$want" >"$PRIVATE_TMP"
    [ -z "$have" ] || prv install -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m "$AWS_FILE_MODE" "$cfg" "$cfg.bak-$(date -u +%Y%m%d%H%M%S)"
    prv install -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m "$AWS_FILE_MODE" "$PRIVATE_TMP" "$cfg" || { error "aws: cannot write $cfg"; return 1; }
    log "aws: $cfg: created ($(printf '%s\n' "$want" | grep -c '^\[') blocks copied from $OWNER_AWS_CONFIG)"
  fi
  access_item "aws directory" "$dir" "$AWS_DIR_MODE" "$SERVICE_USER" || rc=1
  access_item "aws config" "$cfg" "$AWS_FILE_MODE" "$SERVICE_USER" || rc=1
  return $rc
}

ensure_service_aws() { step_sync_profiles && step_aws_setup && { ! service_user_exists || aws_login_all; }; }

cmd_aws() { ensure_service_aws; }

cmd_logout() { # aws sso logout removes the cached tokens and credentials of every profile, not of one
  local p profiles any=0
  [ "$#" -eq 0 ] || { error "logout takes no options"; return 2; }
  need_repo || return 1
  service_user_exists || { log "logout: user $SERVICE_USER does not exist yet: nothing to log out"; return 0; }
  profiles="$(sync_profiles)" || { error "cannot read the AWS profiles from $CATALOG_REPO/$SYNC_CONFIG"; return 1; }
  for p in $profiles; do aws_logged_in "$p" && any=1; done
  if [ "$any" -eq 0 ]; then log "logout: $SERVICE_USER: already logged out of every profile"; return 0; fi
  service_aws sso logout || { error "logout: aws sso logout failed"; return 1; }
  for p in $profiles; do aws_logged_in "$p" && { error "logout: $p is still logged in"; return 1; }; done
  log "logout: $SERVICE_USER: logged out of every profile ($(printf '%s' "$profiles" | tr '\n' ' ')) (created); ./$PROG_NAME aws logs in again"
}