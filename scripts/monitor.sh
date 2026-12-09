#!/bin/bash

#ParcelPath Monitoring Script

echo "Parcelpath Monitor"


# Move to the project directory, regardless of where cron runs it


PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LOG_FILE="$PROJECT_DIR/logs/monitor.log"

# Create the logs folder if it does not exist
mkdir -p "$PROJECT_DIR/logs"

# Track whether any check has failed
ERRORS=0

# Print each result and save it to the log
log_result() {
    TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
    printf "%s | %-12s | %-10s | %s\n" \
        "$TIMESTAMP" "$1" "$2" "$3" | tee -a "$LOG_FILE"

    if [ "$2" = "PROBLEM" ]; then
        ERRORS=1
    fi
}

# Check disk usage
check_disk() {
    DISK_USAGE=$(df -P / | awk 'NR==2 {gsub("%","",$5); print $5}')

    if [ "$DISK_USAGE" -lt 80 ]; then
        log_result "disk" "OK" "$DISK_USAGE% used"
    else
        log_result "disk" "PROBLEM" "$DISK_USAGE% used"
    fi
}

# Check memory usage
check_memory() {
    MEMORY_USAGE=$(free | awk '/Mem:/ {printf "%.0f", ($3/$2)*100}')

    if [ "$MEMORY_USAGE" -lt 80 ]; then
        log_result "memory" "OK" "$MEMORY_USAGE% used"
    else
        log_result "memory" "PROBLEM" "$MEMORY_USAGE% used"
    fi
}

# Check whether a service is running
check_service() {
    SERVICE="$1"

    if systemctl is-active --quiet "$SERVICE"; then
        log_result "$SERVICE" "OK" "Service is running"
    else
        log_result "$SERVICE" "PROBLEM" "$SERVICE is not running"
    fi
}

# Check the application's health endpoint
check_api() {
    RESPONSE=$(curl -s --max-time 5 http://127.0.0.1:3000/api/health)

    if echo "$RESPONSE" | grep -qi "ok"; then
        log_result "api_health" "OK" "status ok"
    else
        log_result "api_health" "PROBLEM" "API health check failed"
    fi
}

echo "========== PARCELPATH MONITOR =========="

check_disk
check_memory

check_service "nginx"
check_service "parcelpath"
check_service "postgresql"
check_service "redis-server"

check_api

if [ "$ERRORS" -eq 0 ]; then
    echo "All checks passed."
    exit 0
else
    echo "One or more checks failed."
    exit 1
fi
