-- AIR sample database schema
--
-- Creates the table AIR's candle loader reads (raw_fx_candles_15m: 15-minute
-- bid/ask candles) and the trading.get_* functions that build 15-minute, 30-minute,
-- 1-hour and 4-hour candles from it. Exported from the original AIR database.
--
-- Run by database/deploy_sample_db.py. Safe to run more than once.

CREATE SCHEMA IF NOT EXISTS trading;

CREATE TABLE IF NOT EXISTS raw_fx_candles_15m (
	id BIGSERIAL,
	from_currency TEXT,
	to_currency TEXT,
	full_name TEXT,
	the_date TIMESTAMP,
	captured_date TIMESTAMP DEFAULT NOW(),
	bid_open DOUBLE PRECISION,
	bid_high DOUBLE PRECISION,
	bid_low DOUBLE PRECISION,
	bid_close DOUBLE PRECISION,
	bid_volume DOUBLE PRECISION,
	ask_open DOUBLE PRECISION,
	ask_high DOUBLE PRECISION,
	ask_low DOUBLE PRECISION,
	ask_close DOUBLE PRECISION,
	ask_volume DOUBLE PRECISION,
	note TEXT
);

CREATE INDEX IF NOT EXISTS raw_fx_candles_15m_from_currency_idx ON raw_fx_candles_15m USING btree(from_currency);
CREATE INDEX IF NOT EXISTS raw_fx_candles_15m_to_currency_idx ON raw_fx_candles_15m USING btree(to_currency);
CREATE INDEX IF NOT EXISTS raw_fx_candles_15m_full_name_idx ON raw_fx_candles_15m USING btree(full_name);
CREATE INDEX IF NOT EXISTS raw_fx_candles_15m_the_date_idx ON raw_fx_candles_15m USING btree(the_date);
CREATE UNIQUE INDEX IF NOT EXISTS raw_fx_candles_15m_full_name_the_date_idx ON raw_fx_candles_15m USING btree(full_name, the_date);

-- News articles (notebooks 07 and 08). The sample data holds SYNTHETIC headlines only.
CREATE TABLE IF NOT EXISTS news_article (
	link TEXT,
	title TEXT,
	summary TEXT,
	published_date TIMESTAMP,
	author TEXT,
	source_ref TEXT,
	full_text TEXT,
	instruments TEXT[],
	captured_date TIMESTAMP DEFAULT (NOW() AT TIME ZONE 'utc'),
	guid TEXT NOT NULL PRIMARY KEY,
	last_update TIMESTAMP DEFAULT (NOW() AT TIME ZONE 'utc')
);
CREATE INDEX IF NOT EXISTS news_article_published_date_idx ON news_article USING btree(published_date);
CREATE INDEX IF NOT EXISTS news_article_source_ref_idx ON news_article USING btree(source_ref);

-- trading.get_candles_from_currencies
CREATE OR REPLACE FUNCTION trading.get_candles_from_currencies(_currencies text[], _this_date timestamp without time zone, _days_back integer, _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0, _ask_candles boolean DEFAULT false)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, open_price double precision, high_price double precision, low_price double precision, close_price double precision, the_date timestamp without time zone, candle_index integer, time_index integer)
 LANGUAGE plpgsql
AS $function$

--function that will grab candles and condense them into actual candles of the correct size (quarts,halfs,hours,quads)
--quarts are 15m, halfs are 30m and quads are 4h candles 

BEGIN
	DROP TABLE IF EXISTS __currencies_tmp; 
	CREATE TEMPORARY TABLE __currencies_tmp 
	ON COMMIT DROP 
	AS ( 
		SELECT UNNEST(_currencies) AS currency
	);
	
	DROP TABLE IF EXISTS _get_candles_from_currencies;

	--build candles of our chosen chart size 
	CREATE TEMPORARY TABLE _get_candles_from_currencies
	ON COMMIT DROP  
	AS (
		WITH selected_candles AS (
			SELECT rfc.from_currency, rfc.to_currency,
			CASE WHEN _ask_candles THEN rfc.ask_open ELSE rfc.bid_open END AS open_price,
			CASE WHEN _ask_candles THEN rfc.ask_high ELSE rfc.bid_high END AS high_price,
			CASE WHEN _ask_candles THEN rfc.ask_low ELSE rfc.bid_low END AS low_price,
			CASE WHEN _ask_candles THEN rfc.ask_close ELSE rfc.bid_close END AS close_price, 
			rfc.the_date - (_candle_offset || ' mins')::INTERVAL AS the_date
			FROM raw_fx_candles_15m rfc 
			WHERE rfc.from_currency  = ANY(SELECT currency FROM __currencies_tmp) 
			AND rfc.to_currency = ANY(SELECT currency FROM __currencies_tmp)
			AND rfc.the_date < _this_date
			AND rfc.the_date >= _this_date -  (_days_back || ' days')::INTERVAL --600 = 400 + 200 (days_back + normalisation_window)
		), 
		candle_indexs AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.open_price,
			sc.high_price,
			sc.low_price,
			sc.close_price,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			(EXTRACT(MINUTE FROM sc.the_date) + 60 * EXTRACT (HOUR FROM sc.the_date))::INT / _chart_resolution AS candle_index,
			sc.the_date::DATE AS date_day
			FROM selected_candles sc
		),
		almost_candles AS (
			SELECT ci.from_currency, 
			ci.to_currency, 
			ci.candle_index,
			COUNT(1) AS n,
			ARRAY_AGG(ci.open_price ORDER BY ci.the_date) AS open_prices, 
			MAX(ci.high_price) AS high_price,
			MIN(ci.low_price) AS low_price,
			ARRAY_AGG(ci.close_price ORDER BY ci.the_date) AS close_prices,
			MIN(ci.the_date) AS the_date
			FROM candle_indexs ci
			GROUP BY ci.from_currency, ci.to_currency, ci.candle_index, ci.date_day
		),
		time_indexed_candles AS (
			SELECT 
			(ROW_NUMBER() OVER ())::INTEGER AS row_index,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.open_prices[1] AS open_price,
			c.high_price,
			c.low_price,
			c.close_prices[c.n] AS close_price,
			c.the_date + (_candle_offset || ' mins')::INTERVAL AS the_date,
			c.candle_index,
			(ROW_NUMBER() OVER (PARTITION BY c.from_currency, c.to_currency ORDER BY c.the_date))::INTEGER AS time_index-- 
			--t.time_index 
			FROM almost_candles c 
			--JOIN time_indexs t ON c.the_date = t.the_date
		)
		SELECT * FROM time_indexed_candles
	);
	
	CREATE INDEX _get_candles_from_currencies_row_index_idx ON _get_candles_from_currencies USING btree(row_index);
	CREATE INDEX _get_candles_from_currencies_full_name_idx ON _get_candles_from_currencies USING btree(full_name);
	CREATE INDEX _get_candles_from_currencies_the_date_idx ON _get_candles_from_currencies USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_candles_from_currencies; 

END
$function$;

-- trading.get_candles_from_instruments
CREATE OR REPLACE FUNCTION trading.get_candles_from_instruments(_instruments text[], _this_date timestamp without time zone, _days_back integer, _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0, _ask_candles boolean DEFAULT false)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, open_price double precision, high_price double precision, low_price double precision, close_price double precision, the_date timestamp without time zone, candle_index integer, time_index integer)
 LANGUAGE plpgsql
AS $function$

--function that will grab candles and condense them into actual candles of the correct size (quarts,halfs,hours,quads)
--quarts are 15m, halfs are 30m and quads are 4h candles 

