#!/usr/bin/env python3
"""Plot a congestion-diagnosis figure from speed-test CSVs.

Panels:
  1. aggregate throughput per direction over time (collapsing download?)
  2. idle vs loaded latency per direction
  3. loaded-latency distribution per file (log scale), highlighting stalls

Usage:
    plot.py OUT.png FILE [FILE ...]
             [--labels 19:28 20:51 22:03] [--title "..."]
             [--stall-ms 1000] [--dpi 120]

Requires matplotlib. On Nix:
    nix-shell -p 'python3.withPackages(ps:[ps.matplotlib])' --run \
      "python3 plot.py out.png *.csv"

Labels default to each file's start time (HH:MM) from the CSV.
"""

import argparse
import csv
import datetime as dt
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.font_manager as fm


def _add_cjk_fonts():
    """Best-effort CJK font so Japanese annotations render instead of tofu."""
    import glob
    for pat in (
        "/nix/store/*noto-fonts-cjk*/share/fonts/opentype/noto-cjk/NotoSansCJK*.ttc",
        "/run/current-system/sw/share/fonts/opentype/noto-cjk/NotoSansCJK*.ttc",
        "/usr/share/fonts/opentype/noto/NotoSansCJK*.ttc",
    ):
        for path in glob.glob(pat):
            try:
                fm.fontManager.addfont(path)
            except Exception:
                pass
    plt.rcParams["font.family"] = ["Noto Sans CJK JP", "Noto Sans CJK SC", "DejaVu Sans"]
    plt.rcParams["axes.unicode_minus"] = False


def load(path):
    with open(path, newline="", encoding="utf-8") as fh:
        return list(csv.DictReader(fh))


def _f(row, key, default=0.0):
    try:
        return float(row.get(key) or default)
    except (TypeError, ValueError):
        return default


def aggregate_peak(events):
    if not events:
        return 0.0
    points = sorted({e[0] for e in events} | {e[1] for e in events})
    return max(sum(m for a, b, m in events if a <= p < b) for p in points)


def start_label(rows):
    if not rows:
        return "?"
    t = min(_f(r, "time") for r in rows)
    return dt.datetime.fromtimestamp(t / 1000).strftime("%H:%M")


def per_file(rows):
    data = {"download": {}, "upload": {}}
    for d in ("download", "upload"):
        ev = [(_f(r, "time"), _f(r, "time") + _f(r, "duration"), _f(r, "bps") / 1e6)
              for r in rows if r.get("direction") == d and int(_f(r, "bytes")) >= 1_000_000]
        loaded = []
        for r in rows:
            if r.get("direction") != d:
                continue
            for v in (r.get("loadedLatencies") or "").split():
                try:
                    loaded.append(float(v))
                except ValueError:
                    pass
        idle = [_f(r, "latency") for r in rows if r.get("direction") == d and _f(r, "latency") > 0]
        data[d] = {"agg": aggregate_peak(ev), "loaded": loaded, "idle": idle}
    return data


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("out")
    ap.add_argument("files", nargs="+")
    ap.add_argument("--labels", nargs="*", default=None)
    ap.add_argument("--title", default="Speed-test diagnosis")
    ap.add_argument("--stall-ms", type=float, default=1000.0)
    ap.add_argument("--dpi", type=int, default=120)
    args = ap.parse_args()

    _add_cjk_fonts()

    rowsets = [load(p) for p in args.files]
    labels = args.labels or [start_label(r) for r in rowsets]
    if len(labels) != len(rowsets):
        sys.exit("--labels count must match number of files")
    datas = [per_file(r) for r in rowsets]

    fig, axes = plt.subplots(1, 3, figsize=(17, 5.2))
    fig.suptitle(args.title, fontsize=14, fontweight="bold")

    # Panel 1: aggregate throughput over time
    ax = axes[0]
    x = range(len(datas))
    dl = [d["download"]["agg"] for d in datas]
    ul = [d["upload"]["agg"] for d in datas]
    ax.plot(x, dl, "o-", color="#e03131", lw=3, ms=10, label="download")
    ax.plot(x, ul, "s-", color="#1c7ed6", lw=3, ms=10, label="upload")
    for xi, v in zip(x, dl):
        ax.annotate(f"{v:.0f}", (xi, v), textcoords="offset points", xytext=(0, -18),
                    ha="center", fontsize=10, fontweight="bold", color="#e03131")
    for xi, v in zip(x, ul):
        ax.annotate(f"{v:.0f}", (xi, v), textcoords="offset points", xytext=(0, 10),
                    ha="center", fontsize=10, fontweight="bold", color="#1c7ed6")
    ax.set_xticks(list(x)); ax.set_xticklabels(labels)
    ax.set_ylabel("aggregate throughput (Mbps)")
    ax.set_title("1. aggregate throughput over time")
    ax.grid(alpha=.3); ax.legend(fontsize=9)
    ax.set_ylim(0, max(ul + dl + [1]) * 1.25)

    # Panel 2: idle vs loaded latency, per direction (last file)
    ax = axes[1]
    d = datas[-1]
    def med(v):
        return sorted(v)[len(v) // 2] if v else 0
    cats, vals, cols = [], [], []
    for name, key, c in (("download\nidle", "idle", "#868e96"), ("download\nloaded", "loaded", "#e03131"),
                         ("upload\nidle", "idle", "#868e96"), ("upload\nloaded", "loaded", "#1c7ed6")):
        direction = name.split("\n")[0]
        cats.append(name); vals.append(med(d[direction][key])); cols.append(c)
    bars = ax.bar(cats, vals, color=cols, width=.6)
    for b, v in zip(bars, vals):
        ax.text(b.get_x() + b.get_width() / 2, v + max(vals) * 0.02, f"{v:.0f}ms",
                ha="center", fontsize=10, fontweight="bold")
    ax.set_ylabel("latency (ms)")
    ax.set_title(f"2. idle vs loaded latency ({labels[-1]})")
    ax.grid(axis="y", alpha=.3)

    # Panel 3: loaded-latency distribution (log)
    ax = axes[2]
    for i, (label, d) in enumerate(zip(labels, datas)):
        loaded = d["download"]["loaded"]
        if not loaded:
            continue
        worst = i == len(datas) - 1
        color = "#e03131" if worst else "#1c7ed6"
        xs = [i + (j % 7 - 3) * 0.045 for j in range(len(loaded))]
        ax.scatter(xs, loaded, s=12, alpha=.45, color=color)
        ax.annotate(f"max {max(loaded):.0f}ms", (i, max(loaded)),
                    textcoords="offset points", xytext=(10, 0), fontsize=9,
                    fontweight="bold", color=("#e03131" if worst else "#495057"), va="center")
    ax.axhline(args.stall_ms, color="#e8590c", ls="--", lw=2)
    ax.text(len(datas) - 0.4, args.stall_ms * 1.2, f"{args.stall_ms:.0f}ms", fontsize=9,
            color="#e8590c", fontweight="bold", ha="right")
    ax.set_yscale("log")
    ax.set_xticks(range(len(labels))); ax.set_xticklabels(labels)
    ax.set_ylabel("download loaded latency (ms, log)")
    ax.set_title("3. stalled requests = loss/retransmit signature")
    ax.grid(alpha=.3, which="both")

    plt.tight_layout(rect=[0, 0, 1, 0.94])
    plt.savefig(args.out, dpi=args.dpi, bbox_inches="tight", facecolor="white")
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
