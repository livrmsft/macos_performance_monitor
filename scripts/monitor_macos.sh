#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT_SCRIPT="$SCRIPT_DIR/generate_report.sh"

INTERVAL=""
DURATION=""
OUT_DIR=""
TOP_N=25
REPORT=1
MEM_HIGH_MB=1024
LEAK_GROWTH_MB=100
LEAK_SAMPLES=3

usage() {
  cat <<'EOF'
macOS performance monitor

Usage:
  ./scripts/monitor_macos.sh -i <seconds> [-d <seconds>] [-o <output_dir>] [options]

Required:
  -i, --interval <seconds>       Sampling interval chosen by the user.

Options:
  -d, --duration <seconds>       Total run time. Omit to run until Ctrl-C.
  -o, --output <dir>             Output directory. Default: ./reports/run-YYYYmmdd-HHMMSS
  -n, --top <count>              Number of highest-RSS processes to record per sample. Default: 25
  --mem-high-mb <mb>             High memory process threshold. Default: 1024
  --leak-growth-mb <mb>          RSS growth threshold for leak suspicion. Default: 100
  --leak-samples <count>         Consecutive growth samples for leak suspicion. Default: 3
  --no-report                    Collect CSV/log data only.
  -h, --help                     Show this help.

Examples:
  ./scripts/monitor_macos.sh -i 5 -d 600
  ./scripts/monitor_macos.sh --interval 10 --duration 3600 --top 40
  ./scripts/monitor_macos.sh -i 2 -o reports/investigation
EOF
}

die() {
  echo "Error: $*" >&2
  exit 1
}

is_number() {
  [[ "${1:-}" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

csv_escape() {
  local value="${1:-}"
  value="${value//\"/\"\"}"
  printf '"%s"' "$value"
}

trim() {
  local value="${1:-}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

bytes_to_mb() {
  awk -v b="${1:-0}" 'BEGIN { printf "%.2f", b / 1024 / 1024 }'
}

kb_to_mb() {
  awk -v kb="${1:-0}" 'BEGIN { printf "%.2f", kb / 1024 }'
}

page_count() {
  local label="$1"
  local file="$2"
  awk -F: -v label="$label" '$1 == label { gsub(/[^0-9]/, "", $2); print $2 + 0; found=1 } END { if (!found) print 0 }' "$file"
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -i|--interval)
        INTERVAL="${2:-}"
        shift 2
        ;;
      -d|--duration)
        DURATION="${2:-}"
        shift 2
        ;;
      -o|--output)
        OUT_DIR="${2:-}"
        shift 2
        ;;
      -n|--top)
        TOP_N="${2:-}"
        shift 2
        ;;
      --mem-high-mb)
        MEM_HIGH_MB="${2:-}"
        shift 2
        ;;
      --leak-growth-mb)
        LEAK_GROWTH_MB="${2:-}"
        shift 2
        ;;
      --leak-samples)
        LEAK_SAMPLES="${2:-}"
        shift 2
        ;;
      --no-report)
        REPORT=0
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown argument: $1"
        ;;
    esac
  done
}

validate_config() {
  [[ -n "$INTERVAL" ]] || die "Sampling interval is required. Use -i <seconds>."
  is_number "$INTERVAL" || die "Interval must be numeric."
  awk -v i="$INTERVAL" 'BEGIN { exit !(i > 0) }' || die "Interval must be greater than 0."

  if [[ -n "$DURATION" ]]; then
    is_number "$DURATION" || die "Duration must be numeric."
    awk -v d="$DURATION" 'BEGIN { exit !(d > 0) }' || die "Duration must be greater than 0."
  fi

  [[ "$TOP_N" =~ ^[0-9]+$ ]] || die "Top process count must be an integer."
  [[ "$MEM_HIGH_MB" =~ ^[0-9]+$ ]] || die "High memory threshold must be an integer."
  [[ "$LEAK_GROWTH_MB" =~ ^[0-9]+$ ]] || die "Leak growth threshold must be an integer."
  [[ "$LEAK_SAMPLES" =~ ^[0-9]+$ ]] || die "Leak sample count must be an integer."
}

