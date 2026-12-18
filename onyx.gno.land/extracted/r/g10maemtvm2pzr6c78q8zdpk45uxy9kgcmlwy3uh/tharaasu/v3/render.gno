package tharaasu

import (
	"strconv"
	"strings"

	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/chart/v0"
	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/unitprice/v0"
	"gno.land/p/moul/realmpath/v0"
)

const (
	realmPath = "/r/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/tharaasu/v3"
	rulePath  = "/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/unitprice/v0$source&file=unitprice.gno"
	ruleLine  = "#L67" // func Judge in unitprice.gno: update if that file changes
	pageSize  = 20
)

// Render is the court's website, drawn entirely on chain.
func Render(path string) string {
	req := realmpath.Parse(path)
	p := req.Path
	switch {
	case p == "":
		return home()
	case strings.HasPrefix(p, "case/"):
		id, err := strconv.Atoi(strings.TrimPrefix(p, "case/"))
		if err != nil || cases.Get(key(id)) == nil {
			return notFound()
		}
		return casePage(cases.Get(key(id)).(*Case))
	case p == "cases":
		page, _ := strconv.Atoi(req.Query.Get("page"))
		return caseList(page)
	case p == "weigh":
		q := req.Query
		return weigh(q.Get("unit"), q.Get("as"), q.Get("ap"), q.Get("bs"), q.Get("bp"))
	case p == "shelf":
		q := req.Query
		return shelf(q.Get("unit"), q.Get("sizes"), q.Get("prices"), q.Get("cur"))
	case p == "shops":
		return shopsPage()
	case p == "evidence":
		return evidencePage()
	case p == "rules":
		return rulesPage()
	}
	return notFound()
}

func home() string {
	var b strings.Builder
	b.WriteString("# Tharaasu\n\n")
	b.WriteString("**The bigger pack is not always the better deal.**\n\n")
	b.WriteString("Tharaasu (Malayalam for *weighing scale*) is a public court for **pack traps**: the big pack that costs more per gram than the small one. ")
	b.WriteString("Weigh two packs below for free, then file the case so the verdict stays on record. ")
	b.WriteString("Every verdict comes from [one short rule](" + rulePath + ruleLine + ") you can read on chain.\n\n")

	{
		e := evidence[0]
		b.WriteString("> **On Zepto in Kochi, the 1.5 kg pack of Relish skinless curry cut cost more per kg than the 1 kg pack in " +
			strconv.Itoa(e.TrapPolls) + " of " + strconv.Itoa(e.Polls) + " price checks** (17 Jul to 16 Sep 2026). " +
			"[See case 1](" + realmPath + ":case/1) · [all evidence](" + realmPath + ":evidence)\n\n")
	}

	b.WriteString("**" + strconv.Itoa(cases.Size()) + " cases on record · " + plural(totalConfirms(), "confirmation") + " · built from " +
		strconv.Itoa(totalPolls()) + " real price checks**\n\n")
	b.WriteString("## Weigh a pack, or a whole shelf\n\n")
	b.WriteString("Standing in a shop with four sizes of the same rice? [Rank the whole shelf](" + realmPath + ":shelf?unit=g&sizes=1000,5000,10000,25000&prices=92,455,930,2380) by price per kg, and see every trap on it.\n\n")
	b.WriteString("No typing needed: [weigh Relish chicken breast, 500 g at ₹269 vs 900 g at ₹538 →](" + realmPath + ":weigh?unit=g&as=500&ap=269&bs=900&bp=538)\n\n")
	b.WriteString(weighForm("g", "", "", "", ""))

	b.WriteString("\n## Latest cases\n\n")
	b.WriteString(caseTable(0, 8))
	b.WriteString("\n[All cases](" + realmPath + ":cases) · [Shops](" + realmPath + ":shops) · [How a verdict is made](" + realmPath + ":rules) · [Evidence from four months of price checks](" + realmPath + ":evidence)\n\n")

	b.WriteString("## How often the big pack lost\n\n")
	b.WriteString(trapShareChart())
	b.WriteString("\n*Share of price checks in which the bigger pack cost more per unit, same app, same minute, both in stock. Nandu's is the control: almost never a trap.*\n")
	return b.String()
}

