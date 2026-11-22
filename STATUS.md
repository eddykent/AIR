# AIR: where it's up to (checked 21 Nov 2026, retired 22 Nov 2026)

AIR is **retired** and no longer developed. It stays as it is: a record of learning quant development, a portfolio piece with nine tour notebooks, and a parts bin for future products.

## Before the repo goes public again

- [x] **Check `config.ini.txt`** (22 Nov 2026): it only held placeholder passwords, so nothing leaked. It was replaced by `config.example.ini`.
- [x] `DONE.txt` (personal notes) removed from tracking on 22 Nov 2026, and git-ignored. It remains in earlier commits. (`TODO.txt` was removed from all history on 22 Oct 2026.)
- [x] Archive the old public repo (22 Nov 2026): renamed to `eddykent/AIR-2022` and archived.
- [ ] Push this version as the new public `eddykent/AIR`.

## Start here

`notebooks/` holds nine tour notebooks, saved with their outputs so they can be read on GitHub without the database:

| Notebook | Shows |
|---|---|
| `01_data_and_indicators` | The core design: one `(pairs, bars, channels)` numpy array; every indicator runs on all 28 pairs at once (vectorized RSI 21x faster than a per-pair loop, identical results) |
| `02_setups_and_backtesting` | Setup to signals to ATR stops to backtest to stats: 112 trades on 27 pairs, backtested in about 9 ms; trades drawn with AIR's own backtest view (`TradeSetupView`: take-profit, stop-loss and outcome boxes) |
| `03_currency_strength` | 28 pair results combined into 8 currency strengths; it catches the Bank of Japan surprise of 20 Dec 2022 (JPY strength jumps from 0.46 to 0.90 in one 15-minute bar) |
| `04_drawing_charts` | AIR's charting layer: `ChartView` layers, `"layer style shape"` addresses and `PlotlyChartPainter`; indicators (Bollinger Bands, EMA) and candlestick patterns drawing themselves |
| `05_chart_patterns` | 15 chart patterns (6 harmonics, 6 trend patterns, 3 shapes) scanned over 28 pairs × 1,659 hourly bars in about 1 s each: turning points, Fibonacci rules, fitted trend lines and rank-based shapes, with a chart of each |
| `06_filters` | Filters that veto trades: vectorized `(pairs, bars)` masks (rollover time, spread over 5 pips) and a 4-hour currency-strength veto that uses partial candles to avoid lookahead; each scored by win rate of blocked trades and a confusion matrix over 453 trades |
| `07_news` | **Work in progress.** The crawled archive (5,702 articles, Sep-Dec 2022; counts only, no headline text), pair relevance (crawler tags, `DirectKeywordInstrumentMap`, `keyword_mappings.json`), a word-based bullish/bearish stand-in for the unfinished AI model, news markers on the chart around the BoJ day, and a lead/lag test: headlines move with price in the 4 h *before* publication (+9 bp, 61%) but not after (coin flip) |
| `08_building_a_strategy` | A `TradeSetup` subclass combining chart patterns (trigger), 200 EMA + RSI (confirmation), time and spread masks, and currency-strength and news vetoes. Five variants are compared on a design period (15 Sep-31 Oct 2022) and the best is tested once out of sample (1 Nov-23 Dec): it ranked first on design and last on test, a clear overfitting example |
| `09_strategy_finder` | `ExhaustiveSearch` over 12 trigger blocks (trend, momentum, currency strength, chart and candlestick patterns): 264 combinations x 28 pairs in about 24 s. AIR's `CombinationChoice` picks 25 winners (+1,199.5 in design); `infer()` runs them on the test period (-518.2). Across 1,118 cells, design vs test correlation is -0.03: the multiple-testing trap, with remedies |

### Running them yourself

You need PostgreSQL 12 or newer and Python 3.10+.

```
pip install -r requirements-notebooks.txt
python database/deploy_sample_db.py        # asks for your PostgreSQL password if config.ini doesn't exist
jupyter lab
```

`deploy_sample_db.py` creates an `air_sample` database, the candle table and AIR's `trading.get_*` candle functions (`database/schema.sql`). It then loads 15-minute bid/ask candles for the 28 pairs (1 Sep to 31 Dec 2022) from `database/sample_data/` and writes `config.ini`. It takes about 20 seconds.

**The sample data is synthetic.** Dukascopy's data may not be redistributed, so `database/_make_synthetic_data.py` measured the real data's statistics and generated new random prices from them. It simulates 8 currencies minute by minute (correlated, fat-tailed shocks, clustered volatility, drifting trends and occasional news-style jumps) and builds all 28 pairs from them, so cross rates stay consistent. It also uses the real intraday rhythm, spreads (including the 21:00 rollover widening), volumes and starting prices, and adds a **simulated** yen shock on 20 Dec 2022 03:00, sized like the real Bank of Japan surprise. Checked against the real data: 15-minute volatility matches (0.99×), and four-month ranges are similar. All nine notebooks run on it without errors, and notebook 03 still catches the yen shock (JPY strength 0.57 → 0.90 in that bar).

