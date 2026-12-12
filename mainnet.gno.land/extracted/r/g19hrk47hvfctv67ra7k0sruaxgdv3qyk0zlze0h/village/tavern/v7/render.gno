package tavern

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render draws the village in gnoweb.
//
//	""                world 1: the village, stats, leaderboard and activity
//	"w/N"             world N
//	"w/N/plot/X/Y"    one lot in world N, with prefilled transaction links
//	"how"             the rules
//	"api/..."         JSON for the web app (see api.gno)
func Render(path string) string {
	if path == "how" {
		return renderHow()
	}
	if strings.HasPrefix(path, "api/") {
		return renderAPI(strings.TrimPrefix(path, "api/"))
	}
	view(0)
	if strings.HasPrefix(path, "w/") {
		parts := strings.SplitN(strings.TrimPrefix(path, "w/"), "/", 2)
		n, err := strconv.Atoi(parts[0])
		if err != nil || !view(n-1) {
			return "There is no such world yet. [Go to world 1](" + base() + ")"
		}
		path = ""
		if len(parts) == 2 {
			path = parts[1]
		}
	}
	if strings.HasPrefix(path, "plot/") {
		parts := strings.Split(path, "/")
		if len(parts) == 3 {
			x, ex := strconv.Atoi(parts[1])
			y, ey := strconv.Atoi(parts[2])
			if ex == nil && ey == nil {
				return renderPlot(x, y)
			}
		}
		return "Unknown lot. [Back to the village](" + wbase() + ")"
	}
	return renderHome()
}

// base is this realm's gnoweb path, e.g. /r/g1abc.../village/tavern/v5
func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// worldNum is the current world, counted from 1 as players see it.
func worldNum() int {
	return worldIndex(wd) + 1
}

// wbase is the gnoweb path of the current world.
func wbase() string {
	return base() + ":w/" + strconv.Itoa(worldNum())
}

// txLink opens the realm's call form for fn, prefilled with args. Calls that
// act on a lot or a world pass the world first, as the functions expect.
func txLink(fn string, args string) string {
	return base() + "$help&func=" + fn + args
}

func worldArg() string {
	return "&world=" + strconv.Itoa(worldNum())
}

// worldsLine lists every world with its seats, linking all but the current one.
func worldsLine() string {
	cur := wd
	out := ""
	for i, x := range worlds {
		if i > 0 {
			out += " · "
		}
		name := ufmt.Sprintf("World %d", i+1)
		if x == cur {
			name = "**" + name + "**"
		} else {
			name = "[" + name + "](" + base() + ":w/" + strconv.Itoa(i+1) + ")"
		}
		out += ufmt.Sprintf("%s, %d of %d holders", name, x.holders, MaxHolders)
	}
	return out
}

func button(href, label, variant string) string {
	out := `<gno-button href="` + href + `" label="` + label + `"`
	if variant != "" {
		out += ` variant="` + variant + `"`
	}
	return out + " />"
}

// stat is one card in a row of gno-columns.
func stat(label, value string) string {
	return "<gno-frame>\n" + label + "\n\n**" + value + "**\n</gno-frame>\n"
}

