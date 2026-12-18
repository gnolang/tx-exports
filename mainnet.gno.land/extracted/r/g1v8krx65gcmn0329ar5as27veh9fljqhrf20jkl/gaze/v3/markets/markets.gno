// Package markets is the read-only gnoweb directory for Gaze collateralized markets.
package markets

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"
	"unicode"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
)

const webRoot = "/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/"
const realmRoot = "gno.land" + webRoot
const appRoot = "https://gazeprotocol.org/app/live/"
const pageSize = 10

// Render serves the market directory and the public account and liquidity views.
func Render(path string) string {
	if path == "" {
		return directory(0)
	}
	section, rest, _ := strings.Cut(path, "/")
	if page := executionPage(section, rest); page != "" {
		return page
	}
	switch section {
	case "wallet":
		return walletPage(rest)
	case "page":
		if offset, ok := pageOffset(rest, pamm.MarketCount()); ok {
			return directory(offset)
		}
	case "portfolio":
		return portfolio(rest)
	case "orders":
		return makerPositions(rest)
	case "limit":
		if isMarketID(rest) && pamm.MarketById(rest) {
			return limitMarket(pamm.MarketInfo(rest))
		}
	case "vault":
		id, account, _ := strings.Cut(rest, "/")
		if isMarketID(id) && pamm.MarketById(id) {
			return vaultMarket(pamm.MarketInfo(id), account)
		}
	default:
		if isMarketID(path) && pamm.MarketById(path) {
			return detail(pamm.MarketInfo(path))
		}
	}
	return "# Market or page not found\n\n" + link("Back to Gaze markets", webRoot+"markets") + "\n"
}

func pageOffset(raw string, total int) (int, bool) {
	offset, err := strconv.Atoi(raw)
	return offset, err == nil && offset > 0 && offset%pageSize == 0 && strconv.Itoa(offset) == raw && offset < total
}

func directory(offset int) string {
	var b strings.Builder
	b.WriteString("# Gaze markets\n\nCollateralized prediction markets on `" + runtime.ChainID() + "`. Newest first.\n\n")
	b.WriteString(link("Portfolio", marketsPath("portfolio")) + " · " + link("Pooled limit positions", marketsPath("orders")) + "\n\n")
	b.WriteString(individualLink(""))
	total := pamm.MarketCount()
	if total == 0 {
		b.WriteString("No markets yet.\n")
	}
	count := 0
	for index := total - offset - 1; index >= 0 && count < pageSize; index-- {
		if id, ok := pamm.MarketAt(index); ok {
			m := pamm.MarketInfo(id)
			b.WriteString("- " + link(plainText(m.Description, 160), webRoot+"markets:"+id) + " — " + status(m) + " · Close: " + closeTime(m.Close) + "\n")
		}
		count++
	}
	if offset > 0 {
		prev := webRoot + "markets"
		if offset > pageSize {
			prev += ":page/" + strconv.Itoa(offset-pageSize)
		}
		b.WriteString("\n" + link("Newer markets", prev) + "\n")
	}
	if count < total-offset {
		b.WriteString("\n" + link("Older markets", webRoot+"markets:page/"+strconv.Itoa(offset+count)) + "\n")
	}
	if onyxV2() {
		b.WriteString("\n" + link("Open Gaze Live", appRoot+"markets/") + "\n")
	}
	return b.String()
}

