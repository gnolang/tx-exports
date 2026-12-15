package baksocounter

import (
	"strconv"
	"strings"
)

// esc neutralises markdown injection from user-supplied text before it is
// rendered on the realm page.
func esc(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\", "`", "\\`", "*", "\\*", "_", "\\_",
		"[", "\\[", "]", "\\]", "<", "\\<", ">", "\\>",
		"#", "\\#", "|", "\\|", "\n", " ", "\r", " ",
	)
	return r.Replace(s)
}

// fmtGNOT renders ugnot as a trimmed GNOT decimal, integer math only.
func fmtGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}

func chillies(n int) string {
	if n == 0 {
		return "-"
	}
	return strings.Repeat("🌶", n)
}

func stars(n int) string {
	return strings.Repeat("★", n) + strings.Repeat("☆", 5-n)
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

// Render serves the stall's pages:
//
//	""            menu board + queue + how to order
//	"queue"       full order queue
//	"regulars"    loyalty leaderboard
//	"reviews"     latest ratings
//	"order/<id>"  one ticket
func Render(path string) string {
	switch {
	case path == "" || path == "menu":
		return renderHome()
	case path == "queue":
		return renderQueue()
	case path == "regulars":
		return renderRegulars()
	case path == "reviews":
		return renderReviews()
	case strings.HasPrefix(path, "order/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "order/"))
		if err != nil || id < 1 || id > len(orders) {
			return "# No such order\n\nBack to the [menu board]($help&func=Render)."
		}
		return renderOrder(orders[id-1])
	}
	return "# Bakso Counter\n\nPages: menu board (home), `queue`, `regulars`, `reviews`, `order/<id>`."
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍜 Bakso Counter — Slamet's Warung\n\n")
	if stallOpen {
		b.WriteString("**OPEN** — the broth is hot. ")
	} else {
		b.WriteString("**CLOSED** — back soon. ")
	}
	b.WriteString("Served so far: **" + strconv.Itoa(servedCount) + " bowls**")
	if ratingCount > 0 {
		avg10 := ratingSum * 10 / ratingCount
		b.WriteString(" · rating **" + strconv.Itoa(avg10/10) + "." + strconv.Itoa(avg10%10) + "/5** (" + strconv.Itoa(ratingCount) + " reviews)")
	}
	b.WriteString(" · queue: **" + strconv.Itoa(QueueLength()) + "**\n\n")

	b.WriteString("## Menu board\n\n")
	b.WriteString("| # | Dish | Price | Spice | Sold | |\n|---|---|---|---|---|---|\n")
	for _, m := range menu {
		avail := ""
		if !m.Available {
			avail = "**sold out**"
		}
		b.WriteString("| " + strconv.Itoa(m.ID) + " | **" + esc(m.Name) + "** — " + esc(m.Description) +
			" | " + fmtGNOT(m.PriceUgnot) + " GNOT | " + chillies(m.Spice) +
			" | " + strconv.Itoa(m.Sold) + " | " + avail + " |\n")
	}

	b.WriteString("\n## How to order\n\n")
	b.WriteString("Pay into escrow; you are only charged when your bowl is served, " +
		"and cancelling a queued order refunds you in full. " +
		"Every served bowl earns a loyalty stamp — **10 stamps = 1 free bowl**.\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath gno.land/r/" + string(Owner) + "/baksocounter \\\n" +
		"  -func Order -args 2 -args 1 -args \"extra sambal\" -send 800000ugnot \\\n" +
		"  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n```\n\n")
	b.WriteString("Then watch the `queue` page, rate your bowl with `Rate`, " +
		"tip the cook with `TipCook`, and spend stamps with `RedeemFreeBowl`.\n\n")
	b.WriteString("Pages: `queue` · `regulars` · `reviews` · `order/<id>`\n")
	return b.String()
}

func orderLine(o Ticket) string {
	price := fmtGNOT(o.TotalUgnot) + " GNOT"
	if o.FreeBowl {
		price = "free bowl 🎟"
	}
	line := "| " + strconv.Itoa(o.ID) + " | " + esc(o.ItemName) + " ×" + strconv.Itoa(o.Qty) +
		" | " + shortAddr(o.Customer) + " | " + price + " | " + o.Status.String() + " |"
	if o.Note != "" {
		line += " " + esc(o.Note) + " |"
	} else {
		line += " |"
	}
	return line + "\n"
}

func renderQueue() string {
	var b strings.Builder
	b.WriteString("# 🧾 Order queue\n\n")
	if QueueLength() == 0 {
		b.WriteString("No tickets waiting. The cook is polishing bowls.\n")
	}
	b.WriteString("| # | Dish | Customer | Total | Status | Note |\n|---|---|---|---|---|---|\n")
	for _, o := range orders {
		if o.Status == StatusQueued || o.Status == StatusCooking {
			b.WriteString(orderLine(o))
		}
	}
	b.WriteString("\n## Recent tickets\n\n")
	b.WriteString("| # | Dish | Customer | Total | Status | Note |\n|---|---|---|---|---|---|\n")
	start := len(orders) - 10
	if start < 0 {
		start = 0
	}
	for i := len(orders) - 1; i >= start; i-- {
		b.WriteString(orderLine(orders[i]))
	}
	return b.String()
}

func renderRegulars() string {
	var b strings.Builder
	b.WriteString("# 🏆 Regulars\n\n")
	b.WriteString("10 stamps = 1 free bowl. Stamps are earned per served bowl.\n\n")
	// Simple insertion sort by bowls served, descending (small N by design).
	sorted := make([]Regular, len(regulars))
	copy(sorted, regulars)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j].BowlsServed > sorted[j-1].BowlsServed; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	b.WriteString("| Customer | Bowls | Stamps | Free bowls | Spent |\n|---|---|---|---|---|\n")
	limit := len(sorted)
	if limit > 20 {
		limit = 20
	}
	for i := 0; i < limit; i++ {
		r := sorted[i]
		b.WriteString("| " + shortAddr(r.Addr) + " | " + strconv.Itoa(r.BowlsServed) +
			" | " + strconv.Itoa(r.Stamps) + " | " + strconv.Itoa(r.FreeBowls) +
			" | " + fmtGNOT(r.SpentUgnot) + " GNOT |\n")
	}
	return b.String()
}

func renderReviews() string {
	var b strings.Builder
	b.WriteString("# ⭐ Reviews\n\n")
	shown := 0
	for i := len(orders) - 1; i >= 0 && shown < 20; i-- {
		o := orders[i]
		if !o.Rated {
			continue
		}
		shown++
		b.WriteString("- " + stars(o.Stars) + " **" + esc(o.ItemName) + "** — " +
			esc(o.Comment) + " (" + shortAddr(o.Customer) + ")\n")
	}
	if shown == 0 {
		b.WriteString("No reviews yet. Be the first to rate a bowl.\n")
	}
	return b.String()
}

func renderOrder(o Ticket) string {
	var b strings.Builder
	b.WriteString("# 🧾 Order #" + strconv.Itoa(o.ID) + "\n\n")
	b.WriteString("- Dish: **" + esc(o.ItemName) + "** ×" + strconv.Itoa(o.Qty) + "\n")
	b.WriteString("- Customer: `" + string(o.Customer) + "`\n")
	if o.FreeBowl {
		b.WriteString("- Paid: free loyalty bowl 🎟\n")
	} else {
		b.WriteString("- Total: " + fmtGNOT(o.TotalUgnot) + " GNOT (" +
			strconv.FormatInt(o.TotalUgnot, 10) + " ugnot)\n")
	}
	b.WriteString("- Status: **" + o.Status.String() + "**\n")
	if o.Note != "" {
		b.WriteString("- Note: " + esc(o.Note) + "\n")
	}
	if o.Rated {
		b.WriteString("- Rating: " + stars(o.Stars) + " " + esc(o.Comment) + "\n")
	}
	return b.String()
}
