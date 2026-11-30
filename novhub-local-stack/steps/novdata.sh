NOVDATA_CONTAINER="novdata-pg"
NOVDATA_PG_PORT=5432
NOVDATA_PG_BIND_ADDR="127.0.0.1"
NOVDATA_PG_READY_TIMEOUT_S=60
HOST_PG_SERVICE="postgresql"
NOVDATA_STARTED_CONTAINER=0
NOVDATA_STARTED_APP=0
NOVDATA_UDP_PORT=8000
NOVDATA_REPO="${NOVDATA_REPO:-$HOME/dev/NovData}"
NOVDATA_LOG_DIR="$STATE_DIR/novdata-logs"
NOVDATA_REPLICATION_EXPECTED_ROWS=10

_novdata_verify() {
  docker exec "$NOVDATA_CONTAINER" psql -U postgres -d swrdb -c \
    "SELECT id, name, customer, location FROM robot;"

  local total
  total="$(docker exec "$NOVDATA_CONTAINER" psql -U postgres -d swrdb -tAc \
    "SELECT count(*) FROM replication_config;" | tr -d '[:space:]')"
  if [ "$total" = "$NOVDATA_REPLICATION_EXPECTED_ROWS" ]; then
    log "ok: replication_config has $total rows"
  else
    warn "replication_config has $total rows, expected $NOVDATA_REPLICATION_EXPECTED_ROWS"
  fi
}

novdata_check() {
  if ! container_running "$NOVDATA_CONTAINER"; then
    warn "not running: $NOVDATA_CONTAINER"
    return 1
  fi
  log "already running: $NOVDATA_CONTAINER"

  if ! listening "$NOVDATA_UDP_PORT"; then
    warn "not running: NovData (nothing listens on UDP $NOVDATA_UDP_PORT)"
    return 1
  fi
  log "already running: NovData (UDP $NOVDATA_UDP_PORT)"

  _novdata_verify
  return 0
}

# Reports who holds NOVDATA_PG_PORT and how to stop it. Never kills or reuses it.
_novdata_report_port_taken() {
  local holder stop_hint container pid cluster ver name
  container="$(docker ps --filter "publish=${NOVDATA_PG_PORT}" --format '{{.Names}}' | head -1)"
  pid="$(listener_pid_info "$NOVDATA_PG_BIND_ADDR" "$NOVDATA_PG_PORT")"
  cluster="$(pg_lsclusters -h 2>/dev/null | awk -v p="$NOVDATA_PG_PORT" '$3 == p && $4 == "online" {print $1, $2; exit}')"
  if [ -n "$container" ]; then
    holder="docker container $container"
    stop_hint="docker stop $container"
  elif [ -n "$pid" ]; then
    holder="pid $pid ($(ps -p "$pid" -o comm= 2>/dev/null))"
    stop_hint="kill $pid"
  elif [ -n "$cluster" ]; then
    read -r ver name <<<"$cluster"
    holder="the host PostgreSQL cluster $ver/$name (online on port $NOVDATA_PG_PORT per pg_lsclusters)"
    stop_hint="sudo systemctl stop ${HOST_PG_SERVICE}@${ver}-${name}   (add: sudo systemctl disable $HOST_PG_SERVICE  to keep it off after a reboot)"
  elif systemctl is-active --quiet "$HOST_PG_SERVICE" 2>/dev/null; then
    holder="possibly the host $HOST_PG_SERVICE service (active, but not confirmed to be on port $NOVDATA_PG_PORT)"
    stop_hint="sudo systemctl stop $HOST_PG_SERVICE"
  else
    holder="an unidentified process (its owner is not visible without root)"
    stop_hint="run 'sudo ss -ltnp' to find it, then stop it"
  fi
  error "${NOVDATA_PG_BIND_ADDR}:${NOVDATA_PG_PORT} is already in use by $holder"
  warn "not our instance: ours is the container $NOVDATA_CONTAINER, which is not running"
  warn "not reusing it: NovData setup would create roles and the database swrdb inside it"
  warn "to free the port: $stop_hint"
  warn "then re-run: ./novdata.sh start"
}

_novdata_require_port_free() {
  container_running "$NOVDATA_CONTAINER" && return 0
  listening_on_address "$NOVDATA_PG_BIND_ADDR" "$NOVDATA_PG_PORT" || return 0
  _novdata_report_port_taken
  return 1
}

