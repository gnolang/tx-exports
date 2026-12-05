package levy

import (
	"strconv"
	"strings"
	"time"
)

// ListJSON returns every levy as a compact JSON array, for web apps.
func ListJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	levies.ReverseIterate("", "", func(k string, v any) bool {
		if !first {
			b.WriteString(",")
		}
		first = false
		writeSummary(&b, v.(*Levy))
		return false
	})
	b.WriteString("]")
	return b.String()
}

// LevyJSON returns one levy in full: milestones, pledgers and the decision log.
func LevyJSON(id int) string {
	l := mustGet(id)
	var b strings.Builder
	writeSummary(&b, l)
	s := b.String()
	b.Reset()
	b.WriteString(s[:len(s)-1]) // reopen the object

	b.WriteString(`,"milestones":[`)
	for i, m := range l.Milestones {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"cap":` + i64(m.Cap) + `,"status":` + q(m.Status) + `,"ref":` + q(m.InvoiceRef) +
			`,"amount":` + i64(m.Amount) + `,"payee":` + q(m.Payee.String()) + `,"terms":` + q(m.TermsHash) +
			`,"for":` + i64(m.For) + `,"against":` + i64(m.Against) + `}`)
	}
	b.WriteString(`],"pledgers":[`)
	first := true
	l.Pool.Pledgers(func(who address, amt int64) bool {
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(`{"address":` + q(who.String()) + `,"amount":` + i64(amt) + `,"refunded":` + strconv.FormatBool(l.Pool.Refunded(who)) + `}`)
		return false
	})
	b.WriteString(`],"log":[`)
	for i, e := range l.log {
		if i > 0 {
			b.WriteString(",")
		}
		p := strings.SplitN(e, "|", 5)
		last := strings.LastIndex(p[4], "|")
		b.WriteString(`{"n":` + p[0] + `,"time":` + q(p[1]) + `,"actor":` + q(p[2]) + `,"action":` + q(p[3]) +
			`,"detail":` + q(p[4][:last]) + `,"hash":` + q(p[4][last+1:]) + `}`)
	}
	b.WriteString(`],"logHead":` + q(l.logHead) + `}`)
	return b.String()
}

func writeSummary(b *strings.Builder, l *Levy) {
	b.WriteString(`{"id":` + strconv.Itoa(l.ID) +
		`,"title":` + q(l.Title) +
		`,"status":` + q(Status(l.ID)) +
		`,"organiser":` + q(l.Organiser.String()) +
		`,"vendor":` + q(l.Vendor.String()) +
		`,"pendingVendor":` + q(l.PendingVendor.String()) +
		`,"vendorChangeEnds":` + q(stamp(l.VendorChangeAt, l.PendingVendor != "")) +
		`,"quote":` + i64(l.Quote) +
		`,"raised":` + i64(l.Pool.Total()) +
		`,"bonus":` + i64(l.Pool.Bonus()) +
		`,"paid":` + i64(l.Paid) +
		`,"pledgers":` + strconv.Itoa(l.Pool.PledgerCount()) +
		`,"next":` + strconv.Itoa(l.Next) +
		`,"milestoneCount":` + strconv.Itoa(len(l.Milestones)) +
		`,"created":` + q(l.Created.UTC().Format(time.RFC3339)) +
		`,"deadline":` + q(l.Pool.Deadline().UTC().Format(time.RFC3339)) +
		`,"aborted":` + strconv.FormatBool(l.Aborted) +
		`,"bonusReclaimed":` + strconv.FormatBool(l.BonusReclaimed) +
		`,"logLength":` + strconv.Itoa(len(l.log)) + `}`)
}

func stamp(t time.Time, ok bool) string {
	if !ok {
		return ""
	}
	return t.Add(VendorCooldown).UTC().Format(time.RFC3339)
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

// q quotes a string as JSON.
func q(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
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
			if r < 0x20 {
				b.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				b.WriteByte(hex[r>>4])
				b.WriteByte(hex[r&0xf])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
