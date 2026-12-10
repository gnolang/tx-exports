package feed

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// FormatE8 prints a price stored as price×1e8, rounded to about seven significant figures.
func FormatE8(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	digits := 0
	if w := v / 100_000_000; w > 0 {
		digits = len(strconv.FormatInt(w, 10))
	}
	keep := 7 - digits // decimals to show
	if keep < 2 {
		keep = 2
	}
	if keep > 8 {
		keep = 8
	}
	unit := int64(1)
	for i := 0; i < 8-keep; i++ {
		unit *= 10
	}
	r := (v + unit/2) / unit // rounded, in units of 10^-keep
	pow := int64(1)
	for i := 0; i < keep; i++ {
		pow *= 10
	}
	fs := strconv.FormatInt(r%pow, 10)
	for len(fs) < keep {
		fs = "0" + fs
	}
	if r/pow > 0 {
		for len(fs) > 2 && fs[len(fs)-1] == '0' {
			fs = fs[:len(fs)-1]
		}
	}
	out := strconv.FormatInt(r/pow, 10) + "." + fs
	if neg {
		out = "-" + out
	}
	return out
}

func ago(t int64) string {
	d := time.Now().Unix() - t
	switch {
	case d < 0:
		return "just now"
	case d < 120:
		return ufmt.Sprintf("%ds ago", d)
	case d < 7200:
		return ufmt.Sprintf("%dm ago", d/60)
	default:
		return ufmt.Sprintf("%dh ago", d/3600)
	}
}

// Render shows the latest price of every asset, or the recent prices of one ("BTC").
func Render(path string) string {
	if path != "" {
		return renderAsset(path)
	}
	var b strings.Builder
	b.WriteString("# Closeline price log\n\n")
	b.WriteString("Every price the Closeline reporter posted, as it landed. A price is kept only if it lands within ")
	b.WriteString(strconv.Itoa(MaxLagSecs))
	b.WriteString(" seconds of its own publish time, is newer than the last one and has a tight enough uncertainty band. ")
	b.WriteString("Closeline markets settle from these prices, and other realms can read them with `Latest` and `Samples`.\n\n")
	b.WriteString("| Asset | Latest | Published | Source | Kept |\n|---|---|---|---|---|\n")
	assets.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Asset)
		if a.Kept == 0 {
			b.WriteString(ufmt.Sprintf("| [%s](:%s) | none yet | | | 0 |\n", a.Name, a.ID))
			return false
		}
		b.WriteString(ufmt.Sprintf("| [%s](:%s) | %s | %s | %s | %d |\n", a.Name, a.ID, FormatE8(a.Last.PriceE8), ago(a.Last.PublishTime), SourceName(a.Last.Source), a.Kept))
		return false
	})
	b.WriteString("\nReporters: ")
	first := true
	reporters.Iterate("", "", func(k string, _ any) bool {
		if !first {
			b.WriteString(", ")
		}
		b.WriteString("`" + k + "`")
		first = false
		return false
	})
	b.WriteString("\n")
	return b.String()
}

func renderAsset(id string) string {
	a, ok := assets.Get(id).(*Asset)
	if !ok || a == nil {
		return "# Unknown asset\n\n[Back](/r/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/feed)\n"
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s: last 40 prices\n\n", a.Name))
	b.WriteString(ufmt.Sprintf("Band limit %d ppm · %d prices kept\n\n", a.MaxConfPpm, a.Kept))
	b.WriteString("| Published (UTC) | Price | Band (ppm) | Source |\n|---|---|---|---|\n")
	tree := logs.Get(id).(*avl.Tree)
	var rows []Sample
	tree.ReverseIterate("", "", func(_ string, v any) bool {
		c := v.(*chunk)
		for i := len(c.data) - recLen; i >= 0 && len(rows) < 40; i -= recLen {
			rows = append(rows, decode(c.data[i:i+recLen]))
		}
		return len(rows) >= 40
	})
	for _, s := range rows {
		b.WriteString(ufmt.Sprintf("| %s | %s | %d | %s |\n", time.Unix(s.PublishTime, 0).UTC().Format("2006-01-02 15:04:05"), FormatE8(s.PriceE8), s.ConfPpm, SourceName(s.Source)))
	}
	return b.String()
}

// SamplesJSON is Samples as JSON, for apps: [{"t":publishTime,"p":priceE8,"c":confPpm,"s":source}].
func SamplesJSON(id string, from, to int64) string {
	var b strings.Builder
	b.WriteString("[")
	for i, s := range Samples(id, from, to) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf(`{"t":%d,"p":%d,"c":%d,"s":%d}`, s.PublishTime, s.PriceE8, s.ConfPpm, s.Source))
	}
	b.WriteString("]")
	return b.String()
}

// LatestJSON is the latest price of every asset as JSON.
func LatestJSON() string {
	var b strings.Builder
	b.WriteString("{")
	first := true
	assets.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Asset)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(ufmt.Sprintf(`%s:{"name":%s,"t":%d,"p":%d,"c":%d,"s":%d,"kept":%d}`, strconv.Quote(a.ID), strconv.Quote(a.Name), a.Last.PublishTime, a.Last.PriceE8, a.Last.ConfPpm, a.Last.Source, a.Kept))
		return false
	})
	b.WriteString("}")
	return b.String()
}
