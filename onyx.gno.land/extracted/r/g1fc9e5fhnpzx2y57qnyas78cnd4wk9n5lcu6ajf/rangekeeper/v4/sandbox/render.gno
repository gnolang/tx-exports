package sandbox

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"

	rm "gno.land/p/g1fc9e5fhnpzx2y57qnyas78cnd4wk9n5lcu6ajf/rangemath"
	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/g1fc9e5fhnpzx2y57qnyas78cnd4wk9n5lcu6ajf/rangekeeper/v4"
	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/position"
)

// Rules filled in for a demo deposit: a new range two tick spacings wide
// (about 4% in this pool), a one-minute wait, 1.5% slippage and a 0.1%
// keeper tip.
const demoRules = "&spreadBps=200&waitMinutes=1&slippageBps=150&tipBps=10&restake=false"

var (
	selfPath   string  // this realm's package path
	selfAddr   address // this realm's address, which holds the demo tokens
	keeperPath string  // Range Keeper's package path: this realm sits under it
	publisher  address // the namespace in the path: only it could publish here
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	selfAddr = cur.Address()
	if parts := strings.Split(selfPath, "/"); len(parts) > 2 {
		publisher = address(parts[2])
	}
	// The sandbox lives at <range keeper path>/sandbox, or under a version
	// below that (/sandbox/v2) if a path had to be published again.
	keeperPath = selfPath
	if i := strings.Index(selfPath, "/sandbox"); i > 0 {
		keeperPath = selfPath[:i]
	}
}

