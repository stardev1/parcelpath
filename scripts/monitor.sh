#!/usr/bin/env bash
# Exit 0 when all checks pass; exit 1 if any check or log write fails.
set -uo pipefail
umask 027

LOG_FILE="${LOG_FILE:-/var/log/parcelpath-monitor.log}"
DISK_LIMIT="${DISK_LIMIT:-85}"
MEMORY_LIMIT="${MEMORY_LIMIT:-90}"
HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:3000/api/health}"
failures=0

log() {
    local line
    line="[$(date -u '+%Y-%m-%dT%H:%M:%SZ')] $*"
    printf '%s\n' "$line"
    if ! printf '%s\n' "$line" >> "$LOG_FILE"; then
        printf 'FAIL: Cannot write monitoring log: %s\n' "$LOG_FILE" >&2
        failures=$((failures + 1))
    fi
}

fail() {
    failures=$((failures + 1))
    log "FAIL | $*"
}

check_limit() {
    local name="$1" value="$2" limit="$3"
    if [[ ! "$value" =~ ^[0-9]+$ ]]; then
        fail "$name usage could not be measured"
    elif (( value >= limit )); then
        fail "$name usage ${value}% (limit ${limit}%)"
    else
        log "PASS | $name usage ${value}% (limit ${limit}%)"
    fi
}

check_resources() {
    local disk memory
    disk="$(df -P / | awk 'NR == 2 {gsub(/%/, "", $5); print $5}')" || disk=""
    memory="$(awk '
        /^MemTotal:/ {total=$2}
        /^MemAvailable:/ {available=$2; found=1}
        END {
            if (total > 0 && found) printf "%.0f\n", 100*(total-available)/total
            else exit 1
        }' /proc/meminfo)" || memory=""
    check_limit "Disk" "$disk" "$DISK_LIMIT"
    check_limit "Memory" "$memory" "$MEMORY_LIMIT"
}

check_services() {
    local service
    for service in nginx postgresql redis-server parcelpath-api; do
        if systemctl is-active --quiet "$service"; then
            log "PASS | Service $service active"
        else
            fail "Service $service inactive or unavailable"
        fi
    done
}

check_health() {
    local response
    if ! response="$(curl --fail --silent --show-error --max-time 10 "$HEALTH_URL")"; then
        fail "API health request failed"
        return
    fi

    if printf '%s' "$response" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    healthy = all(data.get(key) == "ok" for key in ("status", "database", "cache"))
except (ValueError, AttributeError):
    healthy = False
sys.exit(0 if healthy else 1)
'; then
        log "PASS | API, database and cache health ok"
    else
        fail "API health response invalid or reports an unhealthy dependency"
    fi
}

main() {
    local limit
    for limit in "$DISK_LIMIT" "$MEMORY_LIMIT"; do
        if [[ ! "$limit" =~ ^([1-9]|[1-9][0-9]|100)$ ]]; then
            printf 'Thresholds must be integers from 1 to 100.\n' >&2
            exit 1
        fi
    done

    log "Monitoring started"
    check_resources
    check_services
    check_health

    if (( failures > 0 )); then
        log "RESULT | FAIL ($failures failures)"
        exit 1
    fi
    log "RESULT | PASS"
    (( failures == 0 )) || exit 1
}

main "$@"
