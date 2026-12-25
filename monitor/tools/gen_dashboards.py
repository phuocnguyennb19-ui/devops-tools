#!/usr/bin/env python3
"""Generate the Grafana dashboards in config/grafana/dashboards/ (dashboards as code).

Edit this file, run `python3 tools/gen_dashboards.py`, rebuild the grafana image. Never edit the
JSON output by hand: it is overwritten. Datasource UIDs match
config/grafana/provisioning/datasources/datasources.yml.
"""
import json
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "config" / "grafana" / "dashboards"

PROM = {"type": "prometheus", "uid": "prometheus"}
LOKI = {"type": "loki", "uid": "loki"}
TEMPO = {"type": "tempo", "uid": "tempo"}

# Status colours are reserved for thresholds; series use Grafana's categorical palette.
GOOD, WARN, BAD = "green", "orange", "red"

# OpenResty access-log fields. The JSON key "host" (vhost) would clash with the Loki label `host`
# (the VM), so it is extracted under another name.
GW = '{service="openresty", stream="stdout"}'
GW_5XX = '{service="openresty", status_class="5"}'
GW_JSON = '| json vhost="host", status="status", uri="uri", request_time="request_time", upstream_status="upstream_status"'
GW_FILTER = '| vhost=~"$vhost"'

SPANS = 'span_kind=~"SPAN_KIND_SERVER|SPAN_KIND_CONSUMER", service=~"$service"'
FS = 'fstype!~"tmpfs|overlay|squashfs|nsfs|fuse.*"'
NET_DEV = 'device!~"lo|veth.*|br-.*|docker.*|virbr.*"'


def steps(*pairs):
    """steps((None, GOOD), (0.9, WARN), (0.95, BAD)) -> Grafana threshold steps."""
    return {"mode": "absolute", "steps": [{"color": c, "value": v} for v, c in pairs]}


def target(expr, legend="", ds=PROM, instant=False, fmt=None, ref="A"):
    t = {"datasource": ds, "expr": expr, "refId": ref, "legendFormat": legend}
    if ds is LOKI:
        t["queryType"] = "instant" if instant else "range"
    else:
        t["instant"] = instant
        t["range"] = not instant
    if fmt:
        t["format"] = fmt
    return t


def targets(*items, ds=PROM, instant=False, fmt=None):
    """items: (expr, legend) tuples."""
    return [target(e, l, ds, instant, fmt, chr(ord("A") + i)) for i, (e, l) in enumerate(items)]


def by_name(name, **props):
    """Field override matched on the displayed field/series name."""
    return {"matcher": {"id": "byName", "options": name},
            "properties": [{"id": k, "value": v} for k, v in props.items()]}


def by_regex(pattern, **props):
    return {"matcher": {"id": "byRegexp", "options": pattern},
            "properties": [{"id": k, "value": v} for k, v in props.items()]}


def fixed(colour):
    return {"mode": "fixed", "fixedColor": colour}


# HTTP status classes are states, so they wear the reserved status colours (never series colours).
STATUS_CLASS_COLOURS = [by_name("2xx", color=fixed(GOOD)), by_name("3xx", color=fixed("blue")),
                        by_name("4xx", color=fixed(WARN)), by_name("5xx", color=fixed(BAD))]


def timeseries(title, tgts, unit="short", desc="", stack=False, bars=False, minv=0, maxv=None,
               thresholds=None, legend_calcs=("mean", "max"), overrides=()):
    custom = {
        "drawStyle": "bars" if bars else "line",
        "lineWidth": 2,
        "fillOpacity": 70 if bars else (25 if stack else 8),
        "showPoints": "never",
        "spanNulls": False,
        "axisSoftMin": minv,
        "stacking": {"mode": "normal" if stack else "none", "group": "A"},
        "thresholdsStyle": {"mode": "dashed" if thresholds else "off"},
    }
    defaults = {"unit": unit, "custom": custom, "color": {"mode": "palette-classic"}}
    if maxv is not None:
        defaults["max"] = maxv
    if thresholds:
        defaults["thresholds"] = thresholds
    return {
        "type": "timeseries", "title": title, "description": desc, "targets": tgts,
        "datasource": tgts[0]["datasource"],
        "fieldConfig": {"defaults": defaults, "overrides": list(overrides)},
        "options": {
            "legend": {"displayMode": "table", "placement": "bottom", "calcs": list(legend_calcs),
                       "showLegend": True},
            "tooltip": {"mode": "multi", "sort": "desc"},
        },
    }


def stat(title, tgt, unit="short", th=None, desc="", decimals=None, mappings=None, graph=False):
    defaults = {"unit": unit, "color": {"mode": "thresholds"},
                "thresholds": th or steps((None, "text"))}
    if decimals is not None:
        defaults["decimals"] = decimals
    if mappings:
        defaults["mappings"] = mappings
    return {
        "type": "stat", "title": title, "description": desc, "targets": [tgt],
        "datasource": tgt["datasource"],
        "fieldConfig": {"defaults": defaults, "overrides": []},
        "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                    "colorMode": "background" if th else "none",
                    "graphMode": "area" if graph else "none",
                    "textMode": "value", "justifyMode": "center", "wideLayout": True},
    }