func weighForm(unit, as, ap, bs, bp string) string {
	var b strings.Builder
	b.WriteString("<gno-form path=\"weigh\">\n")
	for _, u := range []string{unitprice.Gram, unitprice.Millilitre, unitprice.Piece} {
		sel := ""
		if u == unit {
			sel = ` selected="true"`
		}
		b.WriteString(`<gno-select name="unit" value="` + u + `"` + sel + " />\n")
	}
	b.WriteString(input("as", "number", "Small pack size, e.g. 500", as))
	b.WriteString(input("ap", "text", "Small pack price, e.g. 269", ap))
	b.WriteString(input("bs", "number", "Big pack size, e.g. 900", bs))
	b.WriteString(input("bp", "text", "Big pack price, e.g. 538", bp))
	b.WriteString("</gno-form>\n")
	return b.String()
}

func input(name, typ, placeholder, value string) string {
	out := `<gno-input name="` + name + `" type="` + typ + `" placeholder="` + placeholder + `"`
	if value != "" {
		out += ` value="` + attr(value) + `"`
	}
	return out + " />\n"
}

// weigh judges two packs straight from the URL. Nothing is written on chain.
func weigh(unit, as, ap, bs, bp string) string {
	var b strings.Builder
	b.WriteString("# Weigh two packs\n\n[Tharaasu](" + realmPath + ") / weigh\n\n")
	small, e1 := strconv.ParseInt(strings.TrimSpace(as), 10, 64)
	big, e2 := strconv.ParseInt(strings.TrimSpace(bs), 10, 64)
	sp, e3 := unitprice.ParseMoney(ap)
	bpv, e4 := unitprice.ParseMoney(bp)
	if unit == "" {
		unit = unitprice.Gram
	}
	if e1 != nil || e2 != nil || e3 != nil || e4 != nil {
		b.WriteString("Enter both pack sizes (whole numbers) and both prices (like `45` or `45.50`).\n\n")
		b.WriteString(weighForm(unit, as, ap, bs, bp))
		return b.String()
	}
	v, err := unitprice.Judge(
		unitprice.Pack{Size: small, Unit: unit, Price: sp},
		unitprice.Pack{Size: big, Unit: unit, Price: bpv},
	)
	if err != nil {
		b.WriteString("**Cannot judge:** " + strings.TrimPrefix(err.Error(), "unitprice: ") + "\n\n")
		b.WriteString(weighForm(unit, as, ap, bs, bp))
		return b.String()
	}
	b.WriteString(Scale(v) + "\n\n")
	b.WriteString(verdictLine(v, "") + "\n\n")
	b.WriteString(packTable(v, "") + "\n")
	b.WriteString("This page wrote nothing on chain. To put it on record, add where you saw it and file it:\n\n")
	b.WriteString("<gno-form exec=\"File\">\n")
	b.WriteString(input("shop", "text", "Shop or app, e.g. Zepto", ""))
	b.WriteString(input("city", "text", "City", ""))
	b.WriteString(input("product", "text", "Product, e.g. Relish curry cut", ""))
	b.WriteString(`<gno-input name="unit" type="text" placeholder="Unit" value="` + attr(unit) + `" readonly="true" />` + "\n")
	b.WriteString(input("currency", "text", "Currency code, e.g. INR, USD, EUR", "INR"))
	b.WriteString(`<gno-input name="smallSize" type="number" placeholder="Small pack size" value="` + strconv.FormatInt(v.Small.Size, 10) + `" readonly="true" />` + "\n")
	b.WriteString(`<gno-input name="smallPrice" type="text" placeholder="Small pack price" value="` + money(v.Small.Price) + `" readonly="true" />` + "\n")
	b.WriteString(input("smallMrp", "text", "Small pack printed MRP (optional)", ""))
	b.WriteString(`<gno-input name="bigSize" type="number" placeholder="Big pack size" value="` + strconv.FormatInt(v.Big.Size, 10) + `" readonly="true" />` + "\n")
	b.WriteString(`<gno-input name="bigPrice" type="text" placeholder="Big pack price" value="` + money(v.Big.Price) + `" readonly="true" />` + "\n")
	b.WriteString(input("bigMrp", "text", "Big pack printed MRP (optional)", ""))
	b.WriteString("</gno-form>\n\n")
	b.WriteString("*Filing locks a small storage deposit and needs a gno.land wallet such as Adena. [Weigh another pair](" + realmPath + ":weigh)*\n")
	return b.String()
}

