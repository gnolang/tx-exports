package tharaasu

import (
	"strconv"
	"strings"

	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/chart/v0"
	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/unitprice/v0"
)

const maxShelf = 8

// shelf ranks up to eight packs of one product by price per unit, straight
// from the URL, and names every pair where the bigger pack is the worse deal.
// Nothing is written on chain.
func shelf(unit, sizes, prices, currency string) string {
	var b strings.Builder
	b.WriteString("# Weigh a whole shelf\n\n[Tharaasu](" + realmPath + ") / shelf\n\n")
	if unit == "" {
		unit = unitprice.Gram
	}
	if currency != "" && (len(currency) != 3 || !isLetters(currency)) {
		return b.String() + "Currency must be a 3-letter code such as INR, USD or EUR.\n\n" + shelfForm(unit, "", "", "")
	}
	sym := symbol(strings.ToUpper(currency))
	packs, msg := parseShelf(unit, sizes, prices)
	if msg != "" {
		b.WriteString(msg + "\n\n")
		b.WriteString(shelfForm(unit, sizes, prices, currency))
		return b.String()
	}

	// Rank by exact cross-multiplication, cheapest per unit first.
	order := make([]int, len(packs))
	for i := range order {
		order[i] = i
	}
	for i := 1; i < len(order); i++ {
		for j := i; j > 0 && cheaper(packs[order[j]], packs[order[j-1]]); j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	best := packs[order[0]]

	traps := []string{}
	for i := range packs {
		for j := range packs {
			if packs[i].Size >= packs[j].Size {
				continue
			}
			v, err := unitprice.Judge(packs[i], packs[j])
			if err == nil && v.IsTrap() {
				traps = append(traps, "the **"+sizeText(packs[j].Size, unit)+"** pack costs **"+unitprice.PercentText(v.ExtraBps)+
					" more per "+perWord(unit)+"** than the "+sizeText(packs[i].Size, unit)+" pack")
			}
		}
	}
	if len(traps) == 0 {
		b.WriteString("**No traps on this shelf.** Every bigger pack is cheaper or equal per " + perWord(unit) + ".\n\n")
	} else {
		b.WriteString("**" + strconv.Itoa(len(traps)) + " pack trap")
		if len(traps) > 1 {
			b.WriteString("s")
		}
		b.WriteString(" on this shelf:**\n\n")
		for _, t := range traps {
			b.WriteString("- " + t + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("**Best value: the " + sizeText(best.Size, unit) + " pack at " + unitprice.PerUnitText(best, sym) + ".**\n\n")

	labels := []string{}
	vals := []int64{}
	hi := 0
	b.WriteString("| Rank | Pack | Price | Per unit | vs best |\n|---|---|---|---|---|\n")
	for r, i := range order {
		p := packs[i]
		gap := "best"
		if r > 0 {
			gap = "+" + unitprice.PercentText(extraOver(best, p))
		}
		b.WriteString("| " + strconv.Itoa(r+1) + " | " + sizeText(p.Size, unit) + " | " + unitprice.FormatMoney(p.Price, sym) + " | " +
			unitprice.PerUnitText(p, sym) + " | " + gap + " |\n")
	}
	for i, p := range packs {
		labels = append(labels, sizeText(p.Size, unit))
		vals = append(vals, unitprice.PerUnit(p))
		if i == order[0] {
			hi = i
		}
	}
	b.WriteString("\n" + chart.Bars{Labels: labels, Values: vals, Highlight: hi, Format: func(v int64) string {
		return unitprice.FormatMoney(v, sym)
	}}.Render("price per "+perWord(unit)+" of each pack, cheapest highlighted") + "\n\n")
	b.WriteString("Every comparison above is `unitprice.Judge` on two packs: exact integers, no rounding. Found a trap? " +
		"[File it as a case](" + realmPath + ":weigh) so it stays on record.\n\n")
	b.WriteString("## Try another shelf\n\n" + shelfForm(unit, sizes, prices, currency))
	return b.String()
}

func parseShelf(unit, sizes, prices string) ([]unitprice.Pack, string) {
	ss := splitList(sizes)
	ps := splitList(prices)
	if len(ss) < 2 || len(ss) != len(ps) {
		return nil, "Give two to " + strconv.Itoa(maxShelf) + " packs: sizes like `250,500,1000` and the same number of prices like `60,110,240`."
	}
	if len(ss) > maxShelf {
		return nil, "At most " + strconv.Itoa(maxShelf) + " packs per shelf."
	}
	packs := []unitprice.Pack{}
	for i := range ss {
		n, err := strconv.ParseInt(ss[i], 10, 64)
		if err != nil {
			return nil, "Size `" + chart.Escape(ss[i]) + "` must be a whole number."
		}
		pr, err := unitprice.ParseMoney(ps[i])
		if err != nil {
			return nil, "Price `" + chart.Escape(ps[i]) + "`: " + strings.TrimPrefix(err.Error(), "unitprice: ")
		}
		packs = append(packs, unitprice.Pack{Size: n, Unit: unit, Price: pr})
	}
	if unit != unitprice.Gram && unit != unitprice.Millilitre && unit != unitprice.Piece {
		return nil, "Unit must be g, ml or pc."
	}
	seen := map[int64]bool{}
	for _, p := range packs {
		if p.Size <= 0 || p.Size > 10_000_000 {
			return nil, "Each size must be between 1 and 10,000,000."
		}
		if p.Price <= 0 {
			return nil, "Each price must be above zero."
		}
		if seen[p.Size] {
			return nil, "Two packs have the same size; give each size once."
		}
		seen[p.Size] = true
	}
	// Judge validates every pair too.
	for i := 1; i < len(packs); i++ {
		if _, err := unitprice.Judge(packs[0], packs[i]); err != nil {
			return nil, "**Cannot judge:** " + strings.TrimPrefix(err.Error(), "unitprice: ")
		}
	}
	return packs, ""
}

func splitList(s string) []string {
	out := []string{}
	for _, x := range strings.Split(s, ",") {
		if x = strings.TrimSpace(x); x != "" {
			out = append(out, x)
		}
	}
	return out
}

// cheaper reports whether a costs less per unit than b (exact).
func cheaper(a, b unitprice.Pack) bool { return a.Price*b.Size < b.Price*a.Size }

// extraOver is how much more per unit p costs than best, in basis points.
func extraOver(best, p unitprice.Pack) int64 {
	num := p.Price*best.Size - best.Price*p.Size
	den := best.Price * p.Size
	return (num*10000*2 + den) / (2 * den)
}

func shelfForm(unit, sizes, prices, currency string) string {
	var b strings.Builder
	b.WriteString("<gno-form path=\"shelf\">\n")
	for _, u := range []string{unitprice.Gram, unitprice.Millilitre, unitprice.Piece} {
		sel := ""
		if u == unit {
			sel = ` selected="true"`
		}
		b.WriteString(`<gno-select name="unit" value="` + u + `"` + sel + " />\n")
	}
	b.WriteString(input("sizes", "text", "Pack sizes, e.g. 250,500,1000", sizes))
	b.WriteString(input("prices", "text", "Their prices, e.g. 60,110,240", prices))
	b.WriteString(input("cur", "text", "Currency, e.g. INR, USD, EUR (optional)", currency))
	b.WriteString("</gno-form>\n")
	return b.String()
}
