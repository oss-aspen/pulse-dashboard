#!/bin/sh
# Dev container entrypoint.
#  - pulse-backend: syncs node_modules with package-lock.json, then (re)creates
#    relative @org-pulse/core symlinks so they work in the container AND on the host.
#  - pulse-frontend (SKIP_INSTALL=1): waits for the backend to finish the install.
set -eu

cd /app
CORE=node_modules/@org-pulse/core
HASH_FILE=node_modules/.lock-hash
want=$(sha256sum package-lock.json | cut -d' ' -f1)

if [ "${SKIP_INSTALL:-}" = "1" ]; then
  i=0
  while [ "$(cat "$HASH_FILE" 2>/dev/null || true)" != "$want" ] || [ ! -d "$CORE" ]; do
    i=$((i + 1))
    if [ "$i" -gt 120 ]; then
      echo "[dev-entrypoint] timed out waiting for pulse-backend to install dependencies" >&2
      exit 1
    fi
    sleep 1
  done
else
  have=$(cat "$HASH_FILE" 2>/dev/null || true)
  if [ "$have" != "$want" ] || [ ! -d "$CORE" ]; then
    echo "[dev-entrypoint] installing dependencies (npm ci)..."
    # node_modules is a volume mount point and cannot be removed itself; empty it instead.
    find node_modules -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
    npm ci --ignore-scripts
    echo "$want" > "$HASH_FILE"
  fi

  # link <relative-target> <path>: replaces symlinks (incl. dangling host ones);
  # never touches a real directory.
  link() {
    if [ -e "$2" ] && [ ! -L "$2" ]; then
      echo "[dev-entrypoint] WARN: $2 is a real path, not linking" >&2
      return 0
    fi
    ln -sfn "$1" "$2"
  }

  mkdir -p modules shared
  link "$CORE/src" src
  for d in "$CORE"/modules/*/; do
    [ -d "$d" ] || continue
    m=$(basename "$d")
    link "../$CORE/modules/$m" "modules/$m"
  done
  for s in server client; do
    link "../$CORE/shared/$s" "shared/$s"
  done

  if [ -f "$CORE/index.html" ] \
     && { [ ! -f index.html ] || grep -q '<!-- @org-pulse/core -->' index.html; }; then
    cmp -s "$CORE/index.html" index.html 2>/dev/null || cp "$CORE/index.html" index.html
  fi

  # Enable the upstream-pulse module up front when the upstream compose profile
  # is active: it defaults to disabled and enabling later requires a restart.
  # Writes go through core's storage abstraction; only seeds when the key is
  # absent, so a manual disable via the UI is respected.
  case ",${COMPOSE_PROFILES:-}," in
    *,upstream,*)
      node -e '
        const storage = require("./shared/server/storage");
        storage.initStorage({ dataDir: "data" });
        (async () => {
          const state = (await storage.readFromStorage("modules-state.json")) || {};
          if (!Object.prototype.hasOwnProperty.call(state, "upstream-pulse")) {
            state["upstream-pulse"] = true;
            await storage.writeToStorage("modules-state.json", state);
            console.log("[dev-entrypoint] upstream profile active: enabled upstream-pulse module");
          }
        })().catch((err) => {
          console.error("[dev-entrypoint] failed to enable upstream-pulse:", err.message);
          process.exit(1);
        });
      '
      ;;
  esac
fi

# Bind-mount file events don't propagate on macOS + Podman: poll instead of node --watch.
if [ "${DEV_POLLING:-}" = "true" ] && [ "$*" = "node --watch server/index.js" ]; then
  set -- node deploy/dev-watch.js
fi

exec "$@"