func casePage(c *Case) string {
	var b strings.Builder
	id := strconv.Itoa(c.ID)
	b.WriteString("# Case " + id + ": " + c.Product + "\n\n")
	b.WriteString("[Tharaasu](" + realmPath + ") / [cases](" + realmPath + ":cases) / " + id + "\n\n")
	b.WriteString(Scale(c.Verdict) + "\n\n")
	b.WriteString(verdictLine(c.Verdict, c.Currency) + "\n\n")
	b.WriteString(packTable(c.Verdict, c.Currency) + "\n")
	seen := c.Date
	if c.Seen != "" {
		seen = c.Seen
	}
	b.WriteString("Seen at **" + c.Shop + "**, " + c.City + ", on " + seen + ". Filed " + c.Date + " by `" + c.Filer.String() + "`")
	if c.Evidence > 0 {
		b.WriteString(" from the builder's price archive")
	}
	b.WriteString(".\n\nVerdict by [`unitprice.Judge`](" + rulePath + ruleLine + "): " + kindExplain(c.Verdict.Kind) + "\n\n")

	if c.Evidence > 0 {
		e := evidence[c.Evidence-1]
		b.WriteString("## Four months of evidence\n\n")
		b.WriteString("The bigger pack cost more per " + perWord(e.Unit) + " in **" + strconv.Itoa(e.TrapPolls) + " of " + strconv.Itoa(e.Polls) +
			"** checks where both packs were in stock (first " + e.FirstTrap + ", last " + e.LastTrap + ").\n\n")
		b.WriteString(evidenceChart(e) + "\n\n")
	}

	b.WriteString("## Confirmations\n\n")
	if len(c.Confirms) == 0 {
		b.WriteString("None yet.\n\n")
	} else {
		still, n, _ := Standing(c.ID)
		b.WriteString("**" + standingText(c.Verdict.IsTrap(), still, n) + "**\n\n")
		b.WriteString("| By | Small | Big | Same prices as filed | Verdict on this reading | Date |\n|---|---|---|---|---|---|\n")
		for _, x := range c.Confirms {
			m := "yes"
			if !x.Agrees {
				m = "no"
			}
			now := kindLabel(x.Kind)
			if x.Kind != unitprice.Fair {
				now += " +" + unitprice.PercentText(x.ExtraBps)
			}
			b.WriteString("| `" + x.By.String() + "` | " + unitprice.FormatMoney(x.SmallPrice, symbol(c.Currency)) + " | " +
				unitprice.FormatMoney(x.BigPrice, symbol(c.Currency)) + " | " + m + " | " + now + " | " + x.Date + " |\n")
		}
		b.WriteString("\n*A confirmation is an address, not a person: read them as testimony, not proof.*\n\n")
	}
	b.WriteString(bountySection(c))
	b.WriteString("Seen the same shelf? Record what the two packs cost now. The rule is run again on your prices, so a case can be upheld or overturned:\n\n")
	b.WriteString("<gno-form exec=\"Confirm\">\n")
	b.WriteString(`<gno-input name="id" type="number" placeholder="Case number" value="` + id + `" readonly="true" />` + "\n")
	b.WriteString(input("smallPrice", "text", "Small pack price now", ""))
	b.WriteString(input("bigPrice", "text", "Big pack price now", ""))
	b.WriteString("</gno-form>\n")
	return b.String()
}

func caseList(page int) string {
	if page < 1 {
		page = 1
	}
	var b strings.Builder
	b.WriteString("# All cases\n\n[Tharaasu](" + realmPath + ") / cases\n\n")
	b.WriteString(caseTable((page-1)*pageSize, pageSize))
	n := cases.Size()
	b.WriteString("\n")
	if page > 1 {
		b.WriteString("[Newer](" + realmPath + ":cases?page=" + strconv.Itoa(page-1) + ") ")
	}
	if page*pageSize < n {
		b.WriteString("[Older](" + realmPath + ":cases?page=" + strconv.Itoa(page+1) + ")")
	}
	return b.String()
}

