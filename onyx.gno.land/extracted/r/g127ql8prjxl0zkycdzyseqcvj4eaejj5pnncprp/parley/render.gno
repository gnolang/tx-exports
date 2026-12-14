package parley

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const pageSize = 20

func directionWord(d int) string {
	if d == Paying {
		return "paying"
	}
	return "receiving"
}

func gnot(u int64) string {
	whole := u / 1000000
	frac := u % 1000000
	if frac == 0 {
		return itoa(whole) + " GNOT"
	}
	f := itoa(frac)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	return itoa(whole) + "." + f + " GNOT"
}

func when(t int64) string {
	if t == 0 {
		return "-"
	}
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// Render draws the public pages.
//
//	""      the latest requests
//	"<id>"  one request
//
// Everything a user typed is cleaned before it is written into the page.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	id, err := strconv.ParseUint(path, 10, 64)
	if err != nil || id == 0 || id > lastID {
		return "# Parley\n\nThere is no such page.\n"
	}
	return renderRequest(mustRequest(id))
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Parley\n\n")
	b.WriteString("Post a request with a sealed limit. Take sealed offers. ")
	b.WriteString("One zero-knowledge proof picks the best offer and shows whether it meets the limit. ")
	b.WriteString("The limit and the offers that do not win are never shown.\n\n")
	if lastID == 0 {
		b.WriteString("No requests yet.\n")
		return b.String()
	}
	b.WriteString("| # | Kind | Request | Owner is | Status | Offers |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	t := now()
	shown := 0
	for id := lastID; id >= 1 && shown < pageSize; id-- {
		r := mustRequest(id)
		b.WriteString("| [" + utoa(r.id) + "](" + linkTo(r.id) + ")")
		b.WriteString(" | " + r.kind)
		b.WriteString(" | " + sanitize.TableCell(r.title))
		b.WriteString(" | " + directionWord(r.direction))
		b.WriteString(" | " + phase(r, t))
		b.WriteString(" | " + itoa(int64(len(r.offers))) + " |\n")
		shown++
	}
	if lastID > pageSize {
		b.WriteString("\nShowing the latest " + itoa(pageSize) + " of " + utoa(lastID) + " requests.\n")
	}
	return b.String()
}

// plainLines shows text a user typed as plain text, one paragraph per line.
// Every line is escaped (TableCell is InlineText plus the pipe character),
// so nothing in it can act as markdown: no headings, no tables, no links.
func plainLines(text string) string {
	var out []string
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		out = append(out, sanitize.TableCell(line))
	}
	return strings.Join(out, "\n\n")
}

// linkTo returns the gnoweb path of a request page.
func linkTo(id uint64) string {
	i := strings.Index(selfPath, "/")
	if i < 0 {
		return ":" + utoa(id)
	}
	return selfPath[i:] + ":" + utoa(id)
}

func renderRequest(r *request) string {
	t := now()
	var b strings.Builder
	b.WriteString("# Request " + utoa(r.id) + ": " + sanitize.InlineText(r.title) + "\n\n")
	b.WriteString("**" + phase(r, t) + "**\n\n")
	if r.details != "" {
		b.WriteString(plainLines(r.details) + "\n\n")
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Kind | " + r.kind + " |\n")
	b.WriteString("| Owner | " + r.owner.String() + " |\n")
	b.WriteString("| Owner is | " + directionWord(r.direction) + " |\n")
	b.WriteString("| Limit | sealed |\n")
	b.WriteString("| Privacy rule | " + sanitize.TableCell(r.privacyRule) + " |\n")
	rules := "none"
	if len(r.offerRules) > 0 {
		rules = sanitize.TableCell(strings.Join(r.offerRules, ", "))
	}
	b.WriteString("| Offer rules | " + rules + " |\n")
	b.WriteString("| Offer deposit | " + gnot(r.offerDeposit) + " |\n")
	if r.token != "" {
		what := sanitize.TableCell(tokenUnits(r.token, r.tokenAmount))
		if r.byDelivery() {
			b.WriteString("| Swap | The owner pays GNOT for " + what + ". The winner delivers it. |\n")
		} else {
			b.WriteString("| Swap | The owner sells " + what + " for GNOT. The tokens are locked here. |\n")
		}
		b.WriteString("| Token | " + sanitize.TableCell(r.token) + " |\n")
	}
	b.WriteString("| Offers close | " + when(r.offerEnd) + " |\n")
	b.WriteString("| Offers must be handed over by | " + when(r.handEnd) + " |\n")
	b.WriteString("| Owner must close by | " + when(r.proofEnd) + " |\n")
	if r.status == StatusMatched || r.status == StatusFunded || r.status == StatusSettled ||
		r.status == StatusRefunded || r.status == StatusDefaulted {
		b.WriteString("| Winning amount | " + gnot(r.amount) + " |\n")
		b.WriteString("| Payer | " + r.payer().String() + " |\n")
		b.WriteString("| Payee | " + r.payee().String() + " |\n")
		b.WriteString("| Payer must fund by | " + when(r.fundEnd) + " |\n")
		if r.confirmEnd != 0 && r.byDelivery() {
			b.WriteString("| Winner must deliver by | " + when(r.confirmEnd) + " |\n")
		} else if r.confirmEnd != 0 {
			b.WriteString("| Payee can claim after | " + when(r.confirmEnd) + " |\n")
		}
	}
	b.WriteString("\n## Offers\n\n")
	if len(r.offers) == 0 {
		b.WriteString("No offers yet.\n")
		return b.String()
	}
	b.WriteString("| # | From | Offer |\n|---|---|---|\n")
	for i, o := range r.offers {
		// Only the winning amount is ever written here. Every other offer
		// stays sealed.
		shown := "sealed"
		switch {
		case i == r.winner:
			shown = gnot(r.amount) + " (won)"
		case o.handed:
			shown = "sealed, handed to the owner"
		case r.status != StatusOpen || t >= r.handEnd:
			shown = "sealed, not handed over"
		}
		b.WriteString("| " + itoa(int64(i+1)) + " | " + short(o.filler) + " | " + shown + " |\n")
	}
	return b.String()
}
