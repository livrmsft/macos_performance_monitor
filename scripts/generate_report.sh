#!/usr/bin/env bash

set -euo pipefail

RUN_DIR="${1:-}"
[[ -n "$RUN_DIR" ]] || {
  echo "Usage: ./scripts/generate_report.sh <run_dir>" >&2
  exit 1
}

SYSTEM_CSV="$RUN_DIR/system_metrics.csv"
PROCESS_CSV="$RUN_DIR/process_metrics.csv"
ALERTS_CSV="$RUN_DIR/alerts.csv"
CONFIG_FILE="$RUN_DIR/config.txt"
REPORT_HTML="$RUN_DIR/report.html"

[[ -f "$SYSTEM_CSV" ]] || {
  echo "Missing system metrics CSV: $SYSTEM_CSV" >&2
  exit 1
}
[[ -f "$PROCESS_CSV" ]] || {
  echo "Missing process metrics CSV: $PROCESS_CSV" >&2
  exit 1
}
[[ -f "$ALERTS_CSV" ]] || {
  echo "Missing alerts CSV: $ALERTS_CSV" >&2
  exit 1
}

csv_to_json() {
  local file="$1"
  awk '
    function parse_csv(line, fields,    i, c, q, n, value, nextc) {
      n=1; value=""; q=0
      for (i=1; i<=length(line); i++) {
        c=substr(line, i, 1)
        nextc=substr(line, i+1, 1)
        if (q && c == "\"" && nextc == "\"") {
          value=value "\""
          i++
        } else if (c == "\"") {
          q=!q
        } else if (!q && c == ",") {
          fields[n++]=value
          value=""
        } else {
          value=value c
        }
      }
      fields[n]=value
      return n
    }
    function json_escape(s) {
      gsub(/\\/, "\\\\", s)
      gsub(/"/, "\\\"", s)
      gsub(/\r/, "", s)
      gsub(/\t/, "\\t", s)
      return s
    }
    NR == 1 {
      header_count=parse_csv($0, headers)
      next
    }
    {
      field_count=parse_csv($0, fields)
      if (rows++ > 0) printf ","
      printf "{"
      for (i=1; i<=header_count; i++) {
        if (i > 1) printf ","
        value=fields[i]
        if (value == "" || value ~ /[^0-9.\-]/ || value ~ /^0[0-9]/) {
          printf "\"%s\":\"%s\"", headers[i], json_escape(value)
        } else {
          printf "\"%s\":%s", headers[i], value
        }
      }
      printf "}"
      delete fields
    }
  ' "$file"
}

config_html() {
  if [[ ! -f "$CONFIG_FILE" ]]; then
    return
  fi
  awk -F= '
    function esc(s) {
      gsub(/&/, "\\&amp;", s)
      gsub(/</, "\\&lt;", s)
      gsub(/>/, "\\&gt;", s)
      return s
    }
    {
      key=$1
      value=substr($0, length($1) + 2)
      printf "<tr><th>%s</th><td>%s</td></tr>\n", esc(key), esc(value)
    }
  ' "$CONFIG_FILE"
}

SYSTEM_JSON="$(csv_to_json "$SYSTEM_CSV")"
PROCESS_JSON="$(csv_to_json "$PROCESS_CSV")"
ALERTS_JSON="$(csv_to_json "$ALERTS_CSV")"
CONFIG_ROWS="$(config_html)"

cat > "$REPORT_HTML" <<EOF
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>macOS Performance Report</title>
  <style>
    :root {
      color-scheme: light;
      --bg: #f7f8fb;
      --panel: #ffffff;
      --ink: #1c2530;
      --muted: #657080;
      --line: #dce2ea;
      --accent: #1264a3;
      --good: #1f8a4c;
      --warn: #b96b00;
      --bad: #bd2b2b;
      --chip: #eef3f8;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      background: var(--bg);
      color: var(--ink);
      font: 14px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
    }
    header {
      background: #102030;
      color: #fff;
      padding: 28px 32px;
    }
    header h1 {
      margin: 0 0 8px;
      font-size: 28px;
      letter-spacing: 0;
    }
    header p { margin: 0; color: #d6e2ee; }
    main {
      width: min(1280px, calc(100% - 32px));
      margin: 24px auto 48px;
    }
    section {
      margin: 20px 0;
      background: var(--panel);
      border: 1px solid var(--line);
      border-radius: 8px;
      padding: 20px;
    }
    h2 {
      margin: 0 0 14px;
      font-size: 19px;
      letter-spacing: 0;
    }
    .grid {
      display: grid;
      gap: 14px;
    }
    .kpis {
      grid-template-columns: repeat(auto-fit, minmax(170px, 1fr));
    }
    .charts {
      grid-template-columns: repeat(auto-fit, minmax(320px, 1fr));
    }
    .kpi {
      border: 1px solid var(--line);
      border-radius: 8px;
      padding: 14px;
      background: #fbfcfe;
      min-height: 92px;
    }
    .kpi span {
      display: block;
      color: var(--muted);
      font-size: 12px;
      text-transform: uppercase;
    }
    .kpi strong {
      display: block;
      margin-top: 6px;
      font-size: 24px;
      letter-spacing: 0;
    }
    .kpi small { color: var(--muted); }
    .chart-box {
      border: 1px solid var(--line);
      border-radius: 8px;
      padding: 14px;
      min-height: 300px;
    }
    .chart-box h3 {
      margin: 0 0 12px;
      font-size: 14px;
      color: var(--muted);
      letter-spacing: 0;
    }
    canvas {
      width: 100%;
      height: 240px;
      display: block;
    }
    table {
      width: 100%;
      border-collapse: collapse;
      table-layout: fixed;
    }
    th, td {
      border-bottom: 1px solid var(--line);
      padding: 9px 8px;
      text-align: left;
      vertical-align: top;
      overflow-wrap: anywhere;
    }
    th {
      color: var(--muted);
      font-size: 12px;
      font-weight: 650;
      text-transform: uppercase;
    }
    .pill {
      display: inline-block;
      border-radius: 999px;
      padding: 2px 8px;
      background: var(--chip);
      color: var(--ink);
      font-size: 12px;
    }
    .critical { color: var(--bad); font-weight: 700; }
    .warning { color: var(--warn); font-weight: 700; }
    .ok { color: var(--good); font-weight: 700; }
    .note { color: var(--muted); margin: 8px 0 0; }
    @media (max-width: 720px) {
      header { padding: 22px 18px; }
      main { width: min(100% - 20px, 1280px); }
      section { padding: 14px; }
      canvas { height: 220px; }
    }
  </style>
</head>
<body>
  <header>
    <h1>macOS Performance Report</h1>
    <p>System-wide performance, process-level memory behavior, and stakeholder-ready trend charts.</p>
  </header>

  <main>
    <section>
      <h2>Executive Summary</h2>
      <div class="grid kpis" id="kpis"></div>
      <p class="note" id="summaryNote"></p>
    </section>

    <section>
      <h2>Performance Charts</h2>
      <div class="grid charts">
        <div class="chart-box">
          <h3>CPU Usage</h3>
          <canvas id="cpuChart"></canvas>
        </div>
        <div class="chart-box">
          <h3>Memory Usage</h3>
          <canvas id="memoryChart"></canvas>
        </div>
        <div class="chart-box">
          <h3>Memory Pressure</h3>
          <canvas id="pressureChart"></canvas>
        </div>
        <div class="chart-box">
          <h3>Load Average</h3>
          <canvas id="loadChart"></canvas>
        </div>
        <div class="chart-box">
          <h3>Swap Activity</h3>
          <canvas id="swapChart"></canvas>
        </div>
        <div class="chart-box">
          <h3>Process and Thread Count</h3>
          <canvas id="processThreadChart"></canvas>
        </div>
      </div>
    </section>

    <section>
      <h2>Memory Leak and Stuck Process Findings</h2>
      <div id="alertsTable"></div>
    </section>

    <section>
      <h2>Top Memory Processes</h2>
      <div id="topProcessTable"></div>
    </section>

    <section>
      <h2>Run Configuration</h2>
      <table>
        <tbody>
          $CONFIG_ROWS
        </tbody>
      </table>
    </section>
  </main>

  <script>
    const systemRows = [$SYSTEM_JSON];
    const processRows = [$PROCESS_JSON];
    const alertRows = [$ALERTS_JSON];

    const number = value => Number(value || 0);
    const max = values => values.length ? Math.max(...values.map(number)) : 0;
    const avg = values => values.length ? values.reduce((sum, value) => sum + number(value), 0) / values.length : 0;
    const latest = rows => rows.length ? rows[rows.length - 1] : {};
    const fmt = (value, digits = 1) => Number(value || 0).toFixed(digits);
    const timeLabels = systemRows.map(row => String(row.timestamp || '').replace(/^\\d{4}-\\d{2}-\\d{2} /, ''));

    function drawLineChart(canvasId, series, options = {}) {
      const canvas = document.getElementById(canvasId);
      const rect = canvas.getBoundingClientRect();
      const ratio = window.devicePixelRatio || 1;
      canvas.width = Math.max(320, Math.floor(rect.width * ratio));
      canvas.height = Math.max(220, Math.floor(rect.height * ratio));
      const ctx = canvas.getContext('2d');
      ctx.scale(ratio, ratio);

      const width = canvas.width / ratio;
      const height = canvas.height / ratio;
      const pad = { left: 46, right: 18, top: 16, bottom: 34 };
      const chartW = width - pad.left - pad.right;
      const chartH = height - pad.top - pad.bottom;
      const values = series.flatMap(s => s.values.map(number));
      const yMin = options.yMin ?? Math.min(0, ...values);
      const yMaxRaw = options.yMax ?? Math.max(1, ...values);
      const yMax = yMaxRaw === yMin ? yMaxRaw + 1 : yMaxRaw;

      ctx.clearRect(0, 0, width, height);
      ctx.font = '12px -apple-system, BlinkMacSystemFont, Segoe UI, sans-serif';
      ctx.strokeStyle = '#dce2ea';
      ctx.fillStyle = '#657080';
      ctx.lineWidth = 1;

      for (let i = 0; i <= 4; i++) {
        const y = pad.top + chartH - (chartH * i / 4);
        ctx.beginPath();
        ctx.moveTo(pad.left, y);
        ctx.lineTo(width - pad.right, y);
        ctx.stroke();
        const label = yMin + ((yMax - yMin) * i / 4);
        ctx.fillText(options.unit ? fmt(label, 0) + options.unit : fmt(label, 0), 6, y + 4);
      }

      const pointX = index => pad.left + (series[0].values.length <= 1 ? 0 : chartW * index / (series[0].values.length - 1));
      const pointY = value => pad.top + chartH - ((number(value) - yMin) / (yMax - yMin)) * chartH;

      series.forEach(s => {
        ctx.strokeStyle = s.color;
        ctx.lineWidth = 2;
        ctx.beginPath();
        s.values.forEach((value, index) => {
          const x = pointX(index);
          const y = pointY(value);
          if (index === 0) ctx.moveTo(x, y);
          else ctx.lineTo(x, y);
        });
        ctx.stroke();
      });

      const labelStep = Math.max(1, Math.ceil(timeLabels.length / 4));
      ctx.fillStyle = '#657080';
      for (let i = 0; i < timeLabels.length; i += labelStep) {
        ctx.fillText(timeLabels[i], pointX(i) - 18, height - 10);
      }

      let legendX = pad.left;
      series.forEach(s => {
        ctx.fillStyle = s.color;
        ctx.fillRect(legendX, 8, 10, 10);
        ctx.fillStyle = '#1c2530';
        ctx.fillText(s.name, legendX + 14, 17);
        legendX += ctx.measureText(s.name).width + 34;
      });
    }

    function renderKpis() {
      const last = latest(systemRows);
      const memUsed = number(last.mem_used_mb);
      const memTotal = number(last.mem_total_mb);
      const alertsCritical = alertRows.filter(a => a.severity === 'critical').length;
      const alertsWarning = alertRows.filter(a => a.severity === 'warning').length;
      const cpuUsedSeries = systemRows.map(row => 100 - number(row.cpu_idle_pct));
      const memPctSeries = systemRows.map(row => number(row.mem_total_mb) ? number(row.mem_used_mb) / number(row.mem_total_mb) * 100 : 0);

      const cards = [
        ['Samples', systemRows.length, 'Collected intervals'],
        ['Peak CPU', fmt(max(cpuUsedSeries)) + '%', 'user + system'],
        ['Peak Memory', fmt(max(memPctSeries)) + '%', 'of physical memory'],
        ['Latest Memory', fmt(memUsed / 1024, 2) + ' GB', 'of ' + fmt(memTotal / 1024, 2) + ' GB'],
        ['Alerts', alertsCritical + alertsWarning, alertsCritical + ' critical, ' + alertsWarning + ' warning'],
        ['Top RSS Seen', fmt(max(processRows.map(row => row.rss_mb))) + ' MB', 'highest sampled process RSS']
      ];

      document.getElementById('kpis').innerHTML = cards.map(([label, value, help]) => (
        '<div class="kpi"><span>' + label + '</span><strong>' + value + '</strong><small>' + help + '</small></div>'
      )).join('');

      const leakCount = alertRows.filter(a => a.type === 'process_memory_growth').length;
      const stuckCount = alertRows.filter(a => a.type === 'process_stuck_state').length;
      const noteClass = alertsCritical ? 'critical' : alertsWarning ? 'warning' : 'ok';
      document.getElementById('summaryNote').innerHTML =
        '<span class="' + noteClass + '">' +
        (alertsCritical || alertsWarning ? 'Review attention recommended.' : 'No configured alert thresholds were triggered.') +
        '</span> Memory growth findings: ' + leakCount + '. Stuck-state findings: ' + stuckCount + '.';
    }

    function renderAlerts() {
      const host = document.getElementById('alertsTable');
      if (!alertRows.length) {
        host.innerHTML = '<p class="ok">No alert rows were generated by the configured thresholds.</p>';
        return;
      }
      const rows = alertRows.slice(-100).reverse().map(row => (
        '<tr>' +
        '<td>' + row.timestamp + '</td>' +
        '<td class="' + row.severity + '">' + row.severity + '</td>' +
        '<td><span class="pill">' + row.type + '</span></td>' +
        '<td>' + (row.pid || '') + '</td>' +
        '<td>' + (row.command || '') + '</td>' +
        '<td>' + (row.value || '') + '</td>' +
        '<td>' + (row.detail || '') + '</td>' +
        '</tr>'
      )).join('');
      host.innerHTML =
        '<table><thead><tr><th>Time</th><th>Severity</th><th>Type</th><th>PID</th><th>Command</th><th>Value</th><th>Detail</th></tr></thead><tbody>' +
        rows +
        '</tbody></table>';
    }

    function renderTopProcesses() {
      const latestSample = max(processRows.map(row => row.sample));
      const latestRows = processRows
        .filter(row => number(row.sample) === latestSample)
        .sort((a, b) => number(b.rss_mb) - number(a.rss_mb))
        .slice(0, 20);

      const rows = latestRows.map(row => (
        '<tr>' +
        '<td>' + row.pid + '</td>' +
        '<td>' + row.command + '</td>' +
        '<td>' + row.state + '</td>' +
        '<td>' + fmt(row.cpu_pct) + '%</td>' +
        '<td>' + fmt(row.mem_pct) + '%</td>' +
        '<td>' + fmt(row.rss_mb) + '</td>' +
        '<td>' + row.elapsed + '</td>' +
        '</tr>'
      )).join('');

      document.getElementById('topProcessTable').innerHTML =
        '<table><thead><tr><th>PID</th><th>Command</th><th>State</th><th>CPU</th><th>Mem</th><th>RSS MB</th><th>Elapsed</th></tr></thead><tbody>' +
        rows +
        '</tbody></table>';
    }

    function renderCharts() {
      const cpuUsed = systemRows.map(row => 100 - number(row.cpu_idle_pct));
      drawLineChart('cpuChart', [
        { name: 'CPU used', color: '#1264a3', values: cpuUsed },
        { name: 'CPU system', color: '#b96b00', values: systemRows.map(row => row.cpu_sys_pct) }
      ], { yMin: 0, yMax: Math.max(100, max(cpuUsed)), unit: '%' });

      drawLineChart('memoryChart', [
        { name: 'Used GB', color: '#1264a3', values: systemRows.map(row => number(row.mem_used_mb) / 1024) },
        { name: 'Wired GB', color: '#bd2b2b', values: systemRows.map(row => number(row.mem_wired_mb) / 1024) },
        { name: 'Compressed GB', color: '#1f8a4c', values: systemRows.map(row => number(row.mem_compressed_mb) / 1024) }
      ], { yMin: 0 });

      drawLineChart('pressureChart', [
        { name: 'Free memory %', color: '#1f8a4c', values: systemRows.map(row => row.memory_pressure || 0) }
      ], { yMin: 0, yMax: 100, unit: '%' });

      drawLineChart('loadChart', [
        { name: '1m', color: '#1264a3', values: systemRows.map(row => row.load_1m) },
        { name: '5m', color: '#b96b00', values: systemRows.map(row => row.load_5m) },
        { name: '15m', color: '#657080', values: systemRows.map(row => row.load_15m) }
      ]);

      drawLineChart('swapChart', [
        { name: 'Swapins', color: '#1264a3', values: systemRows.map(row => row.swapins) },
        { name: 'Swapouts', color: '#bd2b2b', values: systemRows.map(row => row.swapouts) }
      ]);

      drawLineChart('processThreadChart', [
        { name: 'Processes', color: '#1264a3', values: systemRows.map(row => row.process_count) },
        { name: 'Threads', color: '#b96b00', values: systemRows.map(row => row.thread_count) }
      ]);
    }

    renderKpis();
    renderAlerts();
    renderTopProcesses();
    renderCharts();
    window.addEventListener('resize', renderCharts);
  </script>
</body>
</html>
EOF

echo "HTML report generated: $REPORT_HTML"