func renderHome() string {
	h := runtime.ChainHeight()
	out := "# Tavern Deeds\n\n"
	out += villageImage() + "\n\n"
	if !sealed {
		out += "> 🚚 **Moving in.** The village is being copied over from the old realm. Play opens in a few minutes.\n\n"
	}
	out += "**Name your price. Pay " + taxPct() + " of it a day in tax. Anyone can buy you out.** Every coin of tax goes to the gnomes who hold a lot, and every tend in the last day adds to a lot's share, up to double for " + ufmt.Sprintf("%d", FullCareTends) + " tends a minute or more apart.\n\n"
	if WebAppURL != "" {
		out += button(playURL(), "Play the village", "warning") + " "
	}
	out += button(base()+":how", "How it works", "outline") + "\n\n"
	out += "## World " + strconv.Itoa(worldNum()) + "\n\n"
	out += worldsLine() + "\n\n"
	out += ufmt.Sprintf("A world seats %d lot holders, each in one world at a time. When every world is full, the next newcomer opens a new one.\n\n", MaxHolders)

	out += "<gno-columns>\n"
	out += stat("Lots held", ufmt.Sprintf("%d of %d", wd.owned, NumPlots))
	out += "<gno-columns-sep>\n"
	out += stat("Tax shared so far", fmtGnot(wd.totalTax+wd.totalFees))
	out += "<gno-columns-sep>\n"
	out += stat("Earned by a fully tended lot", fmtGnot(wd.accPerPlot+wd.accPerCare*FullCareTends))
	out += "</gno-columns>\n\n"

	// The map: one square per lot, laid out like the board.
	out += "## The lots\n\n"
	out += "Pick a square to open its lot. 🟫 is empty and costs " + fmtGnot(MinPrice) + " to claim; an emoji is a held lot.\n\n"
	out += "|   |"
	for x := 0; x < Size; x++ {
		out += ufmt.Sprintf(" %d |", x)
	}
	out += "\n|---|"
	for x := 0; x < Size; x++ {
		out += ":-:|"
	}
	out += "\n"
	for y := 0; y < Size; y++ {
		out += ufmt.Sprintf("| **%d** |", y)
		for x := 0; x < Size; x++ {
			p := wd.plots[y*Size+x]
			cell := "🟫"
			title := ufmt.Sprintf("Empty lot (%d, %d)", x, y)
			if p != nil {
				cell = p.Emoji
				title = fmtGnot(p.Price)
				if p.Label != "" {
					title = p.Label + ", " + title
				}
			}
			out += ufmt.Sprintf(" [%s](%s:plot/%d/%d \"%s\") |", cell, wbase(), x, y, title)
		}
		out += "\n"
	}

	out += "\n## Top earners\n\n" + renderLeaders()

	out += "\n## Recent activity\n\n"
	if len(wd.activity) == 0 {
		out += "Nothing yet. Claim the first lot and it shows up here.\n"
	}
	for _, line := range wd.activity {
		out += "- " + line + "\n"
	}
	out += "\n" + button(txLink("Claim", ""), "Claim your dividends", "outline") + " " +
		button(txLink("Poke", worldArg()), "Collect tax now", "outline") + "\n\n"

	out += "<gno-details summary=\"All the numbers\">\n\n"
	out += "| | |\n|---|---|\n"
	out += "| Tax paid into the pool | " + fmtGnot(wd.totalTax) + " |\n"
	out += "| Claim fees paid to holders | " + fmtGnot(wd.totalFees) + " |\n"
	out += ufmt.Sprintf("| Buyouts | %d |\n", wd.totalSales)
	out += "| Buyout volume | " + fmtGnot(wd.totalVolume) + " |\n"
	out += ufmt.Sprintf("| Tends | %d |\n", wd.totalTends)
	out += ufmt.Sprintf("| Transactions | %d |\n", wd.txCount)
	out += ufmt.Sprintf("| Tax period | %d blocks, about a day |\n", PeriodBlocks)
	out += ufmt.Sprintf("| Block | %d |\n", h)
	out += "\n</gno-details>\n"
	return out
}

func renderLeaders() string {
	type row struct {
		addr string
		amt  int64
	}
	var rows []row
	wd.earned.Iterate("", "", func(k string, v any) bool {
		rows = append(rows, row{k, v.(int64)})
		return false
	})
	// Add dividends not yet credited to current holders.
	for _, p := range wd.plots {
		if p == nil {
			continue
		}
		pending := unclaimedOf(p)
		if pending <= 0 {
			continue
		}
		found := false
		for i := range rows {
			if rows[i].addr == p.Owner.String() {
				rows[i].amt += pending
				found = true
				break
			}
		}
		if !found {
			rows = append(rows, row{p.Owner.String(), pending})
		}
	}
	// Simple selection sort: the list is small.
	for i := 0; i < len(rows); i++ {
		for j := i + 1; j < len(rows); j++ {
			if rows[j].amt > rows[i].amt {
				rows[i], rows[j] = rows[j], rows[i]
			}
		}
	}
	if len(rows) == 0 {
		return "_No earnings yet._\n"
	}
	out := "| # | Holder | Earned |\n|---|---|---|\n"
	for i, r := range rows {
		if i >= 10 {
			break
		}
		out += ufmt.Sprintf("| %d | %s | %s |\n", i+1, shortAddr(address(r.addr)), fmtGnot(r.amt))
	}
	return out
}

