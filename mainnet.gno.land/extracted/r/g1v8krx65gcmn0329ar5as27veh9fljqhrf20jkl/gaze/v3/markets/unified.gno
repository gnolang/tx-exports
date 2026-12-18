package markets

import (
	"strconv"
	"strings"
	"time"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
)

func executionPage(section, rest string) string {
	switch section {
	case "individual":
		return individualOrders(rest)
	case "fifo":
		if isMarketID(rest) && pamm.MarketById(rest) {
			return individualMarket(pamm.MarketInfo(rest))
		}
	case "quote":
		id, options, _ := strings.Cut(rest, "/")
		if isMarketID(id) && pamm.MarketById(id) {
			return quotePage(pamm.MarketInfo(id), options)
		}
	}
	return ""
}

func tradeLinks(id string) string {
	return "Pooled levels and individual orders compete by price. Pooled levels win ties; equal individual prices fill oldest first. Buys then try vault inventory and the AMM. Unspent collateral is refunded unless you explicitly allow minting with an opposite-side vault deposit. Sales continue to the AMM.\n\n" +
		"- " + link("Preview a unified quote", marketsPath("quote/"+id)) + "\n" +
		"- " + actionForm("Buy YES", "router", "BuyUnified", id, "&allowVaultMint=false&buyYes=true") + "\n" +
		"- " + actionForm("Buy NO", "router", "BuyUnified", id, "&allowVaultMint=false&buyYes=false") + "\n" +
		"- " + actionForm("Sell shares", "router", "SellUnified", id, "") + "\n\n"
}

func quotePage(m pamm.MarketView, options string) string {
	header := link("Back to market", marketsPath(m.Id)) + "\n\n# Unified quote: " + plainText(m.Description, 160) + "\n\n"
	if !router.IsBootstrapped(m.Id) || !pamm.TradingOpen(m.Id) {
		return header + "Quotes require an open router market.\n"
	}
	help := "Append `/<buy|sell>/<yes|no>/<amount>/<book-bps>/<refund|mint>/<g1-address>` to `markets:quote/" + m.Id + "`. Use positive ugnot for a buy or raw shares for a sale. Use 1–9,999 bps as the buy ceiling or sell floor for both books, or 0 to skip both. Choose refund for sales. Mint permits a fallback buy that deposits the opposite shares into the vault and can reset its cooldown.\n\n" + addressNotice
	if options == "" {
		return header + help
	}
	args := strings.SplitN(options, "/", 6)
	if len(args) != 6 {
		return header + "Invalid quote parameters.\n\n" + help
	}
	buy, yes, mint := args[0] == "buy", args[1] == "yes", args[4] == "mint"
	amount, err := strconv.ParseInt(args[2], 10, 64)
	bps, limitErr := strconv.ParseInt(args[3], 10, 64)
	if (!buy && args[0] != "sell") || (!yes && args[1] != "no") || (args[4] != "refund" && !(buy && mint)) ||
		err != nil || amount <= 0 || strconv.FormatInt(amount, 10) != args[2] ||
		limitErr != nil || bps < 0 || bps > 9999 || strconv.FormatInt(bps, 10) != args[3] || !validAccount(args[5]) {
		return header + "Invalid quote parameters.\n\n" + help
	}
	account := address(args[5])
	deadline := time.Now().Unix() + 60
	if m.Close < deadline {
		deadline = m.Close
	}
	quote := readQuote(m.Id, account, buy, yes, mint, amount, bps, deadline)
	if quote == "" {
		return header + "Quote unavailable for this request. Check the amount, book limit, and available liquidity.\n"
	}
	return header + accountContext(account) + "\nThis is a quote, not a receipt. The account is also the recipient. Quote deadline: " + closeTime(deadline) + ". No liquidity is reserved.\n\n" +
		"Check `desiredSharesRaw` and `refundRaw` for buys or `collateralOutRaw` and returned shares for sales. `bookFills` gives execution order; `book` is pooled and `orders` is individual. A truncated walk may leave orders unexamined. Compare against the transaction's `TradeReceipt` after inclusion.\n\n```json\n" + quote + "\n```\n"
}

func readQuote(id string, account address, buy, yes, mint bool, amount, bps, deadline int64) string {
	if buy {
		return router.QuoteBuyUnifiedJSON(id, yes, amount, bps, account, account, mint, deadline)
	}
	return router.TryQuoteSellUnifiedJSON(id, yes, amount, bps, account, account, deadline)
}