BEGIN
	DROP TABLE IF EXISTS _return_candles;

	--build candles of our chosen chart size 
	CREATE TEMPORARY TABLE _return_candles
	--ON COMMIT DROP --consider  
	AS (
		WITH selected_candles AS (
			SELECT rfc.from_currency, rfc.to_currency,
			CASE WHEN _ask_candles THEN rfc.ask_open ELSE rfc.bid_open END AS open_price,
			CASE WHEN _ask_candles THEN rfc.ask_high ELSE rfc.bid_high END AS high_price,
			CASE WHEN _ask_candles THEN rfc.ask_low ELSE rfc.bid_low END AS low_price,
			CASE WHEN _ask_candles THEN rfc.ask_close ELSE rfc.bid_close END AS close_price, 
			rfc.the_date - (_candle_offset || ' mins')::INTERVAL AS the_date
			FROM raw_fx_candles_15m rfc
			WHERE rfc.full_name  = ANY(_instruments) 
			AND rfc.the_date < _this_date
			AND rfc.the_date >= _this_date -  (_days_back || ' days')::INTERVAL --600 = 400 + 200 (days_back + normalisation_window)
		), 
		candle_indexs AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.open_price,
			sc.high_price,
			sc.low_price,
			sc.close_price,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			(EXTRACT(MINUTE FROM sc.the_date) + 60 * EXTRACT (HOUR FROM sc.the_date))::INT / _chart_resolution AS candle_index,
			sc.the_date::DATE AS date_day
			FROM selected_candles sc
		),
		almost_candles AS (
			SELECT ci.from_currency, 
			ci.to_currency, 
			ci.candle_index,
			COUNT(1) AS n,
			ARRAY_AGG(ci.open_price ORDER BY ci.the_date) AS open_prices, 
			MAX(ci.high_price) AS high_price,
			MIN(ci.low_price) AS low_price,
			ARRAY_AGG(ci.close_price ORDER BY ci.the_date) AS close_prices,
			MIN(ci.the_date) AS the_date
			FROM candle_indexs ci
			GROUP BY ci.from_currency, ci.to_currency, ci.candle_index, ci.date_day
		),
		time_indexed_candles AS (
			SELECT 
			(ROW_NUMBER() OVER ())::INTEGER AS row_index,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.open_prices[1] AS open_price,
			c.high_price,
			c.low_price,
			c.close_prices[c.n] AS close_price,
			c.the_date + (_candle_offset || ' mins')::INTERVAL AS the_date,
			c.candle_index,
			(ROW_NUMBER() OVER (PARTITION BY c.from_currency, c.to_currency ORDER BY c.the_date))::INTEGER AS time_index-- 
			--t.time_index 
			FROM almost_candles c 
			--JOIN time_indexs t ON c.the_date = t.the_date
		)
		SELECT * FROM time_indexed_candles
	);

	CREATE INDEX _return_candles_from_currency_idx ON _return_candles USING btree(from_currency);
	CREATE INDEX _return_candles_to_currency_idx ON _return_candles USING btree(to_currency);
	CREATE INDEX _return_candles_full_name_idx ON _return_candles USING btree(full_name);
	CREATE INDEX _return_candles_the_date_idx ON _return_candles USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _return_candles; 

END
$function$;

-- trading.get_candles_volumes_from_currencies
CREATE OR REPLACE FUNCTION trading.get_candles_volumes_from_currencies(_currencies text[], _this_date timestamp without time zone, _days_back integer, _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0, _ask_candles boolean DEFAULT false)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, open_price double precision, high_price double precision, low_price double precision, close_price double precision, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone, candle_index integer, time_index integer)
 LANGUAGE plpgsql
AS $function$

--function that will grab candles and condense them into actual candles of the correct size (quarts,halfs,hours,quads)
--quarts are 15m, halfs are 30m and quads are 4h candles 

BEGIN
	DROP TABLE IF EXISTS __currencies_tmp; 
	CREATE TEMPORARY TABLE __currencies_tmp 
	ON COMMIT DROP 
	AS ( 
		SELECT UNNEST(_currencies) AS currency
	);
	
	DROP TABLE IF EXISTS _get_candles_volumes_from_currencies;

	--build candles of our chosen chart size 
	CREATE TEMPORARY TABLE _get_candles_volumes_from_currencies
	ON COMMIT DROP  
	AS (
		WITH selected_candles AS (
			SELECT rfc.from_currency, rfc.to_currency,
			CASE WHEN _ask_candles THEN rfc.ask_open ELSE rfc.bid_open END AS open_price,
			CASE WHEN _ask_candles THEN rfc.ask_high ELSE rfc.bid_high END AS high_price,
			CASE WHEN _ask_candles THEN rfc.ask_low ELSE rfc.bid_low END AS low_price,
			CASE WHEN _ask_candles THEN rfc.ask_close ELSE rfc.bid_close END AS close_price, 
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date - (_candle_offset || ' mins')::INTERVAL AS the_date
			FROM raw_fx_candles_15m rfc
			WHERE rfc.from_currency  = ANY(SELECT currency FROM __currencies_tmp) 
			AND rfc.to_currency = ANY(SELECT currency FROM __currencies_tmp)
			AND rfc.the_date < _this_date
			AND rfc.the_date >= _this_date -  (_days_back || ' days')::INTERVAL --600 = 400 + 200 (days_back + normalisation_window)
		), 
		candle_indexs AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.open_price,
			sc.high_price,
			sc.low_price,
			sc.close_price,
			sc.bid_volume,
			sc.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			(EXTRACT(MINUTE FROM sc.the_date) + 60 * EXTRACT (HOUR FROM sc.the_date))::INT / _chart_resolution AS candle_index,
			sc.the_date::DATE AS date_day
			FROM selected_candles sc
		),
		almost_candles AS (
			SELECT ci.from_currency, 
			ci.to_currency, 
			ci.candle_index,
			COUNT(1) AS n,
			ARRAY_AGG(ci.open_price ORDER BY ci.the_date) AS open_prices, 
			MAX(ci.high_price) AS high_price,
			MIN(ci.low_price) AS low_price,
			ARRAY_AGG(ci.close_price ORDER BY ci.the_date) AS close_prices,
			SUM(ci.bid_volume) AS bid_volume,
			SUM(ci.ask_volume) AS ask_volume,
			MIN(ci.the_date) AS the_date
			FROM candle_indexs ci
			GROUP BY ci.from_currency, ci.to_currency, ci.candle_index, ci.date_day 
		),
		time_indexed_candles AS (
			SELECT 
			(ROW_NUMBER() OVER ())::INTEGER AS row_index,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.open_prices[1] AS open_price,
			c.high_price,
			c.low_price,
			c.close_prices[c.n] AS close_price,
			c.bid_volume,
			c.ask_volume,
			c.the_date + (_candle_offset || ' mins')::INTERVAL AS the_date,
			c.candle_index,
			(ROW_NUMBER() OVER (PARTITION BY c.from_currency, c.to_currency ORDER BY c.the_date))::INTEGER AS time_index-- 
			--t.time_index 
			FROM almost_candles c 
			--JOIN time_indexs t ON c.the_date = t.the_date
		)
		SELECT * FROM time_indexed_candles
	);
	
	CREATE INDEX _get_candles_volumes_from_currencies_row_index_idx ON _get_candles_volumes_from_currencies USING btree(row_index);
	CREATE INDEX _get_candles_volumes_from_currencies_full_name_idx ON _get_candles_volumes_from_currencies USING btree(full_name);
	CREATE INDEX _get_candles_volumes_from_currencies_the_date_idx ON _get_candles_volumes_from_currencies USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_candles_volumes_from_currencies; 

END
$function$;

-- trading.get_candles_volumes_from_instruments
CREATE OR REPLACE FUNCTION trading.get_candles_volumes_from_instruments(_instruments text[], _this_date timestamp without time zone, _days_back integer, _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0, _ask_candles boolean DEFAULT false)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, open_price double precision, high_price double precision, low_price double precision, close_price double precision, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone, candle_index integer, time_index integer)
 LANGUAGE plpgsql
AS $function$

--function that will grab candles and condense them into actual candles of the correct size (quarts,halfs,hours,quads)
--quarts are 15m, halfs are 30m and quads are 4h candles 