func renderPlot(x, y int) string {
	i, err := index(x, y)
	if err != nil {
		return err.Error()
	}
	h := runtime.ChainHeight()
	p := wd.plots[i]
	args := worldArg() + ufmt.Sprintf("&x=%d&y=%d", x, y)
	back := ufmt.Sprintf("[← Back to world %d](%s)\n\n", worldNum(), wbase())

	if p == nil {
		price := SuggestedClaimPrice
		send := MinPrice + suggestedDeposit(price)
		out := ufmt.Sprintf("# Empty lot (%d, %d)\n\n", x, y) + back
		out += lotImage(i) + "\n\n"
		out += "<gno-columns>\n<gno-frame>\n"
		out += "### Claim it\n\n"
		out += "The claim fee is **" + fmtGnot(MinPrice) + "**, shared by everyone already holding a lot. " +
			"You also put down a tax deposit: at least " + taxPct() + " of your price, one day of tax.\n\n"
		out += button(txLink("Buy", buyArgs(args, price, send)), "Claim this lot", "warning") + "\n"
		out += "</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n"
		out += "### What the button fills in\n\n"
		out += "| | |\n|---|---|\n"
		out += "| Your price | " + fmtGnot(price) + " |\n"
		out += "| Sent now | " + fmtGnot(send) + " |\n"
		out += ufmt.Sprintf("| Made of | the fee and %d days of tax |\n\n", SuggestedDepositDays)
		out += "Change either in the form. Amounts there are in ugnot: 1 GNOT is 1000000.\n"
		out += "</gno-frame>\n</gno-columns>\n"
		return out
	}

	owed, _ := owedTax(p, h)
	dep := p.Deposit - owed
	tmp := *p
	tmp.Deposit = dep
	name := p.Label
	if name == "" {
		name = ufmt.Sprintf("Lot (%d, %d)", x, y)
	}
	out := "# " + p.Emoji + " " + name + "\n\n" + back
	out += lotImage(i) + "\n\n"
	out += "<gno-columns>\n<gno-frame>\n"
	out += "### The deed\n\n"
	out += "| | |\n|---|---|\n"
	out += ufmt.Sprintf("| Lot | (%d, %d) |\n", x, y)
	out += "| Owner | " + shortAddr(p.Owner) + " |\n"
	out += "| Price | **" + fmtGnot(p.Price) + "** |\n"
	out += "| Tax a day | " + fmtGnot(PeriodTax(p.Price)) + " |\n"
	out += "| Deposit left | " + fmtGnot(dep) + " |\n"
	out += ufmt.Sprintf("| Deposit lasts | about %d blocks |\n", blocksLeft(&tmp))
	out += ufmt.Sprintf("| Tended | %d times |\n", p.Tends)
	out += "</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n"

	newPrice := p.Price * 3 / 2
	if newPrice > MaxPrice {
		newPrice = MaxPrice
	}
	send := p.Price + suggestedDeposit(newPrice)
	out += "### Buy it\n\n"
	out += "Pay **" + fmtGnot(p.Price) + "** and the lot is yours. The owner gets that price and their unused deposit back.\n\n"
	out += "The button names your new price as **" + fmtGnot(newPrice) + "** and sends **" + fmtGnot(send) +
		"**, the price plus a tax deposit. Change them in the form if you like.\n\n"
	out += button(txLink("Buy", buyArgs(args, newPrice, send)), "Buy this lot", "warning") + "\n"
	out += "</gno-frame>\n</gno-columns>\n\n"

	out += "### If it's yours\n\n"
	out += button(txLink("Tend", args), "Tend", "outline") + " " +
		button(txLink("SetPrice", args+ufmt.Sprintf("&newPrice=%d", p.Price)), "Set price", "outline") + " " +
		button(txLink("TopUp", args+ufmt.Sprintf("&.send=%dugnot", suggestedDeposit(p.Price))), "Top up deposit", "outline") + " " +
		button(txLink("Withdraw", args), "Withdraw deposit", "outline") + " " +
		button(txLink("Decorate", args), "Decorate", "outline") + " " +
		button(txLink("Abandon", args), "Abandon", "caution outline") + "\n\n"
	out += "Decorate takes one of these emoji: " + strings.Join(Palette, " ") + "\n\n"

	out += "<gno-details summary=\"History\">\n\n"
	out += "| | |\n|---|---|\n"
	out += "| Owner address | " + p.Owner.String() + " |\n"
	out += ufmt.Sprintf("| Held since block | %d |\n", p.Acquired)
	out += "| Paid for it | " + fmtGnot(p.PaidFor) + " |\n"
	out += "| Tax paid | " + fmtGnot(p.TaxPaid+owed) + " |\n"
	out += "| Unclaimed dividends | " + fmtGnot(unclaimedOf(p)) + " |\n"
	h = runtime.ChainHeight()
	out += "| Dividend share | " + shareLine(p, h) + " |\n"
	out += ufmt.Sprintf("| Times sold | %d |\n", p.Sales)
	out += "\n</gno-details>\n"
	return out
}

