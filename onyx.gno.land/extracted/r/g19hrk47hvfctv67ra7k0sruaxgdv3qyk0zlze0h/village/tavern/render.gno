package tavern

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render draws the board in gnoweb.
//
//	""          the board, stats, leaderboard and activity
//	"plot/X/Y"  one plot, with prefilled transaction links
//	"how"       the rules
//	"api/..."   JSON for the web app (see api.gno)
func Render(path string) string {
	if path == "how" {
		return renderHow()
	}
	if path == "api/state" {
		return renderState(runtime.ChainHeight())
	}
	if strings.HasPrefix(path, "api/player/") {
		return renderPlayer(address(strings.TrimPrefix(path, "api/player/")))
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
		return "Unknown plot. [Back to the board](" + base() + ")"
	}
	return renderHome()
}

// base is this realm's gnoweb path, e.g. /r/g1abc.../deeds
func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

func txLink(fn string, args string) string {
	return base() + "$help&func=" + fn + args
}

func renderHome() string {
	h := runtime.ChainHeight()
	out := "# 🍺 Tavern Deeds\n\n"
	out += "**Name your price. Pay tax on it. Anyone can buy you out.** The tax goes to everyone holding a plot.\n\n"
	if WebAppURL != "" {
		out += "**[🎮 Play the village](" + WebAppURL + ")**: walk your gnome, tend plots, no wallet pop-ups.\n\n"
	}
	out += boardImage() + "\n\n"
	out += "[How it works](" + base() + ":how) · ⬜ empty: claim for " + fmtGnot(MinPrice) + " · click any plot below\n\n"

	// Board as a markdown table.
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
			p := plots[y*Size+x]
			cell := "⬜"
			title := "empty"
			if p != nil {
				cell = p.Emoji
				title = fmtGnot(p.Price)
				if p.Label != "" {
					title = p.Label + " - " + title
				}
			}
			out += ufmt.Sprintf(" [%s](%s:plot/%d/%d \"%s\") |", cell, base(), x, y, title)
		}
		out += "\n"
	}

	// Stats.
	out += "\n## 📊 Tavern stats\n\n"
	out += ufmt.Sprintf("- Plots held: **%d / %d**\n", owned, NumPlots)
	out += "- Tax paid into the pool: **" + fmtGnot(totalTax) + "**\n"
	out += "- Claim fees paid to holders: **" + fmtGnot(totalFees) + "**\n"
	out += ufmt.Sprintf("- Buyouts: **%d** · Volume: **%s**\n", totalSales, fmtGnot(totalVolume))
	out += ufmt.Sprintf("- Tends: **%d** · Transactions: **%d**\n", totalTends, txCount)
	out += "- Dividend per plot so far: **" + fmtGnot(accPerPlot) + "**\n"
	out += ufmt.Sprintf("- Tax rate: **%s** of price per %d blocks (~1 day)\n", taxPct(), PeriodBlocks)
	out += ufmt.Sprintf("- Block: %d\n", h)

	out += "\n## 🏆 Top earners\n\n" + renderLeaders()

	out += "\n## 📜 Recent activity\n\n"
	if len(activity) == 0 {
		out += "_Nothing yet. Be the first to claim a plot._\n"
	}
	for _, line := range activity {
		out += "- " + line + "\n"
	}
	out += "\n[💸 Claim your dividends](" + txLink("Claim", "") + ") · [🔨 Collect tax now](" + txLink("Poke", "") + ")\n"
	return out
}