func caseTable(offset, count int) string {
	if cases.Size() == 0 {
		return "No cases yet.\n"
	}
	var b strings.Builder
	b.WriteString("| # | Product | Where | Verdict | Extra per unit | Later readings |\n|---|---|---|---|---|---|\n")
	cases.ReverseIterateByOffset(offset, count, func(_ string, v any) bool {
		c := v.(*Case)
		extra := "-"
		if c.Verdict.IsTrap() {
			extra = "+" + unitprice.PercentText(c.Verdict.ExtraBps)
		}
		still, n, _ := Standing(c.ID)
		b.WriteString("| [" + strconv.Itoa(c.ID) + "](" + realmPath + ":case/" + strconv.Itoa(c.ID) + ") | " + c.Product + " | " +
			c.Shop + ", " + c.City + " | " + kindLabel(c.Verdict.Kind) + " | " + extra + " | " +
			standingShort(c.Verdict.IsTrap(), still, n) + " |\n")
		return false
	})
	return b.String()
}

func evidencePage() string {
	var b strings.Builder
	b.WriteString("# Evidence\n\n[Tharaasu](" + realmPath + ") / evidence\n\n")
	b.WriteString("From 16 Jul to 10 Nov 2026 the builder's tracker read chicken and egg prices on Zepto, Blinkit and Swiggy Instamart in Kochi, India, every 30 minutes: " +
		"215 products, 620,000 readings. Two pack sizes are compared only when both were read in the same minute and both were in stock, " +
		"at the price you would actually pay. 19 of the 44 pack pairs were a trap at least once; these are the clearest, plus one control.\n\n")
	b.WriteString(trapShareChart() + "\n\n")
	for _, e := range evidence {
		b.WriteString("## " + e.Product + " — " + e.Shop + "\n\n")
		b.WriteString(sizeText(e.SmallSize, e.Unit) + " vs " + sizeText(e.BigSize, e.Unit) + ": the bigger pack cost more per " + perWord(e.Unit) +
			" in **" + strconv.Itoa(e.TrapPolls) + " of " + strconv.Itoa(e.Polls) + "** checks.\n\n")
		b.WriteString(evidenceChart(e) + "\n\n")
	}
	b.WriteString("**Limits.** One city, two food categories, one tracker. Prices are what the apps showed a logged-out visitor at one address. " +
		"Shrinkflation was checked for and not found (no product changed size), so it is not claimed.\n")
	return b.String()
}

func rulesPage() string {
	var b strings.Builder
	b.WriteString("# How a verdict is made\n\n[Tharaasu](" + realmPath + ") / rules\n\n")
	b.WriteString("Every verdict is computed by [`unitprice.Judge`](" + rulePath + ruleLine + "), a pure function in an immutable package. " +
		"Anyone can import it; nobody, including the author, can change it.\n\n")
	b.WriteString("1. **Same unit, different sizes.** Grams with grams, millilitres with millilitres, pieces with pieces.\n")
	b.WriteString("2. **No division.** The big pack costs more per unit exactly when `bigPrice × smallSize > smallPrice × bigSize`. Integers only, so a verdict never depends on rounding.\n")
	b.WriteString("3. **Selling price decides.** What you pay today decides trap or fair. The printed MRP, when both are known, only says *why*:\n")
	b.WriteString("   - **structural**: the big pack is dearer per unit even at MRP. The trap is built into the price list.\n")
	b.WriteString("   - **promo**: fair at MRP; a discount on the small pack made the big one the worse deal.\n")
	b.WriteString("   - **trap**: dearer at the selling price; MRP unknown.\n")
	b.WriteString("   - **fair**: the big pack is cheaper or equal per unit.\n")
	b.WriteString("4. **Extra paid** is shown in basis points (1% = 100), rounded down.\n\n")
	b.WriteString("Example: Relish boneless chicken breast on Zepto, 23 Jul 2026, MRP ₹269 for 500 g and ₹538 for 900 g: a trap at MRP. " +
		"At the selling price, ₹224 and ₹394, the big pack was cheaper, so the verdict is **fair**. The shopper pays the selling price.\n")
	return b.String()
}

