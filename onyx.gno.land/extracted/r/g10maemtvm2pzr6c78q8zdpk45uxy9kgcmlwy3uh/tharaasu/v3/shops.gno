package tharaasu

import (
	"strconv"
	"strings"

	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/chart/v0"
	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/unitprice/v0"
)

type ShopStat struct {
	Name         string
	Cases, Traps int
	Worst        int64 // highest extra basis points among its traps
	WorstID      int
}

// ShopStats groups every case by shop: how many cases, how many traps and
// the worst one. Other realms can call it too.
func ShopStats() []ShopStat {
	idx := map[string]int{}
	out := []ShopStat{}
	cases.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Case)
		k := strings.ToLower(c.Shop)
		i, ok := idx[k]
		if !ok {
			i = len(out)
			idx[k] = i
			out = append(out, ShopStat{Name: c.Shop})
		}
		out[i].Cases++
		if c.Verdict.IsTrap() {
			out[i].Traps++
			if c.Verdict.ExtraBps > out[i].Worst {
				out[i].Worst, out[i].WorstID = c.Verdict.ExtraBps, c.ID
			}
		}
		return false
	})
	// Most traps first, then the worst trap.
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && (out[j].Traps > out[j-1].Traps || out[j].Traps == out[j-1].Traps && out[j].Worst > out[j-1].Worst); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func shopsPage() string {
	var b strings.Builder
	b.WriteString("# Shops\n\n[Tharaasu](" + realmPath + ") / shops\n\n")
	stats := ShopStats()
	if len(stats) == 0 {
		return b.String() + "No cases yet.\n"
	}
	b.WriteString("Every shop with a case on record, most traps first. A trap here is one filing, not a policy: " +
		"open the worst case to see the packs and every later reading.\n\n")
	b.WriteString("| Shop | Cases | Traps | Worst trap |\n|---|---|---|---|\n")
	labels, vals := []string{}, []int64{}
	for _, s := range stats {
		worst := "-"
		if s.WorstID > 0 {
			worst = "[+" + unitprice.PercentText(s.Worst) + " (case " + strconv.Itoa(s.WorstID) + ")](" + realmPath + ":case/" + strconv.Itoa(s.WorstID) + ")"
		}
		b.WriteString("| " + s.Name + " | " + strconv.Itoa(s.Cases) + " | " + strconv.Itoa(s.Traps) + " | " + worst + " |\n")
		if len(vals) < 12 {
			labels = append(labels, s.Name)
			vals = append(vals, int64(s.Traps))
		}
	}
	b.WriteString("\n" + chart.Bars{Labels: labels, Values: vals, Highlight: -1}.Render("trap cases per shop") + "\n")
	return b.String()
}