func renderLeaders() string {
	type row struct {
		addr string
		amt  int64
	}
	var rows []row
	earned.Iterate("", "", func(k string, v any) bool {
		rows = append(rows, row{k, v.(int64)})
		return false
	})
	// Add dividends not yet credited to current holders.
	for _, p := range plots {
		if p == nil {
			continue
		}
		pending := accPerPlot - p.DivSnapshot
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
	p := plots[i]
	args := ufmt.Sprintf("&x=%d&y=%d", x, y)
	out := ufmt.Sprintf("# Plot (%d, %d)\n\n[← Back to the board](%s)\n\n", x, y, base())

	if p == nil {
		price := SuggestedClaimPrice
		send := MinPrice + suggestedDeposit(price)
		out += "## ⬜ Empty\n\n"
		out += "Claim it for **" + fmtGnot(MinPrice) + "**. The fee is shared by everyone already holding a plot.\n\n"
		out += "You also send a tax deposit: at least " + taxPct() + " of your price (one day of tax).\n\n"
		out += "The link below fills in a price of **" + fmtGnot(price) + "** and sends **" + fmtGnot(send) +
			"** (fee + " + ufmt.Sprintf("%d", SuggestedDepositDays) + " days of tax). Change them in the form if you like. " +
			"Prices are in ugnot: 1 GNOT = 1000000.\n\n"
		out += "[🌱 Claim this plot](" + txLink("Buy", buyArgs(args, price, send)) + ")\n"
		return out
	}

	owed := owedTax(p, h)
	dep := p.Deposit - owed
	out += ufmt.Sprintf("## %s %s\n\n", p.Emoji, p.Label)
	out += "| | |\n|---|---|\n"
	out += "| Owner | " + p.Owner.String() + " |\n"
	out += "| Price | **" + fmtGnot(p.Price) + "** |\n"
	out += "| Tax per day | " + fmtGnot(PeriodTax(p.Price)) + " |\n"
	out += "| Deposit left | " + fmtGnot(dep) + " |\n"
	tmp := *p
	tmp.Deposit = dep
	out += ufmt.Sprintf("| Deposit lasts | ~%d blocks |\n", blocksLeft(&tmp))
	out += "| Paid for it | " + fmtGnot(p.PaidFor) + " |\n"
	out += "| Tax paid | " + fmtGnot(p.TaxPaid+owed) + " |\n"
	out += "| Unclaimed dividends | " + fmtGnot(accPerPlot-p.DivSnapshot) + " |\n"
	out += ufmt.Sprintf("| Times sold | %d |\n", p.Sales)
	out += ufmt.Sprintf("| Tended | %d times |\n", p.Tends)
	out += ufmt.Sprintf("| Held since block | %d |\n\n", p.Acquired)

	newPrice := p.Price * 3 / 2
	if newPrice > MaxPrice {
		newPrice = MaxPrice
	}
	send := p.Price + suggestedDeposit(newPrice)
	out += "### Buy it\n\nPay **" + fmtGnot(p.Price) + "** plus a tax deposit (at least " + taxPct() + " of your new price). " +
		"The owner gets the price and their deposit back.\n\n"
	out += "The link fills in a new price of **" + fmtGnot(newPrice) + "** and sends **" + fmtGnot(send) + "**. Change them in the form if you like.\n\n"
	out += "[💰 Buy this plot](" + txLink("Buy", buyArgs(args, newPrice, send)) + ")\n\n"
	out += "### Owner actions\n\n"
	out += "[🌿 Tend](" + txLink("Tend", args) + ") · " +
		"[🏷 Set price](" +txLink("SetPrice", args+ufmt.Sprintf("&newPrice=%d", p.Price)) + ") · " +
		"[➕ Top up deposit](" + txLink("TopUp", args+ufmt.Sprintf("&.send=%dugnot", suggestedDeposit(p.Price))) + ") · " +
		"[➖ Withdraw](" + txLink("Withdraw", args) + ") · " +
		"[🎨 Decorate](" + txLink("Decorate", args) + ") · " +
		"[🚪 Abandon](" + txLink("Abandon", args) + ")\n\n"
	out += "Emoji palette: " + strings.Join(Palette, " ") + "\n"
	return out
}

// WebAppURL is the playable web client. Empty hides the link.
const WebAppURL = "https://galaxygaming9999-hub.github.io/tavern-deeds/"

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
	out := "# How Tavern Deeds works\n\n[← Back to the board](" + base() + ")\n\n"
	out += "Tavern Deeds uses a **Harberger tax**, an idea from economics for keeping assets with whoever values them most.\n\n"
	out += "1. **Claim** an empty plot for " + fmtGnot(MinPrice) + ". That fee is split among everyone already holding a plot.\n"
	out += "2. **Name your price.** You can change it any time.\n"
	out += ufmt.Sprintf("3. **Pay tax** of %s of your price every %d blocks (~1 day), from a deposit you top up.\n",
		taxPct(), PeriodBlocks)
	out += "4. **Anyone can buy you out** at your price. You get the price plus your unused deposit back.\n"
	out += "5. **All tax goes to holders.** Every held plot earns an equal share. Claim it any time.\n"
	out += "6. **Run out of deposit and the plot is foreclosed**: it goes back to empty.\n\n"
	out += "Price high and you pay more tax. Price low and someone takes your plot. Find the balance.\n\n"
	out += "_Runs on the Gno.land testnet with test GNOT. It is a game, not an investment._\n"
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