_novdata_wait_pg_ready() {
  local waited=0
  until docker exec "$NOVDATA_CONTAINER" pg_isready -q 2>/dev/null; do
    if ! container_running "$NOVDATA_CONTAINER"; then
      error "FAILED: $NOVDATA_CONTAINER exited before accepting connections (see: docker logs $NOVDATA_CONTAINER)"
      return 1
    fi
    if [ "$waited" -ge "$NOVDATA_PG_READY_TIMEOUT_S" ]; then
      error "FAILED: $NOVDATA_CONTAINER not ready after ${NOVDATA_PG_READY_TIMEOUT_S}s (see: docker logs $NOVDATA_CONTAINER)"
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

# Stops only what this run started, so an aborted or failed start leaves nothing half-up.
_novdata_cleanup() {
  trap - EXIT INT TERM
  if [ "$NOVDATA_STARTED_APP" = 1 ]; then
    stop_background novdata
  fi
  if [ "$NOVDATA_STARTED_CONTAINER" = 1 ] && container_running "$NOVDATA_CONTAINER"; then
    warn "start did not complete: stopping $NOVDATA_CONTAINER started by this run"
    docker stop "$NOVDATA_CONTAINER" >/dev/null || true
  fi
  NOVDATA_STARTED_APP=0
  NOVDATA_STARTED_CONTAINER=0
}

novdata_up() {
  local rc=0
  trap _novdata_cleanup EXIT
  trap '_novdata_cleanup; exit 130' INT
  trap '_novdata_cleanup; exit 143' TERM
  _novdata_up_steps || rc=$?
  if [ "$rc" -ne 0 ]; then
    _novdata_cleanup
  fi
  trap - EXIT INT TERM
  NOVDATA_STARTED_APP=0
  NOVDATA_STARTED_CONTAINER=0
  return "$rc"
}

_novdata_up_steps() {
  _novdata_require_port_free || return 1

  if have_container "$NOVDATA_CONTAINER"; then
    if ! container_running "$NOVDATA_CONTAINER"; then
      docker start "$NOVDATA_CONTAINER" >/dev/null || { error "could not start $NOVDATA_CONTAINER"; return 1; }
      NOVDATA_STARTED_CONTAINER=1
      log "started: $NOVDATA_CONTAINER"
    else
      log "already running: $NOVDATA_CONTAINER"
    fi
  else
    prompt_secret POSTGRES_PASSWORD "Postgres superuser password for $NOVDATA_CONTAINER (new container)"
    docker run -d --name "$NOVDATA_CONTAINER" -p "${NOVDATA_PG_BIND_ADDR}:${NOVDATA_PG_PORT}:5432" \
      -e POSTGRES_USER=postgres -e POSTGRES_PASSWORD -e POSTGRES_DB=swrdb \
      postgres:11-alpine >/dev/null || { error "could not create $NOVDATA_CONTAINER"; return 1; }
    NOVDATA_STARTED_CONTAINER=1
    log "created: $NOVDATA_CONTAINER"
  fi

  _novdata_wait_pg_ready || return 1

  local role_count
  role_count="$(docker exec "$NOVDATA_CONTAINER" psql -U postgres -tAc \
    "SELECT count(*) FROM pg_roles WHERE rolname IN ('novdata','noveye')" | tr -d '[:space:]')" \
    || { error "could not query roles in $NOVDATA_CONTAINER"; return 1; }
  if [ "$role_count" = "2" ]; then
    log "already created: roles novdata and noveye"
  else
    log "running initial-roles.sql (a 'database \"swrdb\" already exists' error below is expected and harmless - the container already created it; roles still get created)"
    docker exec -i "$NOVDATA_CONTAINER" psql -U postgres -f - < "$NOVDATA_REPO/res/initial-roles.sql" >/dev/null \
      || { error "initial-roles.sql failed in $NOVDATA_CONTAINER"; return 1; }
    log "created: roles novdata and noveye"
  fi

  read_identity
  mkdir -p "$NOVDATA_LOG_DIR"
  read_novdata_db_key
  export SWR_REPL_FILE_SRC_PATH="$NOVDATA_LOG_DIR"

  is_running novdata || NOVDATA_STARTED_APP=1
  start_background novdata bash -c "cd \"$NOVDATA_REPO\" && exec dotnet run --project NovData"

  wait_for_port novdata "$NOVDATA_UDP_PORT" || return 1
  log "ok: UDP $NOVDATA_UDP_PORT listening"

  _novdata_verify
  return 0
}

novdata_down() {
  stop_background novdata
  if container_running "$NOVDATA_CONTAINER"; then
    docker stop "$NOVDATA_CONTAINER" >/dev/null
    log "stopped: $NOVDATA_CONTAINER"
  else
    log "already stopped: $NOVDATA_CONTAINER"
  fi
  return 0
}