prepare_output() {
  if [[ -z "$OUT_DIR" ]]; then
    OUT_DIR="$(pwd)/reports/run-$(date +%Y%m%d-%H%M%S)"
  fi
  mkdir -p "$OUT_DIR/raw"

  SYSTEM_CSV="$OUT_DIR/system_metrics.csv"
  PROCESS_CSV="$OUT_DIR/process_metrics.csv"
  ALERTS_CSV="$OUT_DIR/alerts.csv"
  CONFIG_FILE="$OUT_DIR/config.txt"

  cat > "$SYSTEM_CSV" <<'EOF'
sample,timestamp,epoch,cpu_user_pct,cpu_sys_pct,cpu_idle_pct,load_1m,load_5m,load_15m,process_count,thread_count,mem_total_mb,mem_used_mb,mem_free_mb,mem_active_mb,mem_inactive_mb,mem_speculative_mb,mem_wired_mb,mem_compressor_mb,mem_compressed_mb,swapins,swapouts,memory_pressure,disk_used_pct,disk_free_gb
EOF

  cat > "$PROCESS_CSV" <<'EOF'
sample,timestamp,epoch,pid,ppid,state,cpu_pct,mem_pct,rss_mb,vsz_mb,elapsed,command
EOF

  cat > "$ALERTS_CSV" <<'EOF'
sample,timestamp,epoch,severity,type,pid,command,value,detail
EOF

  cat > "$CONFIG_FILE" <<EOF
interval_seconds=$INTERVAL
duration_seconds=${DURATION:-until_stopped}
top_processes=$TOP_N
mem_high_mb=$MEM_HIGH_MB
leak_growth_mb=$LEAK_GROWTH_MB
leak_samples=$LEAK_SAMPLES
started_at=$(date)
hostname=$(hostname)
os_version=$(sw_vers -productVersion 2>/dev/null || true)
kernel=$(uname -a)
EOF
}

write_alert() {
  local sample="$1"
  local timestamp="$2"
  local epoch="$3"
  local severity="$4"
  local type="$5"
  local pid="$6"
  local command="$7"
  local value="$8"
  local detail="$9"

  {
    printf '%s,%s,%s,' "$sample" "$(csv_escape "$timestamp")" "$epoch"
    printf '%s,%s,%s,' "$(csv_escape "$severity")" "$(csv_escape "$type")" "$(csv_escape "$pid")"
    printf '%s,%s,%s\n' "$(csv_escape "$command")" "$(csv_escape "$value")" "$(csv_escape "$detail")"
  } >> "$ALERTS_CSV"
}