BEGIN	
	DROP TABLE IF EXISTS _get_candles_volumes_from_instruments;

	--build candles of our chosen chart size 
	CREATE TEMPORARY TABLE _get_candles_volumes_from_instruments
	ON COMMIT DROP  
	AS (
		WITH selected_candles AS (
			SELECT rfc.from_currency, rfc.to_currency,
			CASE WHEN _ask_candles THEN rfc.ask_open ELSE rfc.bid_open END AS open_price,
			CASE WHEN _ask_candles THEN rfc.ask_high ELSE rfc.bid_high END AS high_price,
			CASE WHEN _ask_candles THEN rfc.ask_low ELSE rfc.bid_low END AS low_price,
			CASE WHEN _ask_candles THEN rfc.ask_close ELSE rfc.bid_close END AS close_price, 
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date - (_candle_offset || ' mins')::INTERVAL AS the_date
			FROM raw_fx_candles_15m rfc
			WHERE rfc.full_name = ANY(_instruments) 
			AND rfc.the_date < _this_date
			AND rfc.the_date >= _this_date -  (_days_back || ' days')::INTERVAL --600 = 400 + 200 (days_back + normalisation_window)
		), 
		candle_indexs AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.open_price,
			sc.high_price,
			sc.low_price,
			sc.close_price,
			sc.bid_volume,
			sc.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			(EXTRACT(MINUTE FROM sc.the_date) + 60 * EXTRACT (HOUR FROM sc.the_date))::INT / _chart_resolution AS candle_index,
			sc.the_date::DATE AS date_day
			FROM selected_candles sc
		),
		almost_candles AS (
			SELECT ci.from_currency, 
			ci.to_currency, 
			ci.candle_index,
			COUNT(1) AS n,
			ARRAY_AGG(ci.open_price ORDER BY ci.the_date) AS open_prices, 
			MAX(ci.high_price) AS high_price,
			MIN(ci.low_price) AS low_price,
			ARRAY_AGG(ci.close_price ORDER BY ci.the_date) AS close_prices,
			SUM(ci.bid_volume) AS bid_volume,
			SUM(ci.ask_volume) AS ask_volume,
			MIN(ci.the_date) AS the_date
			FROM candle_indexs ci
			GROUP BY ci.from_currency, ci.to_currency, ci.candle_index, ci.date_day --, vi.from_currency, vi.to_currency, vi.volume_index, vi.date_day  --yikes!
		),
		time_indexed_candles AS (
			SELECT 
			(ROW_NUMBER() OVER ())::INTEGER AS row_index,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.open_prices[1] AS open_price,
			c.high_price,
			c.low_price,
			c.close_prices[c.n] AS close_price,
			c.bid_volume,
			c.ask_volume,
			c.the_date + (_candle_offset || ' mins')::INTERVAL AS the_date,
			c.candle_index,
			(ROW_NUMBER() OVER (PARTITION BY c.from_currency, c.to_currency ORDER BY c.the_date))::INTEGER AS time_index-- 
			--t.time_index 
			FROM almost_candles c 
			--JOIN time_indexs t ON c.the_date = t.the_date
		)
		SELECT * FROM time_indexed_candles
	);
	
	CREATE INDEX _get_candles_volumes_from_instruments_row_index_idx ON _get_candles_volumes_from_instruments USING btree(row_index);
	CREATE INDEX _get_candles_volumes_from_instruments_full_name_idx ON _get_candles_volumes_from_instruments USING btree(full_name);
	CREATE INDEX _get_candles_volumes_from_instruments_the_date_idx ON _get_candles_volumes_from_instruments USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_candles_volumes_from_instruments; 

END
$function$;

-- trading.get_full_from_currencies
CREATE OR REPLACE FUNCTION trading.get_full_from_currencies(_currencies text[], _this_date timestamp without time zone, _days_back integer, _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, bid_open double precision, bid_high double precision, bid_low double precision, bid_close double precision, ask_open double precision, ask_high double precision, ask_low double precision, ask_close double precision, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone, candle_index integer, time_index integer)
 LANGUAGE plpgsql
AS $function$

--function that will grab full and condense them into actual candles of the correct size (quarts,halfs,hours,quads)
--quarts are 15m, halfs are 30m and quads are 4h candles 

BEGIN
	DROP TABLE IF EXISTS __currencies_tmp; 
	CREATE TEMPORARY TABLE __currencies_tmp 
	ON COMMIT DROP 
	AS ( 
		SELECT UNNEST(_currencies) AS currency
	);
	
	DROP TABLE IF EXISTS _get_full_from_currencies;

	--build candles of our chosen chart size 
	CREATE TEMPORARY TABLE _get_full_from_currencies
	ON COMMIT DROP  
	AS (
		WITH selected_full AS (
			SELECT rfc.from_currency, rfc.to_currency,
			rfc.bid_open,
			rfc.bid_high,
			rfc.bid_low,
			rfc.bid_close,
			rfc.ask_open,
			rfc.ask_high,
			rfc.ask_low,
			rfc.ask_close,
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date - (_candle_offset || ' mins')::INTERVAL AS the_date
			FROM raw_fx_candles_15m rfc 
			WHERE rfc.from_currency  = ANY(SELECT currency FROM __currencies_tmp) 
			AND rfc.to_currency = ANY(SELECT currency FROM __currencies_tmp)
			AND rfc.the_date < _this_date
			AND rfc.the_date >= _this_date -  (_days_back || ' days')::INTERVAL --600 = 400 + 200 (days_back + normalisation_window)
		), 
		candle_indexs AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.bid_open,
			sc.bid_high,
			sc.bid_low,
			sc.bid_close,
			sc.ask_open,
			sc.ask_high,
			sc.ask_low,
			sc.ask_close,
			sc.bid_volume,
			sc.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			(EXTRACT(MINUTE FROM sc.the_date) + 60 * EXTRACT (HOUR FROM sc.the_date))::INT / _chart_resolution AS candle_index,
			sc.the_date::DATE AS date_day
			FROM selected_full sc
		),
		almost_full AS (
			SELECT ci.from_currency, 
			ci.to_currency, 
			ci.candle_index,
			COUNT(1) AS n,
			ARRAY_AGG(ci.bid_open ORDER BY ci.the_date) AS bid_opens, 
			MAX(ci.bid_high) AS bid_high,
			MIN(ci.bid_low) AS bid_low,
			ARRAY_AGG(ci.bid_close ORDER BY ci.the_date) AS bid_closes,
			ARRAY_AGG(ci.ask_open ORDER BY ci.the_date) AS ask_opens, 
			MAX(ci.ask_high) AS ask_high,
			MIN(ci.ask_low) AS ask_low,
			ARRAY_AGG(ci.ask_close ORDER BY ci.the_date) AS ask_closes,
			SUM(ci.bid_volume) AS bid_volume,
			SUM(ci.ask_volume) AS ask_volume,
			MIN(ci.the_date) AS the_date
			FROM candle_indexs ci
			GROUP BY ci.from_currency, ci.to_currency, ci.candle_index, ci.date_day
		),
		time_indexed_full AS (
			SELECT 
			(ROW_NUMBER() OVER ())::INTEGER AS row_index,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.bid_opens[1] AS bid_open,
			c.bid_high,
			c.bid_low,
			c.bid_closes[c.n] AS bid_close,
			c.ask_opens[1] AS ask_open,
			c.ask_high,
			c.ask_low,
			c.ask_closes[c.n] AS ask_close,
			c.bid_volume,
			c.ask_volume,
			c.the_date + (_candle_offset || ' mins')::INTERVAL AS the_date,
			c.candle_index,
			(ROW_NUMBER() OVER (PARTITION BY c.from_currency, c.to_currency ORDER BY c.the_date))::INTEGER AS time_index-- 
			--t.time_index 
			FROM almost_full c 
			--JOIN time_indexs t ON c.the_date = t.the_date
		)
		SELECT * FROM time_indexed_full
	);
	
	CREATE INDEX _get_full_from_currencies_row_index_idx ON _get_full_from_currencies USING btree(row_index);
	CREATE INDEX _get_full_from_currencies_full_name_idx ON _get_full_from_currencies USING btree(full_name);
	CREATE INDEX _get_full_from_currencies_the_date_idx ON _get_full_from_currencies USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_full_from_currencies; 