func notFound() string {
	return "# Not found\n\n[Back to Tharaasu](" + realmPath + ")\n"
}

func verdictLine(v unitprice.Verdict, currency string) string {
	small, big := sizeText(v.Small.Size, v.Small.Unit), sizeText(v.Big.Size, v.Big.Unit)
	if !v.IsTrap() {
		return "**Fair.** The " + big + " pack is not dearer per unit than the " + small + " pack."
	}
	return "**" + kindLabel(v.Kind) + ".** The " + big + " pack costs **" + unitprice.PercentText(v.ExtraBps) +
		" more per " + perWord(v.Small.Unit) + "** than the " + small + " pack."
}

func packTable(v unitprice.Verdict, currency string) string {
	sym := symbol(currency)
	row := func(name string, p unitprice.Pack) string {
		mrp := "-"
		if p.MRP > 0 {
			mrp = unitprice.FormatMoney(p.MRP, sym)
		}
		return "| " + name + " | " + sizeText(p.Size, p.Unit) + " | " + unitprice.FormatMoney(p.Price, sym) + " | " + mrp +
			" | **" + unitprice.PerUnitText(p, sym) + "** |\n"
	}
	return "| Pack | Size | Price | MRP | Per unit |\n|---|---|---|---|---|\n" + row("Small", v.Small) + row("Big", v.Big)
}

func trapShareChart() string {
	labels := []string{}
	values := []int64{}
	colors := []string{}
	for _, e := range evidence {
		labels = append(labels, short(e.Product)+", "+strings.TrimPrefix(e.Shop, "Swiggy "))
		values = append(values, int64(e.TrapPolls)*10000/int64(e.Polls))
		if e.TrapPolls*20 < e.Polls {
			colors = append(colors, "#059669")
		} else {
			colors = append(colors, "#dc2626")
		}
	}
	return chart.Bars{Labels: labels, Values: values, Colors: colors, Highlight: -1, Format: unitprice.PercentText}.Render("share of checks where the bigger pack cost more per unit")
}

func evidenceChart(e Evidence) string {
	return chart.Line{
		Labels: e.Weeks,
		Series: []chart.Series{
			{Name: sizeText(e.SmallSize, e.Unit) + " pack", Color: "#2563eb", Values: e.SmallPerUnit},
			{Name: sizeText(e.BigSize, e.Unit) + " pack", Color: "#dc2626", Values: e.BigPerUnit},
		},
		Format: func(v int64) string { return unitprice.FormatMoney(v, "₹") },
	}.Render("weekly median price per " + perWord(e.Unit) + ", " + e.Product)
}

func kindLabel(k string) string {
	switch k {
	case unitprice.Structural:
		return "Trap (structural)"
	case unitprice.Promo:
		return "Trap (promo)"
	case unitprice.Trap:
		return "Trap"
	}
	return "Fair"
}

func kindExplain(k string) string {
	switch k {
	case unitprice.Structural:
		return "the bigger pack is dearer per unit even at the printed MRP."
	case unitprice.Promo:
		return "fair at the printed MRP, but a discount on the small pack made the bigger pack the worse deal."
	case unitprice.Trap:
		return "the bigger pack is dearer per unit at the selling price (MRP not given)."
	}
	return "the bigger pack is cheaper or equal per unit."
}

func sizeText(n int64, unit string) string {
	switch unit {
	case unitprice.Gram:
		if n >= 1000 && n%100 == 0 {
			return trimDec(n) + " kg"
		}
		return strconv.FormatInt(n, 10) + " g"
	case unitprice.Millilitre:
		if n >= 1000 && n%100 == 0 {
			return trimDec(n) + " L"
		}
		return strconv.FormatInt(n, 10) + " ml"
	}
	return strconv.FormatInt(n, 10)
}

func trimDec(n int64) string {
	s := strconv.FormatInt(n/1000, 10)
	if d := (n % 1000) / 100; d != 0 {
		s += "." + strconv.FormatInt(d, 10)
	}
	return s
}

