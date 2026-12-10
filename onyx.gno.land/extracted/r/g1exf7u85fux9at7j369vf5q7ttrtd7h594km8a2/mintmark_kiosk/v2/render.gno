package mintmark_kiosk

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/banknote/v2"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"
)

var (
	kioskBaseURL string
	kioskRouter  *mux.Router
)

func initKioskRouter() {
	kioskBaseURL, _, _ = strings.Cut(txlink.NewLink("Render").URL(), "$")

	kioskRouter = mux.NewRouter()
	kioskRouter.HandleFunc("", renderKioskHome)
	kioskRouter.HandleFunc("api/state", renderKioskAPI)
}

// Render serves the Tavern Kiosk checkout menu and live receipts ledger.
func Render(path string) string {
	return kioskRouter.Render(path)
}

func mintmarkBaseURL() string {
	// ".../mintmark_kiosk" -> ".../mintmark", ".../mintmark_kiosk/v2" -> ".../mintmark/v2"
	return strings.Replace(kioskBaseURL, "_kiosk", "", 1)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-6:]
}

func escapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(ufmt.Sprintf(`\u%04x`, int(c)))
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

func renderKioskHome(res *mux.ResponseWriter, req *mux.Request) {
	pkgPath := unsafe.CurrentRealm().PkgPath()

	var out strings.Builder
	out.WriteString("# MintMark Tavern Kiosk\n\n")
	out.WriteString("Pay for an item by attaching MintMark notes to `Buy`. In that one transaction the kiosk hands MintMark a `BankerTypeOriginSend` banker that can only move the notes you attached, MintMark burns them, and pays their value in ugnot from the series vault to the payout address the series issuer set for this kiosk. No approve step, and the kiosk cannot pick who gets paid.\n\n")
	out.WriteString(ufmt.Sprintf(
		`<gno-button href="%s" label="Back to MintMark Vaults" variant="outline" /> <gno-button href="%s:api/state" label="Kiosk JSON (:api/state)" variant="outline" />`,
		mintmarkBaseURL(),
		kioskBaseURL,
	))
	out.WriteString("\n\n")

	cols := []string{
		ufmt.Sprintf("### Kiosk Realm Address\n`%s`\n\nAllowlist this address in `mintmark.AddMerchant`", kioskAddr.String()),
		ufmt.Sprintf("### Completed 1-Tx Orders\n**%d orders**\n\nZero `approve()` calls required", ReceiptCount()),
		ufmt.Sprintf("### Instant Merchant Payout\n**%s ugnot**\n\nSettled straight from isolated `cur.Sub` vaults", banknote.FormatInt(totalSettled)),
	}
	out.WriteString(md.Columns(cols, false))
	out.WriteString("\n")

	out.WriteString("## Menu (1-Tx Native Checkout)\n\n")
	if len(itemOrder) == 0 {
		out.WriteString("No items listed yet.\n\n")
	} else {
		var cards []string
		var cli strings.Builder
		for _, id := range itemOrder {
			v := itemsByID.Get(id)
			if v == nil {
				continue
			}
			it := v.(*Item)
			if !it.Active {
				continue
			}
			denom := mintmark.SeriesDenom(it.Symbol)
			holderOut, commonsOut, rateBps, expired := mintmark.Quote(it.Symbol, it.PriceUnits)
			sendVal := ufmt.Sprintf("%d%s", it.PriceUnits, denom)
			buyURL := txlink.NewLink("Buy").AddArgs("itemID", it.ID).SetSend(sendVal).URL()
			allowlisted := mintmark.IsMerchant(it.Symbol, kioskAddr)

			statusLine := ufmt.Sprintf("Merchant receives **%s ugnot** (rate %s)", banknote.FormatInt(holderOut), banknote.FormatBps(rateBps))
			if commonsOut > 0 {
				statusLine += ufmt.Sprintf(" (the other %s ugnot of face value has already decayed to the commons)", banknote.FormatInt(commonsOut))
			}
			if expired {
				statusLine = "**Series Expired**"
			}

			allowTag := "Allowlisted"
			if !allowlisted {
				allowTag = "Not allowlisted by the issuer yet: checkout will fail"
			}

			card := ufmt.Sprintf(
				"### %s\n\n%s\n\n- Price: **%s %s**\n- Settlement: %s\n- Status: %s | Sales: %d\n\n<gno-button href=\"%s\" label=\"Pay %s %s (1-Tx)\" variant=\"success\" />",
				sanitize.InlineText(it.Name),
				sanitize.InlineText(it.Description),
				banknote.FormatInt(it.PriceUnits),
				it.Symbol,
				statusLine,
				allowTag,
				it.SalesCount,
				buyURL,
				banknote.FormatInt(it.PriceUnits),
				it.Symbol,
			)
			cards = append(cards, card)

			cli.WriteString(ufmt.Sprintf("# Buy %s (%d %s -> %d ugnot instant merchant settlement)\n", it.Name, it.PriceUnits, it.Symbol, holderOut))
			cli.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath %q -func Buy -args %q -send %q -gas-fee 100000ugnot -gas-wanted 25000000 -broadcast -chainid %s -remote https://rpc.onyx.testnets.gno.land:443 <key>\n\n", pkgPath, it.ID, sendVal, runtime.ChainID()))
		}
		out.WriteString(md.ColumnsN(cards, 3, false))
		out.WriteString("\n")

		out.WriteString("## CLI 1-Tx Checkout Commands (`gnokey`)\n\n")
		out.WriteString(md.LanguageCodeBlock("bash", strings.TrimSpace(cli.String())))
		out.WriteString("\n\n")
	}

	out.WriteString("## Recent 1-Tx Settlement Receipts\n\n")
	if len(receipts) == 0 {
		out.WriteString("No purchases settled yet.\n")
	} else {
		out.WriteString("| # | Block | Item | Buyer | Paid | Instant Settlement |\n")
		out.WriteString("| ---: | ---: | --- | --- | ---: | ---: |\n")
		for i := len(receipts) - 1; i >= 0; i-- {
			r := receipts[i]
			out.WriteString(ufmt.Sprintf("| %d | #%s | %s | `%s` | %s %s | **%s ugnot** |\n",
				r.ID,
				banknote.FormatInt(r.Height),
				sanitize.TableCell(r.ItemName),
				shortAddr(r.Buyer),
				banknote.FormatInt(r.UnitsPaid),
				r.Symbol,
				banknote.FormatInt(r.UgnotSettled),
			))
		}
	}

	res.Write(out.String())
}

