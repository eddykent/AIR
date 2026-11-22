"""Deploy AIR's sample database so the tour notebooks can be run from scratch.

    python database/deploy_sample_db.py                      # synthetic sample data (default)
    python database/deploy_sample_db.py --data data/dukascopy/csv   # real data, if you downloaded it
    python database/deploy_sample_db.py --user postgres --password secret --dbname air_sample

What it does:

1. Creates the database (if it doesn't exist) on your PostgreSQL server.
2. Creates the candle table and AIR's candle-building functions (database/schema.sql).
3. Loads 15-minute bid/ask candles for AIR's 28 currency pairs, 1 Sep to 31 Dec 2022,
   from the CSV files in --data (default: database/sample_data/).
4. Writes config.ini with the connection details, if you don't have one yet.

About the data: database/sample_data/ is SYNTHETIC. It is randomly generated to
behave like the real market (similar volatility, intraday rhythm, spreads and
consistent cross rates) and includes a SIMULATED yen shock on 20 Dec 2022 03:00,
modelled on that day's Bank of Japan surprise. The saved notebooks were run on
real Dukascopy data, so your numbers and charts will differ from them. To get
exactly the same results, download the real data with database/download_dukascopy.py
(it takes a few hours) and load it with --data data/dukascopy/csv.

Needs: PostgreSQL 12 or newer, Python 3.10+, pandas and psycopg2. Takes about a minute.
"""

from __future__ import annotations

import argparse
import configparser
import getpass
import gzip
import io
import os
import sys
import time
from pathlib import Path

import psycopg2

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = ROOT / "database" / "schema.sql"
SAMPLE = ROOT / "database" / "sample_data"
CONFIG = ROOT / "config.ini"

COLUMNS = ["from_currency", "to_currency", "full_name", "the_date",
           "bid_open", "bid_high", "bid_low", "bid_close", "bid_volume",
           "ask_open", "ask_high", "ask_low", "ask_close", "ask_volume"]


def connection_settings(args) -> dict:
    """Command line first, then config.ini, then defaults; ask for the password if still missing."""
    cfg = {}
    if CONFIG.exists():
        parser = configparser.ConfigParser()
        parser.read(CONFIG)
        if parser.has_section("postgres"):
            cfg = dict(parser["postgres"])
    settings = {
        "host": args.host or cfg.get("host") or "localhost",
        "user": args.user or cfg.get("user") or "postgres",
        "password": args.password or cfg.get("password") or os.environ.get("PGPASSWORD"),
        "dbname": args.dbname or cfg.get("dbname") or "air_sample",
    }
    if not settings["password"]:
        settings["password"] = getpass.getpass(f"PostgreSQL password for {settings['user']}@{settings['host']}: ")
    return settings


def connect(settings: dict, dbname: str | None = None):
    return psycopg2.connect(host=settings["host"], user=settings["user"],
                            password=settings["password"], dbname=dbname or settings["dbname"])


def create_database(settings: dict) -> None:
    con = connect(settings, "postgres")
    con.autocommit = True
    with con.cursor() as cur:
        cur.execute("SELECT 1 FROM pg_database WHERE datname = %s", (settings["dbname"],))
        if cur.fetchone():
            print(f"database '{settings['dbname']}' already exists")
        else:
            cur.execute(f'CREATE DATABASE "{settings["dbname"]}"')
            print(f"created database '{settings['dbname']}'")
    con.close()


def create_schema(con) -> None:
    with con.cursor() as cur:
        cur.execute(SCHEMA.read_text(encoding="utf-8"))
    con.commit()
    print("created table raw_fx_candles_15m and the trading.get_* functions")


def open_text(path: Path):
    return gzip.open(path, "rt", encoding="utf-8") if path.suffix == ".gz" else open(path, encoding="utf-8")


NEWS_COLUMNS = ["guid", "published_date", "source_ref", "title", "instruments"]


def load_news(con, path: Path) -> int:
    """Load headlines into news_article, replacing any with the same guid (so re-running is safe)."""
    with open_text(path) as f:
        header = f.readline().strip().split(",")
        if header != NEWS_COLUMNS:
            raise SystemExit(f"{path.name}: expected columns {NEWS_COLUMNS}, got {header}")
        body = f.read()
    with con.cursor() as cur:
        cur.execute("CREATE TEMP TABLE IF NOT EXISTS _news (LIKE news_article)")
        cur.execute("TRUNCATE _news")
        cur.copy_expert(f"COPY _news ({', '.join(NEWS_COLUMNS)}) FROM STDIN WITH (FORMAT csv)", io.StringIO(body))
        cur.execute("DELETE FROM news_article n USING _news x WHERE n.guid = x.guid")
        cur.execute(f"INSERT INTO news_article ({', '.join(NEWS_COLUMNS)}) SELECT {', '.join(NEWS_COLUMNS)} FROM _news")
        n = cur.rowcount
    con.commit()
    return n


