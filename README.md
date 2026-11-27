# Forex Trading Bot Testing Framework (In Python) 

> **This project is retired** (November 2026). It is kept as a record of how I learned quant development, and it is no longer developed.
>
> **Start here:** nine tour notebooks in [`notebooks/`](notebooks/) show the framework working on real data, with every output and chart saved:
> [01](notebooks/01_data_and_indicators.ipynb) vectorized indicators across 28 pairs at once ·
> [02](notebooks/02_setups_and_backtesting.ipynb) setups and a bid/ask-aware backtest ·
> [03](notebooks/03_currency_strength.ipynb) currency strength, which catches the Bank of Japan's December 2022 surprise ·
> [04](notebooks/04_drawing_charts.ipynb) AIR's own charting layer: candles, indicator overlays and candlestick patterns ·
> [05](notebooks/05_chart_patterns.ipynb) chart pattern finders (harmonics, triangles and wedges, head and shoulders) scanning every pair and bar in about a second ·
> [06](notebooks/06_filters.ipynb) filters that veto bad trades: vectorized masks (rollover time, spread) and a 4-hour currency-strength veto built without lookahead, scored with confusion matrices ·
> [07](notebooks/07_news.ipynb) news *(work in progress)*: the crawled archive, pair relevance, a simple bullish/bearish scorer, news markers on the chart, and whether headlines lead or lag the price ·
> [08](notebooks/08_building_a_strategy.ipynb) everything together: chart patterns, indicators, masks, currency-strength and news vetoes in one `TradeSetup`, designed on one period and tested out of sample ·
> [09](notebooks/09_strategy_finder.ipynb) the strategy finder: `ExhaustiveSearch` tries 264 indicator/pattern combinations on 28 pairs in seconds, and an out-of-sample check shows why its best results are mostly luck.
> [STATUS.md](STATUS.md) lists what works and what doesn't.
>
> **Run the notebooks yourself:** with PostgreSQL installed, run `pip install -r requirements-notebooks.txt`, then `python database/deploy_sample_db.py`. In about a minute it creates a database, loads AIR's **synthetic** sample data (randomly generated prices that behave like the Sep–Dec 2022 market, including a simulated yen shock on 20 Dec 2022) and writes `config.ini`. Then start `jupyter lab` in this folder and run or change the notebooks. Your results will differ from the saved ones, which used real Dukascopy data. To reproduce those exactly, see `database/download_dukascopy.py`.

This project is a completely stand alone forex trading framework. The main purpose of this project is to try ideas that are perhaps novel and not common in the CFD trading market and use science and statistics to optimise the best CFD short-term portfolios. This includes getting and procuring data, facilitating the writing of "setup" scripts, creating filters to prevent "bad" trades and backtesting to gauge & execute strategies that get the best results. The framework uses a combination of well-known indicators, mathematical and statistical methods like correlations and ARIMA models and uses AI to predict demands, price action and ANNs/XGBoost/reinforcment learning to attempt to trade the FX market. 

The framework relies heavily on numpy, a linear algebra numerical library and scipy, a scientific computation framework for calculating and backtesting. This makes it very fast for computing maxima/minima, statistics, price-pattern shapes, indicator values and more (https://numpy.org/doc/stable/). 

The utopia of this project is to be able to do something in python like: 

```
from air.data import Grab 
from air.strategy import MyStrat 
from air.filters import NoSillyDecisions 
from air.charting import display 

data = Grab(currencies=['USD','JPY','GBP'],from=2024,until='now')

signals = MyStrat()(data)

better_signals = NoSillyDecisions(craziness=42).filter(signals)

display(better_signals) #might spam charts! 
```

Or even: 

```
from air.data import Grab 
from air.backtest import Backtest, Stats

from air.strategy import SomeoneElsesStrat 

data = Grab(http=True)(currencies=['USD','JPY','GBP'],from=2024,until='now')

signals = SomeoneElsesStrat()(data) # double parentheses - first is for strategy parameters

Backtest()(signals) ## get wins / losses 
```

A "Strategy" can be made in this library with numpy syntactic sugar, like this:

```
from air.indicators import MACD, RSI
from air.strategy import Strategy


class MyStrat(Strategy):

    macd  = MACD(14,23,3) #default
    rsi = RSI(14,20,80) #default
	
    __init__(self, some_params):
	
        #set rsi or macd here if overridden
		pass

    def detect(self,charts):
        rsi_result = self.rsi(charts)
        macd_result = self.macd(charts) 
		
		#nice vectorised syntax here <<<<
        bullish = rsi_result > 80 && macd_result.signal < macd.macd_line   #macd crossed the signal upwards 
        bearish = rsi_result < 20 && macd_result.signal > macd.macd_line   #macd crossed the signal downwards
		
		return bullish, bearish  #return the bullish/bearish np bool masks for fast vectorised extraction
```

All vectorised. Many instruments. All at once. 

This whole project is, ofcourse, a work in progress. Help is invited and discussion is welcome. 
