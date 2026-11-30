package vitadesk3

import "gno.land/p/nt/grc20/v0"

// A stock is one synthetic-equity market: a GRC20 token (6 decimals) whose
// ledger the desk owns, so the desk can mint on Buy and burn on Sell.
type stock struct {
	token  *grc20.Token
	ledger *grc20.PrivateLedger
	teller grc20.Teller
}

var (
	stocks  = map[string]*stock{}
	tickers = []string{} // insertion order, for Render
)

var defaultMarkets = []struct{ ticker, name string }{
	{"NVDA", "Synthetic NVIDIA"},
	{"AAPL", "Synthetic Apple"},
	{"TSLA", "Synthetic Tesla"},
	{"MSFT", "Synthetic Microsoft"},
	{"AMZN", "Synthetic Amazon"},
}

func initStocks(cur realm) {
	for _, m := range defaultMarkets {
		listStock(cur, m.ticker, m.name)
	}
}

func listStock(cur realm, ticker, name string) {
	if _, ok := stocks[ticker]; ok {
		panic("desk: market exists: " + ticker)
	}
	t, l := grc20.NewToken(name, "s"+ticker, 6, nextTokID.Next(), cur)
	stocks[ticker] = &stock{token: t, ledger: l, teller: l.CallerTeller()}
	tickers = append(tickers, ticker)
}

// ListStock lets the admin add a new synthetic stock market after deploy.
func ListStock(cur realm, ticker, name string) {
	assertAdmin(cur)
	listStock(cur, ticker, name)
}

func mustStock(ticker string) *stock {
	s, ok := stocks[ticker]
	if !ok {
		panic("desk: unknown ticker " + ticker)
	}
	return s
}

// TransferStock moves the caller's sStock (standard GRC20 transfer).
func TransferStock(cur realm, ticker string, to address, amount int64) {
	if err := mustStock(ticker).teller.Transfer(0, cur, to, amount); err != nil {
		panic(err.Error())
	}
}

func StockBalance(ticker string, owner address) int64 {
	return mustStock(ticker).token.BalanceOf(owner)
}

func StockSupply(ticker string) int64 {
	return mustStock(ticker).token.TotalSupply()
}

func Tickers() []string { return tickers }