def load(con, folder: Path) -> int:
    files = [f for f in sorted(folder.glob("*.csv.gz")) + sorted(folder.glob("*.csv")) if "news" not in f.name]
    if not files:
        raise SystemExit(f"no .csv or .csv.gz files found in {folder}")
    total = 0
    with con.cursor() as cur:
        for k, path in enumerate(files, 1):
            with open_text(path) as f:
                header = f.readline().strip().split(",")
                if header != COLUMNS:
                    raise SystemExit(f"{path.name}: expected columns {COLUMNS}, got {header}")
                body = f.read()
            # Replace any candles already loaded for this pair and period, so re-running is safe.
            first = body.split("\n", 1)[0].split(",")
            pair = first[2]
            cur.execute("CREATE TEMP TABLE IF NOT EXISTS _load (LIKE raw_fx_candles_15m INCLUDING DEFAULTS)")
            cur.execute("TRUNCATE _load")
            cur.copy_expert(f"COPY _load ({', '.join(COLUMNS)}) FROM STDIN WITH (FORMAT csv)", io.StringIO(body))
            cur.execute("""DELETE FROM raw_fx_candles_15m r USING (SELECT MIN(the_date) lo, MAX(the_date) hi FROM _load) b
                           WHERE r.full_name = %s AND r.the_date BETWEEN b.lo AND b.hi""", (pair,))
            cur.execute(f"""INSERT INTO raw_fx_candles_15m ({', '.join(COLUMNS)})
                            SELECT {', '.join(COLUMNS)} FROM _load""")
            n = cur.rowcount
            total += n
            print(f"  [{k:2d}/{len(files)}] {pair}: {n:,} candles", flush=True)
    con.commit()
    with con.cursor() as cur:
        cur.execute("ANALYZE raw_fx_candles_15m")
    con.commit()
    return total


def smoke_test(con) -> None:
    """Ask AIR's own function for 1-hour candles, as notebooks 04-05 do."""
    with con.cursor() as cur:
        cur.execute("""SELECT COUNT(*), COUNT(DISTINCT full_name), MIN(the_date), MAX(the_date)
                       FROM trading.get_candles_from_currencies(
                         ARRAY['AUD','CAD','CHF','EUR','GBP','JPY','NZD','USD'],
                         '2022-12-23'::timestamp, 99, 60, 0, false)""")
        n, pairs, lo, hi = cur.fetchone()
    con.commit()
    print(f"check: trading.get_candles_from_currencies returned {n:,} hourly candles "
          f"for {pairs} pairs, {lo:%d %b} to {hi:%d %b %Y}")


def write_config(settings: dict) -> None:
    if CONFIG.exists():
        print(f"config.ini already exists, so it was left unchanged "
              f"(check its [postgres] dbname is '{settings['dbname']}')")
        return
    parser = configparser.ConfigParser()
    parser["postgres"] = settings
    with open(CONFIG, "w", encoding="utf-8") as f:
        parser.write(f)
    print("wrote config.ini (it is git-ignored, so your password stays on your machine)")


def main():
    ap = argparse.ArgumentParser(description="Create AIR's sample database for the tour notebooks.")
    ap.add_argument("--host"), ap.add_argument("--user"), ap.add_argument("--password")
    ap.add_argument("--dbname", help="database to create and fill (default: config.ini's, else air_sample)")
    ap.add_argument("--data", default=str(SAMPLE.relative_to(ROOT)),
                    help="folder of candle CSVs (default: database/sample_data, the synthetic data)")
    args = ap.parse_args()

    folder = Path(args.data)
    folder = folder if folder.is_absolute() else ROOT / folder
    settings = connection_settings(args)
    synthetic = folder.resolve() == SAMPLE.resolve()
    print(f"AIR sample database '{settings['dbname']}' on {settings['host']}, "
          f"loading {'SYNTHETIC sample data' if synthetic else 'candles'} from {folder}")

    create_database(settings)
    con = connect(settings)
    create_schema(con)
    t0 = time.time()
    n = load(con, folder)
    print(f"loaded {n:,} candles in {time.time() - t0:.0f}s")
    # Headlines for notebooks 07-08: from --data if it has some, otherwise the SIMULATED sample headlines.
    news_files = sorted(folder.glob("*news*.csv*")) or sorted(SAMPLE.glob("*news*.csv*"))
    for path in news_files:
        print(f"loaded {load_news(con, path):,} headlines from {path.name}"
              + ("" if folder.resolve() == path.parent.resolve() else " (SIMULATED sample headlines)"))
    smoke_test(con)
    con.close()
    write_config(settings)
    print("\nDone. Start Jupyter from the AIR folder (jupyter lab) and run the notebooks in notebooks/.")
    if synthetic:
        print("Remember: this is synthetic data, so results will differ from the saved notebooks.")


if __name__ == "__main__":
    sys.exit(main())
