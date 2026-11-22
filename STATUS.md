# AIR: where it's up to (checked 21 Nov 2026, retired 22 Nov 2026)

AIR is **retired** and no longer developed. It stays as it is: a record of learning quant development, a portfolio piece with five tour notebooks, and a parts bin for future products.

## Before the repo goes public again

- [ ] **Check `config.ini.txt`.** It has been committed since 2022 and was in the old public repo. Some fields are placeholders, but the PostgreSQL password and the Dukascopy and liveforexsignals passwords may be real. If any are real, **change those passwords** (and any other account that uses the same ones), then replace the values with placeholders like `your_password_here`.
- [ ] Decide whether `DONE.txt` stays in the repo. It's personal notes (`TODO.txt` was already removed from history on 22 Oct 2026).
- [ ] Commit the work below, create a new public repo from this cleaned history, and archive or delete the old public `eddykent/AIR`.

## Start here

`notebooks/` holds five tour notebooks, saved with their outputs so they can be read on GitHub without the database:

| Notebook | Shows |
|---|---|
| `01_data_and_indicators` | The core design: one `(pairs, bars, channels)` numpy array; every indicator runs on all 28 pairs at once (vectorized RSI 21x faster than a per-pair loop, identical results) |
| `02_setups_and_backtesting` | Setup to signals to ATR stops to backtest to stats: 112 trades on 27 pairs, backtested in about 9 ms |
| `03_currency_strength` | 28 pair results combined into 8 currency strengths; it catches the Bank of Japan surprise of 20 Dec 2022 (JPY strength jumps from 0.46 to 0.90 in one 15-minute bar) |
| `04_drawing_charts` | AIR's charting layer: `ChartView` layers, `"layer style shape"` addresses and `PlotlyChartPainter`; indicators (Bollinger Bands, EMA) and candlestick patterns drawing themselves |
| `05_chart_patterns` | 15 chart patterns (6 harmonics, 6 trend patterns, 3 shapes) scanned over 28 pairs × 1,659 hourly bars in about 1 s each: turning points, Fibonacci rules, fitted trend lines and rank-based shapes, with a chart of each |

To rebuild them, run `python notebooks/_make_notebooks.py` (01-03) and `python notebooks/_make_chart_notebooks.py` (04-05). This needs the local PostgreSQL database, plus `pip install nbformat nbclient ipykernel`. Notebooks 04-05 also need `pip install kaleido==0.2.1` to save the Plotly charts as images (kaleido 1.x needs Plotly 6, and AIR uses Plotly 5.19).

## What works (tested 21 Nov 2026, Python 3.12, numpy 2.2)

| Area | Status |
|---|---|
| `air/data/base/candles.py`, `data/tools/cursor.py` | ✅ Loads candles from the local PostgreSQL database (`postgresql-x64-12` service) |
| `air/indicators/*` | ✅ All import; EMA, RSI, MACD, Bollinger, ATR and Stochastic tested on real data (4-14 ms for 28 pairs × 1,337 bars) |
| `air/indicators/currency.py` | ✅ Currency strength (Collector / Merge / Wrapper); needed a numpy 2 fix, see below |
| `air/setups/*`, `air/strategy/*`, `air/filters/*` | ✅ All import; `trading_rush.MACD_STOCH` tested end to end |
| `air/backtest.py` | ✅ `BackTesterCandles` and `BackTestStatistics` tested end to end |
| `air/charting/*` | ✅ Chart viewer, candlestick patterns, and harmonic, trend and shape patterns tested on real data (22 Nov 2026, notebooks 04-05) |
| `air/models/*` | ✅ Import (TensorFlow); training not tested |
| `_tests/setup_test.py` | ✅ The full pipeline; the notebooks are based on it |

## What doesn't work (left as is)

| Area | Why |
|---|---|
| `air/data/capture/*`, `air/data/news_archives/*`, `air/web/*`, `air/data/tools/dukascopy.py`, `holefinder.py` | Old import paths from before the code moved into the `air/` package (`import configuration`, `import web`), plus packages that aren't installed (`requests_html`, `feedparser`) |
| `air/training/*` | Same old import paths (`models.…` instead of `air.models.…`); `trade_inspector.py` has a syntax error |
| `air/data/tools/csvupsert.py`, `air/data/text.py` | Break on import (expects a `Volume` column; regex escape warning) |
| `air/web/broker.py` | Selenium automation of a broker site; stops on the start screen (per `run_test.py` notes) |

Data capture is broken, but the database already holds the candles. So everything from data loading to backtesting works.

## Changes made since the last commit

- **6 Sep 2026:** added `RunningHighLows` in `indicators/indicator.py`, so Stochastic, Williams %R and Donchian scan each price window once instead of twice. Checked on 21 Nov 2026 against the saved before-refactor output (`scratchpad/test_rolling_high_low_refactor.py`): identical.
- **21 Nov 2026:** numpy 2 compatibility. `np.int`/`np.float` (removed in numpy 1.24) were changed to `int`/`float` in `indicators/currency.py`, `setups/custom_setups.py` and `strategy/setup_search.py`. Behaviour is unchanged.
- **21 Nov 2026:** added `notebooks/` and this file.
- **22 Nov 2026:** added notebooks 04 and 05 (`notebooks/_make_chart_notebooks.py`), and retired AIR. The `merge()` helper removed from `charting/candle_stick_functions.py` was part of the Sep refactor (it was unused and shadowed the `open`/`high`/`low` names).

## Worth reusing in future products

- **The `(pairs, bars, channels)` array convention and the `Indicator` base class** (`indicators/indicator.py`): callable indicators with named output channels.
- **Currency strength** (`indicators/currency.py`): turns any 0-1 oscillator into per-currency strength. This is the most distinctive idea in AIR, and nothing like it is in Backtest Kit.
- **Bid/ask-aware backtesting** (`backtest.py`): trades are entered and exited on the correct side of the spread.
- **Setups with pluggable stop calculators** (`setups/setup_tools.py`: `ATRStop`, `PipStop`).
