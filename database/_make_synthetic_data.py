"""Generate AIR's synthetic sample data (database/sample_data/*.csv.gz).

    python database/_make_synthetic_data.py

This is the maintainer's script: it needs the original AIR database (Dukascopy
data), which is NOT shipped. It measures summary statistics from the real
1 Sep - 31 Dec 2022 candles and generates new, random prices with similar
behaviour. No real price path is copied.

What is taken from the real data (statistics only):
  * the market-hours calendar (Sunday 21:00 to Friday 20:45 GMT, 15-minute bars)
  * each currency's volatility and the correlations between currencies
  * the intraday activity pattern (quiet Asia, busy London/New York)
  * each pair's typical spread, how spreads widen around the 21:00 rollover,
    and its typical volume
  * the starting price of each pair on 1 Sep 2022
  * the size of the Bank of Japan surprise on 20 Dec 2022 at 03:00, which is
    re-created as a clearly labelled SIMULATED event so notebook 03 still has
    something to find

How prices are generated: 8 currencies each get a random log-value path
(correlated shocks, clustered volatility and drifting trends), simulated
minute by minute. Every pair is base minus quote, so all 28 cross rates stay
consistent, which AIR's currency strength code relies on. Minutes are then
grouped into 15-minute bid candles, with the ask built from the spread.
"""

from __future__ import annotations

import gzip
import io
import os
import sys
from pathlib import Path

import numpy as np
import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "database" / "sample_data"
START, END = "2022-09-01", "2023-01-01"
SEED = 20221220
EVENT_TIME = pd.Timestamp("2022-12-20 03:00")
MINUTES = 15

# Tuning, chosen so the synthetic data's statistics land near the real data's
# (15-minute volatility, fat tails, and how far pairs move over the four months).
DRIFT = 0.02          # trend strength per regime, as a fraction of a currency's 15-minute volatility
T_DF = 4              # degrees of freedom of the Student-t minute shocks (lower = fatter tails)
JUMP_RATE = 1 / 600   # chance per currency per 15-minute bar of a news-style jump
JUMP_SIZE = 7.0       # jump size (standard deviation), in 15-minute volatilities
VOL_SCALE = 0.87      # trims the continuous volatility so that, with the jumps, totals match the real data
PULL = 1 / 4000       # gentle pull back towards the starting levels per bar (half-life about two months)


def load_real() -> pd.DataFrame:
    os.chdir(ROOT)
    sys.path.insert(0, str(ROOT))
    import psycopg2
    from air.configuration import Configuration
    con = psycopg2.connect(Configuration().database_connection_string())
    df = pd.read_sql(f"""SELECT full_name, the_date, bid_open, bid_close, bid_volume, ask_close
                         FROM raw_fx_candles_15m WHERE the_date >= '{START}' AND the_date < '{END}'""", con)
    con.close()
    return df


