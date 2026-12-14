package launchpad_v2

import (
	"strconv"
	"strings"
	"time"

	curve "gno.land/p/g1fkcy9pckkc4txlc85qe0w3zwzsmu0p4h8rtlf8/curve_v2"
	"gno.land/p/nt/avl/v0"
)

const (
	pageSize = 10
	// priceScale turns "ugnot per token unit" into "ugnot per million tokens".
	priceScale    uint64 = 1_000_000_000_000
	unitsPerToken uint64 = 1_000_000
)

// Render serves the gnoweb pages.
//
//	""             overview, newest launches and graduated tokens
//	new            all launches, newest first, paged as new/N
//	graduated      graduated tokens, newest first, paged as graduated/N
//	token/SYMBOL   one token
func Render(path string) string {
	path = strings.Trim(path, "/")
	parts := strings.Split(path, "/")
	switch parts[0] {
	case "":
		return renderHome()
	case "new":
		return renderList("New launches", "new", byID, pageArg(parts))
	case "graduated":
		return renderList("Graduated", "graduated", graduated, pageArg(parts))
	case "token":
		if len(parts) == 2 {
			if v := bySymbol.Get(parts[1]); v != nil {
				return renderToken(v.(*tokenRec))
			}
		}
	}
	return "# Not found\n\n[Back to the overview](" + basePath + ")\n"
}

func pageArg(parts []string) int {
	if len(parts) >= 2 {
		if n, err := strconv.Atoi(parts[1]); err == nil && n >= 1 {
			return n
		}
	}
	return 1
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Sproutpad\n\n")
	b.WriteString("Launch a token on a bonding curve. When the curve sells out it graduates into a pool whose liquidity is locked for good. No admin can mint, pause or withdraw.\n\n")
	b.WriteString("- Launches: " + strconv.Itoa(byID.Size()) + " ([all](" + basePath + ":new))\n")
	b.WriteString("- Graduated: " + strconv.Itoa(graduated.Size()) + " ([see](" + basePath + ":graduated))\n\n")
	b.WriteString("## Newest launches\n\n")
	writeTokens(&b, byID, 0, 5)
	b.WriteString("\n## Recently graduated\n\n")
	writeTokens(&b, graduated, 0, 5)
	b.WriteString("\n## How it works\n\n")
	b.WriteString("- Launch with `CreateToken`, attach at least 1 GNOT.\n")
	b.WriteString("- Trade with `Buy` (attach GNOT) and `Sell`. Both take a minimum output to protect you from price moves.\n")
	b.WriteString("- Every curve trade pays a 1% fee to the token's creator. Creators collect with `ClaimCreatorFees`.\n")
	b.WriteString("- Once 800M tokens are sold the curve ends, the raised GNOT and the other 200M tokens become a pool, and liquidity can never be withdrawn.\n")
	return b.String()
}

func renderList(title, name string, tree *avl.Tree, page int) string {
	var b strings.Builder
	b.WriteString("# " + title + "\n\n")
	writeTokens(&b, tree, (page-1)*pageSize, pageSize)
	pages := (tree.Size() + pageSize - 1) / pageSize
	b.WriteString("\n")
	if page > 1 {
		b.WriteString("[Newer](" + basePath + ":" + name + "/" + strconv.Itoa(page-1) + ") ")
	}
	if page < pages {
		b.WriteString("[Older](" + basePath + ":" + name + "/" + strconv.Itoa(page+1) + ")")
	}
	b.WriteString("\n")
	return b.String()
}

// writeTokens lists the tree's tokens newest first.
func writeTokens(b *strings.Builder, tree *avl.Tree, offset, count int) {
	b.WriteString("| Token | Name | Progress | Price per 1M | Reserve |\n")
	b.WriteString("| --- | --- | --- | --- | ---: |\n")
	written := 0
	tree.ReverseIterateByOffset(offset, count, func(_ string, v any) bool {
		rec := v.(*tokenRec)
		b.WriteString("| [" + rec.symbol + "](" + basePath + ":token/" + rec.symbol + ") | " +
			mdEscape(rec.name) + " | " + progressText(rec) + " | " +
			fmtGnot(rec.price(priceScale)) + " | " + fmtGnot(rec.reserve()) + " |\n")
		written++
		return false
	})
	if written == 0 {
		b.WriteString("| _none yet_ | | | | |\n")
	}
}