// shareLine describes p's dividend share at h, as a multiple of an untended lot's.
func shareLine(p *Plot, h int64) string {
	s := sharesAt(p, h)
	r := recentTends(p, h)
	x := ufmt.Sprintf("%d.%02d×", s/BaseShares, s%BaseShares)
	if r >= FullCareTends {
		return "🌱 " + x + ", full care"
	}
	if r == 0 {
		return ufmt.Sprintf("🥀 %s, untended: each tend in the next day adds a little, up to 2× at %d", x, FullCareTends)
	}
	return ufmt.Sprintf("🌿 %s from %d tends in the last day; full care at %d", x, r, FullCareTends)
}

// WebAppURL is the playable web client. Empty hides the link.
const WebAppURL = "https://tavern-deeds.vercel.app"

// onMainnet is true on Gno.land mainnet, where GNOT is real money.
func onMainnet() bool { return runtime.ChainID() == "gnoland-1" }

// playURL opens the web client on the network this realm runs on.
func playURL() string {
	if onMainnet() {
		return WebAppURL + "/?net=mainnet"
	}
	return WebAppURL
}

// networkNote says which network this is and what the coins are.
func networkNote() string {
	if onMainnet() {
		return "_Runs on Gno.land mainnet: every move spends real GNOT. It is a game, not an investment._\n"
	}
	return "_Runs on the Gno.land testnet with test GNOT. It is a game, not an investment._\n"
}

const (
	SuggestedClaimPrice  int64 = 5_000_000 // what the claim link pre-fills
	SuggestedDepositDays int64 = 3         // days of tax the links pre-fill as deposit
)

func suggestedDeposit(price int64) int64 {
	return PeriodTax(price) * SuggestedDepositDays
}

// buyArgs pre-fills a Buy link with a price and the coins to send, so the
// wallet form arrives complete.
func buyArgs(args string, newPrice, send int64) string {
	return args + ufmt.Sprintf("&newPrice=%d&.send=%dugnot", newPrice, send)
}

func renderHow() string {
	out := "# How Tavern Deeds works\n\n[← Back to the village](" + base() + ")\n\n"
	out += "Tavern Deeds runs on a **Harberger tax**, an idea from economics that keeps things with whoever values them most.\n\n"
	out += "<gno-columns>\n"
	out += "<gno-frame>\n### 1. Claim\n\nTake an empty lot for " + fmtGnot(MinPrice) + ". The fee is split among everyone already holding one.\n</gno-frame>\n"
	out += "<gno-columns-sep>\n"
	out += "<gno-frame>\n### 2. Name a price\n\nSay what your lot is worth. Change it whenever you like.\n</gno-frame>\n"
	out += "<gno-columns-sep>\n"
	out += ufmt.Sprintf("<gno-frame>\n### 3. Pay tax\n\n%s of your price every %d blocks, about a day, from a deposit you keep topped up.\n</gno-frame>\n",
		taxPct(), PeriodBlocks)
	out += "</gno-columns>\n\n"
	out += "<gno-columns>\n"
	out += "<gno-frame>\n### 4. Get bought out\n\nAnyone can buy your lot at your price. You get the price and your unused deposit back.\n</gno-frame>\n"
	out += "<gno-columns-sep>\n"
	out += "<gno-frame>\n### 5. Share the tax\n\nAll tax goes to holders. Every lot holds a share; each tend in the last day adds a hundredth more, up to double at " + ufmt.Sprintf("%d", FullCareTends) + " tends a minute or more apart. Care fades over a day. Claim yours any time.\n</gno-frame>\n"
	out += "<gno-columns-sep>\n"
	out += "<gno-frame>\n### 6. Keep it funded\n\nWhen a deposit runs dry the lot is foreclosed and goes back to empty.\n</gno-frame>\n"
	out += "</gno-columns>\n\n"
	out += "Price high and you pay more tax. Price low and someone takes your lot. Find the balance.\n\n"
	out += "Tend your lot to grow its crop, from bare soil to a golden harvest. Leave it a day and it wilts.\n\n"
	if WebAppURL != "" {
		out += button(playURL(), "Play the village", "warning") + "\n\n"
	}
	out += networkNote()
	return out
}

// taxPct formats TaxBps as a percentage, e.g. 200 -> "2%", 250 -> "2.5%".
func taxPct() string {
	whole := TaxBps / 100
	frac := TaxBps % 100
	if frac == 0 {
		return ufmt.Sprintf("%d%%", whole)
	}
	if frac%10 == 0 {
		return ufmt.Sprintf("%d.%d%%", whole, frac/10)
	}
	if frac < 10 {
		return ufmt.Sprintf("%d.0%d%%", whole, frac)
	}
	return ufmt.Sprintf("%d.%d%%", whole, frac)
}
