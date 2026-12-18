package markets

import (
	"strconv"
	"strings"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/orderbook"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

const pooledNotice = "Bids and asks deposit into shared price levels. Fills are proportional to each provider's position, not individually queued orders. This page does not place individual resting orders.\n"

func limitMarket(m pamm.MarketView) string {
	var b strings.Builder
	b.WriteString(link("Back to market", marketsPath(m.Id)) + "\n\n# Pooled limit trading: " + plainText(m.Description, 160) + "\n\n")
	b.WriteString(pooledNotice + "\n" + link("Look up your pooled positions", marketsPath("orders")) + "\n\n")
	if m.Collateral != "ugnot" {
		return b.String() + "Placement is not offered for markets with collateral other than ugnot.\n"
	}
	if !pamm.TradingOpen(m.Id) {
		return b.String() + "This market is no longer trading. Existing positions may still have inventory to withdraw or fills to claim.\n"
	}
	b.WriteString("## Place a pooled bid or ask\n\n" + formNotice + "\n")
	b.WriteString("Enter a price between 1 and 9,999 basis points. A bid uses positive `collateralIn` in ugnot; set `-send <collateralIn>ugnot` in the generated command. An ask uses positive `sharesIn` in raw wallet shares and sends no coins. Use your own address to retain the position. Placement does not guarantee a fill.\n\n")
	for _, isYes := range []bool{true, false} {
		b.WriteString("- " + actionForm("Place "+sideName(isYes)+" bid", "orderbook", "CreateBidPool", m.Id, "&buyYes="+strconv.FormatBool(isYes)) + "\n")
		b.WriteString("- " + actionForm("Place "+sideName(isYes)+" ask", "orderbook", "DepositShares", m.Id, sideParam(isYes)) + "\n")
	}
	return b.String()
}

func makerPositions(path string) string {
	var b strings.Builder
	b.WriteString(link("Back to Gaze markets", webRoot+"markets") + "\n\n# Pooled limit positions\n\n" + pooledNotice + "\n")
	if path == "" {
		return b.String() + accountPrompt("orders")
	}
	raw, after, paged := strings.Cut(path, "/")
	if !validAccount(raw) {
		return b.String() + "Invalid public address.\n\n" + accountPrompt("orders")
	}
	base := marketsPath("orders/" + raw)
	if paged && !(len(after) == 65 && (after[0] == 'A' || after[0] == 'B') && isMarketID(after[1:])) {
		return b.String() + "Invalid position cursor. " + link("First positions page", base) + "\n"
	}
	account := address(raw)
	b.WriteString(accountContext(account) + "\n" + link("Back to portfolio", marketsPath("portfolio/"+raw)) + "\n\n")
	b.WriteString("Up to ten position entries per page. Includes positions after trading closes or after their inventory fills. Pages are current reads, not a pinned snapshot.\n\n")
	page := orderbook.PositionsPageOf(account, after, pageSize)
	if len(page.Positions) == 0 {
		b.WriteString("No pooled positions were returned on this page.\n\n")
	} else {
		b.WriteString(formNotice + " All management actions here send no collateral.\n\n")
		for _, pos := range page.Positions {
			renderMakerPosition(&b, pos)
		}
	}
	if paged {
		b.WriteString(link("First positions page", base) + "\n\n")
	}
	if page.HasMore {
		b.WriteString(link("Next positions", base+"/"+page.NextCursor) + "\n")
	}
	return b.String()
}

func renderMakerPosition(b *strings.Builder, pos orderbook.UserAskView) {
	m := pamm.MarketInfo(pos.MarketId)
	kind, remainingUnit, claimUnit := "ask", "raw shares", "ugnot"
	withdraw, replace, claim, exit := "WithdrawFromPool", "MigrateAskPosition", "ClaimProceeds", "ExitDepletedAskPool"
	if pos.IsBid {
		kind, remainingUnit, claimUnit = "bid", "ugnot", "raw shares"
		withdraw, replace, claim, exit = "WithdrawFromBidPool", "MigrateBidPosition", "ClaimBidShares", "ExitDepletedBidPool"
	}
	price := strconv.FormatInt(pos.PriceBps, 10)
	b.WriteString("### " + sideName(pos.IsYes) + " " + kind + " at " + price + " bps\n\n")
	b.WriteString(link(plainText(m.Description, 160), marketsPath(m.Id)) + " — " + status(m) + "\n\n")
	b.WriteString("- Remaining to withdraw: " + pos.Withdrawable.String() + " " + remainingUnit + "; fills to claim: " + pos.Pending.String() + " " + claimUnit + ".\n")
	context := sideParam(pos.IsYes)
	level := context + "&priceBps=" + price
	if !pos.Withdrawable.IsZero() {
		b.WriteString("- " + actionForm("Withdraw unfilled inventory (cancel)", "orderbook", withdraw, m.Id, level) + ": enter zero to withdraw all whole units. Also pays accrued fills.\n")
		if m.Collateral == "ugnot" && pamm.TradingOpen(m.Id) {
			b.WriteString("- " + actionForm("Move inventory to a different price (replace)", "orderbook", replace, m.Id, context+"&oldPriceBps="+price) + ": choose a new price from 1 to 9,999 bps and amount to migrate. Also pays accrued fills.\n")
		}
	} else if !pos.Pending.IsZero() || !pos.Scaled.IsZero() {
		b.WriteString("- " + actionForm("Exit depleted position", "orderbook", exit, m.Id, level) + " closes a position with no whole inventory left and pays any accrued fills.\n")
	}
	if !pos.Pending.IsZero() {
		b.WriteString("- " + actionForm("Claim filled proceeds", "orderbook", claim, m.Id, level) + " collects fills without withdrawing inventory.\n")
	}
	if pos.Withdrawable.IsZero() && pos.Pending.IsZero() && pos.Scaled.IsZero() {
		b.WriteString("- No whole inventory or payout shown for this entry.\n")
	}
	b.WriteString("\n")
}
