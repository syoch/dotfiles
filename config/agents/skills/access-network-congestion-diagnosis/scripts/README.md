# scripts

Two dependency-light scripts that turn speed-test CSV exports into a diagnosis.

## analyze.py

Reports, per direction: aggregate throughput (peak of concurrent transfers),
fastest single transfer, idle/loaded latency, and multi-second stalls — plus a
short plain-language verdict.

```sh
python3 analyze.py *.csv                 # human-readable
python3 analyze.py *.csv --json out.json # machine-readable
python3 analyze.py *.csv --stall-ms 800  # tune the stall threshold
```

Stdlib only (no third-party packages).

## plot.py

Draws a 3-panel figure: aggregate throughput over time, idle-vs-loaded latency,
and the loaded-latency distribution (log scale) with the stall threshold marked.

```sh
nix-shell -p 'python3.withPackages(ps:[ps.matplotlib])' --run \
  "python3 plot.py out.png *.csv --labels 19:28 20:51 22:03 --title 'my line'"
```

Requires matplotlib. Labels default to each file's start time (HH:MM); a CJK
font is auto-detected so Japanese annotations render if available.

## Expected CSV columns

Both scripts expect the per-request export of a speed-test engine with:

```
time,direction,bytes,latency,bps,duration,serverTime,responseSize,loadedLatencies
```

Cloudflare's `@cloudflare/speedtest` CSV export uses exactly this shape; extra
columns are ignored, and `analyze.py` exits with a clear error if a required
column is missing.

## Why aggregate throughput

Under loss a single TCP stream collapses to roughly `MSS*8 / (RTT*sqrt(loss))`,
so a low single-stream number does not prove the line is thin. Summing
concurrent transfers separates "bandwidth is actually low" from "one stream is
throttled by loss". These scripts compute both, plus the concurrency, so the
distinction is explicit.