// Render serves the sandbox's pages on gnoweb.
func Render(path string) string {
	if strings.HasPrefix(path, "position/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "position/"), 10, 64)
		if err == nil {
			return renderPosition(id)
		}
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Try Range Keeper\n\n")
	b.WriteString("[Range Keeper](" + web(keeperPath) + ") keeps GnoSwap positions earning: when the price leaves a position's range and stays out, ")
	b.WriteString("a keeper moves the range back around the price. This sandbox on the Onyx testnet gives you a demo position and can push the price out of its range, ")
	b.WriteString("so you can watch a whole move in about five minutes instead of waiting for the market.\n\n")
	if retired {
		b.WriteString("> [!WARNING]\n> This sandbox is retired. [Range Keeper's home page](" + web(keeperPath) + ") links the current one.\n\n")
	}
	b.WriteString("> [!NOTE]\n> You need a gno.land wallet on Onyx (Adena, or gnokey) and up to about 6 test GNOT: the four steps cost that in gas and storage. The Onyx faucet gives 50. Each step is one transaction.\n\n")

	b.WriteString("### 1. Get a demo position\n\n")
	b.WriteString("Up to 1 GNOT plus a few GNS of liquidity in the demo pool, on a range about 4% wide around the price. The sandbox pays for it and it is yours. One per address per day.\n\n")
	b.WriteString("<gno-button href=\"" + web(selfPath) + "$help&func=GetPosition\" label=\"Get a demo position\" />\n\n")
	b.WriteString("On the page that opens, sign `GetPosition` with your wallet, or copy its gnokey command. Then come back and find your position under **Demo positions** below: its page walks you through depositing it, pushing the price out and watching it move back.\n\n")

	b.WriteString("## Demo positions\n\n")
	if len(gifts) == 0 {
		b.WriteString("None yet.\n\n")
	} else {
		b.WriteString("| Position | Owner | Given | Now |\n| --- | --- | --- | --- |\n")
		for i := len(gifts) - 1; i >= 0; i-- {
			g := gifts[i]
			b.WriteString(ufmt.Sprintf("| [#%d](%s) | `%s` | %s | %s |\n",
				g.ID, web(selfPath)+":position/"+strconv.FormatUint(g.ID, 10),
				shortAddr(g.Owner), fmtTime(g.Time), whereNow(g.ID)))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Demo pool\n\n")
	self := selfAddr
	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| Pool | GNOT/GNS, 1% fee: a GnoSwap pool we opened on Onyx for this demo, and added its liquidity |\n")
	b.WriteString(ufmt.Sprintf("| Price now | %s GNS per GNOT (tick %d) |\n", priceAt(spotTick()), spotTick()))
	b.WriteString(ufmt.Sprintf("| Deep liquidity | %s to %s GNS per GNOT |\n", priceAt(13000), priceAt(15000)))
	b.WriteString(ufmt.Sprintf("| Sandbox holds | %s and %s |\n\n",
		fmtAmount(balanceOf(token0, self), "GNOT"), fmtAmount(balanceOf(token1, self), "GNS")))

	b.WriteString("## Latest pushes\n\n")
	if len(pushes) == 0 {
		b.WriteString("None yet.\n\n")
	}
	for i := len(pushes) - 1; i >= 0; i-- {
		p := pushes[i]
		sold := fmtAmount(p.Sold, "GNS")
		if p.Sell0 {
			sold = fmtAmount(p.Sold, "GNOT")
		}
		b.WriteString(ufmt.Sprintf("- %s: [#%d](%s), price from %s to %s GNS per GNOT (sold %s), by `%s`\n",
			fmtTime(p.Time), p.ID, web(keeperPath)+":position/"+strconv.FormatUint(p.ID, 10),
			priceAt(p.From), priceAt(p.To), sold, shortAddr(p.By)))
	}
	b.WriteString("\nThe sandbox only gives out positions and moves the demo pool's price. Anyone can trade in the demo pool, and a push moves its price for everyone in it. Range Keeper does not call the sandbox or trust it: a move after a push passes the same oracle checks as any other.\n")
	return b.String()
}

func renderPosition(id uint64) string {
	idStr := strconv.FormatUint(id, 10)
	tid := grc721.TokenID(idStr)
	var b strings.Builder
	b.WriteString("# Demo position #" + idStr + "\n\n[Back to the sandbox](" + web(selfPath) + ")\n\n")

	owner, err := gnft.OwnerOf(tid)
	if err != nil {
		b.WriteString("There is no GnoSwap position #" + idStr + ".\n")
		return b.String()
	}
	if key, err := position.GetPositionPoolKey(id); err != nil || key != poolKey {
		b.WriteString("This position is not in the demo pool, so the sandbox cannot push its price. Range Keeper looks after it all the same: [see it there](" + web(keeperPath) + ":position/" + idStr + ").\n")
		return b.String()
	}
	lower, upper, _ := position.GetPositionTicks(id)
	spot := spotTick()
	b.WriteString(ufmt.Sprintf("Range **%s to %s** GNS per GNOT. Price now **%s** (%s the range).\n\n",
		priceAt(lower), priceAt(upper), priceAt(spot), sideWords(rm.SideOf(spot, lower, upper))))

	if owner != rangekeeper.Address() {
		approved, _ := gnft.GetApproved(tid)
		b.WriteString("Held by `" + owner.String() + "`. Two steps put it under Range Keeper's care:\n\n")
		b.WriteString("### 2. Let Range Keeper hold it\n\n")
		if approved == rangekeeper.Address() {
			b.WriteString("Done: Range Keeper is approved for this position.\n\n")
		} else {
			b.WriteString("One call on GnoSwap's NFT realm, already filled in. Only the owner can sign it.\n\n")
			b.WriteString("<gno-button href=\"/r/gnoswap/gnft$help&func=Approve&approved=" + rangekeeper.Address().String() + "&tid=" + idStr + "\" label=\"Approve Range Keeper for #" + idStr + "\" />\n\n")
		}
		b.WriteString("### 3. Deposit it\n\n")
		b.WriteString("Filled in with quick demo rules: a new range about 4% wide, a one-minute wait, 1.5% slippage and a 0.1% keeper tip.\n\n")
		b.WriteString("<gno-button href=\"" + web(keeperPath) + "$help&func=Deposit&positionId=" + idStr + demoRules + "\" label=\"Deposit #" + idStr + " in Range Keeper\" />\n\n")
		b.WriteString("Then come back to this page.\n")
		return b.String()
	}

	status := rangekeeper.Status(id)
	b.WriteString("> [!NOTE]\n> **Range Keeper holds it:** " + status + ".\n\n")
	if n := rangekeeper.MoveCount(id); n > 0 {
		times := "once"
		if n > 1 {
			times = strconv.Itoa(n) + " times"
		}
		b.WriteString("### Moved back\n\n")
		b.WriteString("Range Keeper has moved it " + times + ". The latest: " + rangekeeper.LastMove(id) + ".\n\n")
	}
	if rm.SideOf(spot, lower, upper) == rm.Inside {
		if rangekeeper.MoveCount(id) > 0 {
			b.WriteString("### 4. Push it out again\n\n")
		} else {
			b.WriteString("### 4. Push the price out of its range\n\n")
		}
		b.WriteString("The sandbox sells some of its own tokens in the demo pool, just enough to move the price past one edge of this range.\n\n")
		b.WriteString("<gno-form exec=\"PushPrice\">\n  <gno-input name=\"positionId\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" />\n</gno-form>\n\n")
	} else {
		b.WriteString("### 5. Watch it move back\n\n")
		b.WriteString("Once the price has stayed out for the owner's wait (one minute with the demo rules) and has calmed down, ")
		b.WriteString("Range Keeper's checks pass and any keeper may move it. Our keeper bot looks every minute, or you can be the keeper and earn the tip: ")
		b.WriteString("[Rebalance it on its page](" + web(keeperPath) + ":position/" + idStr + ").\n\n")
	}
	b.WriteString("Its full history is on [Range Keeper's page for #" + idStr + "](" + web(keeperPath) + ":position/" + idStr + "). ")
	b.WriteString("When you are done, the owner can withdraw it there at any time.\n")
	return b.String()
}

// whereNow says in a few words where a demo position is.
func whereNow(id uint64) string {
	owner, err := gnft.OwnerOf(grc721.TokenID(strconv.FormatUint(id, 10)))
	if err != nil {
		return "gone"
	}
	if owner == rangekeeper.Address() {
		return "with Range Keeper: " + rangekeeper.Status(id)
	}
	return "in its owner's wallet"
}

func web(pkgPath string) string {
	return strings.TrimPrefix(pkgPath, "gno.land")
}

// priceAt prints the demo pool's price at a tick in GNS per GNOT. Both tokens
// count in millionths, so the price is 1.0001^tick.
func priceAt(tick int32) string {
	return trimDecimals(rm.PriceAtTick(tick, 8, 0), 4)
}

func fmtAmount(amount int64, symbol string) string {
	if amount < 0 {
		amount = 0
	}
	return trimDecimals(rm.FormatFixed(u256.NewUintFromInt64(amount), 6), 4) + " " + symbol
}

func symbolOf(tokenKey string) string {
	if tokenKey == token0 {
		return "GNOT"
	}
	return "GNS"
}

func sideWords(s rm.Side) string {
	switch s {
	case rm.Below:
		return "below"
	case rm.Above:
		return "above"
	}
	return "inside"
}

func trimDecimals(s string, keep int) string {
	dot := strings.Index(s, ".")
	if dot < 0 || len(s)-dot-1 <= keep {
		return s
	}
	s = strings.TrimRight(s[:dot+1+keep], "0")
	return strings.TrimSuffix(s, ".")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + "..." + s[len(s)-4:]
}

func fmtTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("Jan 2, 15:04 UTC")
}

// inWords prints a wait as "5 h 3 min" or "12 min".
func inWords(secs int64) string {
	mins := (secs + 59) / 60
	if mins < 60 {
		return ufmt.Sprintf("%d min", mins)
	}
	return ufmt.Sprintf("%d h %d min", mins/60, mins%60)
}

func chainHeight() int64 {
	return runtime.ChainHeight()
}
