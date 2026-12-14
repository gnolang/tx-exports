package kitty

import (
	"net/url"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

const (
	maxSplitPeople = 12
	maxSplitInput  = 500 // bytes of the paid query the calculator reads
	maxSplitName   = 20  // characters (runes) in a calculator name
)

// splitExample is the calculator's showcase input: five people, where the
// fewest payments (3) beat the usual greedy method (4).
const splitExample = "ada 18, bo 8, cy 3, di 2, eve 19"

// renderSplit answers "?paid=ada 84, bo 36.5, cy 20, di": everyone shares the
// total equally; the result is each person's balance and the fewest payments.
func renderSplit(query string) string {
	var b strings.Builder
	b.WriteString("# Split a bill\n\n")
	b.WriteString("[Back to Kitty](" + realmLink("") + ")\n\n")
	vals, _ := url.ParseQuery(query)
	input := vals.Get("paid")
	if len(input) > maxSplitInput {
		// Not echoed: a long crafted link would otherwise put its text on
		// this realm's page.
		b.WriteString(splitForm(""))
		return b.String() + "> [!WARNING]\n> That input is too long: the calculator reads at most " +
			strconv.Itoa(maxSplitInput) + " characters.\n"
	}
	b.WriteString(splitForm(input))
	if strings.TrimSpace(input) == "" {
		b.WriteString("Type who paid what, separated by commas: `" + splitExample + "`. A name with no amount paid nothing; use a dot for decimals (36.5).\n")
		return b.String()
	}

	names := []string{}
	paid := []int64{}
	seen := map[string]bool{}
	for _, item := range strings.FieldsFunc(input, func(r rune) bool { return r == ',' || r == '\n' || r == ';' }) {
		f := strings.Fields(item)
		if len(f) == 0 {
			continue
		}
		if len(f) > 2 {
			return b.String() + "> [!WARNING]\n> Could not read " + snippet(item) + ": use `name amount`.\n"
		}
		if c := f[0][0]; (c >= '0' && c <= '9') || isZeroAmount(f[0]) || parsesAsAmount(f[0]) {
			return b.String() + "> [!WARNING]\n> " + snippet(f[0]) + " looks like an amount, not a name. Use a dot for decimals (36.5).\n"
		}
		name, _ := cleanText(strings.ToLower(f[0]), len(f[0]))
		if name == "" {
			return b.String() + "> [!WARNING]\n> Could not read " + snippet(item) + ": use `name amount`.\n"
		}
		if utf8.RuneCountInString(name) > maxSplitName {
			return b.String() + "> [!WARNING]\n> " + snippet(name) + " is too long: names are at most " + strconv.Itoa(maxSplitName) + " characters.\n"
		}
		if seen[name] {
			return b.String() + "> [!WARNING]\n> " + md(name) + " appears twice.\n"
		}
		seen[name] = true
		var amt int64
		if len(f) == 2 && !isZeroAmount(f[1]) {
			n, err := parseAmount(f[1])
			if err != nil {
				msg := strings.TrimPrefix(err.Error(), "kitty: ")
				if len(msg) > 60 {
					msg = "invalid amount"
				}
				return b.String() + "> [!WARNING]\n> Could not read the amount for " + md(name) + ": " + md(msg) + ".\n"
			}
			amt = n
		}
		names = append(names, name)
		paid = append(paid, amt)
	}
	if len(names) < 2 {
		return b.String() + "> [!WARNING]\n> Give at least two people.\n"
	}
	if len(names) > maxSplitPeople {
		return b.String() + "> [!WARNING]\n> The calculator takes up to " + strconv.Itoa(maxSplitPeople) + " people; open a kitty for bigger groups.\n"
	}

	var total int64
	for _, p := range paid {
		total += p
	}
	shares, err := settle.SplitEqual(total, len(names))
	if err != nil || total == 0 {
		return b.String() + "> [!WARNING]\n> Nobody paid anything.\n"
	}
	balances := []settle.Balance{}
	bars := []bar{}
	b.WriteString("Total **" + gnot(total) + "**, so each person's share is about **" + gnot(total/int64(len(names))) + "**.\n\n")
	b.WriteString("| Person | Paid | Share | Balance |\n|---|---|---|---|\n")
	for i, n := range names {
		bal := paid[i] - shares[i]
		balances = append(balances, settle.Balance{ID: n, Amount: bal})
		bars = append(bars, bar{Label: n, Value: bal})
		b.WriteString("| " + md(n) + " | " + gnot(paid[i]) + " | " + gnot(shares[i]) + " | " + signedGNOT(bal) + " |\n")
	}
	b.WriteString("\n" + balanceChart(bars) + "\n")
	ts, err := settle.Minimal(balances)
	if err != nil {
		return b.String() + "\n> [!WARNING]\n> " + err.Error() + "\n"
	}
	b.WriteString("\n## Who pays whom\n\n")
	if len(ts) == 0 {
		b.WriteString("Everyone is square.\n")
	}
	g, gerr := settle.Greedy(balances)
	if gerr == nil && len(g) > len(ts) {
		b.WriteString(strconv.Itoa(len(ts)) + " payments, the fewest possible. The usual greedy method would need " + strconv.Itoa(len(g)) + ".\n\n")
		b.WriteString("<gno-columns>\n\n**Kitty: " + strconv.Itoa(len(ts)) + " payments**\n\n" + transferList(ts) +
			"\n<gno-columns-sep />\n\n**Greedy: " + strconv.Itoa(len(g)) + " payments**\n\n" + transferList(g) +
			"\n</gno-columns>\n")
	} else if len(ts) == 1 {
		b.WriteString(transferList(ts) + "\nOne payment settles everything.\n")
	} else if len(ts) > 0 {
		b.WriteString(transferList(ts) + "\n" + strconv.Itoa(len(ts)) + " payments, the fewest possible.\n")
	}
	b.WriteString("\n" + groupsNote(balances, md))
	b.WriteString("\n[Share this result](" + splitLink(input) + "): the link recomputes it, no wallet needed.\n")
	nick := ""
	if validNickname(names[0]) {
		nick = names[0]
	}
	b.WriteString("\nWant to keep track as you go and settle in GNOT? [Open a kitty](" +
		helpLink("NewKitty", "name", "Our group", "myNickname", nick, "members", "") +
		") for this group; friends join from the kitty page.\n")
	return b.String()
}

func splitForm(value string) string {
	// A resubmitted multi-line input must still parse: attr() would turn
	// newlines into spaces, which merges two items into one.
	value = strings.ReplaceAll(value, "\r\n", "\n")
	value = strings.ReplaceAll(value, "\n", ", ")
	return "<gno-form path=\"split\">\n" +
		"  <gno-textarea name=\"paid\" rows=\"2\" placeholder=\"" + splitExample + "\" " +
		"description=\"Who paid what: name amount, separated by commas (a name alone paid nothing)\" value=\"" + attr(value) + "\" />\n" +
		"</gno-form>\n\n"
}

// splitLink links to the calculator's result for an input.
func splitLink(input string) string {
	return realmLink("split?paid=" + url.QueryEscape(input))
}

// transferList is a markdown list of payments ("- **a** pays **b** 8").
func transferList(ts []settle.Transfer) string {
	var b strings.Builder
	for _, t := range ts {
		b.WriteString("- **" + md(t.From) + "** pays **" + md(t.To) + "** " + gnot(t.Amount) + "\n")
	}
	return b.String()
}

// snippet makes a piece of user input safe and short to show inside a
// markdown code span: at most 30 bytes (cut on a rune boundary), backticks
// replaced by ' and line breaks dropped. Code spans show backslashes
// literally, so md() is not used here.
func snippet(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "\r", "")
	s = strings.ReplaceAll(s, "\n", "")
	s = strings.TrimSpace(s)
	if len(s) > 30 {
		cut := 30
		for cut > 0 && !utf8.RuneStart(s[cut]) {
			cut--
		}
		s = s[:cut] + "…"
	}
	if s == "" {
		s = " "
	}
	return "`" + s + "`"
}

// isZeroAmount reads "0", "0.0" and "0.00" as "paid nothing".
func isZeroAmount(s string) bool {
	s = strings.TrimSpace(s)
	return s == "0" || s == "0.0" || s == "0.00"
}

// parsesAsAmount reports whether a calculator name token is really a number.
func parsesAsAmount(s string) bool {
	_, err := parseAmount(s)
	return err == nil
}