func renderKioskAPI(res *mux.ResponseWriter, req *mux.Request) {
	var sb strings.Builder
	sb.WriteString(`{"kioskAddr":"` + escapeJSON(kioskAddr.String()) + `"`)
	sb.WriteString(`,"pkgPath":"` + escapeJSON(unsafe.CurrentRealm().PkgPath()) + `"`)
	sb.WriteString(`,"receiptCount":` + strconv.Itoa(ReceiptCount()))
	sb.WriteString(`,"totalSettledUgnot":` + strconv.FormatInt(totalSettled, 10))
	sb.WriteString(`,"items":[`)
	for i, id := range itemOrder {
		if i > 0 {
			sb.WriteByte(',')
		}
		v := itemsByID.Get(id)
		it := v.(*Item)
		denom := mintmark.SeriesDenom(it.Symbol)
		holderOut, commonsOut, rateBps, expired := mintmark.Quote(it.Symbol, it.PriceUnits)
		sb.WriteString(`{"id":"` + escapeJSON(it.ID) + `"`)
		sb.WriteString(`,"name":"` + escapeJSON(it.Name) + `"`)
		sb.WriteString(`,"description":"` + escapeJSON(it.Description) + `"`)
		sb.WriteString(`,"symbol":"` + escapeJSON(it.Symbol) + `"`)
		sb.WriteString(`,"denom":"` + escapeJSON(denom) + `"`)
		sb.WriteString(`,"priceUnits":` + strconv.FormatInt(it.PriceUnits, 10))
		sb.WriteString(`,"merchant":"` + escapeJSON(mintmark.MerchantPayout(it.Symbol, kioskAddr).String()) + `"`)
		sb.WriteString(`,"holderOut":` + strconv.FormatInt(holderOut, 10))
		sb.WriteString(`,"commonsOut":` + strconv.FormatInt(commonsOut, 10))
		sb.WriteString(`,"rateBps":` + strconv.FormatInt(rateBps, 10))
		sb.WriteString(`,"expired":` + strconv.FormatBool(expired))
		sb.WriteString(`,"salesCount":` + strconv.FormatInt(it.SalesCount, 10) + `}`)
	}
	sb.WriteString(`],"receipts":[`)
	for i, r := range receipts {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"id":` + strconv.FormatInt(r.ID, 10))
		sb.WriteString(`,"itemId":"` + escapeJSON(r.ItemID) + `"`)
		sb.WriteString(`,"itemName":"` + escapeJSON(r.ItemName) + `"`)
		sb.WriteString(`,"buyer":"` + escapeJSON(r.Buyer.String()) + `"`)
		sb.WriteString(`,"merchant":"` + escapeJSON(r.Merchant.String()) + `"`)
		sb.WriteString(`,"symbol":"` + escapeJSON(r.Symbol) + `"`)
		sb.WriteString(`,"unitsPaid":` + strconv.FormatInt(r.UnitsPaid, 10))
		sb.WriteString(`,"ugnotSettled":` + strconv.FormatInt(r.UgnotSettled, 10))
		sb.WriteString(`,"height":` + strconv.FormatInt(r.Height, 10) + `}`)
	}
	sb.WriteString(`]}`)
	res.Write(sb.String())
}
