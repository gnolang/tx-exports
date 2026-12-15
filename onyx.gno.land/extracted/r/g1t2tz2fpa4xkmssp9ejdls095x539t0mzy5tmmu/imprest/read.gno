package imprest

import (
	"strings"
)

// Read API for vm/qeval. These take no realm and change nothing, so the web
// app and anyone else can call them without a wallet, e.g.
//   gno.land/r/<deployer>/imprest.BookJSON("g1...")

// BookJSON returns the book's header, suppliers, cards and counts.
func BookJSON(owner address) string {
	v := books.Get(owner.String())
	if v == nil {
		return "null"
	}
	b := v.(*Book)
	var sb strings.Builder
	sb.WriteString(`{"owner":` + jstr(b.Owner.String()) + `,"name":` + jstr(b.Name) +
		`,"opened":` + i64toa(b.Opened) + `,"paid":` + i64toa(b.Paid) +
		`,"payments":` + itoa(b.NextPay) + `,"open_requests":` + itoa(b.OpenReqs) + `,"suppliers":`)
	writeSuppliers(&sb, b)
	sb.WriteString(`,"cards":[`)
	first := true
	b.Cards.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Card)
		if !first {
			sb.WriteString(",")
		}
		first = false
		writeCard(&sb, c)
		return false
	})
	sb.WriteString("]}")
	return sb.String()
}

// SupplierListJSON returns the suppliers a card may pay, with their caps.
func SupplierListJSON(owner address) string {
	v := books.Get(owner.String())
	if v == nil {
		return "[]"
	}
	var sb strings.Builder
	writeSuppliers(&sb, v.(*Book))
	return sb.String()
}

// CardJSON returns one card and its last payments (newest first, at most 20).
func CardJSON(owner, card address) string {
	v := books.Get(owner.String())
	if v == nil {
		return "null"
	}
	b := v.(*Book)
	cv := b.Cards.Get(card.String())
	if cv == nil {
		return "null"
	}
	var sb strings.Builder
	sb.WriteString(`{"book":` + jstr(b.Name) + `,"owner":` + jstr(b.Owner.String()) + `,"card":`)
	writeCard(&sb, cv.(*Card))
	sb.WriteString(`,"recent":[`)
	n := 0
	b.Payments.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Payment)
		if p.Card != card {
			return false
		}
		if n > 0 {
			sb.WriteString(",")
		}
		writePayment(&sb, p)
		n++
		return n >= pageSize
	})
	sb.WriteString(`],"requests":[`)
	n = 0
	b.Requests.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*Request)
		if r.Card != card {
			return false
		}
		if n > 0 {
			sb.WriteString(",")
		}
		writeRequest(&sb, r)
		n++
		return n >= 10
	})
	sb.WriteString("]}")
	return sb.String()
}

// DaySheetJSON returns every payment made on one UTC day (YYYY-MM-DD).
func DaySheetJSON(owner address, day string) string {
	v := books.Get(owner.String())
	if v == nil {
		return "[]"
	}
	b := v.(*Book)
	var sb strings.Builder
	sb.WriteString("[")
	first := true
	b.ByDay.Iterate(day+"/", day+"0", func(_ string, v any) bool {
		if !first {
			sb.WriteString(",")
		}
		first = false
		writePayment(&sb, v.(*Payment))
		return false
	})
	sb.WriteString("]")
	return sb.String()
}

// RequestsJSON returns the book's requests, newest first (at most 50).
func RequestsJSON(owner address) string {
	v := books.Get(owner.String())
	if v == nil {
		return "[]"
	}
	b := v.(*Book)
	var sb strings.Builder
	sb.WriteString("[")
	n := 0
	b.Requests.ReverseIterate("", "", func(_ string, v any) bool {
		if n > 0 {
			sb.WriteString(",")
		}
		writeRequest(&sb, v.(*Request))
		n++
		return n >= 50
	})
	sb.WriteString("]")
	return sb.String()
}

// TotalsJSON returns live numbers across every book.
func TotalsJSON() string {
	return `{"books":` + itoa(books.Size()) + `,"cards":` + itoa(totalCards) +
		`,"payments":` + itoa(totalCount) + `,"paid":` + i64toa(totalPaid) + `}`
}

func writeSuppliers(sb *strings.Builder, b *Book) {
	sb.WriteString("[")
	first := true
	b.Suppliers.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Supplier)
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(`{"addr":` + jstr(s.Addr.String()) + `,"name":` + jstr(s.Name) +
			`,"cap":` + i64toa(s.Cap) + `,"paid":` + i64toa(s.Paid) + `,"count":` + itoa(s.Count) + `}`)
		return false
	})
	sb.WriteString("]")
}

func writeCard(sb *strings.Builder, c *Card) {
	sb.WriteString(`{"addr":` + jstr(c.Addr.String()) + `,"label":` + jstr(c.Label) +
		`,"retired":` + jbool(c.Retired) + `,"paid":` + i64toa(c.Paid) + `,"count":` + itoa(c.Count) +
		`,"issued":` + i64toa(c.Issued) + `}`)
}

func writePayment(sb *strings.Builder, p *Payment) {
	sb.WriteString(`{"seq":` + itoa(p.Seq) + `,"day":` + jstr(p.Day) + `,"card":` + jstr(p.Card.String()) +
		`,"supplier":` + jstr(p.Supplier.String()) + `,"amount":` + i64toa(p.Amount) +
		`,"purpose":` + jstr(p.Purpose) + `,"receipt":` + jstr(p.Receipt) +
		`,"height":` + i64toa(p.Height) + `,"via_owner":` + jbool(p.ViaOwner) + `,"request":` + itoa(p.ReqID) + `}`)
}

func writeRequest(sb *strings.Builder, r *Request) {
	sb.WriteString(`{"id":` + itoa(r.ID) + `,"card":` + jstr(r.Card.String()) + `,"supplier":` + jstr(r.Supplier.String()) +
		`,"name":` + jstr(r.Name) + `,"amount":` + i64toa(r.Amount) + `,"purpose":` + jstr(r.Purpose) +
		`,"status":` + jstr(r.Status) + `,"height":` + i64toa(r.Height) + `,"closed":` + i64toa(r.Closed) + `}`)
}

func jbool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// jstr quotes s as a JSON string. Inputs are already free of control
// characters, but quotes and backslashes still need escaping.
func jstr(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			sb.WriteString(`\"`)
		case c == '\\':
			sb.WriteString(`\\`)
		case c < 0x20:
			sb.WriteString(`\u00`)
			sb.WriteByte("0123456789abcdef"[c>>4])
			sb.WriteByte("0123456789abcdef"[c&0xf])
		default:
			sb.WriteByte(c)
		}
	}
	sb.WriteByte('"')
	return sb.String()
}
