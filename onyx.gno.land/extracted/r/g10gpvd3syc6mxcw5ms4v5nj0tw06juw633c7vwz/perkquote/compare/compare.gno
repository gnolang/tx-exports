// Package compare renders the shopping agent's comparison in gnoweb. It only
// reads the stores' public offers, so it cannot change a price or move funds.
package compare

import (
	"strconv"
	"strings"

	"gno.land/r/g1arsjvhzh4e8snt3x0jzyc0u2ug4yd54xhhltgf/perkquote/storea"
	"gno.land/r/g15c65j0c3j69xu8acg98aru6vgnvvj0jqsn6fpl/perkquote/storeb"
)

const (
	storeAPath = "gno.land/r/g1arsjvhzh4e8snt3x0jzyc0u2ug4yd54xhhltgf/perkquote/storea"
	storeBPath = "gno.land/r/g15c65j0c3j69xu8acg98aru6vgnvvj0jqsn6fpl/perkquote/storeb"
	site       = "https://perkquote.xyz"

	offerID      = "demo-audio-standard"
	edition      = "standard"
	rightsID     = "studio-use"
	denomination = "ugnot"

	ugnotPerGNOT  int64 = 1_000_000
	defaultBudget int64 = 70 * ugnotPerGNOT

	ordinaryBuyer = address("g1p83mdnzgpa3z4jcme3szyqjycqlwa030ldp853")
	holderBuyer   = address("g16wnfgkg7jqvsz7c6lg7usr5atgx73k0x93pdmn")
)

type quote struct {
	label      string
	path       string
	amount     int64
	version    int64
	crossgrade bool
	matches    bool
}

func quotes(buyer address) []quote {
	a := storea.Offer(buyer)
	b := storeb.Offer(buyer)
	return []quote{
		{"A", storeAPath, a.Amount, a.Version, a.Crossgrade, sameProduct(a.OfferID, a.Edition, a.RightsID, a.Denomination)},
		{"B", storeBPath, b.Amount, b.Version, b.Crossgrade, sameProduct(b.OfferID, b.Edition, b.RightsID, b.Denomination)},
	}
}

func sameProduct(offer, ed, rights, denom string) bool {
	return offer == offerID && ed == edition && rights == rightsID && denom == denomination
}

// lowest applies the CLI's rule: the cheapest matching offer within the
// inclusive ceiling, keeping ties so the buyer chooses between them.
func lowest(all []quote, budget int64) []quote {
	var best []quote
	for _, q := range all {
		if !q.matches || q.amount > budget {
			continue
		}
		if len(best) == 0 || q.amount < best[0].amount {
			best = []quote{q}
		} else if q.amount == best[0].amount {
			best = append(best, q)
		}
	}
	return best
}

func gnot(amount int64) string {
	whole := strconv.FormatInt(amount/ugnotPerGNOT, 10)
	fraction := strings.TrimRight(strconv.FormatInt(ugnotPerGNOT+amount%ugnotPerGNOT, 10)[1:], "0")
	if fraction == "" {
		return whole
	}
	return whole + "." + fraction
}

// parseBudget accepts a GNOT amount with at most six decimal places.
func parseBudget(text string) (int64, bool) {
	whole, fraction, hasFraction := strings.Cut(text, ".")
	if whole == "" || len(whole) > 12 || (hasFraction && (fraction == "" || len(fraction) > 6)) {
		return 0, false
	}
	for _, part := range []string{whole, fraction} {
		for _, r := range part {
			if r < '0' || r > '9' {
				return 0, false
			}
		}
	}
	units, _ := strconv.ParseInt(whole, 10, 64)
	amount := units * ugnotPerGNOT
	if fraction != "" {
		small, _ := strconv.ParseInt(fraction+strings.Repeat("0", 6-len(fraction)), 10, 64)
		amount += small
	}
	return amount, true
}

func storeLink(q quote) string {
	return "[Store " + q.label + "](" + strings.TrimPrefix(q.path, "gno.land") + ")"
}

func writeComparison(b *strings.Builder, buyer address, budget int64) {
	writeQuotes(b, buyer, budget, quotes(buyer))
}

func writeQuotes(b *strings.Builder, buyer address, budget int64, all []quote) {
	b.WriteString("Buyer `" + buyer.String() + "` · Purchase ceiling " + gnot(budget) + " GNOT\n\n")
	b.WriteString("| Store | Price | Reason | Offer version |\n|---|---:|---|---:|\n")
	for _, q := range all {
		reason := "Standard price"
		if q.crossgrade {
			reason = "Qualifying license"
		}
		if !q.matches {
			b.WriteString("| " + storeLink(q) + " | Excluded | Terms differ | |\n")
			continue
		}
		b.WriteString("| " + storeLink(q) + " | " + gnot(q.amount) + " GNOT | " + reason + " | " + strconv.FormatInt(q.version, 10) + " |\n")
	}
	b.WriteString("\n")

	best := lowest(all, budget)
	switch {
	case len(best) == 0:
		b.WriteString("**No matching offer fits this purchase ceiling.**\n\n")
	case len(best) > 1:
		b.WriteString("**Both stores offer the same lowest price within budget.** The buyer chooses.\n\n")
	default:
		chosen := best[0]
		b.WriteString("**Recommended: Store " + chosen.label + " at " + gnot(chosen.amount) + " GNOT.**")
		var nearest int64
		for _, q := range all {
			if q.label != chosen.label && q.matches && (nearest == 0 || q.amount < nearest) {
				nearest = q.amount
			}
		}
		if nearest > 0 {
			b.WriteString(" Saves " + gnot(nearest-chosen.amount) + " GNOT against the other store.")
		}
		b.WriteString("\n\n")
	}
	if len(best) > 0 {
		b.WriteString("[Prepare this purchase for signing](" + site + "/?buyer=" + buyer.String() + "&budget=" + gnot(budget) + ")\n\n")
	}
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# PerkQuote\n\n")
	if path == "" {
		b.WriteString("Your shopping agent finds the best price you qualify for. Both stores sell the same fictional audio software with identical usage rights. Store B charges less to buyers who hold a demo license recorded by the issuer. Prices below are read from the store realms each time this page loads. Amounts are test GNOT.\n\n")
		b.WriteString("## Buyer without a qualifying license\n\n")
		writeComparison(&b, ordinaryBuyer, defaultBudget)
		b.WriteString("## Buyer with a qualifying license\n\n")
		writeComparison(&b, holderBuyer, defaultBudget)
		b.WriteString("## Compare for another address\n\n")
		b.WriteString("Append `:ADDRESS` to this page's path for a 70 GNOT ceiling, or `:ADDRESS/CEILING` to set the ceiling in GNOT.\n")
		return b.String()
	}

	target, ceiling, hasCeiling := strings.Cut(path, "/")
	buyer := address(target)
	budget := defaultBudget
	valid := buyer.IsValid()
	if valid && hasCeiling {
		budget, valid = parseBudget(ceiling)
	}
	if !valid {
		b.WriteString("Use `:ADDRESS` or `:ADDRESS/CEILING`, where ADDRESS is a Gno address and CEILING is in GNOT with at most six decimal places.\n")
		return b.String()
	}
	writeComparison(&b, buyer, budget)
	return b.String()
}