def bargauge(title, tgt, unit="percentunit", th=None, desc="", maxv=1):
    return {
        "type": "bargauge", "title": title, "description": desc, "targets": [tgt],
        "datasource": tgt["datasource"],
        "fieldConfig": {"defaults": {"unit": unit, "min": 0, "max": maxv,
                                     "color": {"mode": "thresholds"},
                                     "thresholds": th or steps((None, GOOD))}, "overrides": []},
        "options": {"orientation": "horizontal", "displayMode": "basic", "showUnfilled": True,
                    "valueMode": "text", "namePlacement": "left",
                    "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False}},
    }


def table(title, tgts, desc="", unit="short", exclude=(), rename=None, sort=None, cell_th=None,
          mappings=None, units=None, no_value=None):
    """units: {displayed column name: unit} for merged tables, where columns differ."""
    transformations = [{"id": "merge", "options": {}}] if len(tgts) > 1 else []
    rename = dict(rename or {})
    if "Value" in rename:
        rename.setdefault("Value #A", rename["Value"])
    excluded = {k: True for k in ("Time", "__name__", *exclude)}
    if "Value" in exclude:
        excluded["Value #A"] = True
    transformations.append({"id": "organize", "options": {
        "excludeByName": excluded, "renameByName": rename}})
    if sort:
        transformations.append({"id": "sortBy", "options": {"sort": [{"field": sort, "desc": True}]}})
    defaults = {"unit": unit, "custom": {"align": "auto", "cellOptions": {"type": "auto"}}}
    colour_overrides = []
    if cell_th:
        col, th = cell_th
        colour_overrides.append(by_name(col, thresholds=th, color={"mode": "thresholds"},
                                        **{"custom.cellOptions": {"type": "color-background", "mode": "basic"}}))
    if mappings:
        defaults["mappings"] = mappings
    if no_value:
        defaults["noValue"] = no_value
    overrides = [by_name(col, unit=u) for col, u in (units or {}).items()] + colour_overrides
    return {
        "type": "table", "title": title, "description": desc, "targets": tgts,
        "datasource": tgts[0]["datasource"], "transformations": transformations,
        "fieldConfig": {"defaults": defaults, "overrides": overrides},
        "options": {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
    }


def logs(title, expr, desc=""):
    return {
        "type": "logs", "title": title, "description": desc, "datasource": LOKI,
        "targets": [target(expr, ds=LOKI)],
        "options": {"showTime": True, "wrapLogMessage": True, "prettifyLogMessage": False,
                    "enableLogDetails": True, "sortOrder": "Descending", "dedupStrategy": "none"},
    }


def text(title, content):
    return {"type": "text", "title": title, "options": {"mode": "markdown", "content": content}}


def row(title):
    return {"type": "row", "title": title, "collapsed": False, "panels": []}


class Layout:
    """Places panels left to right on Grafana's 24-column grid, wrapping rows."""

    def __init__(self):
        self.panels, self.x, self.y, self.row_h = [], 0, 0, 0

    def add(self, panel, w=24, h=8):
        if panel["type"] == "row":
            self.newline()
            w, h = 24, 1
        if self.x + w > 24:
            self.newline()
        panel["id"] = len(self.panels) + 1
        panel["gridPos"] = {"x": self.x, "y": self.y, "w": w, "h": h}
        self.panels.append(panel)
        self.x += w
        self.row_h = max(self.row_h, h)
        if panel["type"] == "row":
            self.newline()

    def newline(self):
        if self.x:
            self.y += self.row_h
        self.x, self.row_h = 0, 0


def var_custom(name, label, options, default):
    """options: [(text, value)]"""
    return {
        "type": "custom", "name": name, "label": label,
        "query": ", ".join(f"{t} : {v}" for t, v in options),
        "current": {"text": next(t for t, v in options if v == default), "value": default},
        "options": [{"text": t, "value": v, "selected": v == default} for t, v in options],
        "hide": 0,
    }


def var_text(name, label, default=""):
    return {"type": "textbox", "name": name, "label": label, "query": default,
            "current": {"text": default, "value": default}, "hide": 0}


def var_query(name, label, ds, query, multi=True, all_value=".+", regex=""):
    return {
        "type": "query", "name": name, "label": label, "datasource": ds,
        "query": query, "definition": query if isinstance(query, str) else "",
        "refresh": 2, "sort": 1, "multi": multi, "includeAll": multi,
        "allValue": all_value if multi else None, "regex": regex,
        "current": {"text": "All", "value": "$__all"} if multi else {}, "hide": 0,
    }


def dashboard(uid, title, layout, tags, variables=(), desc="", time_from="now-6h"):
    return {
        "uid": uid, "title": title, "description": desc,
        "tags": ["monitor", *tags], "timezone": "browser", "editable": False,
        "graphTooltip": 1, "refresh": "1m", "schemaVersion": 39, "version": 1,
        "time": {"from": time_from, "to": "now"},
        "templating": {"list": list(variables)},
        "annotations": {"list": [{
            "builtIn": 1, "datasource": {"type": "grafana", "uid": "-- Grafana --"},
            "enable": True, "hide": True, "iconColor": "rgba(0, 211, 255, 1)",
            "name": "Annotations & Alerts", "type": "dashboard"}]},
        "links": [{"type": "dashboards", "tags": ["monitor"], "asDropdown": True,
                   "title": "Monitor dashboards", "includeVars": False, "keepTime": True}],
        "panels": layout.panels,
    }


# --------------------------------------------------------------------------------------------
# SRE Overview
# --------------------------------------------------------------------------------------------
def sre_overview():
    L = Layout()
    slo_budget = "(1 - $slo)"
    err = lambda r: f'(sum(count_over_time({GW_5XX}[{r}])) or vector(0))'
    tot = lambda r: f'sum(count_over_time({GW}[{r}]))'

    L.add(text("How to read this", (
        "**SLI** = share of gateway requests (OpenResty access log) answered without a **5xx**. "
        "**Error budget** = `1 - SLO` of requests over 30 days. **Burn rate** = how fast the budget "
        "is spent: `1` uses it exactly in 30 days; `14.4` over 1h (or `6` over 6h) spends 2% (5%) "
        "of the monthly budget and is page-worthy. Choose the SLO at the top. Latency is "
        "`request_time` (client to OpenResty to upstream and back).")), w=24, h=3)

    L.add(row("Gateway SLO (OpenResty, last 30 days)"))
    L.add(stat("Availability (30d)", target(f"1 - ({err('30d')} / {tot('30d')})", ds=LOKI, instant=True),
               unit="percentunit", decimals=3,
               th=steps((None, BAD), (0.99, WARN), (0.999, GOOD)),
               desc="Non-5xx share of all gateway requests in the last 30 days."), w=6, h=5)
    L.add(stat("Error budget remaining (30d)",
               target(f"1 - (({err('30d')} / {tot('30d')}) / {slo_budget})", ds=LOKI, instant=True),
               unit="percentunit", decimals=1,
               th=steps((None, BAD), (0.25, WARN), (0.5, GOOD)),
               desc="1 = untouched, 0 = spent, negative = SLO broken."), w=6, h=5)
    L.add(stat("Burn rate 1h", target(f"({err('1h')} / {tot('1h')}) / {slo_budget}", ds=LOKI, instant=True),
               decimals=2, th=steps((None, GOOD), (6, WARN), (14.4, BAD)),
               desc="> 14.4 sustained = 2% of the monthly budget per hour: page."), w=6, h=5)
    L.add(stat("Burn rate 6h", target(f"({err('6h')} / {tot('6h')}) / {slo_budget}", ds=LOKI, instant=True),
               decimals=2, th=steps((None, GOOD), (3, WARN), (6, BAD)),
               desc="> 6 sustained = 5% of the monthly budget in 6h: page."), w=6, h=5)

    L.add(row("Golden signals (gateway)"))
    L.add(timeseries("Traffic by status class",
                     [target(f'sum by (status_class) (count_over_time({{service="openresty", stream="stdout"}}[$__auto]))',
                             "{{status_class}}xx", LOKI)],
                     unit="short", stack=True, bars=True, legend_calcs=("sum",),
                     overrides=STATUS_CLASS_COLOURS,
                     desc="Requests per interval, stacked by status class."), w=12, h=8)
    L.add(timeseries("Error ratio (5xx) vs SLO budget",
                     [target(f"{err('$__auto')} / {tot('$__auto')}", "5xx ratio", LOKI)],
                     unit="percentunit",
                     thresholds=steps((None, GOOD), (0.001, BAD)),
                     overrides=[by_name("5xx ratio", color=fixed(BAD))],
                     desc="Dashed line marks 0.1% (the 99.9% SLO budget)."), w=12, h=8)
    L.add(timeseries("Latency (request_time)", [
        target(f"quantile_over_time(0.50, {GW} {GW_JSON} | unwrap request_time | __error__=\"\" [$__auto]) by (service)", "p50", LOKI, ref="A"),
        target(f"quantile_over_time(0.95, {GW} {GW_JSON} | unwrap request_time | __error__=\"\" [$__auto]) by (service)", "p95", LOKI, ref="B"),
        target(f"quantile_over_time(0.99, {GW} {GW_JSON} | unwrap request_time | __error__=\"\" [$__auto]) by (service)", "p99", LOKI, ref="C"),
    ], unit="s"), w=12, h=8)
    L.add(timeseries("Saturation: active connections (stub_status)", targets(
        ("nginx_connections_active", "active"),
        ("nginx_connections_waiting", "waiting (keep-alive)"),
    ), unit="short"), w=12, h=8)

    L.add(row("Platform health"))
    L.add(stat("Targets down", target("count(up == 0) or vector(0)", instant=True),
               th=steps((None, GOOD), (1, BAD)), desc="Prometheus scrape targets failing now."), w=4, h=4)
    L.add(stat("Critical alerts firing",
               target('count(ALERTS{alertstate="firing", severity="critical"}) or vector(0)', instant=True),
               th=steps((None, GOOD), (1, BAD))), w=4, h=4)
    L.add(stat("Warning alerts firing",
               target('count(ALERTS{alertstate="firing", severity="warning"}) or vector(0)', instant=True),
               th=steps((None, GOOD), (1, WARN))), w=4, h=4)
    L.add(stat("Host CPU", target('1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m]))', instant=True),
               unit="percentunit", th=steps((None, GOOD), (0.75, WARN), (0.9, BAD))), w=4, h=4)
    L.add(stat("Host memory used",
               target("1 - sum(node_memory_MemAvailable_bytes) / sum(node_memory_MemTotal_bytes)", instant=True),
               unit="percentunit", th=steps((None, GOOD), (0.8, WARN), (0.9, BAD))), w=4, h=4)
    L.add(stat("Lowest disk free",
               target(f"min(node_filesystem_avail_bytes{{{FS}}} / node_filesystem_size_bytes{{{FS}}})", instant=True),
               unit="percentunit", th=steps((None, BAD), (0.1, WARN), (0.2, GOOD))), w=4, h=4)
    L.add(table("Firing alerts", [target('ALERTS{alertstate="firing", severity!="none"}', instant=True, fmt="table")],
                exclude=("Value", "alertstate"), no_value="No alerts firing",
                desc="Alerts firing in Prometheus (Alertmanager sends them to Telegram)."), w=12, h=8)
    L.add(table("Containers: restarts (24h) and memory", [
        target('max by (name) (changes(container_start_time_seconds{name!=""}[24h]))', instant=True, fmt="table", ref="A"),
        target('max by (name) (container_memory_working_set_bytes{name!=""})', instant=True, fmt="table", ref="B"),
    ], rename={"name": "container", "Value #A": "restarts 24h", "Value #B": "memory"},
        units={"memory": "bytes"}, sort="restarts 24h"), w=12, h=8)

    L.add(row("Services (from traces)"))
    L.add(table("Services: RED now (5m)", [
        target('sum by (service) (rate(traces_spanmetrics_calls_total{span_kind=~"SPAN_KIND_SERVER|SPAN_KIND_CONSUMER"}[5m]))',
               instant=True, fmt="table", ref="A"),
        target('(sum by (service) (rate(traces_spanmetrics_calls_total{span_kind=~"SPAN_KIND_SERVER|SPAN_KIND_CONSUMER", status_code="STATUS_CODE_ERROR"}[5m])) '
               'or 0 * sum by (service) (rate(traces_spanmetrics_calls_total{span_kind=~"SPAN_KIND_SERVER|SPAN_KIND_CONSUMER"}[5m]))) '
               '/ sum by (service) (rate(traces_spanmetrics_calls_total{span_kind=~"SPAN_KIND_SERVER|SPAN_KIND_CONSUMER"}[5m]))',
               instant=True, fmt="table", ref="B"),
        target('histogram_quantile(0.95, sum by (service, le) (rate(traces_spanmetrics_latency_bucket{span_kind=~"SPAN_KIND_SERVER|SPAN_KIND_CONSUMER"}[5m])))',
               instant=True, fmt="table", ref="C"),
    ], rename={"Value #A": "req/s", "Value #B": "error ratio", "Value #C": "p95"}, sort="error ratio",
        units={"req/s": "reqps", "error ratio": "percentunit", "p95": "s"},
        no_value="No service sends traces yet",
        desc="Server/consumer spans of every service that sends traces. Details: Services (traces) dashboard."),
        w=24, h=6)

    variables = [var_custom("slo", "SLO", [("99.9%", "0.999"), ("99.5%", "0.995"), ("99%", "0.99")], "0.999")]
    return dashboard("monitor-sre-overview", "SRE Overview", L, ["sre", "slo"], variables,
                     desc="Gateway SLO, golden signals and platform health.", time_from="now-24h")


# --------------------------------------------------------------------------------------------
# Gateway (OpenResty)
# --------------------------------------------------------------------------------------------
def gateway():
    L = Layout()
    base = f"{GW} {GW_JSON} {GW_FILTER}"
    L.add(row("Requests (access log)"))
    L.add(timeseries("Requests by vhost", [target(
        f"sum by (vhost) (count_over_time({base} [$__auto]))", "{{vhost}}", LOKI)],
        stack=True, bars=True, legend_calcs=("sum",)), w=12, h=8)
    L.add(timeseries("5xx by vhost", [target(
        f'sum by (vhost) (count_over_time({base} | status=~"5.." [$__auto]))', "{{vhost}}", LOKI)],
        stack=True, bars=True, legend_calcs=("sum",)), w=12, h=8)
    L.add(timeseries("p95 latency by vhost", [target(
        f'quantile_over_time(0.95, {base} | unwrap request_time | __error__="" [$__auto]) by (vhost)',
        "{{vhost}}", LOKI)], unit="s"), w=12, h=8)
    L.add(timeseries("Upstream status (non-2xx)", [target(
        f'sum by (upstream_status) (count_over_time({base} | upstream_status!~"2..|" [$__auto]))',
        "{{upstream_status}}", LOKI)], stack=True, bars=True, legend_calcs=("sum",),
        overrides=[by_regex("5.*", color=fixed(BAD)), by_regex("4.*", color=fixed(WARN))],
        desc="Status returned by the backend; 502/504 with no upstream_status = backend unreachable."), w=12, h=8)
    L.add(table("Top URIs by 5xx (selected range)", [target(
        f'topk(15, sum by (vhost, uri) (count_over_time({base} | status=~"5.." [$__range])))',
        ds=LOKI, instant=True, fmt="table")], rename={"Value": "5xx"}, sort="5xx"), w=12, h=9)
    L.add(table("Slowest URIs p95 (selected range)", [target(
        f'topk(15, quantile_over_time(0.95, {base} | unwrap request_time | __error__="" [$__range]) by (vhost, uri))',
        ds=LOKI, instant=True, fmt="table")], unit="s", rename={"Value": "p95"}, sort="p95"), w=12, h=9)

    L.add(row("Connections (stub_status via nginx-exporter)"))
    L.add(stat("Exporter can read stub_status", target("nginx_up", instant=True),
               th=steps((None, BAD), (1, GOOD)),
               mappings=[{"type": "value", "options": {"0": {"text": "DOWN"}, "1": {"text": "UP"}}}]), w=4, h=8)
    L.add(timeseries("Connections by state", targets(
        ("nginx_connections_reading", "reading"), ("nginx_connections_writing", "writing"),
        ("nginx_connections_waiting", "waiting")), stack=True), w=10, h=8)
    L.add(timeseries("Requests/s and dropped connections/s", targets(
        ("rate(nginx_http_requests_total[$__rate_interval])", "requests/s"),
        ("rate(nginx_connections_accepted[$__rate_interval]) - rate(nginx_connections_handled[$__rate_interval])",
         "dropped/s")), unit="reqps"), w=10, h=8)

    L.add(row("Log lines"))
    L.add(logs("5xx requests", f'{base} | status=~"5.."'), w=24, h=10)

    variables = [var_text("vhost", "vhost (regex)", ".*")]
    return dashboard("monitor-gateway", "Gateway (OpenResty)", L, ["gateway", "nginx"], variables)


# --------------------------------------------------------------------------------------------
# Host
# --------------------------------------------------------------------------------------------
def host():
    L = Layout()
    L.add(stat("Uptime", target("time() - max(node_boot_time_seconds)", instant=True), unit="s"), w=4, h=4)
    L.add(stat("CPU cores", target('count(count by (cpu) (node_cpu_seconds_total{mode="idle"}))', instant=True)), w=4, h=4)
    L.add(stat("Memory total", target("sum(node_memory_MemTotal_bytes)", instant=True), unit="bytes"), w=4, h=4)
    L.add(stat("Load 5m per core", target(
        'max(node_load5) / count(count by (cpu) (node_cpu_seconds_total{mode="idle"}))', instant=True),
        decimals=2, th=steps((None, GOOD), (0.8, WARN), (1.5, BAD))), w=4, h=4)
    L.add(stat("OOM kills (24h)", target("sum(increase(node_vmstat_oom_kill[24h])) or vector(0)", instant=True),
               decimals=0, th=steps((None, GOOD), (1, WARN))), w=4, h=4)
    L.add(stat("Clock offset", target("max(abs(node_timex_offset_seconds))", instant=True), unit="s",
               th=steps((None, GOOD), (0.05, WARN), (0.5, BAD))), w=4, h=4)

    L.add(row("CPU & memory"))
    L.add(timeseries("CPU by mode", [target(
        'sum by (mode) (rate(node_cpu_seconds_total{mode!="idle"}[$__rate_interval])) '
        '/ scalar(count(count by (cpu) (node_cpu_seconds_total{mode="idle"})))', "{{mode}}")],
        unit="percentunit", stack=True, maxv=1), w=12, h=8)
    L.add(timeseries("Load average", targets(("node_load1", "1m"), ("node_load5", "5m"), ("node_load15", "15m"))), w=12, h=8)
    L.add(timeseries("Memory", targets(
        ("node_memory_MemTotal_bytes - node_memory_MemAvailable_bytes", "used"),
        ("node_memory_Cached_bytes + node_memory_Buffers_bytes", "page cache + buffers"),
        ("node_memory_MemAvailable_bytes", "available")), unit="bytes"), w=12, h=8)
    L.add(timeseries("Pressure stall (some, share of time)", targets(
        ("rate(node_pressure_cpu_waiting_seconds_total[$__rate_interval])", "cpu"),
        ("rate(node_pressure_memory_waiting_seconds_total[$__rate_interval])", "memory"),
        ("rate(node_pressure_io_waiting_seconds_total[$__rate_interval])", "io")), unit="percentunit",
        desc="PSI: share of time at least one task waited on the resource. Empty if the kernel has PSI off."), w=12, h=8)

    L.add(row("Disk"))
    L.add(bargauge("Filesystem used", target(
        f"1 - node_filesystem_avail_bytes{{{FS}}} / node_filesystem_size_bytes{{{FS}}}", "{{mountpoint}}", instant=True),
        th=steps((None, GOOD), (0.8, WARN), (0.9, BAD))), w=8, h=8)
    L.add(timeseries("Disk busy (io time)", [target(
        "rate(node_disk_io_time_seconds_total[$__rate_interval])", "{{device}}")], unit="percentunit", maxv=1), w=8, h=8)
    L.add(timeseries("Disk throughput (read + write)", targets(
        ("sum by (device) (rate(node_disk_read_bytes_total[$__rate_interval]))", "{{device}} read"),
        ("sum by (device) (rate(node_disk_written_bytes_total[$__rate_interval]))", "{{device}} write")),
        unit="Bps"), w=8, h=8)

    L.add(row("Network"))
    L.add(timeseries("Received", [target(
        f"rate(node_network_receive_bytes_total{{{NET_DEV}}}[$__rate_interval])", "{{device}}")], unit="Bps"), w=8, h=8)
    L.add(timeseries("Transmitted", [target(
        f"rate(node_network_transmit_bytes_total{{{NET_DEV}}}[$__rate_interval])", "{{device}}")], unit="Bps"), w=8, h=8)
    L.add(timeseries("Errors + drops", [target(
        f"sum by (device) (rate(node_network_receive_errs_total{{{NET_DEV}}}[$__rate_interval]) "
        f"+ rate(node_network_transmit_errs_total{{{NET_DEV}}}[$__rate_interval]) "
        f"+ rate(node_network_receive_drop_total{{{NET_DEV}}}[$__rate_interval]) "
        f"+ rate(node_network_transmit_drop_total{{{NET_DEV}}}[$__rate_interval]))", "{{device}}")],
        unit="pps"), w=8, h=8)
    return dashboard("monitor-host", "Host", L, ["host", "node"])


# --------------------------------------------------------------------------------------------
# Containers
# --------------------------------------------------------------------------------------------
def containers():
    L = Layout()
    sel = 'name=~"$container"'
    L.add(stat("Containers", target(f'count(count by (name) (container_start_time_seconds{{{sel}}}))', instant=True)), w=6, h=4)
    L.add(stat("Restarts (1h)", target(
        f'sum(changes(container_start_time_seconds{{{sel}}}[1h])) or vector(0)', instant=True),
        decimals=0, th=steps((None, GOOD), (1, WARN), (3, BAD))), w=6, h=4)
    L.add(stat("OOM events (24h)", target(
        f'sum(increase(container_oom_events_total{{{sel}}}[24h])) or vector(0)', instant=True),
        decimals=0, th=steps((None, GOOD), (1, BAD))), w=6, h=4)
    L.add(stat("CPU used (cores)", target(
        f'sum(rate(container_cpu_usage_seconds_total{{{sel}}}[5m]))', instant=True), decimals=2), w=6, h=4)

    L.add(row("Resources"))
    L.add(timeseries("CPU (cores)", [target(
        f'sum by (name) (rate(container_cpu_usage_seconds_total{{{sel}}}[$__rate_interval]))', "{{name}}")]), w=12, h=9)
    L.add(timeseries("Memory working set", [target(
        f'max by (name) (container_memory_working_set_bytes{{{sel}}})', "{{name}}")], unit="bytes"), w=12, h=9)
    L.add(timeseries("Memory vs limit", [target(
        f'max by (name) (container_memory_working_set_bytes{{{sel}}} / (container_spec_memory_limit_bytes{{{sel}}} > 0))',
        "{{name}}")], unit="percentunit", maxv=1, thresholds=steps((None, GOOD), (0.9, BAD)),
        desc="Only containers with a memory limit."), w=12, h=9)
    L.add(timeseries("CPU throttled periods", [target(
        f'max by (name) (rate(container_cpu_cfs_throttled_periods_total{{{sel}}}[$__rate_interval]) '
        f'/ rate(container_cpu_cfs_periods_total{{{sel}}}[$__rate_interval]))', "{{name}}")],
        unit="percentunit", maxv=1, desc="Only containers with a CPU quota (cpus:)."), w=12, h=9)

    L.add(row("Network & disk"))
    L.add(timeseries("Network received", [target(
        f'sum by (name) (rate(container_network_receive_bytes_total{{{sel}}}[$__rate_interval]))', "{{name}}")],
        unit="Bps"), w=12, h=8)
    L.add(timeseries("Network transmitted", [target(
        f'sum by (name) (rate(container_network_transmit_bytes_total{{{sel}}}[$__rate_interval]))', "{{name}}")],
        unit="Bps"), w=12, h=8)
    L.add(timeseries("Disk read", [target(
        f'sum by (name) (rate(container_fs_reads_bytes_total{{{sel}}}[$__rate_interval]))', "{{name}}")],
        unit="Bps"), w=12, h=8)
    L.add(timeseries("Disk write", [target(
        f'sum by (name) (rate(container_fs_writes_bytes_total{{{sel}}}[$__rate_interval]))', "{{name}}")],
        unit="Bps"), w=12, h=8)

    L.add(table("All containers (now)", [
        target(f'max by (name, container_label_com_docker_compose_project, container_label_com_docker_compose_service) '
               f'(container_memory_working_set_bytes{{{sel}}})', instant=True, fmt="table", ref="A"),
        target(f'max by (name, container_label_com_docker_compose_project, container_label_com_docker_compose_service) '
               f'(changes(container_start_time_seconds{{{sel}}}[24h]))', instant=True, fmt="table", ref="B"),
        target(f'sum by (name, container_label_com_docker_compose_project, container_label_com_docker_compose_service) '
               f'(rate(container_cpu_usage_seconds_total{{{sel}}}[5m]))', instant=True, fmt="table", ref="C"),
    ], rename={"name": "container", "container_label_com_docker_compose_project": "project",
               "container_label_com_docker_compose_service": "service",
               "Value #A": "memory", "Value #B": "restarts 24h", "Value #C": "cpu cores"},
        units={"memory": "bytes", "restarts 24h": "short", "cpu cores": "short"}, sort="memory"), w=24, h=10)

    variables = [var_query("container", "Container", PROM,
                           {"query": 'label_values(container_start_time_seconds{name!=""}, name)',
                            "refId": "PrometheusVariableQueryEditor-VariableQuery", "qryType": 1})]
    return dashboard("monitor-containers", "Containers", L, ["containers", "cadvisor"], variables)


# --------------------------------------------------------------------------------------------
# Logs
# --------------------------------------------------------------------------------------------
def logs_dashboard():
    L = Layout()
    sel = '{job=~"$job", service=~"$service"}'
    # Backticks: a raw LogQL string, so \b reaches the regex engine as a word boundary.
    err = '|~ `(?i)(level=(error|fatal)|"level":"(error|fatal)"|\\b(error|fatal|panic|exception)\\b)`'
    L.add(timeseries("Log volume by service", [target(
        f"sum by (service) (count_over_time({sel} [$__auto]))", "{{service}}", LOKI)],
        stack=True, bars=True, legend_calcs=("sum",)), w=12, h=8)
    L.add(timeseries("Error-looking lines by service", [target(
        f"sum by (service) (count_over_time({sel} {err} [$__auto]))", "{{service}}", LOKI)],
        stack=True, bars=True, legend_calcs=("sum",),
        desc="Lines matching error/fatal/panic/exception or level=error. A heuristic, not a parsed level."), w=12, h=8)
    L.add(logs("Logs", f'{sel} |~ "$search"'), w=24, h=16)
    L.add(logs("Error-looking lines", f'{sel} {err} |~ "$search"'), w=24, h=12)
    variables = [
        var_query("job", "Source", LOKI, "label_values(job)",
                  regex=""),
        var_query("service", "Service", LOKI, "label_values(service)"),
        var_text("search", "Search (regex)", ""),
    ]
    variables[0]["allValue"] = ".+"
    return dashboard("monitor-logs", "Logs", L, ["logs", "loki"], variables, time_from="now-1h")


# --------------------------------------------------------------------------------------------
# Datastores
# --------------------------------------------------------------------------------------------
def datastores():
    L = Layout()
    updown = [{"type": "value", "options": {"0": {"text": "DOWN"}, "1": {"text": "UP"}}}]
    L.add(row("PostgreSQL"))
    L.add(stat("PostgreSQL", target('pg_up{instance=~"$pg"}', "{{instance}}", instant=True), th=steps((None, BAD), (1, GOOD)),
               mappings=updown), w=4, h=4)
    L.add(stat("Connections used", target(
        'max(sum by (instance) (pg_stat_activity_count{instance=~"$pg"}) / on (instance) max by (instance) (pg_settings_max_connections{instance=~"$pg"}))', instant=True),
        unit="percentunit", th=steps((None, GOOD), (0.7, WARN), (0.85, BAD))), w=4, h=4)
    L.add(stat("Cache hit ratio", target(
        'sum(rate(pg_stat_database_blks_hit{instance=~"$pg"}[5m])) / (sum(rate(pg_stat_database_blks_hit{instance=~"$pg"}[5m])) + sum(rate(pg_stat_database_blks_read{instance=~"$pg"}[5m])))',
        instant=True), unit="percentunit", decimals=2, th=steps((None, BAD), (0.9, WARN), (0.99, GOOD))), w=4, h=4)
    L.add(stat("Deadlocks (24h)", target('sum(increase(pg_stat_database_deadlocks{instance=~"$pg"}[24h])) or vector(0)', instant=True),
               decimals=0, th=steps((None, GOOD), (1, WARN))), w=4, h=4)
    L.add(stat("Largest database", target('max(pg_database_size_bytes{instance=~"$pg"})', instant=True), unit="bytes"), w=4, h=4)
    L.add(stat("Exporter scrape errors", target('max(pg_exporter_last_scrape_error{instance=~"$pg"})', instant=True),
               th=steps((None, GOOD), (1, BAD))), w=4, h=4)
    L.add(timeseries("Connections by state", [target(
        'sum by (instance, state) (pg_stat_activity_count{instance=~"$pg"})', "{{instance}} {{state}}")], stack=True), w=12, h=8)
    L.add(timeseries("Transactions/s by database", targets(
        ('sum by (instance, datname) (rate(pg_stat_database_xact_commit{instance=~"$pg"}[$__rate_interval]))', "{{instance}}/{{datname}} commit"),
        ('sum by (instance, datname) (rate(pg_stat_database_xact_rollback{instance=~"$pg"}[$__rate_interval]))', "{{instance}}/{{datname}} rollback")),
        unit="ops"), w=12, h=8)
    L.add(timeseries("Rows/s (all databases)", targets(
        ('sum(rate(pg_stat_database_tup_fetched{instance=~"$pg"}[$__rate_interval]))', "fetched"),
        ('sum(rate(pg_stat_database_tup_inserted{instance=~"$pg"}[$__rate_interval]))', "inserted"),
        ('sum(rate(pg_stat_database_tup_updated{instance=~"$pg"}[$__rate_interval]))', "updated"),
        ('sum(rate(pg_stat_database_tup_deleted{instance=~"$pg"}[$__rate_interval]))', "deleted")), unit="rowsps"), w=12, h=8)
    L.add(timeseries("Database size", [target('pg_database_size_bytes{instance=~"$pg"}', "{{instance}}/{{datname}}")], unit="bytes"), w=12, h=8)

    L.add(row("Kafka"))
    L.add(stat("Brokers", target("max(kafka_brokers)", instant=True), th=steps((None, BAD), (1, GOOD))), w=4, h=4)
    L.add(stat("Under-replicated partitions", target(
        "sum(kafka_topic_partition_under_replicated_partition) or vector(0)", instant=True),
        th=steps((None, GOOD), (1, BAD))), w=4, h=4)
    L.add(stat("Total consumer lag", target("sum(kafka_consumergroup_lag_sum) or vector(0)", instant=True),
               th=steps((None, GOOD), (10000, WARN))), w=4, h=4)
    L.add(stat("Topics", target("count(count by (topic) (kafka_topic_partitions))", instant=True)), w=4, h=4)
    L.add(stat("Partitions", target("sum(kafka_topic_partitions)", instant=True)), w=4, h=4)
    L.add(stat("Consumer groups", target("count(count by (consumergroup) (kafka_consumergroup_members))", instant=True)), w=4, h=4)
    L.add(timeseries("Consumer lag by group / topic", [target(
        "sum by (consumergroup, topic) (kafka_consumergroup_lag_sum)", "{{consumergroup}} / {{topic}}")]), w=12, h=8)
    L.add(timeseries("Messages in/s by topic", [target(
        'sum by (topic) (rate(kafka_topic_partition_current_offset{topic!~"__.*"}[$__rate_interval]))', "{{topic}}")],
        unit="short"), w=12, h=8)
    return dashboard("monitor-datastores", "Datastores (PostgreSQL, Kafka)", L, ["postgres", "kafka"],
                     [var_query("pg", "PostgreSQL server", PROM, "label_values(pg_up, instance)")])


# --------------------------------------------------------------------------------------------
# Monitoring stack (self-monitoring)
# --------------------------------------------------------------------------------------------
def stack():
    L = Layout()
    updown = [{"type": "value", "options": {"0": {"text": "DOWN"}, "1": {"text": "UP"}}}]
    L.add(table("Scrape targets", [target("up", instant=True, fmt="table")],
                rename={"Value": "up"}, cell_th=("up", steps((None, BAD), (1, GOOD))), mappings=updown,
                sort=None), w=12, h=10)
    L.add(timeseries("Scrape duration by job", [target("max by (job) (scrape_duration_seconds)", "{{job}}")],
                     unit="s"), w=12, h=10)

    L.add(row("Prometheus"))
    L.add(timeseries("Active series", [target("prometheus_tsdb_head_series", "series")]), w=8, h=8)
    L.add(timeseries("Samples ingested/s", [target(
        "sum(rate(prometheus_tsdb_head_samples_appended_total[$__rate_interval]))", "samples/s")]), w=8, h=8)
    L.add(timeseries("TSDB size on disk", [target(
        "prometheus_tsdb_storage_blocks_bytes + prometheus_tsdb_wal_storage_size_bytes", "blocks + WAL")],
        unit="bytes"), w=8, h=8)
    L.add(timeseries("Rule evaluation failures/s", [target(
        "sum by (rule_group) (rate(prometheus_rule_evaluation_failures_total[$__rate_interval]))", "{{rule_group}}")]), w=8, h=8)

    L.add(row("Logs pipeline (Alloy, Loki)"))
    L.add(timeseries("Loki ingest (bytes/s)", [target(
        "sum(rate(loki_distributor_bytes_received_total[$__rate_interval]))", "received")], unit="Bps"), w=8, h=8)
    L.add(timeseries("Loki ingest (lines/s)", [target(
        "sum(rate(loki_distributor_lines_received_total[$__rate_interval]))", "lines/s")]), w=8, h=8)
    L.add(timeseries("Loki request p99 by route", [target(
        'histogram_quantile(0.99, sum by (le, route) (rate(loki_request_duration_seconds_bucket{route=~"loki_api_v1_push|loki_api_v1_query_range|loki_api_v1_query"}[$__rate_interval])))',
        "{{route}}")], unit="s"), w=8, h=8)
    L.add(timeseries("Alloy: entries sent / dropped", targets(
        ("sum(rate(loki_write_sent_entries_total[$__rate_interval]))", "sent"),
        ("sum(rate(loki_write_dropped_entries_total[$__rate_interval]))", "dropped"))), w=8, h=8)

    L.add(row("Traces (Tempo)"))
    L.add(timeseries("Spans received / refused", targets(
        ("sum(rate(tempo_distributor_spans_received_total[$__rate_interval]))", "received"),
        ("sum(rate(tempo_receiver_refused_spans[$__rate_interval])) or vector(0)", "refused"))), w=8, h=8)
    L.add(timeseries("Metrics-generator: spans in / discarded", targets(
        ("sum(rate(tempo_metrics_generator_spans_received_total[$__rate_interval]))", "received"),
        ("sum(rate(tempo_metrics_generator_spans_discarded_total[$__rate_interval])) or vector(0)", "discarded"))),
        w=8, h=8)
    L.add(timeseries("Metrics-generator active series", targets(
        ("sum(tempo_metrics_generator_registry_active_series)", "active"),
        ("sum(rate(tempo_metrics_generator_registry_series_limited_total[$__rate_interval])) or vector(0)", "limited/s")),
        desc="Span-metric series written to Prometheus. 'limited' > 0 means series are being dropped."), w=8, h=8)
    return dashboard("monitor-stack", "Monitoring stack", L, ["self-monitoring"])


# --------------------------------------------------------------------------------------------
# Services (RED from traces)
# --------------------------------------------------------------------------------------------
def services():
    L = Layout()
    calls = f"traces_spanmetrics_calls_total{{{SPANS}}}"
    errs = f'traces_spanmetrics_calls_total{{{SPANS}, status_code="STATUS_CODE_ERROR"}}'
    lat = f"traces_spanmetrics_latency_bucket{{{SPANS}}}"
    L.add(text("About", (
        "RED metrics computed by Tempo from the spans apps send (OTLP to `tempo:4317`/`tempo:4318`). "
        "Counted on **server/consumer** spans. Click a point with an exemplar (diamond) to open its trace.")),
        w=24, h=2)
    L.add(stat("Requests/s", target(f"sum(rate({calls}[5m]))", instant=True), unit="reqps", decimals=2), w=8, h=4)
    L.add(stat("Error ratio", target(f"(sum(rate({errs}[5m])) or vector(0)) / sum(rate({calls}[5m]))", instant=True),
               unit="percentunit", decimals=2, th=steps((None, GOOD), (0.01, WARN), (0.05, BAD))), w=8, h=4)
    L.add(stat("p95 latency", target(f"histogram_quantile(0.95, sum by (le) (rate({lat}[5m])))", instant=True),
               unit="s", th=steps((None, GOOD), (0.5, WARN), (1, BAD))), w=8, h=4)

    L.add(row("Rate, errors, duration by service"))
    L.add(timeseries("Requests/s", [target(f"sum by (service) (rate({calls}[$__rate_interval]))", "{{service}}")],
                     unit="reqps"), w=8, h=8)
    L.add(timeseries("Error ratio", [target(
        f"(sum by (service) (rate({errs}[$__rate_interval])) or (0 * sum by (service) (rate({calls}[$__rate_interval])))) "
        f"/ sum by (service) (rate({calls}[$__rate_interval]))", "{{service}}")], unit="percentunit"), w=8, h=8)
    p95 = target(f"histogram_quantile(0.95, sum by (service, le) (rate({lat}[$__rate_interval])))", "{{service}}")
    p95["exemplar"] = True
    L.add(timeseries("p95 latency", [p95], unit="s"), w=8, h=8)

    L.add(row("Endpoints (span name)"))
    L.add(table("Endpoints (selected range)", [
        target(f"round(sum by (service, span_name) (increase({calls}[$__range])))", instant=True, fmt="table", ref="A"),
        target(f"round(sum by (service, span_name) (increase({errs}[$__range])))", instant=True, fmt="table", ref="B"),
        target(f"histogram_quantile(0.95, sum by (service, span_name, le) (increase({lat}[$__range])))",
               instant=True, fmt="table", ref="C"),
    ], rename={"span_name": "endpoint", "Value #A": "calls", "Value #B": "errors", "Value #C": "p95"},
        units={"calls": "short", "errors": "short", "p95": "s"}, no_value="0", sort="errors"), w=24, h=10)

    L.add(row("Dependencies (service graph)"))
    L.add({"type": "nodeGraph", "title": "Service map", "datasource": TEMPO,
           "targets": [{"datasource": TEMPO, "queryType": "serviceMap", "refId": "A"}],
           "options": {}}, w=12, h=12)
    L.add(table("Calls between services (5m)", [
        target("sum by (client, server) (rate(traces_service_graph_request_total[5m]))", instant=True, fmt="table", ref="A"),
        target("sum by (client, server) (rate(traces_service_graph_request_failed_total[5m])) "
               "or (0 * sum by (client, server) (rate(traces_service_graph_request_total[5m])))",
               instant=True, fmt="table", ref="B"),
        target("histogram_quantile(0.95, sum by (client, server, le) (rate(traces_service_graph_request_server_seconds_bucket[5m])))",
               instant=True, fmt="table", ref="C"),
    ], rename={"Value #A": "req/s", "Value #B": "failed/s", "Value #C": "server p95"}, sort="failed/s",
        units={"req/s": "reqps", "failed/s": "reqps", "server p95": "s"}), w=12, h=12)

    variables = [var_query("service", "Service", PROM,
                           {"query": "label_values(traces_spanmetrics_calls_total, service)",
                            "refId": "PrometheusVariableQueryEditor-VariableQuery", "qryType": 1})]
    return dashboard("monitor-services", "Services (traces)", L, ["traces", "red"], variables, time_from="now-3h")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    built = {
        "sre-overview.json": sre_overview(),
        "gateway.json": gateway(),
        "host.json": host(),
        "containers.json": containers(),
        "logs.json": logs_dashboard(),
        "datastores.json": datastores(),
        "monitoring-stack.json": stack(),
        "services.json": services(),
    }
    for name, dash in built.items():
        (OUT / name).write_text(json.dumps(dash, indent=2) + "\n")
        print(f"wrote {OUT / name} ({len(dash['panels'])} panels)")


if __name__ == "__main__":
    main()