def calibrate(df: pd.DataFrame) -> dict:
    close = df.pivot(index="the_date", columns="full_name", values="bid_close").sort_index()
    pairs = list(close.columns)
    cur = sorted({c for p in pairs for c in p.split("/")})
    A = np.zeros((len(pairs), len(cur)))
    for i, p in enumerate(pairs):
        b, q = p.split("/")
        A[i, cur.index(b)], A[i, cur.index(q)] = 1, -1
    Aplus = np.vstack([A, np.ones(len(cur))])           # currencies sum to zero (no numeraire)

    # Currency returns per bar: least-squares split of the 28 pair returns into 8 currency moves.
    R = np.log(close).diff().fillna(0).values
    X = np.linalg.lstsq(Aplus, np.vstack([R.T, np.zeros(len(R))]), rcond=None)[0].T
    cr = pd.DataFrame(X, index=close.index, columns=cur)

    event = cr.loc[EVENT_TIME].values.copy()             # the size of the real BoJ move
    calm = cr.drop(index=EVENT_TIME)
    slot = calm.index.hour * 4 + calm.index.minute // 15
    activity = calm.abs().mean(axis=1).groupby(slot).mean().reindex(range(96)).interpolate().bfill().ffill()
    activity = (activity / np.sqrt((activity ** 2).mean())).values      # RMS 1
    # Covariance after removing the intraday pattern, so it can be re-applied per slot.
    scaled = calm.values / activity[slot][:, None]
    cov = np.cov(scaled.T)

    first = df[df.the_date == df.the_date.min()].set_index("full_name").bid_open.reindex(pairs)
    levels0 = np.linalg.lstsq(Aplus, np.append(np.log(first.values), 0), rcond=None)[0]

    df = df.assign(spread_bp=(df.ask_close - df.bid_close) / df.bid_close * 1e4, hour=df.the_date.dt.hour)
    spread_bp = df.groupby("full_name").spread_bp.median().reindex(pairs).values
    spread_hour = (df.groupby("hour").spread_bp.median() / df.spread_bp.median()).reindex(range(24)).fillna(1).values
    volume = df.groupby("full_name").bid_volume.mean().reindex(pairs).values

    return dict(pairs=pairs, currencies=cur, A=A, cov=cov, activity=activity, event=event,
                levels0=levels0, spread_bp=spread_bp, spread_hour=spread_hour, volume=volume,
                timeline=close.index)


def simulate(cal: dict, rng: np.random.Generator):
    tl = cal["timeline"]
    n, k = len(tl), len(cal["currencies"])
    slot = tl.hour * 4 + tl.minute // 15
    act = cal["activity"][slot]

    # Correlated currency shocks from the measured covariance (it is singular: currencies sum to zero).
    w, V = np.linalg.eigh(cal["cov"])
    L = V * np.sqrt(np.clip(w, 0, None))

    # Clustered volatility: a slowly wandering common volatility level (log AR(1)), mean about 1.
    logv = np.zeros(n)
    for t in range(1, n):
        logv[t] = 0.995 * logv[t - 1] + 0.035 * rng.standard_normal()
    vol = np.exp(logv - logv.var() / 2)

    # Drifting trends: each currency's drift changes every few days, so trends and ranges both happen.
    drift = np.zeros((n, k))
    t = 0
    while t < n:
        length = int(rng.integers(150, 500))                        # 1.5 to 5 trading days of bars
        drift[t:t + length] = rng.normal(0, DRIFT, k) * np.sqrt(np.diag(cal["cov"]))
        t += length
    drift -= drift.mean(axis=1, keepdims=True)

    # Minute-level shocks inside each 15-minute bar. Student-t shocks (scaled to unit variance)
    # give the fat tails real FX has: most minutes are quiet, a few are not.
    z = rng.standard_t(T_DF, (n, MINUTES, k)) / np.sqrt(T_DF / (T_DF - 2))
    shocks = z @ L.T / np.sqrt(MINUTES)
    minute_ret = shocks * (VOL_SCALE * act * vol)[:, None, None] + drift[:, None, :] / MINUTES

    # News-style jumps: now and then one currency moves several bars' worth in a minute.
    sd = np.sqrt(np.diag(cal["cov"]))
    jumps = rng.random((n, k)) < JUMP_RATE
    bars, curs = np.nonzero(jumps)
    sizes = rng.normal(0, JUMP_SIZE, len(bars)) * sd[curs] * act[bars]
    minute_ret[bars, rng.integers(0, MINUTES, len(bars)), curs] += sizes

    # SIMULATED central-bank surprise for the yen, sized like the real 20 Dec 2022 move,
    # spread over the first 3 minutes of the bar, with nervy trading for a few hours after.
    e = tl.get_indexer([EVENT_TIME])[0]
    if e >= 0:
        minute_ret[e, :3, :] += cal["event"] / 3
        after = slice(e + 1, e + 17)
        minute_ret[after] *= 2.0

    # Walk the bars, with a gentle pull back towards the starting levels so that four-month
    # moves stay in the range real FX showed, while day-to-day movement is unaffected.
    levels = np.empty((n, MINUTES, k))
    prev = cal["levels0"].copy()
    for t in range(n):
        path = prev + np.cumsum(minute_ret[t], axis=0)
        pull = -PULL * (prev - cal["levels0"]) * np.arange(1, MINUTES + 1)[:, None] / MINUTES
        levels[t] = path + pull
        prev = levels[t, -1]
    return levels, (act * vol)


