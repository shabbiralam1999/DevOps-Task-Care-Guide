#!/usr/bin/env bash
# system_health.sh - collect CPU, memory, disk, load and top memory processes,
# append a timestamped entry to a log file and exit with a monitoring-friendly code.
#
# Exit codes: 0 = healthy, 1 = warning, 2 = critical, 3 = usage/internal error.
set -euo pipefail

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

CPU_WARN=90
MEM_WARN=85
DISK_WARN=80
CRIT_OFFSET=10
LOG_FILE="${HEALTH_LOG_FILE:-${SCRIPT_DIR}/health_log.txt}"
MAX_SIZE_KB=1024
KEEP=5
JSON=0

usage() {
  cat <<USAGE
Usage: ${0##*/} [options]

Collect CPU, memory, disk (all mounted filesystems), load average and the top 5
processes by memory. Append a timestamped entry to the log file.

Options:
  --cpu N          CPU warning threshold in %        (default: ${CPU_WARN})
  --mem N          Memory warning threshold in %     (default: ${MEM_WARN})
  --disk N         Disk warning threshold in %       (default: ${DISK_WARN})
  --crit-offset N  Critical = warning threshold + N  (default: ${CRIT_OFFSET}, capped at 100)
  --json           Output (and log) a JSON document instead of text
  --log-file PATH  Log file (default: \$HEALTH_LOG_FILE or ${SCRIPT_DIR}/health_log.txt)
  --max-size KB    Rotate the log when it exceeds KB kilobytes (default: ${MAX_SIZE_KB})
  --keep N         Number of rotated logs to keep    (default: ${KEEP})
  -h, --help       Show this help
  -V, --version    Show version

Environment:
  HEALTH_WEBHOOK_URL  If set, a Slack/Discord-compatible JSON message is POSTed
                      when the status is not OK (never changes the exit code).

Exit codes: 0 healthy | 1 warning | 2 critical | 3 usage or internal error
USAGE
}

die() {
  echo "error: $*" >&2
  exit 3
}

need_pct() {
  local name="$1" value="${2:-}"
  [[ "$value" =~ ^[0-9]+$ ]] || die "$name expects an integer, got '${value}'"
  ((value >= 1 && value <= 100)) || die "$name must be between 1 and 100, got ${value}"
}

need_int() {
  local name="$1" value="${2:-}"
  [[ "$value" =~ ^[0-9]+$ ]] || die "$name expects a non-negative integer, got '${value}'"
}

while (($# > 0)); do
  case "$1" in
    --cpu) need_pct --cpu "${2:-}"; CPU_WARN="$2"; shift 2 ;;
    --mem) need_pct --mem "${2:-}"; MEM_WARN="$2"; shift 2 ;;
    --disk) need_pct --disk "${2:-}"; DISK_WARN="$2"; shift 2 ;;
    --crit-offset) need_int --crit-offset "${2:-}"; CRIT_OFFSET="$2"; shift 2 ;;
    --max-size) need_int --max-size "${2:-}"; MAX_SIZE_KB="$2"; shift 2 ;;
    --keep) need_int --keep "${2:-}"; KEEP="$2"; shift 2 ;;
    --log-file) [[ -n "${2:-}" ]] || die "--log-file expects a path"; LOG_FILE="$2"; shift 2 ;;
    --json) JSON=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -V | --version) echo "${0##*/} ${VERSION}"; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done

crit_of() {
  local c=$(($1 + CRIT_OFFSET))
  ((c > 100)) && c=100
  echo "$c"
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\t'/ }"
  s="${s//$'\n'/ }"
  s="${s//$'\r'/ }"
  printf '%s' "$s"
}

# ---- collectors -------------------------------------------------------------

