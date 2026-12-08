package signboard

import (
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g19hrk47hvfctv67ra7k0sruaxgdv3qyk0zlze0h/harberger/v1"
)

// Render draws the Signboard: a picture of the six signs, then a table with
// each sign's holder, price and line, and a check that the realm holds every
// coin it owes.
func Render(path string) string {
	h := runtime.ChainHeight()
	out := "# The Signboard\n\n"
	out += "Six signs hang over the Tavern Deeds door. Each is held under a **Harberger tax**: " +
		"buy one at its price, write a line on it, and keep it for as long as you pay " +
		strconv.FormatInt(market.Config().TaxBps/100, 10) + "% of your price in tax per period. " +
		"Anyone may buy it from you at the price you named. The tax is shared by everyone holding a sign.\n\n"
	out += "![The Signboard](" + boardSVG() + ")\n\n"

	out += "| Sign | Line | Holder | Price | Deposit lasts | |\n|---|---|---|---|---|---|\n"
	for s := 1; s <= Signs; s++ {
		i := s - 1
		l := market.Lot(i)
		if l == nil {
			cost := market.Config().ClaimFee
			price := market.Config().MinPrice
			send := cost + market.MinDeposit(price)
			out += "| " + strconv.Itoa(s) + " | *empty* | | | | [Take it for " + harberger.Format(cost) + "](" +
				txLink("Buy", ufmt3(s, price, cost)+"&message=&.send="+strconv.FormatInt(send, 10)+"ugnot") + ") |\n"
			continue
		}
		msg := messageOf(i)
		if msg == "" {
			msg = "*blank*"
		}
		send := l.Price + market.MinDeposit(l.Price)
		out += "| " + strconv.Itoa(s) + " | " + msg + " | " + short(l.Owner) + " | " + harberger.Format(l.Price) +
			" | " + blocksText(market.BlocksLeft(i)) + " | [Buy](" +
			txLink("Buy", ufmt3(s, l.Price, l.Price)+"&message=&.send="+strconv.FormatInt(send, 10)+"ugnot") +
			") · [Write](" + txLink("Write", "&sign="+strconv.Itoa(s)+"&message=") + ") |\n"
	}

	st := market.Stats()
	out += "\n**" + strconv.Itoa(market.Held()) + " of " + strconv.Itoa(Signs) + "** signs held · " +
		strconv.Itoa(txCount) + " transactions · " + harberger.Format(st.TotalTax+st.TotalFees) +
		" shared out in tax and fees · block " + strconv.FormatInt(h, 10) + "\n\n"

	held := banker.NewReadonlyBanker().GetCoins(unsafe.CurrentRealm().Address()).AmountOf(Denom)
	owes := market.Owes()
	mark := "✅ Solvent"
	if held < owes {
		mark = "❌ Short"
	}
	out += "**" + mark + ":** the realm holds " + harberger.Format(held) + " and owes " + harberger.Format(owes) +
		" (every deposit plus every dividend not yet claimed).\n\n"

	out += "[Claim your share of the tax](" + txLink("Claim", "") + ") · " +
		"Money rules: the unchanged [harberger package](/p/g19hrk47hvfctv67ra7k0sruaxgdv3qyk0zlze0h/harberger/v1), " +
		"the same engine that runs [Tavern Deeds](/r/g19hrk47hvfctv67ra7k0sruaxgdv3qyk0zlze0h/village/tavern/v4).\n"
	return out
}

func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

func txLink(fn, args string) string { return base() + "$help&func=" + fn + args }

func ufmt3(sign int, price, maxCost int64) string {
	return "&sign=" + strconv.Itoa(sign) + "&newPrice=" + strconv.FormatInt(price, 10) + "&maxCost=" + strconv.FormatInt(maxCost, 10)
}

func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func blocksText(b int64) string {
	days := b * 5 / 86_400 // about 5 s a block
	if days == 1 {
		return "about a day"
	}
	if days > 1 {
		return "about " + strconv.FormatInt(days, 10) + " days"
	}
	return strconv.FormatInt(b, 10) + " blocks"
}

// boardSVG draws two rows of three hanging wooden signs, each with its line
// (or "for sale") painted on. Messages are already limited to a safe set of
// characters; spaces and the few punctuation marks that matter in a URL are
// encoded here.
func boardSVG() string {
	var b strings.Builder
	b.WriteString("data:image/svg+xml;charset=utf-8,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20viewBox='0%200%20720%20300'%20width='720'%20height='300'%3E")
	b.WriteString("%3Crect%20width='720'%20height='300'%20fill='%23201812'/%3E")
	for r := 0; r < 2; r++ {
		y := 18 + r*142
		b.WriteString("%3Crect%20x='10'%20y='" + strconv.Itoa(y) + "'%20width='700'%20height='10'%20fill='%235a3b22'/%3E")
		for c := 0; c < 3; c++ {
			i := r*3 + c
			x := 24 + c*232
			for _, cx := range []int{x + 30, x + 170} {
				b.WriteString("%3Crect%20x='" + strconv.Itoa(cx) + "'%20y='" + strconv.Itoa(y+10) + "'%20width='4'%20height='18'%20fill='%23998866'/%3E")
			}
			fill, text, ink := "8a5a32", "for sale", "e8d8b0"
			if l := market.Lot(i); l != nil {
				fill, ink = "b07a3e", "201812"
				text = messageOf(i)
				if text == "" {
					text = "..."
				}
			}
			sy := strconv.Itoa(y + 28)
			b.WriteString("%3Crect%20x='" + strconv.Itoa(x) + "'%20y='" + sy + "'%20width='204'%20height='96'%20rx='6'%20fill='%23" + fill + "'%20stroke='%23201812'%20stroke-width='4'/%3E")
			b.WriteString("%3Ctext%20x='" + strconv.Itoa(x+12) + "'%20y='" + strconv.Itoa(y+50) + "'%20font-family='monospace'%20font-size='13'%20fill='%23" + ink + "'%3E" + strconv.Itoa(i+1) + "%3C/text%3E")
			lines := wrap(text, 22)
			for k, ln := range lines {
				b.WriteString("%3Ctext%20x='" + strconv.Itoa(x+102) + "'%20y='" + strconv.Itoa(y+76+k*18-(len(lines)-1)*9) +
					"'%20text-anchor='middle'%20font-family='monospace'%20font-size='15'%20font-weight='bold'%20fill='%23" + ink + "'%3E" + svgText(ln) + "%3C/text%3E")
			}
		}
	}
	b.WriteString("%3C/svg%3E")
	return b.String()
}

// wrap splits a line into at most three rows of n characters on spaces.
func wrap(s string, n int) []string {
	var rows []string
	cur := ""
	for _, w := range strings.Split(s, " ") {
		if cur != "" && len(cur)+1+len(w) > n {
			rows = append(rows, cur)
			cur = ""
		}
		if cur != "" {
			cur += " "
		}
		cur += w
	}
	if cur != "" {
		rows = append(rows, cur)
	}
	if len(rows) > 3 {
		rows = rows[:3]
	}
	return rows
}

func svgText(s string) string {
	s = strings.ReplaceAll(s, " ", "%20")
	s = strings.ReplaceAll(s, "!", "%21")
	s = strings.ReplaceAll(s, "?", "%3F")
	s = strings.ReplaceAll(s, ",", "%2C")
	s = strings.ReplaceAll(s, ":", "%3A")
	return s
}