def build_pairs(cal, levels, bar_vol, rng) -> dict[str, pd.DataFrame]:
    tl = cal["timeline"]
    n = len(tl)
    hour = tl.hour.values
    out = {}
    for i, pair in enumerate(cal["pairs"]):
        b, q = pair.split("/")
        jb, jq = cal["currencies"].index(b), cal["currencies"].index(q)
        px = np.exp(levels[:, :, jb] - levels[:, :, jq])               # (bars, minutes) closes of each minute
        close = px[:, -1]
        open_ = np.concatenate([[px[0, 0]], close[:-1]])              # each bar opens at the last close
        high = np.maximum(px.max(axis=1), open_)
        low = np.minimum(px.min(axis=1), open_)
        digits = 3 if pair.endswith("JPY") else 5
        spread = cal["spread_bp"][i] * cal["spread_hour"][hour] * np.exp(rng.normal(0, 0.15, n)) * 1e-4 * close
        move = np.abs(np.log(close / open_))
        bid_vol = cal["volume"][i] * bar_vol / bar_vol.mean() * np.exp(rng.normal(-0.08, 0.4, n)) * (1 + 40 * move)
        ask_vol = bid_vol * np.exp(rng.normal(0, 0.1, n))
        base, quote = pair.split("/")
        r = lambda x: np.round(x, digits)
        out[pair] = pd.DataFrame({
            "from_currency": base, "to_currency": quote, "full_name": pair, "the_date": tl,
            "bid_open": r(open_), "bid_high": r(high), "bid_low": r(low), "bid_close": r(close),
            "bid_volume": np.round(bid_vol, 2),
            "ask_open": r(open_ + spread), "ask_high": r(high + spread), "ask_low": r(low + spread),
            "ask_close": r(close + spread), "ask_volume": np.round(ask_vol, 2),
        })
    return out


CURRENCY_NAMES = {"AUD": "Aussie", "CAD": "Loonie", "CHF": "Swiss franc", "EUR": "Euro",
                  "GBP": "Pound", "JPY": "Yen", "NZD": "Kiwi", "USD": "US dollar"}   # words in keyword_mappings.json
UP_VERBS = ["rallies", "climbs", "gains", "jumps", "rises", "advances", "rebounds", "surges"]
DOWN_VERBS = ["slides", "falls", "drops", "slips", "declines", "retreats", "tumbles", "sinks"]
TAILS = ["as traders reassess the outlook", "in busy trading", "after a volatile session",
         "as risk appetite shifts", "ahead of key data", "on renewed flows", "as yields move"]
NEUTRAL = ["traders look ahead to this week's data", "technical levels to watch", "weekly outlook",
           "what to expect from the central bank", "market positioning update", "volatility review"]


