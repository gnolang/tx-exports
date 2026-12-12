package oracle

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Render is the oracle's whole UI on gnoweb. Each feed page recomputes its
// price from the listed samples inside the VM on every view.
func Render(path string) string {
	if path != "" {
		return renderFeed(path)
	}
	p := current()
	out := "# Clarion Oracle v3: staked prices\n\n"
	out += "Anyone can attest by bonding GNOT. Prices are the stake-weighted median of fresh samples, published only once " +
		strconv.Itoa(p.Quorum) + " attesters agree. A sample that strays more than " + bps(p.SlashBandBps) +
		" from its peers can be slashed by anyone, who keeps " + bps(p.SlashBps) + " of the liar's stake.\n\n"
	out += "**Rules in force:** fresh for " + i64(p.FreshBlocks) + " blocks, quorum " + strconv.Itoa(p.Quorum) +
		", minimum stake " + ugnot(p.MinStake) + ", unbonding " + i64(p.UnbondBlocks) + " blocks. "
	if pending != nil {
		out += "A rule change is pending and can take effect at block " + i64(pendingAt) + "."
	} else {
		out += "Rule changes are timelocked for " + i64(TimelockBlocks) + " blocks."
	}
	out += "\n\n## Feeds\n\n"
	syms := ListFeeds()
	if len(syms) == 0 {
		return out + "_No feeds yet._\n"
	}
	out += "| symbol | price | attesters | stake to control | loss if caught |\n|---|---|---|---|---|\n"
	for _, s := range syms {
		price, n, ok := GetPrice(s)
		ctrl, loss := SecurityMargin(s)
		ps := "_below quorum_"
		if ok {
			ps = fixed(price)
		}
		out += "| [" + s + "](:" + s + ") | " + ps + " | " + strconv.Itoa(n) + " | " + ugnot(ctrl) + " | " + ugnot(loss) + " |\n"
	}
	return out
}

func renderFeed(symbol string) string {
	v := feeds.Get(symbol)
	if v == nil {
		return "# " + symbol + " not found"
	}
	f := v.(*feedState)
	h := runtime.ChainHeight()
	out := "# " + symbol + "\n\n"
	price, n, ok := GetPrice(symbol)
	if ok {
		out += "**Price:** " + fixed(price) + " (from " + strconv.Itoa(n) + " fresh attesters, block " + i64(h) + ")\n\n"
		if m, ok2 := weightedMedian(counted(f, h)); ok2 && m == price {
			out += "✓ re-computed in the VM from the samples below on this view\n\n"
		}
	} else {
		out += "**No price:** only " + strconv.Itoa(n) + " fresh attesters, quorum is " + strconv.Itoa(current().Quorum) + ".\n\n"
	}
	ctrl, loss := SecurityMargin(symbol)
	out += "To move this price an attacker needs more than **" + ugnot(ctrl) + "** staked, and loses **" + ugnot(loss) + "** for every proven lie.\n\n"

	out += "## Samples counted now\n\n"
	rec, _ := GetSubmissions(symbol)
	if rec == "" {
		out += "_None fresh._\n\n"
	} else {
		out += "| attester | price | block | weight |\n|---|---|---|---|\n"
		for _, part := range strings.Split(rec, ",") {
			eq := strings.Index(part, "=")
			at := strings.Index(part, "@")
			hs := strings.Index(part, "#")
			pr, _ := strconv.ParseInt(part[eq+1:at], 10, 64)
			w, _ := strconv.ParseInt(part[hs+1:], 10, 64)
			out += "| `" + part[:eq] + "` | " + fixed(pr) + " | " + part[at+1:hs] + " | " + ugnot(w) + " |\n"
		}
		out += "\n"
	}
	out += "## Check it yourself\n\nSort the samples by price (ties by address), add up weights, and the price is the first sample where the running total reaches half of all weight. `GetSubmissions(\"" +
		symbol + "\")` returns them; the Proof Room on the Clarion dashboard does this in your browser.\n"
	return out
}

func fixed(v int64) string {
	whole := v / 100_000_000
	frac := v % 100_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		fs := strconv.FormatInt(frac+100_000_000, 10)[1:]
		for len(fs) > 0 && fs[len(fs)-1] == '0' {
			fs = fs[:len(fs)-1]
		}
		s += "." + fs
	}
	return s
}

func ugnot(v int64) string {
	whole := v / 1_000_000
	frac := v % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:]
		for len(f) > 0 && f[len(f)-1] == '0' {
			f = f[:len(f)-1]
		}
		s += "." + f
	}
	return s + " GNOT"
}

func bps(v int64) string {
	s := strconv.FormatInt(v/100, 10)
	if v%100 != 0 {
		s += "." + strconv.FormatInt(v%100+100, 10)[1:]
	}
	return s + "%"
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }
