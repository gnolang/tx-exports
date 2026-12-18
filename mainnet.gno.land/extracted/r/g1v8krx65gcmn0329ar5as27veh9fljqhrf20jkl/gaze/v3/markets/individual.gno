package markets

import (
	"strconv"
	"strings"
	"time"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pmrouter"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
)

func individualLink(raw string) string {
	path := "individual"
	if raw != "" {
		path += "/" + raw
	}
	return link("Individual orders and escrow", marketsPath(path)) + "\n\n"
}

func individualMarketLink(id string) string {
	return "- " + link("Individual limit orders", marketsPath("fifo/"+id)) + "\n"
}

func individualMarket(m pamm.MarketView) string {
	var b strings.Builder
	b.WriteString(link("Back to market", marketsPath(m.Id)) + "\n\n# Individual orders: " + plainText(m.Description, 160) + "\n\n" + individualLink(""))
	if m.Collateral != "ugnot" || !pmrouter.IsRegistered(m.Id) {
		return b.String() + "This market is not registered for individual ugnot orders.\n"
	}
	if !pamm.TradingOpen(m.Id) {
		return b.String() + "Trading has ended. Check your orders to recover escrow and claim fills.\n"
	}
	b.WriteString(formNotice + "\nEnter both positive totals: `collateralIn` (ugnot) divided by `sharesIn` (raw shares) sets the limit price. For unified fills, bid at least 0.0001 GNOT per share or ask at most 0.9999. A bid escrows exactly `-send <collateralIn>ugnot`. An ask escrows wallet shares and sends no coins. An Adena review leaves `to` empty, so the signing account owns the order; in a native form, enter your own address as `to`. Choose whether to accept partial fills and set a future Unix-seconds deadline no later than market close (" + strconv.FormatInt(m.Close, 10) + "). Expiry stops fills; cancel separately to return escrow.\n\n")
	for _, yes := range []bool{true, false} {
		for _, bid := range []bool{true, false} {
			label := orderLabel(yes, bid)
			b.WriteString("- " + actionForm("Place "+label, "pmrouter", "MakeOrder", m.Id, sideParam(yes)+"&isBuy="+strconv.FormatBool(bid)) + "\n")
		}
	}
	b.WriteString("\n## Individual book\n\nUp to ten active orders per side in price and time order, subject to a scan limit. Pooled levels are separate. The ratio is the original price, not remaining size or a quote.\n")
	for _, yes := range []bool{true, false} {
		for _, bid := range []bool{true, false} {
			b.WriteString("\n### " + orderLabel(yes, bid) + "\n\n")
			orders, next := pmrouter.GetActiveOrdersPage(m.Id, yes, bid, "", pageSize)
			for _, o := range orders {
				b.WriteString("- " + orderTerms(o) + " · " + orderEscrow(o) + " · `" + o.Hash + "`\n")
			}
			if len(orders) == 0 {
				b.WriteString("No orders returned.\n")
			}
			if next != "" {
				b.WriteString("\nAdditional entries not scanned.\n")
			}
			if pmrouter.GetListedOrderCount(m.Id, yes, bid) > router.MaxUnifiedOrderScan {
				b.WriteString("\n" + actionForm("Prune expired listings", "pmrouter", "PruneExpiredOrders", m.Id,
					sideParam(yes)+"&isBuy="+strconv.FormatBool(bid)) + ". No send. This clears expired listings, not escrow. Leave the cursor blank to start at the best price.\n")
			}
		}
	}
	return b.String()
}

func orderLabel(yes, bid bool) string {
	if bid {
		return sideName(yes) + " bid"
	}
	return sideName(yes) + " ask"
}

func orderTerms(o pmrouter.Order) string {
	fill := "all or none"
	if o.PartialFill {
		fill = "partial fills allowed"
	}
	return o.Collateral.String() + " ugnot / " + o.Shares.String() + " raw shares · " + fill + " · deadline " + closeTime(o.Deadline)
}

func orderEscrow(o pmrouter.Order) string {
	if o.IsBuy {
		return "Escrow: " + o.EscrowCollateral.String() + " ugnot"
	}
	return "Escrow: " + o.EscrowShares.String() + " raw shares"
}