def make_news(pairs: dict, rng: np.random.Generator) -> pd.DataFrame:
    """SIMULATED headlines from the synthetic prices. Like real market reports, most describe a move
    that has just happened (published shortly after a large 4-hour move), so they do not predict prices."""
    import uuid
    rows = []

    def add(when, title, tags):
        rows.append({"guid": str(uuid.uuid5(uuid.NAMESPACE_URL, f"air-synthetic/{when}/{title}")),
                     "published_date": when, "source_ref": "synthetic", "title": f"SIMULATED: {title}",
                     "instruments": "{" + ",".join(tags) + "}"})

    hourly = {p: d.set_index("the_date").bid_close.resample("1h").last().dropna() for p, d in pairs.items()}
    # 1. Pair headlines after the largest 4-hour moves, at most one per pair every 8 hours.
    for pair, close in hourly.items():
        r4 = np.log(close).diff(4).dropna()
        threshold = r4.abs().quantile(0.97)
        last = None
        for t, r in r4[r4.abs() > threshold].items():
            if last is not None and t - last < pd.Timedelta(hours=8):
                continue
            last = t
            verb = rng.choice(UP_VERBS if r > 0 else DOWN_VERBS)
            when = t + pd.Timedelta(hours=1) + pd.Timedelta(minutes=int(rng.integers(5, 55)))
            add(when, f"{pair} {verb} {rng.choice(TAILS)}", [pair])
    # 2. Currency headlines after the largest moves of a currency against the other seven.
    for cur, name in CURRENCY_NAMES.items():
        legs = [(p, 1 if p.startswith(cur) else -1) for p in hourly if cur in p.split("/")]
        move = sum(np.log(hourly[p]).diff(4) * s for p, s in legs).dropna() / len(legs)
        threshold = move.abs().quantile(0.985)
        last = None
        for t, r in move[move.abs() > threshold].items():
            if last is not None and t - last < pd.Timedelta(hours=12):
                continue
            last = t
            verb = rng.choice(UP_VERBS if r > 0 else DOWN_VERBS)
            when = t + pd.Timedelta(hours=1) + pd.Timedelta(minutes=int(rng.integers(5, 55)))
            add(when, f"{name} {verb} across the board {rng.choice(TAILS)}", [p for p, _ in legs])
    # 3. Neutral headlines at random times in market hours (no direction words).
    stamps = hourly["EUR/USD"].index
    for t in rng.choice(stamps, size=900, replace=False):
        pair = rng.choice(list(pairs))
        add(pd.Timestamp(t) + pd.Timedelta(minutes=int(rng.integers(0, 60))), f"{pair}: {rng.choice(NEUTRAL)}", [pair])
    # 4. The simulated Bank of Japan announcement that goes with the simulated yen shock.
    add(EVENT_TIME + pd.Timedelta(minutes=4), "Yen surges after a surprise from the Bank of Japan",
        [p for p in pairs if "JPY" in p])
    return pd.DataFrame(rows).sort_values("published_date").reset_index(drop=True)


def gz_text(path):
    """A gzip text writer with a fixed timestamp, so regenerating identical data gives identical bytes."""
    return io.TextIOWrapper(gzip.GzipFile(path, "wb", mtime=0), encoding="utf-8", newline="")


def main():
    print("reading the real candles to measure their statistics...")
    real = load_real()
    cal = calibrate(real)
    rng = np.random.default_rng(SEED)
    levels, bar_vol = simulate(cal, rng)
    pairs = build_pairs(cal, levels, bar_vol, rng)
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("*.csv.gz"):
        old.unlink()
    total = 0
    for pair, df in pairs.items():
        path = OUT / f"SYN_{pair.replace('/', '')}_15m.csv.gz"
        with gz_text(path) as f:
            df.to_csv(f, index=False, date_format="%Y-%m-%d %H:%M:%S")
        total += path.stat().st_size
    print(f"wrote {len(pairs)} files, {sum(len(d) for d in pairs.values()):,} candles, "
          f"{total / 1e6:.1f} MB, to {OUT.relative_to(ROOT)}")

    news = make_news(pairs, np.random.default_rng(SEED + 1))   # own seed: prices are unaffected
    path = OUT / "SYN_news_headlines.csv.gz"
    with gz_text(path) as f:
        news.to_csv(f, index=False, date_format="%Y-%m-%d %H:%M:%S")
    print(f"wrote {len(news):,} SIMULATED headlines to {path.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