END
$function$;

-- trading.get_full_from_instruments
CREATE OR REPLACE FUNCTION trading.get_full_from_instruments(_instruments text[], _this_date timestamp without time zone, _days_back integer, _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, bid_open double precision, bid_high double precision, bid_low double precision, bid_close double precision, ask_open double precision, ask_high double precision, ask_low double precision, ask_close double precision, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone, candle_index integer, time_index integer)
 LANGUAGE plpgsql
AS $function$

--function that will grab full and condense them into actual candles of the correct size (quarts,halfs,hours,quads)
--quarts are 15m, halfs are 30m and quads are 4h candles 

BEGIN
	DROP TABLE IF EXISTS _get_full_from_instruments;

	--build candles of our chosen chart size 
	CREATE TEMPORARY TABLE _get_full_from_instruments
	ON COMMIT DROP  
	AS (
		WITH selected_full AS (
			SELECT rfc.from_currency, rfc.to_currency,
			rfc.bid_open,
			rfc.bid_high,
			rfc.bid_low,
			rfc.bid_close,
			rfc.ask_open,
			rfc.ask_high,
			rfc.ask_low,
			rfc.ask_close,
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date - (_candle_offset || ' mins')::INTERVAL AS the_date
			FROM raw_fx_candles_15m rfc 
			WHERE rfc.full_name  = ANY(_instruments) 
			AND rfc.the_date < _this_date
			AND rfc.the_date >= _this_date -  (_days_back || ' days')::INTERVAL --600 = 400 + 200 (days_back + normalisation_window)
		), 
		candle_indexs AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.bid_open,
			sc.bid_high,
			sc.bid_low,
			sc.bid_close,
			sc.ask_open,
			sc.ask_high,
			sc.ask_low,
			sc.ask_close,
			sc.bid_volume,
			sc.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			(EXTRACT(MINUTE FROM sc.the_date) + 60 * EXTRACT (HOUR FROM sc.the_date))::INT / _chart_resolution AS candle_index,
			sc.the_date::DATE AS date_day
			FROM selected_full sc
		),
		almost_full AS (
			SELECT ci.from_currency, 
			ci.to_currency, 
			ci.candle_index,
			COUNT(1) AS n,
			ARRAY_AGG(ci.bid_open ORDER BY ci.the_date) AS bid_opens, 
			MAX(ci.bid_high) AS bid_high,
			MIN(ci.bid_low) AS bid_low,
			ARRAY_AGG(ci.bid_close ORDER BY ci.the_date) AS bid_closes,
			ARRAY_AGG(ci.ask_open ORDER BY ci.the_date) AS ask_opens, 
			MAX(ci.ask_high) AS ask_high,
			MIN(ci.ask_low) AS ask_low,
			ARRAY_AGG(ci.ask_close ORDER BY ci.the_date) AS ask_closes,
			SUM(ci.bid_volume) AS bid_volume,
			SUM(ci.ask_volume) AS ask_volume,
			MIN(ci.the_date) AS the_date
			FROM candle_indexs ci
			GROUP BY ci.from_currency, ci.to_currency, ci.candle_index, ci.date_day
		),
		time_indexed_full AS (
			SELECT 
			(ROW_NUMBER() OVER ())::INTEGER AS row_index,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.bid_opens[1] AS bid_open,
			c.bid_high,
			c.bid_low,
			c.bid_closes[c.n] AS bid_close,
			c.ask_opens[1] AS ask_open,
			c.ask_high,
			c.ask_low,
			c.ask_closes[c.n] AS ask_close,
			c.bid_volume,
			c.ask_volume,
			c.the_date + (_candle_offset || ' mins')::INTERVAL AS the_date,
			c.candle_index,
			(ROW_NUMBER() OVER (PARTITION BY c.from_currency, c.to_currency ORDER BY c.the_date))::INTEGER AS time_index-- 
			--t.time_index 
			FROM almost_full c 
			--JOIN time_indexs t ON c.the_date = t.the_date
		)
		SELECT * FROM time_indexed_full
	);
	
	CREATE INDEX _get_full_from_instruments_row_index_idx ON _get_full_from_instruments USING btree(row_index);
	CREATE INDEX _get_full_from_instruments_full_name_idx ON _get_full_from_instruments USING btree(full_name);
	CREATE INDEX _get_full_from_instruments_the_date_idx ON _get_full_from_instruments USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_full_from_instruments; 

END
$function$;

-- trading.get_partial_candles_from_currencies
CREATE OR REPLACE FUNCTION trading.get_partial_candles_from_currencies(_currencies text[], _trade_times timestamp without time zone[], _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0, _ask_candles boolean DEFAULT false)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, open_price double precision, high_price double precision, low_price double precision, close_price double precision, the_date timestamp without time zone)
 LANGUAGE plpgsql
AS $function$

BEGIN 
	DROP TABLE IF EXISTS __currencies_tmp; 
	CREATE TEMPORARY TABLE __currencies_tmp 
	ON COMMIT DROP 
	AS ( 
		SELECT UNNEST(_currencies) AS currency
	);

	DROP TABLE IF EXISTS __candle_ends;
	CREATE TEMPORARY TABLE __candle_ends 
	AS (
		SELECT * FROM UNNEST(ARRAY[_trade_times]
		) WITH ORDINALITY AS a(the_date,row_index)
	);

	DROP TABLE IF EXISTS __candle_ranges; 
	CREATE TEMPORARY TABLE __candle_ranges
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date,  --chart_resolution
				MAX(ce.the_date) + INTERVAL '2 mins' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		candle_cutoffs AS (
			SELECT generate_series(
				tr.start_date::date::timestamp,
				tr.end_date::date::timestamp + INTERVAL '1 day',
				(_chart_resolution || ' mins')::INTERVAL --candle offset
			) - (_candle_offset || ' mins')::INTERVAL 
			AS pc_start_date
			FROM the_range tr
		)
		SELECT cc.pc_start_date AS start_date, 
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (ce.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS end_date, --roll back to nearest 15 mins !
			ce.the_date,
			ce.row_index
		FROM __candle_ends ce 
		JOIN candle_cutoffs cc ON cc.pc_start_date <= ce.the_date AND cc.pc_start_date + (_chart_resolution || ' mins')::INTERVAL > ce.the_date
		ORDER BY row_index
	);
	
	DROP TABLE IF EXISTS _get_partial_candles_from_currencies;
	CREATE TEMPORARY TABLE _get_partial_candles_from_currencies
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date, 
				MAX(ce.the_date) + INTERVAL '2 minutes' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		selected_candles AS (
			SELECT rfc.from_currency, rfc.to_currency,
			CASE WHEN _ask_candles THEN rfc.ask_open ELSE rfc.bid_open END AS open_price,
			CASE WHEN _ask_candles THEN rfc.ask_high ELSE rfc.bid_high END AS high_price,
			CASE WHEN _ask_candles THEN rfc.ask_low ELSE rfc.bid_low END AS low_price,
			CASE WHEN _ask_candles THEN rfc.ask_close ELSE rfc.bid_close END AS close_price, 
			rfc.the_date
			FROM raw_fx_candles_15m rfc
			JOIN the_range tr ON rfc.the_date <= tr.end_date AND rfc.the_date >= tr.start_date AND tsrange(tr.start_date,tr.end_date) @> rfc.the_date
			WHERE rfc.from_currency  = ANY(SELECT currency FROM __currencies_tmp) 
			AND rfc.to_currency = ANY(SELECT currency FROM __currencies_tmp)
		), 
		candle_groups AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.open_price,
			sc.high_price,
			sc.low_price,
			sc.close_price,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			cr.row_index
			FROM selected_candles sc
			JOIN __candle_ranges cr ON sc.the_date >= cr.start_date AND sc.the_date < cr.end_date AND tsrange(cr.start_date,cr.end_date) @> sc.the_date
		),
		almost_candles AS (
			SELECT 
			cg.row_index,
			cg.from_currency, 
			cg.to_currency, 
			COUNT(1) AS n,
			ARRAY_AGG(cg.open_price ORDER BY cg.the_date) AS open_prices, 
			MAX(cg.high_price) AS high_price,
			MIN(cg.low_price) AS low_price,
			ARRAY_AGG(cg.close_price ORDER BY cg.the_date) AS close_prices,
			MIN(cg.the_date) AS the_date 
			FROM candle_groups cg
			GROUP BY cg.from_currency, cg.to_currency, cg.row_index
		),
		partial_candles AS (
			SELECT 
			c.row_index::INTEGER,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.open_prices[1] AS open_price,
			c.high_price,
			c.low_price,
			c.close_prices[c.n] AS close_price,
			c.the_date
			FROM almost_candles c 
		)
		SELECT * FROM partial_candles
	);
	
	CREATE INDEX _get_partial_candles_from_currencies_row_index_idx ON _get_partial_candles_from_currencies USING btree(row_index);
	CREATE INDEX _get_partial_candles_from_currencies_full_name_idx ON _get_partial_candles_from_currencies USING btree(full_name);
	CREATE INDEX _get_partial_candles_from_currencies_the_date_idx ON _get_partial_candles_from_currencies USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_partial_candles_from_currencies; 

