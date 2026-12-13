package lastcall

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1w0s6vs8mkurhphufhqt59u9rwwzg9qz94zm6tj/batchauction/v1"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves:
//
//	""               the tavern board: batch status, book, last clearings
//	"account/<addr>" balances and open orders of one account
//	"batch/<n>"      every fill of one clearing
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "account":
		return renderAccount(address(parts[1]))
	case len(parts) == 2 && parts[0] == "batch":
		n, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# 404\n\nbad batch number"
		}
		return renderBatch(n)
	}
	return "# 404\n\n[Back to the tavern](" + webPath("") + ")"
}

func renderHome() string {
	var sb strings.Builder
	h := runtime.ChainHeight()

	sb.WriteString("# 🍺 LastCall\n\n")
	sb.WriteString("**The tavern's batch auction for ALE / GNOT.** Orders gather for ")
	sb.WriteString(ufmt.Sprintf("%d blocks. At last call, every matching order trades at **one fair price** ", BatchBlocks))
	sb.WriteString("for everyone, so being first in the block buys you nothing.\n\n")

	// Status
	sb.WriteString("## 🔔 Batch status\n\n")
	if h < closeAt {
		sb.WriteString(ufmt.Sprintf("Batch **#%d** is open. Last call at block **%d** (now %d, %d to go).\n\n",
			batchNo, closeAt, h, closeAt-h))
	} else {
		sb.WriteString(ufmt.Sprintf("Batch **#%d** closed at block %d. The next transaction settles it, or [ring the bell](%s).\n\n",
			batchNo, closeAt, txLink("Settle", "")))
	}
	ip, iv := Indicative()
	if iv > 0 {
		sb.WriteString(ufmt.Sprintf("**If last call were now:** %d ALE would trade at **%d ugnot** each.\n\n", iv, ip))
	} else {
		sb.WriteString("**If last call were now:** nothing would trade; bids and asks do not cross yet.\n\n")
	}
	if lastPrice > 0 {
		sb.WriteString(ufmt.Sprintf("Last clearing price: **%d ugnot / ALE**.\n\n", lastPrice))
	}

	// Book
	sb.WriteString("## 📜 The book\n\n")
	bids, asks := ladder()
	if len(bids) == 0 && len(asks) == 0 {
		sb.WriteString("The book is empty. Be the first: grab ALE from the faucet and place an order.\n\n")
	} else {
		sb.WriteString("| Bids (ALE) | Price (ugnot) | Asks (ALE) |\n|---:|:---:|:---|\n")
		for _, lv := range mergeLadder(bids, asks) {
			sb.WriteString(ufmt.Sprintf("| %s | %d | %s |\n", qtyCell(lv.bid), lv.price, qtyCell(lv.ask)))
		}
		sb.WriteString(ufmt.Sprintf("\n%d open orders.\n\n", book.Size()))
	}

	// History
	sb.WriteString("## 🧾 Recent last calls\n\n")
	if len(history) == 0 {
		sb.WriteString("No batch has closed with orders in it yet.\n\n")
	} else {
		sb.WriteString("| Batch | Block | Price | Volume | Orders in batch |\n|---:|---:|---:|---:|---:|\n")
		for i := len(history) - 1; i >= 0 && i >= len(history)-10; i-- {
			c := history[i]
			price := "no cross"
			if c.Volume > 0 {
				price = strconv.FormatInt(c.Price, 10)
			}
			sb.WriteString(ufmt.Sprintf("| [#%d](%s) | %d | %s | %d | %d |\n",
				c.Batch, webPath("batch/"+strconv.FormatInt(c.Batch, 10)), c.Height, price, c.Volume, c.Orders))
		}
		sb.WriteString("\n")
	}

	// Solvency
	lg, la := Liabilities()
	hg, ha := Holdings()
	sb.WriteString("## 🔍 Proof of solvency\n\n")
	sb.WriteString("Computed live from the ledger on every page view.\n\n")
	sb.WriteString("| | Owed to drinkers | Held by the tavern | |\n|---|---:|---:|---|\n")
	sb.WriteString(ufmt.Sprintf("| ugnot | %d | %d | %s |\n", lg, hg, okMark(hg >= lg)))
	sb.WriteString(ufmt.Sprintf("| ALE | %d | %d | %s |\n\n", la, ha, okMark(ha >= la)))

	// Actions
	sb.WriteString("## 🍻 Pull up a stool\n\n")
	sb.WriteString("1. [Claim " + strconv.FormatInt(FaucetAmount, 10) + " ALE from the tap](" + txLink("Faucet", "") + "), once every " + strconv.FormatInt(FaucetCooldown, 10) + " blocks\n")
	sb.WriteString("2. [Deposit GNOT](" + txLink("DepositGnot", "") + "): attach ugnot with the call (`-send 1000000ugnot`)\n")
	sb.WriteString("3. [Place a buy](" + txLink("PlaceBuy", "&price=&qty=") + ") or [place a sell](" + txLink("PlaceSell", "&price=&qty=") + "); price is in ugnot per ALE\n")
	sb.WriteString("4. [Cancel an order](" + txLink("Cancel", "&id=") + ") any time before last call\n")
	sb.WriteString("5. [Withdraw GNOT](" + txLink("WithdrawGnot", "&amount=") + "), [withdraw ALE](" + txLink("WithdrawAle", "&amount=") + ") to your wallet, or [deposit wallet ALE](" + txLink("DepositAle", "&amount=") + ")\n\n")
	sb.WriteString("See your balances and orders at `" + webPath("account/<your g1 address>") + "`.\n\n")

	// Why
	sb.WriteString("## 🧙 Why a batch auction?\n\n")
	sb.WriteString("In a continuous order book, whoever lands first wins: a bot that sees your order can jump ahead of it, ")
	sb.WriteString("and block producers can reorder trades for profit. LastCall removes the race:\n\n")
	sb.WriteString("- **One price per batch.** Every fill in a batch executes at the same uniform clearing price, the one that trades the most volume.\n")
	sb.WriteString("- **Order inside a batch is irrelevant.** Price never depends on arrival order. Time only breaks exact rounding ties at the marginal price.\n")
	sb.WriteString("- **You never pay more than your limit.** Buyers lock funds at their limit and get the difference back at the clearing price.\n")
	sb.WriteString("- **No keeper, no admin.** The first transaction after last call settles the batch. There is no owner key and no fee.\n\n")
	sb.WriteString("Rules: maximise volume, then minimise the buy/sell imbalance, then stay closest to the last price. ")
	sb.WriteString("The marginal price level is shared pro rata. The engine is the reusable pure package `gno.land/p/g1w0s6vs8mkurhphufhqt59u9rwwzg9qz94zm6tj/batchauction/v1`.\n")
	return sb.String()
}

