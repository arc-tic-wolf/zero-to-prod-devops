#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# system_health.sh Ã¢â‚¬â€ Production Linux host health collector & threshold checker
# Exit codes: 0 = healthy, 1 = warning, 2 = critical
# ---------------------------------------------------------------------------

# Default thresholds (percentage)
CPU_WARN=80
MEM_WARN=85
DISK_WARN=80
CPU_CRIT=95
MEM_CRIT=95
DISK_CRIT=90

OUTPUT_JSON=false
LOG_FILE="${HEALTH_LOG_FILE:-health_log.txt}"
MAX_LOG_BYTES="${HEALTH_LOG_MAX_BYTES:-1048576}" # 1 MiB default rotation threshold
MAX_ROTATIONS="${HEALTH_LOG_MAX_ROTATIONS:-5}"

usage() {
    cat <<'EOF'
Usage: system_health.sh [OPTIONS]

Collects Linux host health metrics (CPU, memory, disk usage across all mounted
filesystems, load average and top 5 processes by memory), appends a timestamped
entry to health_log.txt with automatic log rotation and returns monitoring exit
codes (0 = healthy, 1 = warning, 2 = critical).

Options:
  --cpu N          CPU warning threshold percentage (default: 80)
  --mem N          Memory warning threshold percentage (default: 85)
  --disk N         Disk warning threshold percentage (default: 80)
  --cpu-crit N     CPU critical threshold percentage (default: 95)
  --mem-crit N     Memory critical threshold percentage (default: 95)
  --disk-crit N    Disk critical threshold percentage (default: 90)
  --log-file PATH  Log file path (default: health_log.txt)
  --json           Output JSON format to stdout and log file
  -h, --help       Show this help message and exit

Environment variables:
  HEALTH_LOG_FILE           Override default log file path
  HEALTH_LOG_MAX_BYTES      Rotate log when size exceeds N bytes (default: 1048576)
  HEALTH_LOG_MAX_ROTATIONS  Number of rotated log archives to keep (default: 5)
  ALERT_WEBHOOK_URL         Optional Slack or Discord webhook URL for alerts
EOF
}

