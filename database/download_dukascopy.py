"""Optional: download the real Sep-Dec 2022 candles from Dukascopy, to reproduce the saved notebooks exactly.

    python database/download_dukascopy.py                     # writes data/dukascopy/csv/*.csv.gz
    python database/deploy_sample_db.py --data data/dukascopy/csv

AIR ships SYNTHETIC sample data (database/sample_data/), because Dukascopy's data
may not be redistributed. The saved notebooks were run on real Dukascopy data. If
you want your results to match them exactly, this script downloads the same
data from Dukascopy's public datafeed onto your own machine.

Please read before running:
  * Dukascopy's terms of use apply to the data. Use it for your own research,
    and don't commit or share it (data/ is git-ignored for this reason).
  * The datafeed is rate limited. This script downloads one file at a time with
    a pause between files, and backs off for minutes at a time when the server
    says "too many requests" (429) or "busy" (503). The full download is about
    5,800 small files, so expect it to take a few HOURS. It is safe to stop and
    restart: finished files are cached in data/dukascopy/raw/ and skipped.
  * Dukascopy's 1-minute candles are rebuilt into AIR's 15-minute candles the
    same way AIR's original capture did. A check of 20 Dec 2022 against the
    original database matched every candle exactly.
"""

from __future__ import annotations

import argparse
import datetime as dt
import gzip
import lzma
import struct
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

import numpy as np
import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
PAIRS_FILE = ROOT / "fx_pairs" / "fx_mains.txt"
RAW = ROOT / "data" / "dukascopy" / "raw"
CSV = ROOT / "data" / "dukascopy" / "csv"
FEED = "https://datafeed.dukascopy.com/datafeed/{sym}/{y}/{m:02d}/{d:02d}/{side}_candles_min_1.bi5"
RECORD = struct.Struct(">5if")       # seconds into the day, open, close, low, high (int points), volume


def read_pairs() -> list[str]:
    lines = PAIRS_FILE.read_text(encoding="utf-8").splitlines()
    return [ln.strip() for ln in lines if ln.strip() and not ln.strip().startswith("--")]


def trading_days(start: dt.date, end: dt.date) -> list[dt.date]:
    """Every day in [start, end) except Saturday, when FX is closed (Sunday has the evening open)."""
    days, d = [], start
    while d < end:
        if d.weekday() != 5:
            days.append(d)
        d += dt.timedelta(days=1)
    return days


def raw_path(pair: str, day: dt.date, side: str) -> Path:
    return RAW / pair.replace("/", "") / f"{day:%Y-%m-%d}_{side}.bi5"


def fetch(pair: str, day: dt.date, side: str, max_wait: float) -> None:
    """Download one day of 1-minute candles, waiting politely whenever the server pushes back."""
    path = raw_path(pair, day, side)
    url = FEED.format(sym=pair.replace("/", ""), y=day.year, m=day.month - 1, d=day.day, side=side)  # months from 0
    wait = 30.0
    while True:
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "AIR-sample-data/1.0 (personal research)"})
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read()
            path.parent.mkdir(parents=True, exist_ok=True)
            path.with_suffix(".part").write_bytes(raw)
            path.with_suffix(".part").replace(path)
            return
        except urllib.error.HTTPError as e:
            if e.code == 404:                                  # no file for that day
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"")
                return
            reason = f"HTTP {e.code}"
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
            reason = type(e).__name__
        print(f"    server said {reason}; waiting {wait / 60:.1f} min before trying again", flush=True)
        time.sleep(wait)
        wait = min(wait * 2, max_wait)


def read_minutes(path: Path, day: dt.date, point: float) -> pd.DataFrame:
    raw = path.read_bytes()
    if not raw:
        return pd.DataFrame(columns=["the_date", "open", "high", "low", "close", "volume"])
    a = np.array(list(RECORD.iter_unpack(lzma.decompress(raw))), dtype=float)
    df = pd.DataFrame({
        "the_date": pd.Timestamp(day) + pd.to_timedelta(a[:, 0], unit="s"),
        "open": a[:, 1] / point, "close": a[:, 2] / point,
        "low": a[:, 3] / point, "high": a[:, 4] / point, "volume": a[:, 5],
    })
    return df[df["volume"] > 0]                                # zero-volume minutes are market-closed filler


