package g1ekasq5kwales2t3re9sref0l2uv32v602ec037

import (
	"strconv"
	"strings"
)

// diffBlock renders a line diff between base and proposed bytes.
// Bounded line comparison: no LCS, no quadratic memory, safe inside on-chain
// execution limits. Lines align by index, which is what a reviewer of a short
// document needs and all this realm promises.
func diffBlock(base, proposed string) string {
	bl := strings.Split(base, "\n")
	pl := strings.Split(proposed, "\n")

	var out []string
	n := len(bl)
	if len(pl) > n {
		n = len(pl)
	}
	for i := 0; i < n; i++ {
		hasA, hasC := i < len(bl), i < len(pl)
		switch {
		case hasA && hasC && bl[i] == pl[i]:
			out = append(out, " "+bl[i])
		case hasA && !hasC:
			out = append(out, "-"+bl[i])
		case !hasA && hasC:
			out = append(out, "+"+pl[i])
		default:
			out = append(out, "-"+bl[i])
			out = append(out, "+"+pl[i])
		}
	}

	var b strings.Builder
	f := fence(strings.Join(out, "\n"))
	b.WriteString(f + "diff\n")
	b.WriteString("--- revision\n+++ proposal\n")
	b.WriteString("@@ " + strconv.Itoa(len(bl)) + " lines to " + strconv.Itoa(len(pl)) + " lines @@\n")
	for _, l := range out {
		b.WriteString(l + "\n")
	}
	b.WriteString(f + "\n")
	return b.String()
}

// ts formats chain seconds as "YYYY-MM-DD HH:MM" in UTC without importing time,
// so Render stays cheap and deterministic. Civil-from-days, Hinnant.
func ts(sec int64) string {
	if sec == 0 {
		return "-"
	}
	days := sec / 86400
	rem := sec % 86400
	hh := rem / 3600
	mm := (rem % 3600) / 60

	z := days + 719468
	era := z / 146097
	if z < 0 && z%146097 != 0 {
		era--
	}
	doe := z - era*146097
	yoe := (doe - doe/1460 + doe/36524 - doe/146096) / 365
	y := yoe + era*400
	doy := doe - (365*yoe + yoe/4 - yoe/100)
	mp := (5*doy + 2) / 153
	d := doy - (153*mp+2)/5 + 1
	m := mp + 3
	if m > 12 {
		m -= 12
	}
	if m <= 2 {
		y++
	}
	return pad4(y) + "-" + pad2(m) + "-" + pad2(d) + " " + pad2(hh) + ":" + pad2(mm)
}

func pad2(n int64) string {
	s := strconv.FormatInt(n, 10)
	if len(s) < 2 {
		return "0" + s
	}
	return s
}

func pad4(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 4 {
		s = "0" + s
	}
	return s
}
