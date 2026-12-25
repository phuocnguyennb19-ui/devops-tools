#!/usr/bin/env python3
"""Run every query of the generated dashboards against a live Prometheus and Loki.

Usage: python3 tools/check_dashboards.py [--prom URL] [--loki URL]
Reports per query: OK (data), EMPTY (valid, no series) or ERROR (rejected by the server).
Template variables are replaced by permissive values; Grafana macros by fixed windows.
"""
import argparse
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

DASH_DIR = Path(__file__).resolve().parent.parent / "config" / "grafana" / "dashboards"

SUBST = [
    ("$__rate_interval", "2m"), ("$__auto", "1m"), ("$__range", "1h"),
    ("$container", ".+"), ("$vhost", ".*"), ("$job", ".+"), ("$service", ".+"), ("$pg", ".+"),
    ("$search", ""), ("$slo", "0.999"),
]


def substitute(expr):
    for k, v in SUBST:
        expr = expr.replace(k, v)
    return expr


def get(url, params):
    full = f"{url}?{urllib.parse.urlencode(params)}"
    try:
        with urllib.request.urlopen(full, timeout=30) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        body = e.read().decode(errors="replace")
        try:
            return json.loads(body)
        except json.JSONDecodeError:
            return {"status": "error", "error": body[:300]}


def run(expr, ds, prom, loki):
    now = int(time.time())
    if ds == "prometheus":
        d = get(f"{prom}/api/v1/query", {"query": expr})
        if d.get("status") != "success":
            return "ERROR", d.get("error", "?")
        return ("OK" if d["data"]["result"] else "EMPTY"), ""
    is_log_query = not any(f in expr for f in ("count_over_time", "quantile_over_time", "rate(", "sum(", "vector("))
    if is_log_query:
        d = get(f"{loki}/loki/api/v1/query_range",
                {"query": expr, "start": now - 3600, "end": now, "limit": 5})
    else:
        d = get(f"{loki}/loki/api/v1/query", {"query": expr, "time": now})
    if d.get("status") != "success":
        return "ERROR", (d.get("error") or d.get("message") or json.dumps(d))[:300]
    return ("OK" if d["data"]["result"] else "EMPTY"), ""


def queries(dash):
    for p in dash["panels"]:
        for t in p.get("targets", []):
            if "expr" in t:  # Tempo service-map targets have no expression; Grafana checks those
                yield p["title"], t["datasource"]["type"], t["expr"]
    for v in dash.get("templating", {}).get("list", []):
        if v["type"] == "query":
            q = v["query"]["query"] if isinstance(v["query"], dict) else v["query"]
            yield f"variable ${v['name']}", v["datasource"]["type"], q


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--prom", default="http://127.0.0.1:19090")
    ap.add_argument("--loki", default="http://127.0.0.1:13100")
    a = ap.parse_args()
    totals = {"OK": 0, "EMPTY": 0, "ERROR": 0}
    for f in sorted(DASH_DIR.glob("*.json")):
        dash = json.loads(f.read_text())
        print(f"== {dash['title']}")
        for title, ds, expr in queries(dash):
            if expr.startswith("label_values("):
                # Grafana resolves these itself; check that the metric/label exists instead.
                inner = expr[len("label_values("):-1]
                if ds == "prometheus":
                    metric, label = inner.rsplit(",", 1)
                    status, err = run(f"count by ({label.strip()}) ({metric.strip()})", ds, a.prom, a.loki)
                else:
                    d = get(f"{a.loki}/loki/api/v1/label/{inner.strip()}/values", {})
                    status, err = ("OK" if d.get("data") else "EMPTY"), ""
            else:
                status, err = run(substitute(expr), ds, a.prom, a.loki)
            totals[status] += 1
            if status != "OK":
                print(f"  {status:5} [{ds}] {title}: {expr[:140]}" + (f"\n        -> {err}" if err else ""))
    print(f"\nOK={totals['OK']} EMPTY={totals['EMPTY']} ERROR={totals['ERROR']}")
    sys.exit(1 if totals["ERROR"] else 0)


if __name__ == "__main__":
    main()
