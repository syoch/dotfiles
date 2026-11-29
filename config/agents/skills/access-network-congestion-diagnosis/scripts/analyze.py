#!/usr/bin/env python3
"""Analyze speed-test CSV exports and diagnose directional congestion.

Reads one or more CSV files produced by a speed-test engine that records
per-request samples with these columns:

    time, direction, bytes, latency, bps, duration, serverTime,
    responseSize, loadedLatencies

(Cloudflare's @cloudflare/speedtest CSV export uses exactly this shape.
 Extra columns are ignored.)

For each file it reports, per direction:
  * aggregate throughput  (peak of the sum of concurrently in-flight transfers)
  * fastest single transfer
  * idle vs loaded latency, and the increase
  * multi-second stalls (packet-loss / retransmit signature)

Usage:
    analyze.py FILE [FILE ...] [--json OUT] [--stall-ms 1000]

Why aggregate throughput matters: a single TCP stream collapses to roughly
`MSS*8 / (RTT * sqrt(loss))` under loss, so a low single-stream number does
NOT prove the line is thin. Summing concurrent transfers separates
"bandwidth is actually low" from "one stream is being throttled by loss".
"""

import argparse
import csv
import json
import sys
from statistics import median


REQUIRED = {"time", "direction", "bytes", "latency", "bps", "duration", "loadedLatencies"}
MIN_BIG = 1_000_000  # >=1MB samples are used for throughput and stalls


def load(path):
    with open(path, newline="", encoding="utf-8") as fh:
        reader = csv.DictReader(fh)
        missing = REQUIRED - set(reader.fieldnames or [])
        if missing:
            sys.exit(f"{path}: missing columns: {sorted(missing)}")
        return list(reader)


def _f(row, key, default=0.0):
    try:
        return float(row.get(key) or default)
    except (TypeError, ValueError):
        return default


def aggregate_peak(events):
    """Peak of the sum of bps over all transfers overlapping at a point.

    events: list of (start_ms, end_ms, mbps)
    """
    if not events:
        return 0.0
    points = sorted({e[0] for e in events} | {e[1] for e in events})
    best = 0.0
    for p in points:
        total = sum(mbps for a, b, mbps in events if a <= p < b)
        best = max(best, total)
    return best


def concurrent_max(events):
    if not events:
        return 0
    points = sorted({e[0] for e in events} | {e[1] for e in events})
    return max(sum(1 for a, b, _ in events if a <= p < b) for p in points)


def analyze(path, stall_ms=1000.0, big=MIN_BIG):
    rows = load(path)
    out = {"file": path, "directions": {}}
    times = [_f(r, "time") for r in rows]
    out["start_ms"], out["end_ms"] = (min(times), max(times)) if times else (0, 0)

    for d in ("download", "upload"):
        drows = [r for r in rows if r.get("direction") == d]
        events = [
            (_f(r, "time"), _f(r, "time") + _f(r, "duration"), _f(r, "bps") / 1e6)
            for r in drows
            if int(_f(r, "bytes")) >= big
        ]
        idle = [_f(r, "latency") for r in drows if _f(r, "latency") > 0]
        loaded = []
        for r in drows:
            for v in (r.get("loadedLatencies") or "").split():
                try:
                    loaded.append(float(v))
                except ValueError:
                    pass
        stalls = sorted((v for v in loaded if v >= stall_ms), reverse=True)
        out["directions"][d] = {
            "samples": len(drows),
            "aggregate_peak_mbps": round(aggregate_peak(events), 1),
            "fastest_single_mbps": round(max((m for _, _, m in events), default=0.0), 1),
            "concurrent_max": concurrent_max(events),
            "idle_latency_median_ms": round(median(idle), 1) if idle else None,
            "loaded_latency_median_ms": round(median(loaded), 1) if loaded else None,
            "loaded_latency_p99_ms": round(sorted(loaded)[int(len(loaded) * 0.99)], 1) if loaded else None,
            "loaded_latency_max_ms": round(max(loaded), 1) if loaded else None,
            "stall_count": len(stalls),
            "stall_max_ms": round(stalls[0], 1) if stalls else 0.0,
            "stall_values_ms": [round(v, 1) for v in stalls[:10]],
        }

    dl = out["directions"]["download"]
    ul = out["directions"]["upload"]
    if dl["aggregate_peak_mbps"]:
        out["asymmetry_upload_over_download"] = round(
            ul["aggregate_peak_mbps"] / dl["aggregate_peak_mbps"], 2)
    return out


def verdict(res):
    """Turn one file's numbers into a few plain-language lines."""
    dl = res["directions"]["download"]
    ul = res["directions"]["upload"]
    lines = []
    if dl["aggregate_peak_mbps"] and ul["aggregate_peak_mbps"]:
        ratio = ul["aggregate_peak_mbps"] / dl["aggregate_peak_mbps"]
        if ratio >= 2.0:
            lines.append(f"download is {ratio:.1f}x slower than upload (directional asymmetry)")
        elif ratio <= 0.5:
            lines.append(f"upload is {1/ratio:.1f}x slower than download (directional asymmetry)")
    if dl["stall_count"]:
        lines.append(f"download stalled >=1s {dl['stall_count']}x (max {dl['stall_max_ms']:.0f}ms) -> loss/retransmit signature")
    if dl["idle_latency_median_ms"] and dl["loaded_latency_median_ms"]:
        inc = dl["loaded_latency_median_ms"] - dl["idle_latency_median_ms"]
        if inc >= 30:
            lines.append(f"download loaded latency +{inc:.0f}ms over idle -> queue on the download path")
    if dl["concurrent_max"] >= 2 and dl["aggregate_peak_mbps"] < 100:
        lines.append("aggregate stays low even with concurrent transfers -> not single-stream throttling")
    return lines


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="+")
    ap.add_argument("--json", metavar="OUT", help="also write raw results as JSON")
    ap.add_argument("--stall-ms", type=float, default=1000.0,
                    help="loaded-latency threshold for a stall (default 1000)")
    args = ap.parse_args()

    results = [analyze(p, stall_ms=args.stall_ms) for p in args.files]

    for res in results:
        print("=" * 68)
        print(res["file"])
        for d in ("download", "upload"):
            x = res["directions"][d]
            print(f"  {d}:")
            print(f"    aggregate {x['aggregate_peak_mbps']:7.1f} Mbps "
                  f"(max concurrent {x['concurrent_max']}, fastest single {x['fastest_single_mbps']:.1f})")
            print(f"    idle {x['idle_latency_median_ms']} ms -> loaded {x['loaded_latency_median_ms']} ms "
                  f"(p99 {x['loaded_latency_p99_ms']}, max {x['loaded_latency_max_ms']})")
            print(f"    stalls >= {args.stall_ms:.0f} ms: {x['stall_count']}"
                  + (f" (max {x['stall_max_ms']:.0f}ms)" if x["stall_count"] else ""))
        print("  verdict:")
        for line in verdict(res):
            print(f"    - {line}")
        print()

    if args.json:
        with open(args.json, "w", encoding="utf-8") as fh:
            json.dump(results, fh, indent=2)
        print(f"wrote {args.json}")


if __name__ == "__main__":
    main()