collect_system_sample() {
  local sample="$1"
  local timestamp="$2"
  local epoch="$3"
  local top_file="$OUT_DIR/raw/top-$sample.txt"
  local vm_file="$OUT_DIR/raw/vm_stat-$sample.txt"
  local pressure_file="$OUT_DIR/raw/memory_pressure-$sample.txt"

  top -l 1 -n 0 -s 0 > "$top_file" 2>/dev/null || true
  vm_stat > "$vm_file" 2>/dev/null || true
  memory_pressure > "$pressure_file" 2>/dev/null || true

  local cpu_line cpu_user cpu_sys cpu_idle
  cpu_line="$(awk '/CPU usage:/ { print; exit }' "$top_file")"
  cpu_user="$(printf '%s\n' "$cpu_line" | awk -F'[:,%]' '{ gsub(/[^0-9.]/, "", $2); print $2 + 0 }')"
  cpu_sys="$(printf '%s\n' "$cpu_line" | awk -F'[:,%]' '{ gsub(/[^0-9.]/, "", $4); print $4 + 0 }')"
  cpu_idle="$(printf '%s\n' "$cpu_line" | awk -F'[:,%]' '{ gsub(/[^0-9.]/, "", $6); print $6 + 0 }')"

  local load_line load_1 load_5 load_15
  load_line="$(awk '/Load Avg:/ { print; exit }' "$top_file")"
  load_1="$(printf '%s\n' "$load_line" | awk -F'[:,]' '{ gsub(/[^0-9.]/, "", $2); print $2 + 0 }')"
  load_5="$(printf '%s\n' "$load_line" | awk -F'[:,]' '{ gsub(/[^0-9.]/, "", $3); print $3 + 0 }')"
  load_15="$(printf '%s\n' "$load_line" | awk -F'[:,]' '{ gsub(/[^0-9.]/, "", $4); print $4 + 0 }')"

  local proc_line process_count thread_count
  proc_line="$(awk '/^Processes:/ { print; exit }' "$top_file")"
  process_count="$(printf '%s\n' "$proc_line" | awk -F'[:,]' '{ gsub(/[^0-9]/, "", $2); print $2 + 0 }')"
  thread_count="$(printf '%s\n' "$proc_line" | awk '{ for (i=1; i<=NF; i++) if ($i ~ /^threads,?$/) { print $(i-1) + 0; found=1 } } END { if (!found) print 0 }')"

  local page_size mem_total_bytes mem_total_mb
  page_size="$(awk '/page size of/ { gsub(/[^0-9]/, "", $8); print $8 + 0; exit }' "$vm_file")"
  [[ "$page_size" -gt 0 ]] || page_size=4096
  mem_total_bytes="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
  mem_total_mb="$(bytes_to_mb "$mem_total_bytes")"

  local pages_free pages_active pages_inactive pages_speculative pages_wired pages_compressor pages_compressed
  pages_free="$(page_count "Pages free" "$vm_file")"
  pages_active="$(page_count "Pages active" "$vm_file")"
  pages_inactive="$(page_count "Pages inactive" "$vm_file")"
  pages_speculative="$(page_count "Pages speculative" "$vm_file")"
  pages_wired="$(page_count "Pages wired down" "$vm_file")"
  pages_compressor="$(page_count "Pages occupied by compressor" "$vm_file")"
  pages_compressed="$(page_count "Pages stored in compressor" "$vm_file")"

  local mem_free_mb mem_active_mb mem_inactive_mb mem_speculative_mb mem_wired_mb mem_compressor_mb mem_compressed_mb mem_used_mb
  mem_free_mb="$(awk -v p="$pages_free" -v s="$page_size" 'BEGIN { printf "%.2f", p * s / 1024 / 1024 }')"
  mem_active_mb="$(awk -v p="$pages_active" -v s="$page_size" 'BEGIN { printf "%.2f", p * s / 1024 / 1024 }')"
  mem_inactive_mb="$(awk -v p="$pages_inactive" -v s="$page_size" 'BEGIN { printf "%.2f", p * s / 1024 / 1024 }')"
  mem_speculative_mb="$(awk -v p="$pages_speculative" -v s="$page_size" 'BEGIN { printf "%.2f", p * s / 1024 / 1024 }')"
  mem_wired_mb="$(awk -v p="$pages_wired" -v s="$page_size" 'BEGIN { printf "%.2f", p * s / 1024 / 1024 }')"
  mem_compressor_mb="$(awk -v p="$pages_compressor" -v s="$page_size" 'BEGIN { printf "%.2f", p * s / 1024 / 1024 }')"
  mem_compressed_mb="$(awk -v p="$pages_compressed" -v s="$page_size" 'BEGIN { printf "%.2f", p * s / 1024 / 1024 }')"
  mem_used_mb="$(awk -v total="$mem_total_mb" -v free="$mem_free_mb" -v spec="$mem_speculative_mb" 'BEGIN { used = total - free - spec; if (used < 0) used = 0; printf "%.2f", used }')"

  local swapins swapouts pressure disk_used_pct disk_free_gb
  swapins="$(page_count "Swapins" "$vm_file")"
  swapouts="$(page_count "Swapouts" "$vm_file")"
  pressure="$(awk -F: '/System-wide memory free percentage/ { gsub(/^[ \t]+|%/, "", $2); print $2 + 0; found=1 } END { if (!found) print "" }' "$pressure_file")"
  disk_used_pct="$(df -Pk / | awk 'NR==2 { gsub(/%/, "", $5); print $5 + 0 }')"
  disk_free_gb="$(df -Pk / | awk 'NR==2 { printf "%.2f", $4 / 1024 / 1024 }')"

  {
    printf '%s,%s,%s,' "$sample" "$(csv_escape "$timestamp")" "$epoch"
    printf '%s,%s,%s,%s,%s,%s,%s,%s,' "$cpu_user" "$cpu_sys" "$cpu_idle" "$load_1" "$load_5" "$load_15" "$process_count" "$thread_count"
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,' "$mem_total_mb" "$mem_used_mb" "$mem_free_mb" "$mem_active_mb" "$mem_inactive_mb" "$mem_speculative_mb" "$mem_wired_mb" "$mem_compressor_mb" "$mem_compressed_mb" "$swapins" "$swapouts"
    printf '%s,%s,%s\n' "$(csv_escape "$pressure")" "$disk_used_pct" "$disk_free_gb"
  } >> "$SYSTEM_CSV"

  awk -v used="$mem_used_mb" -v total="$mem_total_mb" -v free="$pressure" 'BEGIN { exit !(total > 0 && used / total >= 0.90 && free != "" && free < 15) }' && \
    write_alert "$sample" "$timestamp" "$epoch" "warning" "system_high_memory" "" "system" "${mem_used_mb}MB/${mem_total_mb}MB" "System memory usage is high and memory_pressure reports less than 15% free memory." || true

  awk -v free="$pressure" 'BEGIN { exit !(free != "" && free < 10) }' && \
    write_alert "$sample" "$timestamp" "$epoch" "warning" "system_memory_pressure" "" "system" "${pressure}% free" "memory_pressure reports less than 10% free memory." || true
}

