#!/usr/bin/env bash
set -euo pipefail

# Find the project folder relative to this script.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_DIR="/opt/parcelpath"
ENV_DIR="/etc/parcelpath"
ENV_FILE="$ENV_DIR/parcelpath.env"

APP_USER="parcelpath"
DB_NAME="parcelpath"
DB_USER="parcelpath"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

fail() {
    log "ERROR: $*"
    exit 1
}

# Administrator access is required for server setup.
if [[ "$EUID" -ne 0 ]]; then
    fail "Run this script on the Ubuntu server using sudo."
fi

# Confirm the required operating system.
if [[ ! -r /etc/os-release ]]; then
    fail "Cannot identify the operating system."
fi

source /etc/os-release

if [[ "$ID" != "ubuntu" || "$VERSION_ID" != "24.04" ]]; then
    fail "This project requires Ubuntu 24.04."
fi

# Confirm the configuration files are present.
for config in \
    "$PROJECT_DIR/infra/systemd/parcelpath-api.service" \
    "$PROJECT_DIR/infra/nginx/parcelpath.conf"
do
    [[ -f "$config" ]] || fail "Missing configuration: $config"
done

log "Preflight checks passed."

# Install the tools and services required by ParcelPath.
log "Installing server packages..."

export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y \
    ca-certificates \
    curl \
    gnupg \
    openssl \
    nginx \
    postgresql \
    redis-server \
    python3

# Install the Node.js version required by the application.
log "Installing Node.js 26..."

node_setup="$(mktemp)"
curl -fsSL https://deb.nodesource.com/setup_26.x -o "$node_setup"
bash "$node_setup"
rm -f "$node_setup"

apt-get install -y nodejs

# Confirm the installed Node.js major version.
node_major="$(node -p 'process.versions.node.split(".")[0]')"

if [[ "$node_major" != "26" ]]; then
    fail "Expected Node.js 26, but found $(node --version)."
fi

log "Server packages installed. Node.js: $(node --version)"

# Create separate accounts for running and deploying the application.
log "Creating application and deployment accounts..."

DEPLOY_USER="deployer"

if ! id "$APP_USER" >/dev/null 2>&1; then
    useradd --system --user-group \
        --home-dir "$APP_DIR" \
        --no-create-home \
        --shell /usr/sbin/nologin \
        "$APP_USER"
fi

if ! id "$DEPLOY_USER" >/dev/null 2>&1; then
    useradd --create-home --user-group \
        --shell /bin/bash \
        "$DEPLOY_USER"
fi

# Deployment files are managed by the deployment account.
install -d -m 755 -o "$DEPLOY_USER" -g "$DEPLOY_USER" \
    "$APP_DIR" \
    "$APP_DIR/releases"

# Production settings are accessible only to root and the app group.
install -d -m 750 -o root -g "$APP_USER" "$ENV_DIR"

# Prepare the deployment account's SSH directory.
install -d -m 700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" \
    "/home/$DEPLOY_USER/.ssh"

# Start the supporting services and enable them at boot.
log "Starting PostgreSQL, Redis and nginx..."

systemctl enable --now postgresql
systemctl enable --now redis-server
systemctl enable --now nginx

log "Accounts, folders and supporting services prepared."

# Create production settings only if they do not already exist.
log "Preparing protected application settings..."

if [[ ! -f "$ENV_FILE" ]]; then
    DB_PASSWORD="$(openssl rand -hex 24)"
    STAFF_API_KEY="$(openssl rand -hex 24)"

    previous_umask="$(umask)"
    umask 077

    cat > "$ENV_FILE" <<SETTINGS
NODE_ENV=production
HOST=127.0.0.1
PORT=3000
DATABASE_URL=postgres://${DB_USER}:${DB_PASSWORD}@127.0.0.1:5432/${DB_NAME}
REDIS_URL=redis://127.0.0.1:6379/0
CACHE_TTL_SECONDS=300
STAFF_API_KEY=${STAFF_API_KEY}
TRUST_PROXY=1
RATE_LIMIT_MAX=10
CORS_ORIGIN=
APP_VERSION=initial
SETTINGS

    umask "$previous_umask"
    log "Created production settings."
else
    log "Keeping existing production settings."
fi

chown root:"$APP_USER" "$ENV_FILE"
chmod 640 "$ENV_FILE"

# Read the database password from the protected settings.
log "Preparing the PostgreSQL database..."

PARCELPATH_DB_PASSWORD="$(python3 - "$ENV_FILE" <<'PY'
import sys
from urllib.parse import urlparse

with open(sys.argv[1]) as settings:
    for line in settings:
        if line.startswith("DATABASE_URL="):
            password = urlparse(line.strip().split("=", 1)[1]).password
            if not password:
                raise SystemExit("Database password is missing.")
            print(password)
            break
    else:
        raise SystemExit("DATABASE_URL is missing.")
PY
)"

[[ -n "$PARCELPATH_DB_PASSWORD" ]] || fail "Cannot read database password."
export PARCELPATH_DB_PASSWORD

# Create the login and database if missing; keep the password in sync.
runuser -u postgres -- psql -X -v ON_ERROR_STOP=1 <<'SQL'
\getenv db_password PARCELPATH_DB_PASSWORD

SELECT 'CREATE ROLE parcelpath LOGIN'
WHERE NOT EXISTS (
    SELECT FROM pg_roles WHERE rolname = 'parcelpath'
)
\gexec

SELECT format(
    'ALTER ROLE parcelpath WITH LOGIN PASSWORD %L',
    :'db_password'
)
\gexec

SELECT 'CREATE DATABASE parcelpath OWNER parcelpath'
WHERE NOT EXISTS (
    SELECT FROM pg_database WHERE datname = 'parcelpath'
)
\gexec
SQL

unset PARCELPATH_DB_PASSWORD

log "PostgreSQL database and login prepared."

# Install the API service definition.
install -m 644 \
    "$PROJECT_DIR/infra/systemd/parcelpath-api.service" \
    /etc/systemd/system/parcelpath-api.service

systemctl daemon-reload
systemctl enable parcelpath-api

# Install and enable the ParcelPath website configuration.
install -m 644 \
    "$PROJECT_DIR/infra/nginx/parcelpath.conf" \
    /etc/nginx/sites-available/parcelpath

ln -sfn /etc/nginx/sites-available/parcelpath \
    /etc/nginx/sites-enabled/parcelpath

# Replace the default nginx welcome site.
rm -f /etc/nginx/sites-enabled/default

nginx -t
systemctl reload nginx

log "Nginx and API service configuration installed."

# Confirm the required database and cache versions.
psql --version | grep -q 'PostgreSQL) 16\.' \
    || fail "PostgreSQL 16 is required."

redis-server --version | grep -q 'v=7\.' \
    || fail "Redis 7 is required."

# Confirm supporting services are running.
for service in postgresql redis-server nginx; do
    systemctl is-active --quiet "$service" \
        || fail "$service is not running."
done

log "Server setup complete. Ready for the first application deployment."

# Validate and install restricted deployment permissions.
visudo -cf "$PROJECT_DIR/infra/sudoers/parcelpath-deploy"

install -o root -g root -m 440 \
    "$PROJECT_DIR/infra/sudoers/parcelpath-deploy" \
    /etc/sudoers.d/parcelpath-deploy

log "Restricted deployment permissions installed."

# Install the database helper as a root-owned executable.
install -o root -g root -m 755 \
    "$PROJECT_DIR/infra/bin/parcelpath-db-task" \
    /usr/local/bin/parcelpath-db-task