END
$function$;

-- trading.get_partial_candles_from_instruments
CREATE OR REPLACE FUNCTION trading.get_partial_candles_from_instruments(_instruments text[], _trade_times timestamp without time zone[], _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0, _ask_candles boolean DEFAULT false)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, open_price double precision, high_price double precision, low_price double precision, close_price double precision, the_date timestamp without time zone)
 LANGUAGE plpgsql
AS $function$

BEGIN 

	DROP TABLE IF EXISTS __candle_ends;
	CREATE TEMPORARY TABLE __candle_ends 
	AS (
		SELECT * FROM UNNEST(ARRAY[_trade_times]
		) WITH ORDINALITY AS a(the_date,row_index)
	);

	DROP TABLE IF EXISTS __candle_ranges; 
	CREATE TEMPORARY TABLE __candle_ranges
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date,  --chart_resolution
				MAX(ce.the_date) + INTERVAL '2 mins' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		candle_cutoffs AS (
			SELECT generate_series(
				tr.start_date::date::timestamp,
				tr.end_date::date::timestamp + INTERVAL '1 day',
				(_chart_resolution || ' mins')::INTERVAL --candle offset
			) - (_candle_offset || ' mins')::INTERVAL 
			AS pc_start_date
			FROM the_range tr
		)
		SELECT cc.pc_start_date AS start_date, 
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (ce.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS end_date, --roll back to nearest 15 mins !
			ce.the_date,
			ce.row_index
		FROM __candle_ends ce 
		JOIN candle_cutoffs cc ON cc.pc_start_date <= ce.the_date AND cc.pc_start_date + (_chart_resolution || ' mins')::INTERVAL > ce.the_date
		ORDER BY row_index
	);
	
	DROP TABLE IF EXISTS _get_partial_candles_from_instruments;
	CREATE TEMPORARY TABLE _get_partial_candles_from_instruments
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date, 
				MAX(ce.the_date) + INTERVAL '2 minutes' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		selected_candles AS (
			SELECT rfc.from_currency, rfc.to_currency,
			CASE WHEN _ask_candles THEN rfc.ask_open ELSE rfc.bid_open END AS open_price,
			CASE WHEN _ask_candles THEN rfc.ask_high ELSE rfc.bid_high END AS high_price,
			CASE WHEN _ask_candles THEN rfc.ask_low ELSE rfc.bid_low END AS low_price,
			CASE WHEN _ask_candles THEN rfc.ask_close ELSE rfc.bid_close END AS close_price, 
			rfc.the_date
			FROM raw_fx_candles_15m rfc
			JOIN the_range tr ON rfc.the_date <= tr.end_date AND rfc.the_date >= tr.start_date AND tsrange(tr.start_date,tr.end_date) @> rfc.the_date
			WHERE rfc.full_name  = ANY(_instruments) 
		), 
		candle_groups AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.open_price,
			sc.high_price,
			sc.low_price,
			sc.close_price,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			cr.row_index
			FROM selected_candles sc
			JOIN __candle_ranges cr ON sc.the_date >= cr.start_date AND sc.the_date < cr.end_date AND tsrange(cr.start_date,cr.end_date) @> sc.the_date
		),
		almost_candles AS (
			SELECT 
			cg.row_index,
			cg.from_currency, 
			cg.to_currency, 
			COUNT(1) AS n,
			ARRAY_AGG(cg.open_price ORDER BY cg.the_date) AS open_prices, 
			MAX(cg.high_price) AS high_price,
			MIN(cg.low_price) AS low_price,
			ARRAY_AGG(cg.close_price ORDER BY cg.the_date) AS close_prices,
			MIN(cg.the_date) AS the_date 
			FROM candle_groups cg
			GROUP BY cg.from_currency, cg.to_currency, cg.row_index
		),
		partial_candles AS (
			SELECT 
			c.row_index::INTEGER,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.open_prices[1] AS open_price,
			c.high_price,
			c.low_price,
			c.close_prices[c.n] AS close_price,
			c.the_date
			FROM almost_candles c 
		)
		SELECT * FROM partial_candles
	);
	
	CREATE INDEX _get_partial_candles_from_instruments_row_index_idx ON _get_partial_candles_from_instruments USING btree(row_index);
	CREATE INDEX _get_partial_candles_from_instruments_full_name_idx ON _get_partial_candles_from_instruments USING btree(full_name);
	CREATE INDEX _get_partial_candles_from_instruments_the_date_idx ON _get_partial_candles_from_instruments USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_partial_candles_from_instruments; 

END
$function$;

-- trading.get_partial_candles_volumes_from_currencies
CREATE OR REPLACE FUNCTION trading.get_partial_candles_volumes_from_currencies(_currencies text[], _trade_times timestamp without time zone[], _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0, _ask_candles boolean DEFAULT false)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, open_price double precision, high_price double precision, low_price double precision, close_price double precision, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone)
 LANGUAGE plpgsql
AS $function$