func renderToken(rec *tokenRec) string {
	var b strings.Builder
	b.WriteString("# " + mdEscape(rec.name) + " (" + rec.symbol + ")\n\n")
	if rec.description != "" {
		b.WriteString(mdEscape(rec.description) + "\n\n")
	}
	b.WriteString("- Status: **" + rec.phase.String() + "**\n")
	b.WriteString("- Progress: " + progressText(rec) + "\n")
	b.WriteString("- Price per 1M tokens: " + fmtGnot(rec.price(priceScale)) + " GNOT\n")
	b.WriteString("- Market cap at this price: " + fmtGnot(marketCap(rec)) + " GNOT\n")
	b.WriteString("- Supply: " + fmtTokens(params.TotalSupply()) + " (fixed)\n")
	b.WriteString("- GNOT in reserves: " + fmtGnot(rec.reserve()) + "\n")
	b.WriteString("- Volume: " + fmtGnot(rec.volume) + " GNOT in " + strconv.Itoa(rec.trades) + " curve trades\n")
	b.WriteString("- Creator: " + mdCode(rec.creator.String()) + "\n")
	b.WriteString("- Unclaimed creator fees: " + fmtGnot(rec.creatorFees) + " GNOT\n")
	b.WriteString("- Launched: " + fmtTime(rec.createdAt) + "\n")
	if rec.phase == phaseAMM {
		b.WriteString("- Graduated: " + fmtTime(rec.graduatedAt) + "\n")
		b.WriteString("- Pool: " + fmtGnot(rec.pool.Quote()) + " GNOT and " + fmtTokens(rec.pool.Token()) + " tokens, locked\n")
		b.WriteString("- Pool fee: " + bpsText(rec.pool.FeeBps()) + ", kept in the pool\n")
	} else {
		b.WriteString("- Curve fee: " + bpsText(rec.curve.Params().FeeBps) + ", paid to the creator\n")
		b.WriteString("- Left on the curve: " + fmtTokens(rec.curve.Remaining()) + "\n")
		if earlyOpen(rec) {
			left := rec.createdAt + earlyWindowSecs - now()
			b.WriteString("- Early window: " + strconv.FormatInt((left+59)/60, 10) + " min left, 2% per address\n")
		}
	}
	b.WriteString("- Registry key: " + mdCode(rec.key) + "\n")
	b.WriteString("\n## Recent trades\n\n")
	if len(rec.recent) == 0 {
		b.WriteString("_No trades yet._\n")
	} else {
		b.WriteString("| When | Side | Who | Tokens | GNOT |\n")
		b.WriteString("| --- | --- | --- | ---: | ---: |\n")
		for i := len(rec.recent) - 1; i >= 0 && len(rec.recent)-i <= 10; i-- {
			t := rec.recent[i]
			side := "sell"
			if t.buy {
				side = "buy"
			}
			b.WriteString("| " + fmtTime(t.at) + " | " + side + " | " + mdCode(t.who.String()) + " | " +
				fmtTokens(t.tokens) + " | " + fmtGnot(t.quote) + " |\n")
		}
	}
	b.WriteString("\n[Back to the overview](" + basePath + ")\n")
	return b.String()
}

func marketCap(rec *tokenRec) uint64 {
	var vy, vx uint64
	if rec.phase == phaseAMM {
		vy, vx = rec.pool.Quote(), rec.pool.Token()
	} else {
		vy, vx = rec.curve.VirtualQuote(), rec.curve.VirtualTokens()
	}
	v, _ := curve.MulDiv(vy, params.TotalSupply(), vx)
	return v
}

func progressText(rec *tokenRec) string {
	var bps uint64 = 10000
	if rec.phase == phaseCurve {
		bps = rec.curve.ProgressBps()
	}
	filled := int(bps * 20 / 10000)
	bar := strings.Repeat("#", filled) + strings.Repeat("-", 20-filled)
	return "`[" + bar + "]` " + bpsText(bps)
}

// bpsText renders basis points as a percentage with up to two decimals.
func bpsText(bps uint64) string {
	whole := bps / 100
	frac := bps % 100
	s := strconv.FormatUint(whole, 10)
	if frac == 0 {
		return s + "%"
	}
	f := strconv.FormatUint(frac, 10)
	if frac < 10 {
		f = "0" + f
	}
	return s + "." + strings.TrimRight(f, "0") + "%"
}

// fmtGnot renders ugnot as GNOT, for example 30007327 becomes "30.007327".
func fmtGnot(ugnot uint64) string {
	return fmtFixed(ugnot, 1_000_000, 6)
}

// fmtTokens renders token units as whole tokens with thousands separators.
func fmtTokens(units uint64) string {
	whole := units / unitsPerToken
	s := strconv.FormatUint(whole, 10)
	var out []byte
	for i := 0; i < len(s); i++ {
		if i > 0 && (len(s)-i)%3 == 0 {
			out = append(out, ',')
		}
		out = append(out, s[i])
	}
	res := string(out)
	frac := units % unitsPerToken
	if frac != 0 {
		f := strconv.FormatUint(frac, 10)
		for len(f) < 6 {
			f = "0" + f
		}
		res += "." + strings.TrimRight(f, "0")
	}
	return res
}

func fmtFixed(n, unit uint64, places int) string {
	whole := strconv.FormatUint(n/unit, 10)
	frac := n % unit
	if frac == 0 {
		return whole
	}
	f := strconv.FormatUint(frac, 10)
	for len(f) < places {
		f = "0" + f
	}
	return whole + "." + strings.TrimRight(f, "0")
}

func fmtTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04:05") + " UTC"
}