**For the real data**, run `python database/download_dukascopy.py`, then `python database/deploy_sample_db.py --data data/dukascopy/csv`. The download script fetches the same candles from Dukascopy's public datafeed for your own use (Dukascopy's terms apply, and `data/` is git-ignored). The feed is heavily rate limited, so the script goes one file at a time and backs off when told to: expect a few hours. It resumes if interrupted. On a sample day (20 Dec 2022, EUR/USD) its rebuilt candles matched AIR's original database exactly.

The saved notebooks were generated and run by maintainer scripts that are kept locally, not in the repo. Running the notebooks yourself only needs the steps above. Notebooks 02, 04 and 05 use `kaleido==0.2.1` to save AIR's Plotly charts as images (kaleido 1.x needs Plotly 6, and AIR uses Plotly 5.19).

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
| `air/filters/ai_based.py` `NewsFilter` | Uses `KeywordMapHelper`, whose module was lost in an early refactor; the AI news model it calls was never finished. Notebook 08 has a small working news veto instead |
| `air/data/capture/*`, `air/data/news_archives/*`, `air/web/*`, `air/data/tools/dukascopy.py`, `holefinder.py` | Old import paths from before the code moved into the `air/` package (`import configuration`, `import web`), plus packages that aren't installed (`requests_html`, `feedparser`) |
| `air/training/*` | Same old import paths (`models.…` instead of `air.models.…`); `trade_inspector.py` has a syntax error |
| `air/data/tools/csvupsert.py`, `air/data/text.py` | Break on import (expects a `Volume` column; regex escape warning) |
| `air/web/broker.py` | Selenium automation of a broker site; stops on the start screen (per `run_test.py` notes) |

Data capture is broken, but the database already holds the candles. So everything from data loading to backtesting works.

## Changes made since the last commit

- **6 Sep 2026:** added `RunningHighLows` in `indicators/indicator.py`, so Stochastic, Williams %R and Donchian scan each price window once instead of twice. Checked on 21 Nov 2026 against the saved before-refactor output (`scratchpad/test_rolling_high_low_refactor.py`): identical.
- **21 Nov 2026:** numpy 2 compatibility. `np.int`/`np.float` (removed in numpy 1.24) were changed to `int`/`float` in `indicators/currency.py`, `setups/custom_setups.py` and `strategy/setup_search.py`. Behaviour is unchanged.
- **21 Nov 2026:** added `notebooks/` and this file.
- **22 Nov 2026:** added notebooks 04 and 05, and retired AIR. The `merge()` helper removed from `charting/candle_stick_functions.py` was part of the Sep refactor (it was unused and shadowed the `open`/`high`/`low` names).
- **22 Nov 2026:** added notebook 06 (filters). Fixed `PipSpreadFilter.__init__`, which ignored its `max_pips` argument and always used 5. Notebook 02's trade chart now uses AIR's own `TradeSetupView` backtest boxes instead of matplotlib markers. Stopped tracking 90 compiled `.pyc` files.
- **22 Nov 2026:** added notebooks 07 (news, work in progress) and 08 (building a strategy). The sample database now includes a `news_article` table with 1,801 SIMULATED headlines. Fixed invalid regex escapes in `air/data/text.py`. `.gitignore`'s `data/` rule was anchored to `/data/`, because it also matched the `air/data/` code package (all its files were already tracked, so nothing was lost).
- **22 Nov 2026:** added notebook 09 (strategy finder) and fixed three bugs in the search: `ExhaustiveSearch.prune_combinations` kept the combinations it should have removed (it now keeps the valid ones); the `CurrencyWrapper` trigger blocks in `trigger_block_lists.py` tested the candle prices (`npc`) instead of the strength values (`res`), so they never fired; and `infer()` used `DataFrame.append`, which pandas 2 removed.
- **22 Nov 2026:** added `database/` (schema, synthetic sample data, deploy and Dukascopy download scripts), `config.example.ini` and `requirements-notebooks.txt`. `instrument_details.csv` moved from the git-ignored `data/csvs/` to `config/`, because a fresh clone couldn't run notebook 02 without it (`air/utils.py` default path updated). Stopped tracking `config.ini.txt` (placeholders only) and `DONE.txt` (personal notes).

## Worth reusing in future products

- **The `(pairs, bars, channels)` array convention and the `Indicator` base class** (`indicators/indicator.py`): callable indicators with named output channels.
- **Currency strength** (`indicators/currency.py`): turns any 0-1 oscillator into per-currency strength. This is the most distinctive idea in AIR, and nothing like it is in Backtest Kit.
- **Bid/ask-aware backtesting** (`backtest.py`): trades are entered and exited on the correct side of the spread.
- **Setups with pluggable stop calculators** (`setups/setup_tools.py`: `ATRStop`, `PipStop`).