BEGIN 
	DROP TABLE IF EXISTS __currencies_tmp; 
	CREATE TEMPORARY TABLE __currencies_tmp 
	ON COMMIT DROP 
	AS ( 
		SELECT UNNEST(_currencies) AS currency
	);

	DROP TABLE IF EXISTS __candle_ends;
	CREATE TEMPORARY TABLE __candle_ends 
	AS (
		SELECT * FROM UNNEST(ARRAY[_trade_times]
		) WITH ORDINALITY AS a(the_date,row_index)
	);

	DROP TABLE IF EXISTS __candle_ranges; 
	CREATE TEMPORARY TABLE __candle_ranges
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date,  --chart_resolution
				MAX(ce.the_date) + INTERVAL '2 mins' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		candle_cutoffs AS (
			SELECT generate_series(
				tr.start_date::date::timestamp,
				tr.end_date::date::timestamp + INTERVAL '1 day',
				(_chart_resolution || ' mins')::INTERVAL --candle offset
			) - (_candle_offset || ' mins')::INTERVAL 
			AS pc_start_date
			FROM the_range tr
		)
		SELECT cc.pc_start_date AS start_date, 
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (ce.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS end_date, --roll back to nearest 15 mins !
			ce.the_date,
			ce.row_index
		FROM __candle_ends ce 
		JOIN candle_cutoffs cc ON cc.pc_start_date <= ce.the_date AND cc.pc_start_date + (_chart_resolution || ' mins')::INTERVAL > ce.the_date
		ORDER BY row_index
	);
	
	DROP TABLE IF EXISTS _get_partial_candles_volumes_from_currencies;
	CREATE TEMPORARY TABLE _get_partial_candles_volumes_from_currencies
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date, 
				MAX(ce.the_date) + INTERVAL '2 minutes' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		selected_candles AS (
			SELECT rfc.from_currency, rfc.to_currency,
			CASE WHEN _ask_candles THEN rfc.ask_open ELSE rfc.bid_open END AS open_price,
			CASE WHEN _ask_candles THEN rfc.ask_high ELSE rfc.bid_high END AS high_price,
			CASE WHEN _ask_candles THEN rfc.ask_low ELSE rfc.bid_low END AS low_price,
			CASE WHEN _ask_candles THEN rfc.ask_close ELSE rfc.bid_close END AS close_price, 
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date
			FROM raw_fx_candles_15m rfc
			JOIN the_range tr ON rfc.the_date <= tr.end_date AND rfc.the_date >= tr.start_date AND tsrange(tr.start_date,tr.end_date) @> rfc.the_date
			WHERE rfc.from_currency  = ANY(SELECT currency FROM __currencies_tmp) 
			AND rfc.to_currency = ANY(SELECT currency FROM __currencies_tmp)
		), 
		candle_groups AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.open_price,
			sc.high_price,
			sc.low_price,
			sc.close_price,
			sc.bid_volume,
			sc.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			cr.row_index
			FROM selected_candles sc
			JOIN __candle_ranges cr ON sc.the_date >= cr.start_date AND sc.the_date < cr.end_date AND tsrange(cr.start_date,cr.end_date) @> sc.the_date
		),		
		almost_candles AS (
			SELECT 
			cg.row_index,
			cg.from_currency, 
			cg.to_currency, 
			COUNT(1) AS n,
			ARRAY_AGG(cg.open_price ORDER BY cg.the_date) AS open_prices, 
			MAX(cg.high_price) AS high_price,
			MIN(cg.low_price) AS low_price,
			ARRAY_AGG(cg.close_price ORDER BY cg.the_date) AS close_prices,
			SUM(cg.bid_volume) AS bid_volume,
			SUM(cg.ask_volume) AS ask_volume,
			MIN(cg.the_date) AS the_date
			FROM candle_groups cg 
			GROUP BY cg.from_currency, cg.to_currency, cg.row_index
		),
		partial_candles AS (
			SELECT 
			c.row_index::INTEGER,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.open_prices[1] AS open_price,
			c.high_price,
			c.low_price,
			c.close_prices[c.n] AS close_price,
			c.bid_volume,
			c.ask_volume,
			c.the_date
			FROM almost_candles c 
		)
		SELECT * FROM partial_candles
	);
	
	CREATE INDEX _get_partial_candles_volumes_from_currencies_row_index_idx ON _get_partial_candles_volumes_from_currencies USING btree(row_index);
	CREATE INDEX _get_partial_candles_volumes_from_currencies_full_name_idx ON _get_partial_candles_volumes_from_currencies USING btree(full_name);
	CREATE INDEX _get_partial_candles_volumes_from_currencies_the_date_idx ON _get_partial_candles_volumes_from_currencies USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_partial_candles_volumes_from_currencies; 

END
$function$;

-- trading.get_partial_candles_volumes_from_instruments
CREATE OR REPLACE FUNCTION trading.get_partial_candles_volumes_from_instruments(_instruments text[], _trade_times timestamp without time zone[], _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0, _ask_candles boolean DEFAULT false)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, open_price double precision, high_price double precision, low_price double precision, close_price double precision, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone)
 LANGUAGE plpgsql
AS $function$

BEGIN 

	DROP TABLE IF EXISTS __candle_ends;
	CREATE TEMPORARY TABLE __candle_ends 
	AS (
		SELECT * FROM UNNEST(ARRAY[_trade_times]
		) WITH ORDINALITY AS a(the_date,row_index)
	);

	DROP TABLE IF EXISTS __candle_ranges; 
	CREATE TEMPORARY TABLE __candle_ranges
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date,  --chart_resolution
				MAX(ce.the_date) + INTERVAL '2 mins' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		candle_cutoffs AS (
			SELECT generate_series(
				tr.start_date::date::timestamp,
				tr.end_date::date::timestamp + INTERVAL '1 day',
				(_chart_resolution || ' mins')::INTERVAL --candle offset
			) - (_candle_offset || ' mins')::INTERVAL 
			AS pc_start_date
			FROM the_range tr
		)
		SELECT cc.pc_start_date AS start_date, 
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (ce.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS end_date, --roll back to nearest 15 mins !
			ce.the_date,
			ce.row_index
		FROM __candle_ends ce 
		JOIN candle_cutoffs cc ON cc.pc_start_date <= ce.the_date AND cc.pc_start_date + (_chart_resolution || ' mins')::INTERVAL > ce.the_date
		ORDER BY row_index
	);
	
	DROP TABLE IF EXISTS _get_partial_candles_volumes_from_instruments;
	CREATE TEMPORARY TABLE _get_partial_candles_volumes_from_instruments
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date, 
				MAX(ce.the_date) + INTERVAL '2 minutes' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		selected_candles AS (
			SELECT rfc.from_currency, rfc.to_currency,
			CASE WHEN _ask_candles THEN rfc.ask_open ELSE rfc.bid_open END AS open_price,
			CASE WHEN _ask_candles THEN rfc.ask_high ELSE rfc.bid_high END AS high_price,
			CASE WHEN _ask_candles THEN rfc.ask_low ELSE rfc.bid_low END AS low_price,
			CASE WHEN _ask_candles THEN rfc.ask_close ELSE rfc.bid_close END AS close_price, 
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date
			FROM raw_fx_candles_15m rfc
			JOIN the_range tr ON rfc.the_date <= tr.end_date AND rfc.the_date >= tr.start_date AND tsrange(tr.start_date,tr.end_date) @> rfc.the_date
			WHERE rfc.full_name  = ANY(_instruments) 
		), 
		candle_groups AS (
			SELECT sc.from_currency, 
			sc.to_currency,
			sc.open_price,
			sc.high_price,
			sc.low_price,
			sc.close_price,
			sc.bid_volume,
			sc.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sc.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			cr.row_index
			FROM selected_candles sc
			JOIN __candle_ranges cr ON sc.the_date >= cr.start_date AND sc.the_date < cr.end_date AND tsrange(cr.start_date,cr.end_date) @> sc.the_date
		),		
		almost_candles AS (
			SELECT 
			cg.row_index,
			cg.from_currency, 
			cg.to_currency, 
			COUNT(1) AS n,
			ARRAY_AGG(cg.open_price ORDER BY cg.the_date) AS open_prices, 
			MAX(cg.high_price) AS high_price,
			MIN(cg.low_price) AS low_price,
			ARRAY_AGG(cg.close_price ORDER BY cg.the_date) AS close_prices,
			SUM(cg.bid_volume) AS bid_volume,
			SUM(cg.ask_volume) AS ask_volume,
			MIN(cg.the_date) AS the_date
			FROM candle_groups cg 
			GROUP BY cg.from_currency, cg.to_currency, cg.row_index
		),
		partial_candles AS (
			SELECT 
			c.row_index::INTEGER,
			c.from_currency,
			c.to_currency,
			c.from_currency || '/' || c.to_currency AS full_name,
			c.open_prices[1] AS open_price,
			c.high_price,
			c.low_price,
			c.close_prices[c.n] AS close_price,
			c.bid_volume,
			c.ask_volume,
			c.the_date
			FROM almost_candles c 
		)
		SELECT * FROM partial_candles
	);
	
	CREATE INDEX _get_partial_candles_volumes_from_instruments_row_index_idx ON _get_partial_candles_volumes_from_instruments USING btree(row_index);
	CREATE INDEX _get_partial_candles_volumes_from_instruments_full_name_idx ON _get_partial_candles_volumes_from_instruments USING btree(full_name);
	CREATE INDEX _get_partial_candles_volumes_from_instruments_the_date_idx ON _get_partial_candles_volumes_from_instruments USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_partial_candles_volumes_from_instruments; 