func detail(m pamm.MarketView) string {
	var b strings.Builder
	b.WriteString(link("Back to Gaze markets", webRoot+"markets") + "\n\n# " + plainText(m.Description, 1000) + "\n\n")
	b.WriteString("- Status: **" + status(m) + "**\n")
	b.WriteString("- Close time: " + closeTime(m.Close) + "\n")
	if m.CanClose && pamm.TradingOpen(m.Id) {
		b.WriteString("- The resolver can close trading early.\n")
	}
	b.WriteString("- Market ID: `" + m.Id + "`\n")
	b.WriteString("- Collateral: " + m.CollateralLocked.String() + " raw " + plainText(m.Collateral, 128) + " locked\n")
	b.WriteString("- Resolver: `" + m.Resolver.String() + "`\n")
	b.WriteString("- Settlement: " + settlement(m) + "\n")

	bootstrapped := router.IsBootstrapped(m.Id)
	open := pamm.TradingOpen(m.Id)
	b.WriteString("\n## Odds and liquidity\n\n")
	if bootstrapped {
		s := router.GetMarketSummary(m.Id)
		switch {
		case !open:
			b.WriteString("Trading has ended. Reserves and inventory below are balances, not available trade size.\n\n")
		case s.ReserveYes.IsZero() || s.ReserveNo.IsZero():
			b.WriteString("AMM spot odds are unavailable without reserves on both sides.\n\n")
		default:
			b.WriteString("AMM spot odds: **YES " + percent(s.PriceBps) + " / NO " + percent(10000-s.PriceBps) + "**. This is not an execution quote.\n\n")
		}
		b.WriteString("- AMM reserves (raw shares): YES " + s.ReserveYes.String() + " / NO " + s.ReserveNo.String() + "\n")
		b.WriteString("- Vault inventory (raw shares): YES " + s.VaultYes.String() + " / NO " + s.VaultNo.String() + "\n\n")
		b.WriteString("Balances do not include order book depth or guarantee a fill.\n")
	} else {
		b.WriteString("This market is not registered with the Gaze router. Router odds, router liquidity, and routed Buy and Sell forms are unavailable.\n")
	}

	if open && bootstrapped {
		b.WriteString("\n## Trade\n\n" + tradeLinks(m.Id))
		b.WriteString("Choose Adena to prepare a transaction, or Native form for gnoweb Actions. Check a fresh quote and simulation first. Set a positive minimum output and a short deadline (Unix seconds). An Adena review leaves the recipient empty, so the contract pays the signing account; in a native form, set your own address as the recipient. Book price limits are in basis points and apply only to order book fills.\n\n")
		b.WriteString("Buy collateral and sell minimum output are in ugnot (1 GNOT = 1,000,000 ugnot). Buy minimum output and sell input are in raw shares (1 display share = 1,000,000 raw shares). Set `-send <collateralIn>ugnot` on the generated buy command. A sale sends no collateral. Review the generated command and its gas fee, gas limit, and maximum storage deposit separately before signing.\n")

		b.WriteString("\n## Buy + Vault\n\n")
		b.WriteString("Split the full collateral into YES and NO shares. The recipient keeps one side in their wallet and deposits the other in the vault. This starts or resets the withdrawal cooldown.\n\n")
		for _, keepYes := range []bool{true, false} {
			label := "Keep " + sideName(keepYes) + " in wallet, vault " + sideName(!keepYes)
			b.WriteString("- " + actionForm(label, "router", "MintAndVaultWithDeadline", m.Id, "&keepYes="+strconv.FormatBool(keepYes)) + "\n")
		}
		b.WriteString("\nEnter a positive `collateralIn` in ugnot and a short Unix-seconds deadline. An Adena review leaves `to` empty, which means the signing account; in a native form, enter your own address as `to`. Attach exactly `-send <collateralIn>ugnot`.\n")
	}
	if m.Resolved {
		b.WriteString("\n## Winnings\n\n")
		b.WriteString("- " + actionForm("Claim winnings", "pamm", "Claim", m.Id, "") + " redeems all winning shares in the signing wallet.\n")
		b.WriteString("- " + actionForm("Claim part of winnings", "pamm", "ClaimAmount", m.Id, "") + " redeems a positive `amount` of raw winning shares, up to the wallet balance. Unredeemed shares stay in the wallet.\n\n")
		b.WriteString("Enter the payout address as `to`. Send no collateral. Vault proceeds are separate.\n")
	}
	if m.Collateral == "ugnot" || bootstrapped {
		b.WriteString("\n## Liquidity positions\n\n")
		if m.Collateral == "ugnot" {
			b.WriteString("- " + link("Pooled limit trading", marketsPath("limit/"+m.Id)) + "\n")
			b.WriteString(individualMarketLink(m.Id))
		}
		if bootstrapped {
			b.WriteString("- " + link("Manage vault deposits and proceeds", marketsPath("vault/"+m.Id)) + "\n")
		}
	}
	if onyxV2() {
		b.WriteString("\n" + link("Open this market in Gaze Live", appRoot+"market/?id="+m.Id) + "\n")
	}
	return b.String()
}

func status(m pamm.MarketView) string {
	if m.Resolved {
		if m.Outcome {
			return "Resolved: YES"
		}
		return "Resolved: NO"
	}
	if !pamm.TradingOpen(m.Id) {
		return "Closed, awaiting settlement"
	}
	return "Open"
}

func onyxV2() bool {
	return runtime.ChainID() == "onyx-1" && strings.HasSuffix(realmRoot, "/gaze/v2/")
}

func closeTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func percent(bps int64) string {
	return strconv.FormatInt(bps/100, 10) + "." + strconv.FormatInt(bps%100+100, 10)[1:] + "%"
}

func isMarketID(id string) bool {
	if len(id) != 64 {
		return false
	}
	for _, c := range id {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func marketsPath(path string) string {
	return webRoot + "markets:" + path
}

func actionForm(label, realmName, function, marketID, context string) string {
	// The context supplied by the realm contains only fixed side and price
	// values. The normal buy path always disables the mint fallback.
	route := realmName + "/" + function + "/" + marketID
	for _, field := range strings.Split(context, "&") {
		if key, value, ok := strings.Cut(field, "="); ok && key != "allowVaultMint" {
			route += "/" + value
		}
	}
	return walletChoice(label, route, webRoot+realmName+"$help&func="+function+"&marketId="+marketID+context)
}

func walletChoice(label, route, manual string) string {
	return link(label+" · Adena", marketsPath("wallet/"+route)) + " · " + link("Native form", manual)
}

func sideName(isYes bool) string {
	if isYes {
		return "YES"
	}
	return "NO"
}

func sideParam(isYes bool) string {
	return "&isYes=" + strconv.FormatBool(isYes)
}

func link(label, url string) string {
	return "[" + label + "](" + url + ")"
}

// Entity-encode ASCII punctuation so market text cannot open Markdown links,
// HTML, or gnoweb forms. Bound the rendered text and flatten line breaks.
// Drop control (Cc) and format (Cf) characters: bidirectional overrides and
// isolates (U+202A-202E, U+2066-2069), zero-width characters and tag
// characters would make a question read differently from its logical text on
// the detail page, the review page and link labels.
func plainText(text string, limit int) string {
	var b strings.Builder
	for i, r := range text {
		if i >= limit {
			b.WriteString("…")
			break
		}
		switch {
		case unicode.IsSpace(r):
			b.WriteByte(' ')
		case unicode.IsControl(r) || unicode.Is(unicode.Cf, r):
			continue
		case r >= '!' && r <= '/' || r >= ':' && r <= '@' || r >= '[' && r <= '\x60' || r >= '{' && r <= '~':
			b.WriteString("&#" + strconv.Itoa(int(r)) + ";")
		default:
			b.WriteRune(r)
		}
	}
	if text := strings.TrimSpace(b.String()); text != "" {
		return text
	}
	return "(not provided)"
}