collect_process_sample() {
  local sample="$1"
  local timestamp="$2"
  local epoch="$3"
  local ps_file="$OUT_DIR/raw/ps-$sample.txt"

  ps -axo pid=,ppid=,stat=,%cpu=,%mem=,rss=,vsz=,etime=,comm= -r > "$ps_file"

  awk -v sample="$sample" \
      -v ts="$timestamp" \
      -v epoch="$epoch" \
      -v top_n="$TOP_N" \
      -v high_mb="$MEM_HIGH_MB" \
      -v alerts="$ALERTS_CSV" \
      -v process_csv="$PROCESS_CSV" '
    function csv(v) {
      gsub(/"/, "\"\"", v)
      return "\"" v "\""
    }
    function alert(sev, type, pid, cmd, value, detail) {
      print sample "," csv(ts) "," epoch "," csv(sev) "," csv(type) "," csv(pid) "," csv(cmd) "," csv(value) "," csv(detail) >> alerts
    }
    {
      pid=$1; ppid=$2; state=$3; cpu=$4; mem=$5; rss=$6; vsz=$7; elapsed=$8
      cmd=$9
      for (i=10; i<=NF; i++) cmd=cmd " " $i
      rss_mb=rss/1024
      vsz_mb=vsz/1024
      rows[NR]=pid SUBSEP ppid SUBSEP state SUBSEP cpu SUBSEP mem SUBSEP rss_mb SUBSEP vsz_mb SUBSEP elapsed SUBSEP cmd
      rss_values[NR]=rss_mb
      if (rss_mb >= high_mb) {
        alert("warning", "process_high_memory", pid, cmd, sprintf("%.2fMB", rss_mb), "Process RSS is above configured high-memory threshold.")
      }
      if (state ~ /U|D/) {
        alert("critical", "process_stuck_state", pid, cmd, state, "Process is in an uninterruptible or stuck-looking scheduler state.")
      }
      if (cpu >= 95) {
        alert("warning", "process_high_cpu", pid, cmd, sprintf("%.2f%%", cpu), "Process CPU is very high in this sample.")
      }
    }
    END {
      for (rank=1; rank<=top_n; rank++) {
        best=-1; best_i=0
        for (i in rss_values) {
          if (rss_values[i] > best) {
            best=rss_values[i]
            best_i=i
          }
        }
        if (best_i == 0) break
        split(rows[best_i], f, SUBSEP)
        printf "%s,%s,%s,%s,%s,%s,%s,%s,%.2f,%.2f,%s,%s\n", sample, csv(ts), epoch, f[1], f[2], csv(f[3]), f[4], f[5], f[6], f[7], csv(f[8]), csv(f[9]) >> process_csv
        delete rss_values[best_i]
      }
    }
  ' "$ps_file"
}

