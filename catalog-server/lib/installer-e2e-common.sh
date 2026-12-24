# shellcheck shell=bash
# Shared by installer-preflight.sh and installer-e2e.sh: the host script's settings and helpers, the test settings, the selected host.

source "$SCRIPT_DIR/catalog-host.sh"

E2E_CONF="$SCRIPT_DIR/installer-e2e.conf"
E2E_KEYS=(ALLOWED_ENVS REQUIRED_OS_ID REQUIRED_OS_VERSION PROBE_PATH PROBE_BODY STATUS_UNAUTHORIZED STATUS_OK CODE_USAGE CODE_AWS BAD_PROFILE
  JWT_INSTALLED DATA_MARKER PRIVATE_KEY_HEADER SERVER_WAIT_SECONDS SERVER_POLL_SECONDS FOLLOW_SECONDS LOG_LINES WORK_PREFIX)
E2E_ENV_ARG=""

e2e_env_option() { # $1 = value after --env
  [ -n "${1:-}" ] || { error "--env needs a name"; exit 2; }
  E2E_ENV_ARG="$1"
}

e2e_load() { # settings, selected host, role ARNs; refuses an environment that is not in ALLOWED_ENVS
  load_conf
  read_keys "$API_CONF" PRIVATE_KEY TOKEN_FILE API_BIND KEY_BITS SERVER_UNIT
  read_keys "$E2E_CONF" "${E2E_KEYS[@]}"
  ENV_NAME="${E2E_ENV_ARG:-$DEFAULT_ENV}"; select_env
  case " $ALLOWED_ENVS " in *" $ENV_NAME "*) ;; *) error "env $ENV_NAME is not in ALLOWED_ENVS of $(basename "$E2E_CONF"): the test wipes the host"; return 1 ;; esac
  validate_host installer-e2e && validate_profiles installer-e2e
}