END
$function$;

-- trading.get_partial_volumes_from_currencies
CREATE OR REPLACE FUNCTION trading.get_partial_volumes_from_currencies(_currencies text[], _trade_times timestamp without time zone[], _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone)
 LANGUAGE plpgsql
AS $function$

BEGIN 
	
	DROP TABLE IF EXISTS __currencies_tmp; 
	CREATE TEMPORARY TABLE __currencies_tmp 
	ON COMMIT DROP 
	AS ( 
		SELECT UNNEST(_currencies) AS currency
	);

	DROP TABLE IF EXISTS __candle_ends;
	CREATE TEMPORARY TABLE __candle_ends 
	AS (
		SELECT * FROM UNNEST(ARRAY[_trade_times]
		) WITH ORDINALITY AS a(the_date,row_index)
	);

	DROP TABLE IF EXISTS __candle_ranges; 
	CREATE TEMPORARY TABLE __candle_ranges
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date,  --chart_resolution
				MAX(ce.the_date) + INTERVAL '2 mins' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		candle_cutoffs AS (
			SELECT generate_series(
				tr.start_date::date::timestamp,
				tr.end_date::date::timestamp + INTERVAL '1 day',
				(_chart_resolution || ' mins')::INTERVAL --candle offset
			) - (_candle_offset || ' mins')::INTERVAL 
			AS pc_start_date
			FROM the_range tr
		)
		SELECT cc.pc_start_date AS start_date, 
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (ce.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS end_date, --roll back to nearest 15 mins !
			ce.the_date,
			ce.row_index
		FROM __candle_ends ce 
		JOIN candle_cutoffs cc ON cc.pc_start_date <= ce.the_date AND cc.pc_start_date + (_chart_resolution || ' mins')::INTERVAL > ce.the_date
		ORDER BY row_index
	);
	
	DROP TABLE IF EXISTS _get_partial_volumes_from_currencies;
	CREATE TEMPORARY TABLE _get_partial_volumes_from_currencies
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date, 
				MAX(ce.the_date) + INTERVAL '2 minutes' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		selected_volumes AS (
			SELECT rfc.from_currency, rfc.to_currency,
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date
			FROM raw_fx_candles_15m rfc
			JOIN the_range tr ON rfc.the_date <= tr.end_date AND rfc.the_date >= tr.start_date AND tsrange(tr.start_date,tr.end_date) @> rfc.the_date
			WHERE rfc.from_currency = ANY(SELECT currency FROM __currencies_tmp) 
			AND rfc.to_currency = ANY(SELECT currency FROM __currencies_tmp) 
		), 
		volume_groups AS (
			SELECT sv.from_currency, 
			sv.to_currency,
			sv.bid_volume,
			sv.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sv.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			cr.row_index
			FROM selected_volumes sv
			JOIN __candle_ranges cr ON sv.the_date >= cr.start_date AND sv.the_date < cr.end_date AND tsrange(cr.start_date,cr.end_date) @> sv.the_date
		),
		collected_volumes AS (
			SELECT 
			vg.row_index,
			vg.from_currency, 
			vg.to_currency, 
			SUM(vg.bid_volume) AS bid_volume,
			SUM(vg.ask_volume) AS ask_volume,			
			MIN(vg.the_date) AS the_date 
			FROM volume_groups vg
			GROUP BY vg.from_currency, vg.to_currency, vg.row_index
		),
		partial_candles AS (
			SELECT 
			cv.row_index::INTEGER,
			cv.from_currency,
			cv.to_currency,
			cv.from_currency || '/' || cv.to_currency AS full_name,
			cv.bid_volume,
			cv.ask_volume,
			cv.the_date
			FROM collected_volumes cv 
		)
		SELECT * FROM partial_candles
	);
	
	CREATE INDEX _get_partial_volumes_from_currencies_row_index_idx ON _get_partial_volumes_from_currencies USING btree(row_index);
	CREATE INDEX _get_partial_volumes_from_currencies_full_name_idx ON _get_partial_volumes_from_currencies USING btree(full_name);
	CREATE INDEX _get_partial_volumes_from_currencies_the_date_idx ON _get_partial_volumes_from_currencies USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_partial_volumes_from_currencies; 

END
$function$;

-- trading.get_partial_volumes_from_instruments
CREATE OR REPLACE FUNCTION trading.get_partial_volumes_from_instruments(_instruments text[], _trade_times timestamp without time zone[], _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone)
 LANGUAGE plpgsql
AS $function$

BEGIN 

	DROP TABLE IF EXISTS __candle_ends;
	CREATE TEMPORARY TABLE __candle_ends 
	AS (
		SELECT * FROM UNNEST(ARRAY[_trade_times]
		) WITH ORDINALITY AS a(the_date,row_index)
	);

	DROP TABLE IF EXISTS __candle_ranges; 
	CREATE TEMPORARY TABLE __candle_ranges
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date,  --chart_resolution
				MAX(ce.the_date) + INTERVAL '2 mins' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		candle_cutoffs AS (
			SELECT generate_series(
				tr.start_date::date::timestamp,
				tr.end_date::date::timestamp + INTERVAL '1 day',
				(_chart_resolution || ' mins')::INTERVAL --candle offset
			) - (_candle_offset || ' mins')::INTERVAL 
			AS pc_start_date
			FROM the_range tr
		)
		SELECT cc.pc_start_date AS start_date, 
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (ce.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS end_date, --roll back to nearest 15 mins !
			ce.the_date,
			ce.row_index
		FROM __candle_ends ce 
		JOIN candle_cutoffs cc ON cc.pc_start_date <= ce.the_date AND cc.pc_start_date + (_chart_resolution || ' mins')::INTERVAL > ce.the_date
		ORDER BY row_index
	);
	
	DROP TABLE IF EXISTS _get_partial_volumes_from_instruments;
	CREATE TEMPORARY TABLE _get_partial_volumes_from_instruments
	ON COMMIT DROP 
	AS (
		WITH the_range AS (
			SELECT 
				MIN(ce.the_date) - (_chart_resolution || ' mins')::INTERVAL AS start_date, 
				MAX(ce.the_date) + INTERVAL '2 minutes' AS end_date --enure we get all candles so add buffer 
			FROM __candle_ends ce
		),
		selected_volumes AS (
			SELECT rfc.from_currency, rfc.to_currency,
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date
			FROM raw_fx_candles_15m rfc
			JOIN the_range tr ON rfc.the_date <= tr.end_date AND rfc.the_date >= tr.start_date AND tsrange(tr.start_date,tr.end_date) @> rfc.the_date
			WHERE rfc.full_name  = ANY(_instruments) 
		), 
		volume_groups AS (
			SELECT sv.from_currency, 
			sv.to_currency,
			sv.bid_volume,
			sv.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sv.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			cr.row_index
			FROM selected_volumes sv
			JOIN __candle_ranges cr ON sv.the_date >= cr.start_date AND sv.the_date < cr.end_date AND tsrange(cr.start_date,cr.end_date) @> sv.the_date
		),
		collected_volumes AS (
			SELECT 
			vg.row_index,
			vg.from_currency, 
			vg.to_currency, 
			SUM(vg.bid_volume) AS bid_volume,
			SUM(vg.ask_volume) AS ask_volume,			
			MIN(vg.the_date) AS the_date 
			FROM volume_groups vg
			GROUP BY vg.from_currency, vg.to_currency, vg.row_index
		),
		partial_candles AS (
			SELECT 
			cv.row_index::INTEGER,
			cv.from_currency,
			cv.to_currency,
			cv.from_currency || '/' || cv.to_currency AS full_name,
			cv.bid_volume,
			cv.ask_volume,
			cv.the_date
			FROM collected_volumes cv 
		)
		SELECT * FROM partial_candles
	);
	
	CREATE INDEX _get_partial_volumes_from_instruments_row_index_idx ON _get_partial_volumes_from_instruments USING btree(row_index);
	CREATE INDEX _get_partial_volumes_from_instruments_full_name_idx ON _get_partial_volumes_from_instruments USING btree(full_name);
	CREATE INDEX _get_partial_volumes_from_instruments_the_date_idx ON _get_partial_volumes_from_instruments USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_partial_volumes_from_instruments; 

