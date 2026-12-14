package haggle

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Render shows the market in gnoweb.
//
//	""        home: intro, how to try it, agents, Tavern Board, market, recent deals
//	"<id>"    one listing with its round-by-round negotiation logs
//	"page/<n>" older listings, 20 per page
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "page/") {
		n, err := strconv.Atoi(strings.TrimPrefix(path, "page/"))
		if err != nil || n < 1 || (n > 1 && (n-1)*pageSize >= len(listings)) {
			return notFound("No such page.")
		}
		return "# Haggle market, page " + strconv.Itoa(n) + "\n\n[Back to the tavern](" + base() + ")\n\n" + marketTable(n)
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(listings) {
		return notFound("No listing with that ID.")
	}
	return renderListing(listings[id-1])
}

func notFound(msg string) string {
	return "# Not found\n\n" + msg + " [Back to the market](" + base() + ")\n"
}

// realmWeb is this realm's web path, like /r/<addr>/haggle/v7, so links
// are absolute and work from every page. It is read from the chain, so the
// same code works on any path (testnet v7 or the mainnet path) with no
// edits. It is only used to build links, never to decide who may do what.
var realmWeb string

func init() {
	realmWeb = webPath(unsafe.CurrentRealm().PkgPath())
}

// rememberPath fills realmWeb from a crossing call if init could not.
func rememberPath(cur realm) {
	if realmWeb == "" {
		realmWeb = webPath(cur.PkgPath())
	}
}

func webPath(pkgPath string) string {
	if !strings.HasPrefix(pkgPath, "gno.land/r/") {
		return ""
	}
	return strings.TrimPrefix(pkgPath, "gno.land")
}

func base() string {
	if realmWeb != "" {
		return realmWeb
	}
	return webPath(unsafe.CurrentRealm().PkgPath())
}

func listingLink(id int) string {
	return "[#" + strconv.Itoa(id) + "](" + base() + ":" + strconv.Itoa(id) + ")"
}

// callLink builds a gnoweb action link: it opens the function's call page
// ($help) with the arguments already filled in, ready to copy as a gnokey
// command. Opening the link does nothing on-chain by itself. kv holds name/value pairs; values here are
// numbers, style names or fixed words, so they need no escaping.
func callLink(fn string, kv ...string) string {
	s := base() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		s += "&" + kv[i] + "=" + kv[i+1]
	}
	return s
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Haggle\n\n*Tavern agents haggle for you. The chain holds the coins and keeps score.*\n\n")
	b.WriteString("List something for sale, or send an agent to buy it. You set your limit; your agent never goes past it. " +
		"The buyer's ceiling waits in escrow while two agents trade offers for up to 10 rounds. " +
		"Deal: the seller is paid and the buyer gets the change, in the same transaction. " +
		"No deal: every ugnot goes back. Each negotiation is logged, hashed with sha256, and can be replayed by anyone.\n\n")

	b.WriteString("## Try it in 3 steps\n\n")
	b.WriteString("1. **Get a key and some GNOT.** Make a key with gnokey (`gnokey add mykey`). On the testnet, GNOT is free at faucet.gno.land.\n")
	b.WriteString("2. **Pick a side.** Sell: [list an item](" + callLink("ListItem", "item", "Old%20bike", "floor", "800",
		"openingAsk", "1200", "askStep", "100", "style", Steady) + "). " +
		"Buy: open any open listing below and tap a **Haggle with ...** link. Each link opens the call page with everything filled in, your ceiling included.\n")
	b.WriteString("3. **Run it and watch.** Copy the gnokey command from that page and run it. Your agent haggles inside that one transaction; the listing page then shows every round, the price, your change and the log hash.\n\n")
	b.WriteString("## Meet the agents\n\n| Style | Agent | How it haggles | Deals as seller | Deals as buyer |\n|---|---|---|---|---|\n")
	for i, a := range agents {
		b.WriteString("| `" + a.Style + "` | " + a.Name + " | " + a.Blurb + " | " + strconv.Itoa(sellerWins[i]) +
			" | " + strconv.Itoa(buyerWins[i]) + " |\n")
	}
	b.WriteString("\n")

	if len(listings) == 0 {
		b.WriteString("## Market\n\nNo listings yet. Be the first: [list an item](" + callLink("ListItem", "item", "Old%20bike",
			"floor", "800", "openingAsk", "1200", "askStep", "100", "style", Steady) + ").\n")
		return b.String()
	}

	b.WriteString("## Tavern Board\n\n")
	b.WriteString("**" + strconv.Itoa(len(listings)) + "** listings, **" + strconv.Itoa(openCount) + "** open, **" +
		strconv.Itoa(talkCount) + "** negotiations, **" + strconv.Itoa(dealCount) + "** deals, **" +
		fmtInt(tradeVolume) + "** ugnot traded\n\n")
	if dealCount > 0 {
		b.WriteString("- Best bargain: listing " + listingLink(bestCutID) + ", " + fmtInt(bestCut) + "% below the opening ask\n")
		b.WriteString("- Quickest handshake: listing " + listingLink(fastID) + ", " + strconv.Itoa(fastRounds) + " rounds\n")
		b.WriteString("- Biggest deal: listing " + listingLink(bigID) + ", " + fmtInt(bigPrice) + " ugnot\n\n")
	} else {
		b.WriteString("No deals yet. The first handshake tops the board.\n\n")
	}

	b.WriteString("## Market\n\n")
	b.WriteString(marketTable(1))

	if len(recent) > 0 {
		b.WriteString("\n## Recent deals\n\n| Listing | Item | Price | Rounds | Seller agent | Buyer agent |\n|---|---|---|---|---|---|\n")
		for i := len(recent) - 1; i >= 0; i-- {
			l := listings[recent[i]-1]
			t := l.Talks[len(l.Talks)-1] // a sold listing's last talk is its deal
			b.WriteString("| " + listingLink(l.ID) + " | " + l.Item + " | " + fmtInt(t.Price) + " | " +
				strconv.Itoa(len(t.Rounds)) + " | " + persona(l.Style) + " | " + persona(t.Style) + " |\n")
		}
	}
	return b.String()
}