detect_growth_alerts() {
  local sample="$1"
  local timestamp="$2"
  local epoch="$3"

  awk -F, -v sample="$sample" \
      -v ts="$timestamp" \
      -v epoch="$epoch" \
      -v growth="$LEAK_GROWTH_MB" \
      -v samples="$LEAK_SAMPLES" \
      -v alerts="$ALERTS_CSV" '
    function uncsv(v) {
      gsub(/^"/, "", v)
      gsub(/"$/, "", v)
      gsub(/""/, "\"", v)
      return v
    }
    function csv(v) {
      gsub(/"/, "\"\"", v)
      return "\"" v "\""
    }
    NR == 1 { next }
    $1 >= sample - samples {
      key=$4 "|" uncsv($12)
      rss=$9 + 0
      if (!(key in first) || $1 < first_sample[key]) {
        first[key]=rss
        first_sample[key]=$1
      }
      if (!(key in last) || $1 > last_sample[key]) {
        last[key]=rss
        last_sample[key]=$1
      }
      count[key]++
      pid[key]=$4
      cmd[key]=uncsv($12)
    }
    END {
      for (key in count) {
        delta=last[key]-first[key]
        if (count[key] >= samples && delta >= growth) {
          detail=sprintf("RSS grew by %.2fMB across the recent sampled window. This is a leak suspicion, not proof.", delta)
          print sample "," csv(ts) "," epoch "," csv("warning") "," csv("process_memory_growth") "," csv(pid[key]) "," csv(cmd[key]) "," csv(sprintf("+%.2fMB", delta)) "," csv(detail) >> alerts
        }
      }
    }
  ' "$PROCESS_CSV"
}

finish() {
  local exit_code=$?
  trap - INT TERM EXIT
  echo
  echo "Collection stopped. Output: $OUT_DIR"
  if [[ "$REPORT" -eq 1 && -x "$REPORT_SCRIPT" ]]; then
    "$REPORT_SCRIPT" "$OUT_DIR" || true
  elif [[ "$REPORT" -eq 1 ]]; then
    bash "$REPORT_SCRIPT" "$OUT_DIR" || true
  fi
  exit "$exit_code"
}

main() {
  parse_args "$@"
  validate_config
  prepare_output
  trap finish INT TERM EXIT

  echo "Collecting macOS performance data"
  echo "Output: $OUT_DIR"
  echo "Interval: ${INTERVAL}s"
  if [[ -n "$DURATION" ]]; then
    echo "Duration: ${DURATION}s"
  else
    echo "Duration: until Ctrl-C"
  fi

  local start_epoch now elapsed sample timestamp
  start_epoch="$(date +%s)"
  sample=0

  while true; do
    now="$(date +%s)"
    elapsed="$(awk -v n="$now" -v s="$start_epoch" 'BEGIN { print n - s }')"
    if [[ -n "$DURATION" ]]; then
      awk -v e="$elapsed" -v d="$DURATION" 'BEGIN { exit !(e >= d) }' && break
    fi

    sample=$((sample + 1))
    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
    echo "Sample $sample at $timestamp"

    collect_system_sample "$sample" "$timestamp" "$now"
    collect_process_sample "$sample" "$timestamp" "$now"
    detect_growth_alerts "$sample" "$timestamp" "$now"

    if [[ -n "$DURATION" ]]; then
      now="$(date +%s)"
      elapsed="$(awk -v n="$now" -v s="$start_epoch" 'BEGIN { print n - s }')"
      awk -v e="$elapsed" -v d="$DURATION" 'BEGIN { exit !(e >= d) }' && break
    fi
    sleep "$INTERVAL"
  done

  trap - INT TERM EXIT
  echo "Collection complete. Output: $OUT_DIR"
  if [[ "$REPORT" -eq 1 ]]; then
    bash "$REPORT_SCRIPT" "$OUT_DIR"
  fi
}

main "$@"