END
$function$;

-- trading.get_volumes_from_currencies
CREATE OR REPLACE FUNCTION trading.get_volumes_from_currencies(_currencies text[], _this_date timestamp without time zone, _days_back integer, _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone, candle_index integer, time_index integer)
 LANGUAGE plpgsql
AS $function$

--function that will grab candles and condense them into actual candles of the correct size (quarts,halfs,hours,quads)
--quarts are 15m, halfs are 30m and quads are 4h candles 

BEGIN
	DROP TABLE IF EXISTS __currencies_tmp; 
	CREATE TEMPORARY TABLE __currencies_tmp 
	ON COMMIT DROP 
	AS ( 
		SELECT UNNEST(_currencies) AS currency
	);
	
	DROP TABLE IF EXISTS _get_volumes_from_currencies;

	--build volumes of our chosen chart size 
	CREATE TEMPORARY TABLE _get_volumes_from_currencies
	ON COMMIT DROP  
	AS (
		WITH selected_volume AS (
			SELECT rfc.from_currency, rfc.to_currency,
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date - (_candle_offset || ' mins')::INTERVAL AS the_date
			FROM raw_fx_candles_15m rfc
			WHERE rfc.from_currency  = ANY(SELECT currency FROM __currencies_tmp) 
			AND rfc.to_currency = ANY(SELECT currency FROM __currencies_tmp)
			AND rfc.the_date < _this_date
			AND rfc.the_date >= _this_date -  (_days_back || ' days')::INTERVAL --600 = 400 + 200 (days_back + normalisation_window)
		), 
		volume_indexs AS (
			SELECT sv.from_currency, 
			sv.to_currency,
			sv.bid_volume,
			sv.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sv.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			(EXTRACT(MINUTE FROM sv.the_date) + 60 * EXTRACT (HOUR FROM sv.the_date))::INT / _chart_resolution AS volume_index,
			sv.the_date::DATE AS date_day
			FROM selected_volume sv
		),
		collected_volumes AS (
			SELECT vi.from_currency, 
			vi.to_currency, 
			vi.volume_index,
			SUM(vi.bid_volume) AS bid_volume,
			SUM(vi.ask_volume) AS ask_volume,
			MIN(vi.the_date) AS the_date
			FROM volume_indexs vi
			GROUP BY vi.from_currency, vi.to_currency, vi.volume_index, vi.date_day
		),
		time_indexed_volumes AS (
			SELECT 
			(ROW_NUMBER() OVER ())::INTEGER AS row_index,
			v.from_currency,
			v.to_currency,
			v.from_currency || '/' || v.to_currency AS full_name,
			v.bid_volume,
			v.ask_volume,
			v.the_date + (_candle_offset || ' mins')::INTERVAL AS the_date,
			v.volume_index AS candle_index, --should line up with candles
			(ROW_NUMBER() OVER (PARTITION BY v.from_currency, v.to_currency ORDER BY v.the_date))::INTEGER AS time_index-- 
			--t.time_index 
			FROM collected_volumes v
			--JOIN time_indexs t ON c.the_date = t.the_date
		)
		SELECT * FROM time_indexed_volumes
	);
	
	CREATE INDEX _get_volumes_from_currencies_row_index_idx ON _get_volumes_from_currencies USING btree(row_index);
	CREATE INDEX _get_volumes_from_currencies_full_name_idx ON _get_volumes_from_currencies USING btree(full_name);
	CREATE INDEX _get_volumes_from_currencies_the_date_idx ON _get_volumes_from_currencies USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_volumes_from_currencies; 

END
$function$;

-- trading.get_volumes_from_instruments
CREATE OR REPLACE FUNCTION trading.get_volumes_from_instruments(_instruments text[], _this_date timestamp without time zone, _days_back integer, _chart_resolution integer DEFAULT 15, _candle_offset integer DEFAULT 0)
 RETURNS TABLE(row_index integer, from_currency text, to_currency text, full_name text, bid_volume double precision, ask_volume double precision, the_date timestamp without time zone, candle_index integer, time_index integer)
 LANGUAGE plpgsql
AS $function$

--function that will grab candles and condense them into actual candles of the correct size (quarts,halfs,hours,quads)
--quarts are 15m, halfs are 30m and quads are 4h candles 

BEGIN
		
	DROP TABLE IF EXISTS _get_volumes_from_instruments;

	--build volumes of our chosen chart size 
	CREATE TEMPORARY TABLE _get_volumes_from_instruments
	ON COMMIT DROP  
	AS (
		WITH selected_volume AS (
			SELECT rfc.from_currency, rfc.to_currency,
			rfc.bid_volume,
			rfc.ask_volume,
			rfc.the_date - (_candle_offset || ' mins')::INTERVAL AS the_date
			FROM raw_fx_candles_15m rfc 
			WHERE rfc.full_name  = ANY(_instruments) 
			AND rfc.the_date < _this_date
			AND rfc.the_date >= _this_date -  (_days_back || ' days')::INTERVAL --600 = 400 + 200 (days_back + normalisation_window)
		), 
		volume_indexs AS (
			SELECT sv.from_currency, 
			sv.to_currency,
			sv.bid_volume,
			sv.ask_volume,
			TO_TIMESTAMP (FLOOR(( EXTRACT ('EPOCH' FROM (sv.the_date )) ) / (60*15) ) * (60*15)) AT TIME ZONE 'UTC' AS the_date, --fix date
			(EXTRACT(MINUTE FROM sv.the_date) + 60 * EXTRACT (HOUR FROM sv.the_date))::INT / _chart_resolution AS volume_index,
			sv.the_date::DATE AS date_day
			FROM selected_volume sv
		),
		collected_volumes AS (
			SELECT vi.from_currency, 
			vi.to_currency, 
			vi.volume_index,
			SUM(vi.bid_volume) AS bid_volume,
			SUM(vi.ask_volume) AS ask_volume,
			MIN(vi.the_date) AS the_date
			FROM volume_indexs vi
			GROUP BY vi.from_currency, vi.to_currency, vi.volume_index, vi.date_day
		),
		time_indexed_volumes AS (
			SELECT 
			(ROW_NUMBER() OVER ())::INTEGER AS row_index,
			v.from_currency,
			v.to_currency,
			v.from_currency || '/' || v.to_currency AS full_name,
			v.bid_volume,
			v.ask_volume,
			v.the_date + (_candle_offset || ' mins')::INTERVAL AS the_date,
			v.volume_index AS candle_index, --should line up with candles
			(ROW_NUMBER() OVER (PARTITION BY v.from_currency, v.to_currency ORDER BY v.the_date))::INTEGER AS time_index-- 
			--t.time_index 
			FROM collected_volumes v
			--JOIN time_indexs t ON c.the_date = t.the_date
		)
		SELECT * FROM time_indexed_volumes
	);
	
	CREATE INDEX _get_volumes_from_instruments_row_index_idx ON _get_volumes_from_instruments USING btree(row_index);
	CREATE INDEX _get_volumes_from_instruments_full_name_idx ON _get_volumes_from_instruments USING btree(full_name);
	CREATE INDEX _get_volumes_from_instruments_the_date_idx ON _get_volumes_from_instruments USING btree(the_date); --check

	RETURN QUERY SELECT * FROM _get_volumes_from_instruments; 

END
$function$;

