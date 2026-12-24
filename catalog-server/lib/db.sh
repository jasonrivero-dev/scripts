# shellcheck shell=bash
# Database URL resolution & sqlx migrations.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/db.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

db_url() { env_get "$ENV_FILE" "$ENV_KEY"; }

test_url() { # the URL with DB_TEST_NAME swapped in; fails when no test database is configured
  local url head query=""
  [ -n "$DB_TEST_NAME" ] || return 1
  url="$(db_url)" || return 1
  head="${url%%\?*}"
  [ "$head" = "$url" ] || query="?${url#*\?}"
  printf '%s/%s%s' "${head%/*}" "$DB_TEST_NAME" "$query"
}

api_test_url() { # the test URL with the login of the read-only role (created by the installer); fails when that role has no stored password
  local url pw
  [ -n "$API_ROLE" ] && [ -n "$API_SECRETS_FILE" ] && url="$(test_url)" || return 1
  pw="$(env_get "$API_SECRETS_FILE" CATALOG_API_PASSWORD)" || return 1
  printf '%s://%s:%s@%s' "${url%%://*}" "$API_ROLE" "$pw" "${url#*@}"
}

migrations_pending() { # prints the number of pending migrations
  local url out
  url="$(db_url)" || { error "$ENV_KEY is not set in $ENV_FILE: run ./local-install.sh" >&2; return 1; }
  out="$(cd "$CATALOG_REPO" && DATABASE_URL="$url" clean_env sqlx migrate info --source "$MIGRATIONS_DIR" 2>&1)" \
    || { error "cannot read the migration state (is PostgreSQL running and the login valid?)" >&2; return 1; }
  printf '%s\n' "$out" | grep -c 'pending'
  return 0
}

step_migrations() {
  local pending total url
  pending="$(migrations_pending)" || return 1
  if [ "$pending" -eq 0 ]; then log "migrations: already applied"; return 0; fi
  url="$(db_url)"
  (cd "$CATALOG_REPO" && DATABASE_URL="$url" clean_env sqlx migrate run --source "$MIGRATIONS_DIR" >/dev/null 2>&1) \
    || { error "sqlx migrate run failed"; return 1; }
  pending="$(migrations_pending)" || return 1
  [ "$pending" -eq 0 ] && log "migrations: applied (created)" || { error "migrations: $pending still pending"; return 1; }
}

cmd_migrate() { need_repo || return 1; step_migrations; }