func perWord(unit string) string {
	switch unit {
	case unitprice.Gram:
		return "kg"
	case unitprice.Millilitre:
		return "litre"
	}
	return "piece"
}

func short(s string) string {
	if i := strings.IndexByte(s, ','); i > 0 {
		return s[:i]
	}
	return s
}

func symbol(code string) string {
	switch code {
	case "INR", "":
		return "₹"
	case "USD":
		return "$"
	case "EUR":
		return "€"
	case "GBP":
		return "£"
	}
	if len(code) != 3 || !isLetters(code) {
		return ""
	}
	return code + " "
}

func money(v int64) string { return unitprice.FormatMoney(v, "") }

func attr(s string) string { return chart.Escape(s) }

func totalConfirms() int {
	n := 0
	cases.Iterate("", "", func(_ string, v interface{}) bool {
		n += len(v.(*Case).Confirms)
		return false
	})
	return n
}

func totalPolls() int {
	n := 0
	for _, e := range evidence {
		n += e.Polls
	}
	return n
}

func standingText(filedTrap bool, still, n int) string {
	if n == 0 {
		return "No later readings yet."
	}
	if filedTrap {
		return "Still a trap in " + strconv.Itoa(still) + " of " + strconv.Itoa(n) + " later readings."
	}
	return "Turned into a trap in " + strconv.Itoa(still) + " of " + strconv.Itoa(n) + " later readings."
}

func standingShort(filedTrap bool, still, n int) string {
	if n == 0 {
		return "none yet"
	}
	return strconv.Itoa(still) + " of " + strconv.Itoa(n) + " still trap"
}

func bountySection(c *Case) string {
	var b strings.Builder
	id := strconv.Itoa(c.ID)
	b.WriteString("## Bounty\n\n")
	if c.Funded == 0 && len(c.Payments) == 0 {
		b.WriteString("Nothing behind this case yet. ")
	} else {
		b.WriteString("**" + gnot(c.Bounty) + " held** for people who go back to the shelf (" + gnot(c.Funded) + " funded")
		if len(c.Payments) > 0 {
			b.WriteString(", " + plural(len(c.Payments), "reward") + " paid")
		}
		b.WriteString(").\n\n")
		if len(c.Payments) > 0 {
			b.WriteString("| Paid to | Amount | Block |\n|---|---|---|\n")
			for _, p := range c.Payments {
				b.WriteString("| `" + p.To.String() + "` | " + gnot(p.Amount) + " | " + strconv.FormatInt(p.Height, 10) + " |\n")
			}
			b.WriteString("\n")
		}
	}
	b.WriteString("Put coins behind it (0.1 to 100 GNOT a deposit): [fund with 1 GNOT]($help&func=Fund&id=" + id + "&.send=1000000ugnot) · " +
		"[fund with 5 GNOT]($help&func=Fund&id=" + id + "&.send=5000000ugnot). The coins sit in this realm, counted per case. " +
		"Only the filer can pay them out, and only to an address that confirmed the case: **you are trusting the filer**, so fund cases whose filer you trust. Rewards do not delay reclaim. " +
		"If the case goes quiet for " + strconv.FormatInt(reclaimBlocks, 10) + " blocks, each funder can [reclaim]($help&func=Reclaim&id=" + id + ") their unspent share.\n\n")
	if len(c.Confirms) > 0 && c.Bounty > 0 {
		b.WriteString("Filer: reward a confirmer (amount in ugnot, 1 GNOT = 1000000):\n\n<gno-form exec=\"Reward\">\n")
		b.WriteString(`<gno-input name="id" type="number" placeholder="Case number" value="` + id + `" readonly="true" />` + "\n")
		b.WriteString(input("to", "text", "Confirmer address", c.Confirms[len(c.Confirms)-1].By.String()))
		b.WriteString(input("amount", "number", "Amount in ugnot", ""))
		b.WriteString("</gno-form>\n\n")
	}
	return b.String()
}

func plural(n int, w string) string {
	if n == 1 {
		return "1 " + w
	}
	return strconv.Itoa(n) + " " + w + "s"
}