func individualOrders(path string) string {
	var b strings.Builder
	b.WriteString(link("Back to Gaze markets", webRoot+"markets") + "\n\n# Individual orders and escrow\n\n")
	if path == "" {
		return b.String() + accountPrompt("individual")
	}
	raw, suffix, paged := strings.Cut(path, "/")
	if !validAccount(raw) {
		return b.String() + "Invalid public address.\n\n" + accountPrompt("individual")
	}
	account := address(raw)
	base := marketsPath("individual/" + raw)
	total := pmrouter.GetUserOrderCount(account)
	offset := 0
	if paged {
		n, ok := pageOffset(suffix, total)
		if !ok {
			return b.String() + "Invalid orders page. " + link("First orders page", base) + "\n"
		}
		offset = n
	}
	b.WriteString(accountContext(account) + "\n" + link("Back to portfolio", marketsPath("portfolio/"+raw)) + "\n\n")
	b.WriteString("Ten orders per page, newest first, including inactive orders. New orders may shift page boundaries. Escrow and unclaimed fills are separate from wallet balances.\n\n")
	if total == 0 {
		return b.String() + "No individual orders found.\n"
	}
	b.WriteString(formNotice + "\n")
	for _, o := range pmrouter.GetUserOrders(account, offset, pageSize) {
		renderIndividualOrder(&b, o)
	}
	if paged {
		b.WriteString(link("First orders page", base) + "\n\n")
	}
	if total-offset > pageSize {
		b.WriteString(link("Older orders", base+"/"+strconv.Itoa(offset+pageSize)) + "\n")
	}
	return b.String()
}

func orderAction(label, function string, o pmrouter.Order) string {
	route := "pmrouter/" + function + "/" + o.MarketId + "/" + strconv.Itoa(o.Index) + "/" + o.Hash
	manual := webRoot + "pmrouter$help&func=" + function + "&orderHash=" + o.Hash
	if function == "ReplaceOrder" {
		escrow := o.EscrowShares
		if o.IsBuy {
			escrow = o.EscrowCollateral
		}
		route += "/" + escrow.String()
		manual += "&expectedEscrow=" + escrow.String()
	}
	return walletChoice(label, route, manual)
}

func renderIndividualOrder(b *strings.Builder, o pmrouter.Order) {
	m := pamm.MarketInfo(o.MarketId)
	active := pmrouter.IsOrderActive(o.Hash)
	state := "Inactive"
	switch {
	case active:
		state = "Active"
	case o.SharesFilled.Eq(o.Shares):
		state = "Filled"
	case o.Active && time.Now().Unix() > o.Deadline:
		state = "Expired"
	case o.Active:
		state = "Market closed"
	}
	b.WriteString("### " + orderLabel(o.IsYes, o.IsBuy) + " · " + state + "\n\n")
	b.WriteString(link(plainText(m.Description, 160), marketsPath(m.Id)) + " — " + status(m) + "\n\n")
	b.WriteString("- Order: `" + o.Hash + "`\n- " + orderTerms(o) + "\n- " + orderEscrow(o) + "\n")
	b.WriteString("- Filled: " + o.SharesFilled.String() + " raw shares for " + o.CollateralFilled.String() + " ugnot\n")
	b.WriteString("- Unclaimed: " + o.ClaimableShares.String() + " raw shares and " + o.ClaimableColl.String() + " ugnot\n")
	if !o.EscrowShares.IsZero() || !o.EscrowCollateral.IsZero() {
		b.WriteString("- " + orderAction("Cancel and recover escrow", "CancelOrder", o) + ". No send. Claim fills separately.\n")
		if active {
			b.WriteString("- " + orderAction("Replace order", "ReplaceOrder", o) + ": enter new totals excluding prior fills, a future expiry and a partial-fill choice. If escrow changes, refresh and review again. Replacement loses queue priority. Claim old fills under this hash. ")
			if o.IsBuy {
				b.WriteString("Send only the positive increase over current ugnot escrow; a decrease is refunded. Recheck after any fill.\n")
			} else {
				b.WriteString("Additional shares come from your wallet; excess shares return to it. No send.\n")
			}
		}
	}
	if !o.ClaimableShares.IsZero() || !o.ClaimableColl.IsZero() {
		b.WriteString("- " + orderAction("Claim fills", "ClaimProceeds", o) + ". No send. Remaining escrow stays on the order.\n")
	}
	b.WriteString("\n")
}
