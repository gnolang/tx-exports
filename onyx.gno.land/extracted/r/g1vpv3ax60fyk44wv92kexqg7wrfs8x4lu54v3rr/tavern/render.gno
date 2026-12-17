package tavern

import (
	"strconv"
	"strings"
)

// fmtGNOT renders a ugnot amount as a GNOT string with up to six
// decimal places, trailing zeros trimmed: 1500000 -> "1.5".
func fmtGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:] // zero-padded 6 digits
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}

// escapeInline neutralizes markdown-significant characters in
// user-supplied text (patron names are allowlist-validated already,
// but guestbook messages are free text) so it can be rendered inline
// without breaking or hijacking the page layout.
func escapeInline(s string) string {
	var sb strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '#', '|', '>', '<':
			sb.WriteRune('\\')
		}
		sb.WriteRune(r)
	}
	return sb.String()
}

// sortedPatrons returns all patrons ordered by the given less
// function, with address order as a stable tie-break so rendering is
// deterministic.
func sortedPatrons(less func(a, b *Patron) bool) []*Patron {
	out := make([]*Patron, 0, len(patronOrder))
	for _, addr := range patronOrder {
		out = append(out, patrons[addr])
	}
	// Insertion sort: patron counts are small, and this keeps the
	// realm free of dependencies beyond the core standard library.
	fullLess := func(a, b *Patron) bool {
		if less(a, b) {
			return true
		}
		if less(b, a) {
			return false
		}
		return a.Addr.String() < b.Addr.String()
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && fullLess(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func renderMenu(sb *strings.Builder) {
	sb.WriteString("## Menu\n\n")
	sb.WriteString("| # | Item | Price (GNOT) | Sold | About |\n")
	sb.WriteString("|---|------|--------------|------|-------|\n")
	special := specialIndex()
	for i, item := range menu {
		name := item.Name
		if i == special {
			name += " (house special, 25% off)"
		}
		sb.WriteString("| " + strconv.Itoa(i) + " | " + name + " | " +
			fmtGNOT(effectivePrice(i)) + " | " + strconv.Itoa(itemSales[i]) +
			" | " + item.Blurb + " |\n")
	}
	sb.WriteString("\n")
}

func renderBoard(sb *strings.Builder, limit int) {
	byOrders := sortedPatrons(func(a, b *Patron) bool {
		if a.Orders != b.Orders {
			return a.Orders > b.Orders
		}
		return a.Spent > b.Spent
	})
	sb.WriteString("## Regulars leaderboard (by orders)\n\n")
	if len(byOrders) == 0 {
		sb.WriteString("No patrons yet. The stools are empty and waiting.\n\n")
	} else {
		for i, p := range byOrders {
			if i >= limit {
				break
			}
			sb.WriteString(strconv.Itoa(i+1) + ". **" + escapeInline(p.Name) +
				"** - " + strconv.Itoa(p.Orders) + " orders, " +
				fmtGNOT(p.Spent) + " GNOT spent, " + strconv.Itoa(p.Visits) +
				" visits\n")
		}
		sb.WriteString("\n")
	}

	byTips := sortedPatrons(func(a, b *Patron) bool {
		return a.Tipped > b.Tipped
	})
	sb.WriteString("## Most generous tippers\n\n")
	anyTips := len(byTips) > 0 && byTips[0].Tipped > 0
	if !anyTips {
		sb.WriteString("The tip jar is empty. Be the first to make it sing.\n\n")
	} else {
		for i, p := range byTips {
			if i >= limit || p.Tipped == 0 {
				break
			}
			sb.WriteString(strconv.Itoa(i+1) + ". **" + escapeInline(p.Name) +
				"** - " + fmtGNOT(p.Tipped) + " GNOT tipped\n")
		}
		sb.WriteString("\n")
	}
}

func renderOrders(sb *strings.Builder, limit int) {
	sb.WriteString("## Fresh from the kitchen\n\n")
	if len(ordersLog) == 0 {
		sb.WriteString("No orders yet. The kitchen is quiet.\n\n")
		return
	}
	start := 0
	if len(ordersLog) > limit {
		start = len(ordersLog) - limit
	}
	for i := len(ordersLog) - 1; i >= start; i-- {
		o := ordersLog[i]
		sb.WriteString("- **" + escapeInline(o.PatronName) + "** ordered " +
			o.ItemName + " for " + fmtGNOT(o.Price) + " GNOT (block " +
			strconv.FormatInt(o.Height, 10) + ")\n")
	}
	sb.WriteString("\n")
}

func renderGuestbook(sb *strings.Builder, limit int) {
	sb.WriteString("## Guestbook\n\n")
	if len(guestbook) == 0 {
		sb.WriteString("Blank pages, waiting for the first story.\n\n")
		return
	}
	start := 0
	if len(guestbook) > limit {
		start = len(guestbook) - limit
	}
	for i := len(guestbook) - 1; i >= start; i-- {
		g := guestbook[i]
		sb.WriteString("> \"" + escapeInline(g.Message) + "\" - **" +
			escapeInline(g.PatronName) + "**\n\n")
	}
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# The Tavern\n\n")
	sb.WriteString("An on-chain tavern on Gno.land. Check in, order from the menu, " +
		"tip the keeper, and sign the guestbook - every visit, order and kind word " +
		"lives in this realm.\n\n")
	sb.WriteString("**Patrons:** " + strconv.Itoa(len(patronOrder)) +
		" · **Orders served:** " + strconv.Itoa(totalOrders) +
		" · **Tip jar:** " + fmtGNOT(tipJar) + " GNOT\n\n")
	renderMenu(&sb)
	renderBoard(&sb, 5)
	renderOrders(&sb, 5)
	renderGuestbook(&sb, 5)
	sb.WriteString("## How to join in\n\n")
	sb.WriteString("With `gnokey` (testnet GNOT is free from the faucet):\n\n")
	sb.WriteString("- Check in: `maketx call -func CheckIn -args \"YourName\"`\n")
	sb.WriteString("- Order: `maketx call -func Order -args <menu#> -send <price>ugnot`\n")
	sb.WriteString("- Tip: `maketx call -func LeaveTip -send <amount>ugnot`\n")
	sb.WriteString("- Guestbook: `maketx call -func SignGuestbook -args \"Your message\"`\n\n")
	sb.WriteString("More pages: [menu](.) · [board](board) · [guestbook](guestbook) - " +
		"and any patron's card at `patron/<address>`.\n")
	return sb.String()
}

func renderPatron(addrStr string) string {
	addr := address(addrStr)
	p, ok := patrons[addr]
	if !ok {
		return "# Unknown patron\n\nNo patron with address `" + addrStr +
			"` has checked in yet.\n"
	}
	var sb strings.Builder
	sb.WriteString("# Patron card: " + escapeInline(p.Name) + "\n\n")
	sb.WriteString("- Address: `" + p.Addr.String() + "`\n")
	sb.WriteString("- Visits: " + strconv.Itoa(p.Visits) + "\n")
	sb.WriteString("- Orders: " + strconv.Itoa(p.Orders) + "\n")
	sb.WriteString("- Spent: " + fmtGNOT(p.Spent) + " GNOT\n")
	sb.WriteString("- Tipped: " + fmtGNOT(p.Tipped) + " GNOT\n")
	sb.WriteString("- First seen at block: " + strconv.FormatInt(p.FirstSeen, 10) + "\n")
	sb.WriteString("- Last seen at block: " + strconv.FormatInt(p.LastSeen, 10) + "\n")
	return sb.String()
}

// Render serves the realm's markdown pages:
//
//	""                the tavern home page
//	"menu"            the menu only
//	"board"           full leaderboards
//	"guestbook"       the full guestbook
//	"patron/<addr>"   one patron's card
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "menu":
		var sb strings.Builder
		sb.WriteString("# The Tavern - Menu\n\n")
		renderMenu(&sb)
		return sb.String()
	case path == "board":
		var sb strings.Builder
		sb.WriteString("# The Tavern - Leaderboards\n\n")
		renderBoard(&sb, 25)
		return sb.String()
	case path == "guestbook":
		var sb strings.Builder
		sb.WriteString("# The Tavern - Guestbook\n\n")
		renderGuestbook(&sb, maxGuestbook)
		return sb.String()
	case strings.HasPrefix(path, "patron/"):
		return renderPatron(strings.TrimPrefix(path, "patron/"))
	default:
		return "# The Tavern\n\nNo page called `" + path +
			"`. Try the [home page](.) instead.\n"
	}
}
