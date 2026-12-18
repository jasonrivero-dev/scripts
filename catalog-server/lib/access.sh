# shellcheck shell=bash
# Permissions, group membership, directory traversal & ACL checks.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/access.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

trav_ok() { # mode owner group who(service|member): can the account traverse a directory with this mode and ownership
  local m="$1" ou="$2" og="$3" who="$4" u g o
  u="${m: -3:1}"; g="${m: -2:1}"; o="${m: -1:1}"
  (( o & 1 )) && return 0
  [ "$og" = "$SERVICE_GROUP" ] && (( g & 1 )) && return 0
  [ "$who" = service ] && [ "$ou" = "$SERVICE_USER" ] && (( u & 1 )) && return 0
  [ "$who" = member ] && [ "$ou" = "$(id -un)" ] && (( u & 1 )) && return 0
  return 1
}

access_item() { # label path expected-mode [owner]; reports owner, group, mode and ACLs of a path
  local label="$1" path="$2" want="$3" owner="${4:-root}" st acl eff rc=0
  prv_test -e "$path" || { warn "access: $label $path: missing"; return 1; }
  st="$(prv_stat "$path")"
  if [ "$st" = "$want $owner:$SERVICE_GROUP" ]; then log "access: $label: already $owner:$SERVICE_GROUP mode $want"
  else warn "access: $label: is $st, expected $want $owner:$SERVICE_GROUP (not changed by this script)"; rc=1; fi
  command -v getfacl >/dev/null 2>&1 || { warn "access: getfacl missing (acl package; install-prerequisites.sh installs it)"; return 1; }
  acl="$(prv getfacl -p "$path" 2>/dev/null)" || { warn "access: cannot read the ACL of $path"; return 1; }
  if printf '%s\n' "$acl" | grep -qE '^(mask|default:|user:[^:]|group:[^:])'; then
    eff="$(printf '%s\n' "$acl" | grep -E '^group::' | head -1)"
    warn "access: $label: extended ACL present ($(printf '%s\n' "$acl" | grep -E '^(mask|default:|user:[^:]|group:[^:])' | tr '\n' ' '))"
    case "$eff" in *"#effective:"*) case "${eff##*#effective:}" in r*) ;; *) warn "access: $label: the ACL mask removes group read"; rc=1 ;; esac ;; esac
  else log "access: $label: no extended ACL"; fi
  return $rc
}

step_novarc_access() {
  local me members rc=0 session
  me="$(id -un)"
  if getent passwd "$SERVICE_USER" >/dev/null 2>&1; then log "access: user $SERVICE_USER: already exists"
  else log "access: user $SERVICE_USER: not yet (the package creates it)"; fi
  if getent group "$SERVICE_GROUP" >/dev/null 2>&1; then log "access: group $SERVICE_GROUP: already exists"
  else error "access: group $SERVICE_GROUP is missing (setup-database.sh creates it)"; return 1; fi
  if [ "$(id -u)" -ne 0 ]; then
    members="$(getent group "$SERVICE_GROUP" | cut -d: -f4)"
    case ",$members," in
      *",$me,"*) log "access: $me: already a member of $SERVICE_GROUP" ;;
      *) prv usermod -aG "$SERVICE_GROUP" "$me" || { error "access: cannot add $me to $SERVICE_GROUP"; return 1; }
         log "access: $me: added to $SERVICE_GROUP (created)" ;;
    esac
    session=" $(id -nG) "
    case "$session" in
      *" $SERVICE_GROUP "*) log "access: $me: $SERVICE_GROUP is active in this session" ;;
      *) warn "access: $me: member, new login needed for the group to apply in this session (files are read through sudo until then)" ;;
    esac
  fi
  access_item "directory" "$CONF_DIR" "$CONF_DIR_MODE" || rc=1
  access_item "secrets file" "$SECRETS_FILE" "$FILE_MODE" || rc=1
  access_item "env file" "$ENV_FILE" "$FILE_MODE" || rc=1
  return $rc
}

cmd_access() { step_novarc_access; }