cpu_usage() {
  # Percentage of non-idle CPU time measured over a 1 second sample of /proc/stat.
  local _ u1 n1 s1 i1 w1 q1 sq1 st1 u2 n2 s2 i2 w2 q2 sq2 st2
  read -r _ u1 n1 s1 i1 w1 q1 sq1 st1 _ < /proc/stat
  sleep 1
  read -r _ u2 n2 s2 i2 w2 q2 sq2 st2 _ < /proc/stat
  local idle=$(((i2 + w2) - (i1 + w1)))
  local total=$(((u2 + n2 + s2 + i2 + w2 + q2 + sq2 + st2) - (u1 + n1 + s1 + i1 + w1 + q1 + sq1 + st1)))
  if ((total <= 0)); then
    echo 0
  else
    echo $(((100 * (total - idle) + total / 2) / total))
  fi
}

mem_usage() {
  awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END { if (t > 0) printf "%d", ((t - a) * 100 / t) + 0.5; else print 0 }' /proc/meminfo
}

disk_usage() {
  # "mountpoint pct" per real filesystem; falls back to / (e.g. inside containers).
  local out
  out="$(df -P -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | awk 'NR>1 {gsub("%","",$5); print $6, $5}')"
  if [[ -z "$out" ]]; then
    out="$(df -P / | awk 'NR>1 {gsub("%","",$5); print $6, $5}')"
  fi
  printf '%s\n' "$out"
}

top_mem() {
  # "pid|command|%mem" for the 5 largest processes (awk reads everything: no SIGPIPE).
  ps -eo pid=,comm=,%mem= --sort=-%mem | awk 'NR<=5 {print $1 "|" $2 "|" $3}'
}

rotate_log() {
  local file="$1" max_bytes=$((MAX_SIZE_KB * 1024)) size i
  [[ -f "$file" ]] || return 0
  size="$(stat -c %s "$file")"
  ((size > max_bytes)) || return 0
  if ((KEEP == 0)); then
    : >"$file"
    return 0
  fi
  rm -f "${file}.${KEEP}"
  for ((i = KEEP - 1; i >= 1; i--)); do
    [[ -f "${file}.${i}" ]] && mv -f "${file}.${i}" "${file}.$((i + 1))"
  done
  mv -f "$file" "${file}.1"
}

send_webhook() {
  local text="$1"
  [[ -n "${HEALTH_WEBHOOK_URL:-}" ]] || return 0
  command -v curl >/dev/null 2>&1 || { echo "curl not found; webhook skipped" >&2; return 0; }
  local escaped
  escaped="$(json_escape "$text")"
  curl -fsS --max-time 10 -H 'Content-Type: application/json' \
    -d "{\"text\":\"${escaped}\",\"content\":\"${escaped}\"}" \
    "$HEALTH_WEBHOOK_URL" >/dev/null || echo "webhook delivery failed" >&2
}

# ---- main -------------------------------------------------------------------

TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
HOST="$(hostname)"
CPU="$(cpu_usage)"
MEM="$(mem_usage)"
read -r L1 L5 L15 _ < /proc/loadavg

STATUS=0
WARNINGS=()

check() {
  # check <label> <value> <warn-threshold>
  local label="$1" value="$2" warn="$3" crit
  crit="$(crit_of "$warn")"
  if ((value >= crit)); then
    WARNINGS+=("[CRITICAL] ${label} at ${value}% (critical >= ${crit}%)")
    STATUS=2
  elif ((value >= warn)); then
    WARNINGS+=("[WARNING] ${label} at ${value}% (threshold ${warn}%)")
    ((STATUS >= 1)) || STATUS=1
  fi
}

check "CPU usage" "$CPU" "$CPU_WARN"
check "Memory usage" "$MEM" "$MEM_WARN"

DISK_MOUNTS=()
DISK_PCTS=()
while read -r mount pct; do
  [[ -n "${mount:-}" ]] || continue
  DISK_MOUNTS+=("$mount")
  DISK_PCTS+=("$pct")
  check "Disk usage on ${mount}" "$pct" "$DISK_WARN"
done < <(disk_usage)

TOP_PIDS=()
TOP_CMDS=()
TOP_MEMS=()
while IFS='|' read -r pid cmd pmem; do
  [[ -n "${pid:-}" ]] || continue
  TOP_PIDS+=("$pid")
  TOP_CMDS+=("$cmd")
  TOP_MEMS+=("$pmem")