func renderAccount(addr address) string {
	var sb strings.Builder
	sb.WriteString("# 🍺 Tab for " + addr.String() + "\n\n")
	sb.WriteString(ufmt.Sprintf("| | Free | Locked in orders |\n|---|---:|---:|\n"))
	var lockedG, lockedA int64
	var mine []*restingOrder
	book.Iterate("", "", func(_ string, v any) bool {
		o := v.(*restingOrder)
		if o.Owner == addr {
			mine = append(mine, o)
			if o.Side == batchauction.Buy {
				lockedG += o.Qty * o.Price
			} else {
				lockedA += o.Qty
			}
		}
		return false
	})
	sb.WriteString(ufmt.Sprintf("| ugnot | %d | %d |\n| ALE | %d | %d |\n\n", FreeGnot(addr), lockedG, FreeAle(addr), lockedA))
	sb.WriteString(ufmt.Sprintf("Wallet ALE (outside the exchange): %d\n\n", Token.BalanceOf(addr)))
	sb.WriteString("## Open orders\n\n")
	if len(mine) == 0 {
		sb.WriteString("None.\n\n")
	} else {
		sb.WriteString("| Id | Side | Price | Open | Filled | Placed at block |\n|---:|---|---:|---:|---:|---:|\n")
		for _, o := range mine {
			sb.WriteString(ufmt.Sprintf("| %d | %s | %d | %d | %d | %d |\n",
				o.ID, o.Side.String(), o.Price, o.Qty, o.Original-o.Qty, o.Placed))
		}
		sb.WriteString("\n")
	}
	sb.WriteString("[Back to the tavern](" + webPath("") + ")\n")
	return sb.String()
}