// marketTable shows one page of listings, newest first.
func marketTable(page int) string {
	var b strings.Builder
	b.WriteString("| ID | Item | Status | Opening ask | Seller agent | Talks | Action |\n|---|---|---|---|---|---|---|\n")
	hi := len(listings) - (page-1)*pageSize // one past the newest index on this page
	lo := hi - pageSize
	if lo < 0 {
		lo = 0
	}
	for i := hi - 1; i >= lo; i-- {
		l := listings[i]
		action := ""
		if l.Status == Open {
			action = "[Haggle](" + base() + ":" + strconv.Itoa(l.ID) + ")"
		}
		b.WriteString("| " + listingLink(l.ID) + " | " + l.Item + " | " + string(l.Status) + " | " + fmtInt(l.OpeningAsk) +
			" | " + persona(l.Style) + " | " + strconv.Itoa(len(l.Talks)) + " | " + action + " |\n")
	}
	if lo > 0 {
		b.WriteString("\n[Older listings](" + base() + ":page/" + strconv.Itoa(page+1) + ")\n")
	}
	return b.String()
}

func renderListing(l *Listing) string {
	var b strings.Builder
	sid := strconv.Itoa(l.ID)
	b.WriteString("# " + l.Item + "\n\n[Back to the market](" + base() + ")\n\n")
	b.WriteString("| Listing | Status | Opening ask | Step | Seller agent | Listed at block |\n|---|---|---|---|---|---|\n")
	b.WriteString("| " + sid + " | " + string(l.Status) + " | " + fmtInt(l.OpeningAsk) + " ugnot | " + fmtInt(l.AskStep) +
		" | " + persona(l.Style) + " | " + fmtInt(l.Height) + " |\n\n")
	b.WriteString("Seller: " + l.Seller.String() + ". The floor is not shown here (it can still be read from the realm state).\n")

	if l.Status == Open {
		bid := l.OpeningAsk / 2
		if bid < 1 {
			bid = 1
		}
		send := fmtInt(l.OpeningAsk) + denom
		b.WriteString("\n## Haggle for it\n\nPick your agent. Each link opens the call with a starting bid of " + fmtInt(bid) +
			", a step of " + fmtInt(l.AskStep) + " and a ceiling of " + fmtInt(l.OpeningAsk) +
			" ugnot (the amount you send). Change any of them before you run it; whatever is not spent comes back.\n\n")
		for _, a := range agents {
			b.WriteString("- [Haggle with " + a.Name + "](" + callLink("Haggle", "id", sid, "openingBid", fmtInt(bid),
				"bidStep", fmtInt(l.AskStep), "style", a.Style, ".send", send) + "): " + a.Blurb + "\n")
		}
		b.WriteString("\nSeller only: [cancel this listing](" + callLink("Cancel", "id", sid) + ").\n")
	}

	if len(l.Talks) == 0 {
		b.WriteString("\nNo negotiations yet.\n")
		return b.String()
	}
	first := len(l.Talks) - showTalks
	if first < 0 {
		first = 0
	}
	b.WriteString("\n## Negotiations\n")
	if first > 0 {
		b.WriteString("\n" + strconv.Itoa(first) + " older negotiations not shown. Check any of them with `VerifyLog`.\n")
	}
	for i := len(l.Talks) - 1; i >= first; i-- {
		t := l.Talks[i]
		n := strconv.Itoa(i + 1)
		b.WriteString("\n### Negotiation " + n + ": " + persona(l.Style) + " vs " + persona(t.Style) + "\n\n")
		b.WriteString("Buyer " + t.Buyer.String() + " at block " + fmtInt(t.Height) + "\n\n")
		b.WriteString("| Round | Seller asks | Buyer bids | Gap |\n|---|---|---|---|\n")
		for r := range t.Asks {
			gap := t.Asks[r] - t.Bids[r]
			cell := fmtInt(gap)
			if gap <= 0 {
				cell = "met"
			}
			b.WriteString("| " + strconv.Itoa(r+1) + " | " + fmtInt(t.Asks[r]) + " | " + fmtInt(t.Bids[r]) + " | " + cell + " |\n")
		}
		if t.Deal {
			b.WriteString("\nResult: deal at **" + fmtInt(t.Price) + " ugnot** in round " + strconv.Itoa(len(t.Rounds)) +
				", buyer got " + fmtInt(t.Ceiling-t.Price) + " ugnot change\n")
		} else {
			b.WriteString("\nResult: no deal after " + strconv.Itoa(maxRounds) + " rounds, buyer refunded " + fmtInt(t.Ceiling) + " ugnot\n")
		}
		b.WriteString("\nLog hash: `" + t.LogHash + "`. Replay and check it with `VerifyLog(" + sid + ", " + n + ")`.\n")
	}
	return b.String()
}