done < <(top_mem)

case "$STATUS" in
  0) STATUS_TEXT="OK" ;;
  1) STATUS_TEXT="WARNING" ;;
  *) STATUS_TEXT="CRITICAL" ;;
esac

build_json() {
  local i sep out
  out="{\"timestamp\":\"${TS}\",\"host\":\"$(json_escape "$HOST")\",\"status\":\"${STATUS_TEXT}\""
  out+=",\"exit_code\":${STATUS},\"cpu_percent\":${CPU},\"memory_percent\":${MEM}"
  out+=",\"load_average\":{\"1m\":${L1},\"5m\":${L5},\"15m\":${L15}}"
  out+=",\"thresholds\":{\"cpu\":${CPU_WARN},\"memory\":${MEM_WARN},\"disk\":${DISK_WARN},\"critical_offset\":${CRIT_OFFSET}}"
  out+=",\"disks\":["
  sep=""
  for ((i = 0; i < ${#DISK_MOUNTS[@]}; i++)); do
    out+="${sep}{\"mount\":\"$(json_escape "${DISK_MOUNTS[$i]}")\",\"percent\":${DISK_PCTS[$i]}}"
    sep=","
  done
  out+="],\"top_memory_processes\":["
  sep=""
  for ((i = 0; i < ${#TOP_PIDS[@]}; i++)); do
    out+="${sep}{\"pid\":${TOP_PIDS[$i]},\"command\":\"$(json_escape "${TOP_CMDS[$i]}")\",\"memory_percent\":${TOP_MEMS[$i]}}"
    sep=","
  done
  out+="],\"warnings\":["
  sep=""
  for ((i = 0; i < ${#WARNINGS[@]}; i++)); do
    out+="${sep}\"$(json_escape "${WARNINGS[$i]}")\""
    sep=","
  done
  out+="]}"
  printf '%s\n' "$out"
}

build_text() {
  local i disks="" tops=""
  for ((i = 0; i < ${#DISK_MOUNTS[@]}; i++)); do
    disks+="${DISK_MOUNTS[$i]}=${DISK_PCTS[$i]}% "
  done
  for ((i = 0; i < ${#TOP_PIDS[@]}; i++)); do
    tops+="${TOP_CMDS[$i]}(${TOP_PIDS[$i]})=${TOP_MEMS[$i]}% "
  done
  printf '[%s] host=%s status=%s CPU: %s%% | Memory: %s%% | Load: %s %s %s | Disk: %s| Top mem: %s\n' \
    "$TS" "$HOST" "$STATUS_TEXT" "$CPU" "$MEM" "$L1" "$L5" "$L15" "$disks" "$tops"
}

if ((JSON == 1)); then
  ENTRY="$(build_json)"
else
  ENTRY="$(build_text)"
fi

# Logging must never mask the health result: report problems but keep going.
if mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null && rotate_log "$LOG_FILE" 2>/dev/null &&
  printf '%s\n' "$ENTRY" >>"$LOG_FILE" 2>/dev/null; then
  :
else
  echo "warning: could not write log file ${LOG_FILE}" >&2
fi

printf '%s\n' "$ENTRY"
if ((JSON == 0)); then
  echo "Top 5 processes by memory:"
  for ((i = 0; i < ${#TOP_PIDS[@]}; i++)); do
    printf '  %-8s %-20s %s%%\n' "${TOP_PIDS[$i]}" "${TOP_CMDS[$i]}" "${TOP_MEMS[$i]}"
  done
  for ((i = 0; i < ${#WARNINGS[@]}; i++)); do
    echo "${WARNINGS[$i]}"
  done
else
  for ((i = 0; i < ${#WARNINGS[@]}; i++)); do
    echo "${WARNINGS[$i]}" >&2
  done
fi

if ((STATUS > 0)); then
  send_webhook "${HOST}: ${STATUS_TEXT} - ${WARNINGS[*]}"
fi

exit "$STATUS"