func renderBatch(n int64) string {
	for _, c := range history {
		if c.Batch != n {
			continue
		}
		var sb strings.Builder
		sb.WriteString(ufmt.Sprintf("# 🧾 Last call #%d\n\nClosed at block %d with %d orders in the book.\n\n", c.Batch, c.Height, c.Orders))
		if c.Volume == 0 {
			sb.WriteString("Bids and asks did not cross; nothing traded.\n\n")
		} else {
			sb.WriteString(ufmt.Sprintf("**%d ALE traded at %d ugnot each.** Every fill below used that price.\n\n", c.Volume, c.Price))
			sb.WriteString("| Order | Account | Side | Limit | Filled |\n|---:|---|---|---:|---:|\n")
			for _, f := range c.Fills {
				sb.WriteString(ufmt.Sprintf("| %d | [%s](%s) | %s | %d | %d |\n",
					f.OrderID, short(f.Owner), webPath("account/"+f.Owner.String()), f.Side.String(), f.Limit, f.Qty))
			}
			sb.WriteString("\n")
		}
		sb.WriteString("[Back to the tavern](" + webPath("") + ")\n")
		return sb.String()
	}
	return ufmt.Sprintf("# 404\n\nBatch %d is not in the recent history.\n\n[Back to the tavern](%s)\n", n, webPath(""))
}

type level struct {
	price    int64
	bid, ask int64
}

// ladder aggregates open quantity per price on each side.
func ladder() (bids, asks map[int64]int64) {
	bids, asks = map[int64]int64{}, map[int64]int64{}
	book.Iterate("", "", func(_ string, v any) bool {
		o := v.(*restingOrder)
		if o.Side == batchauction.Buy {
			bids[o.Price] += o.Qty
		} else {
			asks[o.Price] += o.Qty
		}
		return false
	})
	return
}

// mergeLadder returns price levels from highest to lowest.
func mergeLadder(bids, asks map[int64]int64) []level {
	seen := map[int64]bool{}
	var prices []int64
	for p := range bids {
		if !seen[p] {
			seen[p] = true
			prices = append(prices, p)
		}
	}
	for p := range asks {
		if !seen[p] {
			seen[p] = true
			prices = append(prices, p)
		}
	}
	// insertion sort, descending; the book is capped at MaxOpenOrders levels
	for i := 1; i < len(prices); i++ {
		for j := i; j > 0 && prices[j] > prices[j-1]; j-- {
			prices[j], prices[j-1] = prices[j-1], prices[j]
		}
	}
	out := make([]level, len(prices))
	for i, p := range prices {
		out[i] = level{price: p, bid: bids[p], ask: asks[p]}
	}
	return out
}

func okMark(ok bool) string {
	if ok {
		return "✅ solvent"
	}
	return "❌ SHORTFALL"
}

func qtyCell(q int64) string {
	if q == 0 {
		return ""
	}
	return strconv.FormatInt(q, 10)
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// webPath turns a render path into a gnoweb link for this realm.
func webPath(sub string) string {
	p := strings.TrimPrefix(realmPath, "gno.land")
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

func txLink(fn, args string) string {
	return strings.TrimPrefix(realmPath, "gno.land") + "$help&func=" + fn + args
}
