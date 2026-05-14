# macOS Performance Monitor

Shell-based macOS performance monitoring for system-wide health, process-level resource usage, memory pressure, suspected memory growth, high-memory processes, and stuck-looking process states. The generated stakeholder report is a self-contained HTML file with charts.

## Quick Start

```bash
chmod +x scripts/monitor_macos.sh scripts/generate_report.sh
./scripts/monitor_macos.sh --interval 5 --duration 600
```

The user chooses the sampling interval with `--interval`. If `--duration` is omitted, collection runs until `Ctrl-C`.

## Common Runs

Collect every 10 seconds for 1 hour:

```bash
./scripts/monitor_macos.sh -i 10 -d 3600
```

Collect every 2 seconds and keep the top 50 memory processes per sample:

```bash
./scripts/monitor_macos.sh -i 2 -d 300 --top 50
```

Use a custom output directory:

```bash
./scripts/monitor_macos.sh -i 5 -d 900 -o reports/app-investigation
```

Generate or regenerate the HTML report from an existing run:

```bash
./scripts/generate_report.sh reports/run-YYYYmmdd-HHMMSS
```

## Collected Data

System metrics:

- CPU user/system/idle percentages
- 1, 5, and 15 minute load averages
- Process and thread counts
- Physical memory total/used/free
- Active, inactive, speculative, wired, compressor, and compressed memory
- Swapins and swapouts
- `memory_pressure` free percentage when available
- Root disk usage and free space

Process metrics:

- Highest RSS processes per sample
- PID, parent PID, scheduler state, CPU percentage, memory percentage
- RSS and VSZ in MB
- Elapsed process lifetime
- Command name

Alerts:

- System memory usage above 90%
- System memory pressure below 10% free memory
- Process RSS above `--mem-high-mb`
- Process memory growth above `--leak-growth-mb` over `--leak-samples`
- Stuck-looking scheduler state such as uninterruptible sleep
- Very high process CPU in a sample

## Memory Leak Notes

The script reports suspected memory growth, not proof of a leak. macOS memory behavior includes caches, compression, app warm-up, and allocator behavior. A real leak investigation should compare growth over a meaningful duration and validate with application-specific tools such as Instruments, leaks, heap snapshots, or app logs.

## Output Files

Each run creates:

- `system_metrics.csv`
- `process_metrics.csv`
- `alerts.csv`
- `config.txt`
- `raw/` command snapshots
- `report.html`

Open `report.html` in a browser to share the chart-based report with stakeholders.
