# shellcheck shell=sh

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd) || exit 1
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd) || exit 1
cd "$repo_root" || exit 1

. "$script_dir/dev-env.sh"

# Resolve an environment variable the way Compose does: shell environment first,
# then the repo-root .env file. Keys passed here are fixed, alphanumeric names.
env_value() {
  env_value_key=$1
  if printenv "$env_value_key" >/dev/null 2>&1; then
    printenv "$env_value_key"
  else
    envval "$env_value_key"
  fi
}

collectoss_url() {
  collectoss_url_value=$(env_value COLLECTOSS_DATABASE_URL)
  if [ -n "$collectoss_url_value" ]; then
    printf '%s\n' "$collectoss_url_value"
    return 0
  fi

  collectoss_url_user=$(env_value AUGUR_USERNAME)
  collectoss_url_password=$(env_value AUGUR_PASSWORD)
  if [ -z "$collectoss_url_user" ] || [ -z "$collectoss_url_password" ]; then
    printf '\n'
    return 0
  fi

  collectoss_url_host=$(env_value AUGUR_HOST)
  collectoss_url_port=$(env_value AUGUR_PORT)
  collectoss_url_database=$(env_value AUGUR_DATABASE)
  printf 'postgresql://%s:%s@%s:%s/%s\n' \
    "$collectoss_url_user" \
    "$collectoss_url_password" \
    "${collectoss_url_host:-host.containers.internal}" \
    "${collectoss_url_port:-5411}" \
    "${collectoss_url_database:-augur}"
}

collectoss_schema() {
  collectoss_schema_value=$(env_value COLLECTOSS_SCHEMA)
  if [ -z "$collectoss_schema_value" ]; then
    collectoss_schema_value=$(env_value AUGUR_SCHEMA)
  fi
  printf '%s\n' "${collectoss_schema_value:-data}"
}

collectoss_reachable() {
  collectoss_probe_runtime=$1
  collectoss_probe_url=$2
  COLLECTOSS_DATABASE_URL="$collectoss_probe_url" "$collectoss_probe_runtime" run --rm \
    --add-host=host.docker.internal:host-gateway \
    --add-host=host.containers.internal:host-gateway \
    -e COLLECTOSS_DATABASE_URL \
    postgres:16-alpine sh -c 'pg_isready -d "$COLLECTOSS_DATABASE_URL"' >/dev/null 2>&1
}

print_config_error() {
  echo "ERROR: CollectOSS is the default contribution data source for the upstream profile, but its database is not configured." >&2
  echo "Set COLLECTOSS_DATABASE_URL or AUGUR_USERNAME/AUGUR_PASSWORD in .env (see .env.example), or use make dev-up-core / make dev-up-demo." >&2
}

print_placeholder_error() {
  echo "ERROR: CollectOSS configuration still contains a placeholder ('<')." >&2
  echo "Replace the placeholders in .env (see .env.example), or use make dev-up-core / make dev-up-demo." >&2
}

preflight() {
  preflight_profiles=$(env_value COMPOSE_PROFILES)
  case ",$preflight_profiles," in
    *,upstream,*) ;;
    *) return 0 ;;
  esac

  preflight_data_source=$(env_value DEFAULT_DATA_SOURCE)
  preflight_data_source=${preflight_data_source:-collectoss}
  [ "$preflight_data_source" = collectoss ] || return 0

  preflight_url=$(collectoss_url)
  if [ -z "$preflight_url" ]; then
    print_config_error
    exit 1
  fi
  if printf '%s' "$preflight_url" | grep -q '<'; then
    print_placeholder_error
    exit 1
  fi

  preflight_runtime=${CONTAINER_RUNTIME:?CONTAINER_RUNTIME must be set (run via make)}
  if collectoss_reachable "$preflight_runtime" "$preflight_url"; then
    echo "CollectOSS DB reachable"
  else
    echo "CollectOSS DB not reachable — is your SSH tunnel to port 5411 up?" >&2
  fi
}

check() {
  if [ ! -f .env ]; then
    echo "ERROR: copy .env.example to .env and configure CollectOSS first" >&2
    exit 1
  fi

  check_url=$(collectoss_url)
  check_schema=$(collectoss_schema)
  if [ -z "$check_url" ]; then
    echo "ERROR: set COLLECTOSS_DATABASE_URL or AUGUR_USERNAME/AUGUR_PASSWORD in .env" >&2
    exit 1
  fi
  if printf '%s' "$check_url" | grep -q '<'; then
    echo "ERROR: replace the CollectOSS placeholders in .env first" >&2
    exit 1
  fi
  if ! printf '%s' "$check_schema" | grep -Eq '^[a-z_][a-z0-9_]*$'; then
    echo "ERROR: COLLECTOSS_SCHEMA must match ^[a-z_][a-z0-9_]*$" >&2
    exit 1
  fi

  check_runtime=${CONTAINER_RUNTIME:?CONTAINER_RUNTIME must be set (run via make)}
  COLLECTOSS_DATABASE_URL="$check_url" COLLECTOSS_SCHEMA="$check_schema" \
    "$check_runtime" run --rm \
    --add-host=host.docker.internal:host-gateway \
    --add-host=host.containers.internal:host-gateway \
    -e COLLECTOSS_DATABASE_URL \
    -e COLLECTOSS_SCHEMA \
    postgres:16-alpine sh -c '
      set -e
      pg_isready -d "$COLLECTOSS_DATABASE_URL"
      PGOPTIONS="-c default_transaction_read_only=on" \
        psql -d "$COLLECTOSS_DATABASE_URL" -c "SELECT count(*) AS repo_count FROM ${COLLECTOSS_SCHEMA}.repo;"
    '
}

case ${1:-} in
  preflight) preflight ;;
  check) check ;;
  *)
    echo "usage: sh scripts/dev-collectoss.sh {preflight|check} (run via make dev-up / make dev-check-collectoss)" >&2
    exit 2
    ;;
esac