def fifteen_minute(df: pd.DataFrame) -> pd.DataFrame:
    df = df.assign(slot=df["the_date"].dt.floor("15min"))
    return df.groupby("slot").agg(open=("open", "first"), high=("high", "max"), low=("low", "min"),
                                  close=("close", "last"), volume=("volume", "sum"))


def build_pair_csv(pair: str, days) -> int:
    """Turn a pair's cached 1-minute files into AIR's 15-minute bid/ask candles."""
    point, digits = (1e3, 3) if pair.endswith("JPY") else (1e5, 5)
    sides = {}
    for side in ("BID", "ASK"):
        frames = [read_minutes(raw_path(pair, d, side), d, point) for d in days]
        frames = [f for f in frames if len(f)]
        sides[side] = fifteen_minute(pd.concat(frames)) if frames else pd.DataFrame()
    both = sides["BID"].join(sides["ASK"], lsuffix="_bid", rsuffix="_ask", how="inner")
    base, quote = pair.split("/")
    out = pd.DataFrame({
        "from_currency": base, "to_currency": quote, "full_name": pair, "the_date": both.index,
        **{f"bid_{c}": both[f"{c}_bid"].round(digits) for c in ("open", "high", "low", "close")},
        "bid_volume": both["volume_bid"].round(2),
        **{f"ask_{c}": both[f"{c}_ask"].round(digits) for c in ("open", "high", "low", "close")},
        "ask_volume": both["volume_ask"].round(2),
    })
    CSV.mkdir(parents=True, exist_ok=True)
    with gzip.open(CSV / f"DUKASCOPY_{pair.replace('/', '')}_15m.csv.gz", "wt", encoding="utf-8", newline="") as f:
        out.to_csv(f, index=False, date_format="%Y-%m-%d %H:%M:%S")
    return len(out)


def main():
    ap = argparse.ArgumentParser(description="Download real Sep-Dec 2022 FX candles from Dukascopy for AIR.")
    ap.add_argument("--start", default="2022-09-01", help="first day (default 2022-09-01)")
    ap.add_argument("--end", default="2023-01-01", help="day after the last day (default 2023-01-01)")
    ap.add_argument("--pause", type=float, default=2.0, help="seconds between downloads (default 2)")
    ap.add_argument("--max-wait", type=float, default=900, help="longest back-off in seconds (default 900)")
    ap.add_argument("--yes", action="store_true", help="skip the terms-of-use confirmation")
    args = ap.parse_args()

    start, end = dt.date.fromisoformat(args.start), dt.date.fromisoformat(args.end)
    pairs, days = read_pairs(), trading_days(start, end)
    jobs = [(p, d, s) for p in pairs for d in days for s in ("BID", "ASK")]
    todo = [j for j in jobs if not raw_path(*j).exists()]

    print(__doc__.split("Please read before running:")[1].split('"""')[0].rstrip())
    print(f"\n{len(jobs)} files needed, {len(jobs) - len(todo)} already downloaded, {len(todo)} to go.")
    if todo and not args.yes:
        if input("Download them for your own personal use under Dukascopy's terms? [y/N] ").strip().lower() != "y":
            return 1

    t0 = time.time()
    for n, job in enumerate(todo, 1):
        fetch(*job, max_wait=args.max_wait)
        if n % 100 == 0 or n == len(todo):
            per = (time.time() - t0) / n
            print(f"  {n}/{len(todo)} files, about {(len(todo) - n) * per / 3600:.1f} h left", flush=True)
        time.sleep(args.pause)

    print("building 15-minute candles...")
    total = sum(build_pair_csv(p, days) for p in pairs)
    print(f"wrote {total:,} candles for {len(pairs)} pairs to {CSV.relative_to(ROOT)}")
    print("Load them with:  python database/deploy_sample_db.py --data data/dukascopy/csv")


if __name__ == "__main__":
    sys.exit(main())
