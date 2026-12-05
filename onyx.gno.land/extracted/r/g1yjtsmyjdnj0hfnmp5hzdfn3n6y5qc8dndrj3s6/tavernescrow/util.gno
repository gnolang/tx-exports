package tavernescrow

import (
	"strconv"
	"strings"
	"time"
)

// pad turns an id into a fixed-width key so the AVL tree sorts numerically.
func pad(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

// clean removes control characters and trims the text.
func clean(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 0x20 || c == 0x7f {
			b.WriteByte(' ')
			continue
		}
		b.WriteByte(c)
	}
	return strings.TrimSpace(b.String())
}

// esc makes user text safe to print inside a Markdown page, so an invoice
// title cannot inject links, headings, tables or HTML into the realm page.
func esc(s string) string {
	const specials = "\\`*_{}[]()<>#+-!|~&:"
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if strings.IndexByte(specials, c) >= 0 {
			b.WriteByte('\\')
		}
		b.WriteByte(c)
	}
	return b.String()
}

// gnot formats an ugnot amount as GNOT, trimming trailing zeros.
func gnot(u int64) string {
	whole := u / 1000000
	frac := u % 1000000
	s := strconv.FormatInt(whole, 10)
	if frac == 0 {
		return s + " GNOT"
	}
	f := strconv.FormatInt(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	return s + "." + f + " GNOT"
}

// stamp formats a unix time for display.
func stamp(t int64) string {
	if t == 0 {
		return "-"
	}
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04") + " UTC"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:7] + "..." + s[len(s)-5:]
}

// parseMilestones reads "Title:amount|Title:amount" where amount is a whole
// number of ugnot. A title may contain colons; the last colon splits the
// amount off.
func parseMilestones(spec string) []*Milestone {
	spec = strings.TrimSpace(spec)
	if spec == "" {
		panic("milestones are empty")
	}
	parts := strings.Split(spec, "|")
	if len(parts) > maxMilestones {
		panic("too many milestones, the limit is " + strconv.Itoa(maxMilestones))
	}
	out := make([]*Milestone, 0, len(parts))
	var total int64
	for _, p := range parts {
		i := strings.LastIndex(p, ":")
		if i < 0 {
			panic("each milestone must look like Title:amount")
		}
		title := clean(p[:i])
		if title == "" || len(title) > maxMilestoneTitle {
			panic("milestone title must be 1 to " + strconv.Itoa(maxMilestoneTitle) + " characters")
		}
		amt, err := strconv.ParseInt(strings.TrimSpace(p[i+1:]), 10, 64)
		if err != nil || amt <= 0 {
			panic("milestone amount must be a positive whole number of ugnot")
		}
		if amt > 1000000000000000 { // 1 billion GNOT, far above supply
			panic("milestone amount is too large")
		}
		total += amt
		out = append(out, &Milestone{Title: title, Amount: amt})
	}
	_ = total
	return out
}

func sumMilestones(ms []*Milestone) int64 {
	var t int64
	for _, m := range ms {
		t += m.Amount
	}
	return t
}
