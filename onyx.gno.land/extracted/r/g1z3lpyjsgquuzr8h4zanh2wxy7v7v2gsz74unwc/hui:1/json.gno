package hui

import (
	"strconv"
	"strings"

	"gno.land/p/g1z3lpyjsgquuzr8h4zanh2wxy7v7v2gsz74unwc/rosca"
)

// The JSON views are read-only (call them with vm/qeval). They return copies
// of the state as JSON strings so that web clients do not have to parse Gno
// values. Amounts are in ugnot and times are unix seconds.

// CircleJSON returns one circle with its members and rounds.
func CircleJSON(id int) string {
	return mustGet(id).json(true)
}

// CirclesJSON returns a page of circles, newest first, without round details.
func CirclesJSON(offset, limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}
	var items []string
	skipped := 0
	circles.ReverseIterate("", "", func(_ string, v any) bool {
		if skipped < offset {
			skipped++
			return false
		}
		items = append(items, v.(*Circle).json(false))
		return len(items) >= limit
	})
	return `{"now":` + itoa64(now()) + `,"total":` + strconv.Itoa(circles.Size()) + `,"circles":[` + strings.Join(items, ",") + `]}`
}

// MyCirclesJSON returns the ids of the circles an address has a seat in or organizes.
func MyCirclesJSON(addr string) string {
	a := address(addr)
	var ids []string
	circles.ReverseIterate("", "", func(_ string, v any) bool {
		c := v.(*Circle)
		if c.organizer == a || c.indexOf(a) >= 0 {
			ids = append(ids, strconv.Itoa(c.id))
		}
		return false
	})
	return "[" + strings.Join(ids, ",") + "]"
}

func (c *Circle) json(full bool) string {
	var b strings.Builder
	b.WriteString("{")
	field(&b, "id", strconv.Itoa(c.id))
	field(&b, "name", strconv.Quote(c.name))
	field(&b, "organizer", strconv.Quote(c.organizer.String()))
	field(&b, "contribution", itoa64(c.contribution))
	field(&b, "size", strconv.Itoa(c.size))
	field(&b, "period", itoa64(c.period))
	field(&b, "depositRounds", strconv.Itoa(c.depositUnits))
	field(&b, "deposit", itoa64(c.deposit()))
	field(&b, "mode", strconv.Quote(c.mode))
	field(&b, "maxBid", itoa64(rosca.MaxDiscount(c.fullPot(), c.capBps)))
	field(&b, "maxBidPercent", strconv.Itoa(c.capBps/100))
	field(&b, "status", strconv.Quote(c.status))
	field(&b, "createdAt", itoa64(c.createdAt))
	field(&b, "start", itoa64(c.start))
	field(&b, "settled", strconv.Itoa(c.settled))
	field(&b, "seatsTaken", strconv.Itoa(len(c.members)))
	field(&b, "inviteOnly", strconv.FormatBool(len(c.allow) > 0))
	if c.status == StatusRunning {
		field(&b, "openRound", strconv.Itoa(c.settled+1))
		field(&b, "dueAt", itoa64(c.dueAt(c.settled+1)))
	}
	field(&b, "now", itoa64(now()))

	var ms []string
	for _, m := range c.members {
		ms = append(ms, `{"addr":`+strconv.Quote(m.addr.String())+
			`,"joinedAt":`+itoa64(m.joinedAt)+
			`,"deposit":`+itoa64(m.deposit)+
			`,"wonRound":`+strconv.Itoa(m.wonRound)+
			`,"shortfall":`+itoa64(m.shortfall)+`}`)
	}
	b.WriteString(`"members":[` + strings.Join(ms, ",") + `]`)

	if full {
		var rs []string
		for _, r := range c.rounds {
			var bids []string
			for _, bd := range r.bids {
				bids = append(bids, `{"member":`+strconv.Itoa(bd.Member)+`,"discount":`+itoa64(bd.Discount)+`,"seq":`+strconv.Itoa(bd.Seq)+`}`)
			}
			rs = append(rs, `{"n":`+strconv.Itoa(r.n)+
				`,"dueAt":`+itoa64(c.dueAt(r.n))+
				`,"paid":`+boolList(r.paid)+
				`,"covered":`+intList(r.covered)+
				`,"missing":`+intList(r.missing)+
				`,"dividends":`+intList(r.dividends)+
				`,"bids":[`+strings.Join(bids, ",")+`]`+
				`,"winner":`+strconv.Itoa(r.winner)+
				`,"pot":`+itoa64(r.pot)+
				`,"payout":`+itoa64(r.payout)+
				`,"discount":`+itoa64(r.discount)+
				`,"settledAt":`+itoa64(r.settledAt)+`}`)
		}
		b.WriteString(`,"rounds":[` + strings.Join(rs, ",") + `]`)
	}
	b.WriteString("}")
	return b.String()
}

func field(b *strings.Builder, k, v string) {
	b.WriteString(`"` + k + `":` + v + `,`)
}

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }

func boolList(xs []bool) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = strconv.FormatBool(x)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func intList(xs []int64) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = itoa64(x)
	}
	return "[" + strings.Join(parts, ",") + "]"
}