validate_percentage() {
    local flag="$1"
    local val="$2"
    if ! [[ "${val}" =~ ^[0-9]+$ ]] || (( val < 1 || val > 100 )); then
        echo "Error: ${flag} must be an integer between 1 and 100 (got '${val}')." >&2
        exit 2
    fi
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --cpu)
                [[ $# -lt 2 ]] && { echo "Error: --cpu requires a value" >&2; exit 2; }
                validate_percentage "--cpu" "$2"
                CPU_WARN="$2"
                shift 2
                ;;
            --mem)
                [[ $# -lt 2 ]] && { echo "Error: --mem requires a value" >&2; exit 2; }
                validate_percentage "--mem" "$2"
                MEM_WARN="$2"
                shift 2
                ;;
            --disk)
                [[ $# -lt 2 ]] && { echo "Error: --disk requires a value" >&2; exit 2; }
                validate_percentage "--disk" "$2"
                DISK_WARN="$2"
                shift 2
                ;;
            --cpu-crit)
                [[ $# -lt 2 ]] && { echo "Error: --cpu-crit requires a value" >&2; exit 2; }
                validate_percentage "--cpu-crit" "$2"
                CPU_CRIT="$2"
                shift 2
                ;;
            --mem-crit)
                [[ $# -lt 2 ]] && { echo "Error: --mem-crit requires a value" >&2; exit 2; }
                validate_percentage "--mem-crit" "$2"
                MEM_CRIT="$2"
                shift 2
                ;;
            --disk-crit)
                [[ $# -lt 2 ]] && { echo "Error: --disk-crit requires a value" >&2; exit 2; }
                validate_percentage "--disk-crit" "$2"
                DISK_CRIT="$2"
                shift 2
                ;;
            --log-file)
                [[ $# -lt 2 ]] && { echo "Error: --log-file requires a value" >&2; exit 2; }
                LOG_FILE="$2"
                shift 2
                ;;
            --json)
                OUTPUT_JSON=true
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                echo "Error: Unknown option '$1'. Use --help for usage." >&2
                exit 2
                ;;
        esac
    done
}

rotate_log_if_needed() {
    if [[ ! -f "${LOG_FILE}" ]]; then
        return 0
    fi

    local file_size
    file_size=$(stat -c%s "${LOG_FILE}" 2>/dev/null || wc -c < "${LOG_FILE}")
    if (( file_size < MAX_LOG_BYTES )); then
        return 0
    fi

    local i
    for (( i = MAX_ROTATIONS - 1; i >= 1; i-- )); do
        if [[ -f "${LOG_FILE}.${i}" ]]; then
            mv -f "${LOG_FILE}.${i}" "${LOG_FILE}.$((i + 1))"
        fi
    done
    mv -f "${LOG_FILE}" "${LOG_FILE}.1"
}

get_cpu_usage() {
    # Sample /proc/stat twice over 0.2s for an accurate non-cumulative CPU percentage
    local _cpu1 user1 nice1 sys1 idle1 iowait1 irq1 softirq1 steal1 _rest1
    local _cpu2 user2 nice2 sys2 idle2 iowait2 irq2 softirq2 steal2 _rest2

    read -r _cpu1 user1 nice1 sys1 idle1 iowait1 irq1 softirq1 steal1 _rest1 < /proc/stat
    sleep 0.2
    read -r _cpu2 user2 nice2 sys2 idle2 iowait2 irq2 softirq2 steal2 _rest2 < /proc/stat

    local idle_delta=$(( (idle2 + iowait2) - (idle1 + iowait1) ))
    local total1=$(( user1 + nice1 + sys1 + idle1 + iowait1 + irq1 + softirq1 + steal1 ))
    local total2=$(( user2 + nice2 + sys2 + idle2 + iowait2 + irq2 + softirq2 + steal2 ))
    local total_delta=$(( total2 - total1 ))

    if (( total_delta <= 0 )); then
        echo "0"
        return
    fi

    echo $(( (100 * (total_delta - idle_delta)) / total_delta ))
}

get_memory_usage() {
    awk '/^MemTotal:/ {total=$2} /^MemAvailable:/ {avail=$2} END {
        if (total > 0) {
            printf "%d", ((total - avail) * 100) / total
        } else {
            print 0
        }
    }' /proc/meminfo
}

get_load_average() {
    awk '{printf "%s, %s, %s", $1, $2, $3}' /proc/loadavg
}

get_disk_usage_rows() {
    # Exclude virtual/pseudo filesystems while keeping all real mounted filesystems
    df -P -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null \
        | awk 'NR > 1 {gsub(/%/, "", $5); printf "%s|%s|%s\n", $6, $5, $1}'
}

get_top_processes() {
    ps -eo pid=,comm=,%mem=,%cpu= --sort=-%mem \
        | head -n 5 \
        | awk '{printf "%s|%s|%s|%s\n", $1, $2, $3, $4}'
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    printf '%s' "${s}"
}

send_webhook_if_configured() {
    local status_label="$1"
    local summary="$2"
    if [[ -z "${ALERT_WEBHOOK_URL:-}" ]] || [[ "${status_label}" == "healthy" ]]; then
        return 0
    fi
    if command -v curl >/dev/null 2>&1; then
        local escaped
        escaped=$(json_escape "[${status_label^^}] Host $(hostname): ${summary}")
        curl -fsS -m 5 -X POST -H "Content-Type: application/json" \
            -d "{\"text\":\"${escaped}\",\"content\":\"${escaped}\"}" \
            "${ALERT_WEBHOOK_URL}" >/dev/null 2>&1 || true
    fi
}

main() {
    parse_args "$@"

    local timestamp hostname_val cpu_pct mem_pct load_avg
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    hostname_val=$(hostname)
    cpu_pct=$(get_cpu_usage)
    mem_pct=$(get_memory_usage)
    load_avg=$(get_load_average)

    local -a disk_rows=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && disk_rows+=("${line}")
    done < <(get_disk_usage_rows)

    local -a top_procs=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && top_procs+=("${line}")
    done < <(get_top_processes)

    local exit_code=0
    local -a warnings=()

    if (( cpu_pct >= CPU_CRIT )); then
        warnings+=("[CRITICAL] CPU usage ${cpu_pct}% >= ${CPU_CRIT}% threshold")
        exit_code=2
    elif (( cpu_pct >= CPU_WARN )); then
        warnings+=("[WARNING] CPU usage ${cpu_pct}% >= ${CPU_WARN}% threshold")
        (( exit_code < 1 )) && exit_code=1
    fi

    if (( mem_pct >= MEM_CRIT )); then
        warnings+=("[CRITICAL] Memory usage ${mem_pct}% >= ${MEM_CRIT}% threshold")
        exit_code=2
    elif (( mem_pct >= MEM_WARN )); then
        warnings+=("[WARNING] Memory usage ${mem_pct}% >= ${MEM_WARN}% threshold")
        (( exit_code < 1 )) && exit_code=1
    fi

    local row mount_point use_pct device
    for row in "${disk_rows[@]}"; do
        IFS='|' read -r mount_point use_pct device <<< "${row}"
        if [[ "${use_pct}" =~ ^[0-9]+$ ]]; then
            if (( use_pct >= DISK_CRIT )); then
                warnings+=("[CRITICAL] Disk usage on ${mount_point} (${device}) is ${use_pct}% >= ${DISK_CRIT}% threshold")
                exit_code=2
            elif (( use_pct >= DISK_WARN )); then
                warnings+=("[WARNING] Disk usage on ${mount_point} (${device}) is ${use_pct}% >= ${DISK_WARN}% threshold")
                (( exit_code < 1 )) && exit_code=1
            fi
        fi
    done

    local status_label="healthy"
    if (( exit_code == 1 )); then
        status_label="warning"
    elif (( exit_code == 2 )); then
        status_label="critical"
    fi

    rotate_log_if_needed

    if [[ "${OUTPUT_JSON}" == true ]]; then
        local disks_json=""
        local sep=""
        for row in "${disk_rows[@]}"; do
            IFS='|' read -r mount_point use_pct device <<< "${row}"
            disks_json+="${sep}{\"mount\":\"$(json_escape "${mount_point}")\",\"device\":\"$(json_escape "${device}")\",\"usage_percent\":${use_pct}}"
            sep=","
        done

        local procs_json=""
        sep=""
        local pid comm pmem pcpu
        for row in "${top_procs[@]}"; do
            IFS='|' read -r pid comm pmem pcpu <<< "${row}"
            procs_json+="${sep}{\"pid\":${pid},\"command\":\"$(json_escape "${comm}")\",\"mem_percent\":${pmem},\"cpu_percent\":${pcpu}}"
            sep=","
        done

        local warnings_json=""
        sep=""
        local w
        for w in "${warnings[@]}"; do
            warnings_json+="${sep}\"$(json_escape "${w}")\""
            sep=","
        done

        local json_line
        json_line="{\"timestamp\":\"${timestamp}\",\"hostname\":\"$(json_escape "${hostname_val}")\",\"status\":\"${status_label}\",\"exit_code\":${exit_code},\"cpu_percent\":${cpu_pct},\"memory_percent\":${mem_pct},\"load_average\":\"$(json_escape "${load_avg}")\",\"disks\":[${disks_json}],\"top_processes\":[${procs_json}],\"warnings\":[${warnings_json}]}"

        printf '%s\n' "${json_line}" | tee -a "${LOG_FILE}"
    else
        {
            printf '=== System Health Check [%s] host=%s status=%s ===\n' "${timestamp}" "${hostname_val}" "${status_label}"
            printf 'CPU Usage:    %s%% (warn: %s%%, crit: %s%%)\n' "${cpu_pct}" "${CPU_WARN}" "${CPU_CRIT}"
            printf 'Memory Usage: %s%% (warn: %s%%, crit: %s%%)\n' "${mem_pct}" "${MEM_WARN}" "${MEM_CRIT}"
            printf 'Load Average: %s\n' "${load_avg}"
            printf 'Disk Usage:\n'
            for row in "${disk_rows[@]}"; do
                IFS='|' read -r mount_point use_pct device <<< "${row}"
                printf '  - %-20s %3s%% (%s)\n' "${mount_point}" "${use_pct}" "${device}"
            done
            printf 'Top 5 Processes by Memory:\n'
            printf '  %-8s %-20s %-8s %-8s\n' "PID" "COMMAND" "%MEM" "%CPU"
            local pid comm pmem pcpu
            for row in "${top_procs[@]}"; do
                IFS='|' read -r pid comm pmem pcpu <<< "${row}"
                printf '  %-8s %-20s %-8s %-8s\n' "${pid}" "${comm}" "${pmem}" "${pcpu}"
            done
            if (( ${#warnings[@]} > 0 )); then
                local w
                for w in "${warnings[@]}"; do
                    printf '%s\n' "${w}"
                done
            fi
            printf '\n'
        } | tee -a "${LOG_FILE}"
    fi

    if (( ${#warnings[@]} > 0 )); then
        send_webhook_if_configured "${status_label}" "${warnings[*]}"
    fi

    exit "${exit_code}"
}

main "$@"
