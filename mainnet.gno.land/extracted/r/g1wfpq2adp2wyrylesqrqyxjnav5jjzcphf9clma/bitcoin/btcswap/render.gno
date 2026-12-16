package btcswap

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcrelay"
)

// Render shows the order book ("") or one order ("order/<id>").
func Render(path string) string {
	if strings.HasPrefix(path, "order/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "order/"), 10, 64)
		if err != nil {
			return "# Not found\n"
		}
		return renderOrder(id)
	}
	return renderBook()
}

func renderBook() string {
	tip, _ := btcrelay.Tip()
	var b strings.Builder
	b.WriteString("# Realm Tap — GNOT for bitcoin, no middleman\n\n")
	b.WriteString("Sellers lock GNOT here. Buyers pay bitcoin straight to the seller's address. ")
	b.WriteString("This realm checks the Bitcoin payment itself, against Bitcoin headers verified on Gno.land, ")
	b.WriteString("and releases the GNOT. No custodian, no bridge, no oracle.\n\n")
	b.WriteString(ufmt.Sprintf("Network: **%s**. Bitcoin tip seen by the relay: **%d**. Payments need **%d** confirmations.\n\n",
		btcrelay.Network(), tip, rules().minConf))
	if realBitcoin() {
		b.WriteString("> [!WARNING] Real bitcoin\n")
		b.WriteString(ufmt.Sprintf("> A payment can't be undone or refunded, and this code has had no outside audit. An order may ask for at most %d sats.\n\n", uint64(MaxPriceSats)))
	}
	b.WriteString("| Order | GNOT | Price (sats) | Status |\n|---|---|---|---|\n")
	n := 0
	orders.ReverseIterate("", "", func(_ string, v any) bool {
		o := v.(*Order)
		b.WriteString(ufmt.Sprintf("| [#%d](:order/%d) | %s | %d | %s |\n", o.ID, o.ID, gnot(o.Amount), o.PriceSats, o.Status))
		n++
		return n >= 50
	})
	if n == 0 {
		b.WriteString("| — | — | — | no orders yet |\n")
	}
	return b.String()
}

func renderOrder(id uint64) string {
	o := GetOrder(id)
	if o == nil {
		return "# Order not found\n"
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Order #%d — %s\n\n", o.ID, o.Status))
	b.WriteString(ufmt.Sprintf("- **Selling:** %s GNOT\n", gnot(o.Amount)))
	b.WriteString(ufmt.Sprintf("- **Price:** %d sats\n", o.PriceSats))
	b.WriteString(ufmt.Sprintf("- **Seller:** %s\n", o.Seller.String()))
	b.WriteString(ufmt.Sprintf("- **Pays to:** `%s`\n", o.BTCAddress))
	switch o.Status {
	case "open":
		b.WriteString(ufmt.Sprintf("\nReserve it with a deposit of %s GNOT (returned when you claim).\n", gnot(DepositFor(id))))
	case "reserved":
		r := o.Res
		b.WriteString(ufmt.Sprintf("\n**Reserved by** %s\n\n", r.Buyer.String()))
		b.WriteString(ufmt.Sprintf("Pay **exactly %d sats** to `%s`, ", r.Sats, o.BTCAddress))
		b.WriteString(ufmt.Sprintf("mined after block **%d** and within about **%d** more blocks. ", r.After, blocksLeft(r.After, r.afterHash, r.Window)))
		b.WriteString("Any other amount, two payments, or a later block releases nothing. ")
		b.WriteString(ufmt.Sprintf("After %d confirmations, submit the transaction with Claim.\n", rules().minConf))
	case "filled":
		b.WriteString(ufmt.Sprintf("\n**Paid by Bitcoin transaction** `%s`\n", o.FilledTx))
	}
	return b.String()
}

// gnot formats ugnot as GNOT with up to 6 decimals.
func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0")
}
