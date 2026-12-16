package driplock

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	schedule "gno.land/p/g1c4p2qq2l7ndqrn7weez9z53x99mtv5rcxhm7s8/driplock/schedule/v2"
	"gno.land/r/nt/grc20reg/v0"
)

// DashboardLimit caps each of the two lists in DashboardJSON.
const DashboardLimit = 50

// DashboardJSON describes everything an address sends and receives as one
// JSON document, for wallets and the Driplock website. It is read-only, so a
// client can call it for free through a query.
//
//	{"now":..,"count":..,"address":"g1..","receiving":[..],"sending":[..],
//	 "moreReceiving":false,"moreSending":false}
//
// Each list holds the newest DashboardLimit streams, newest first, and the
// "more" flag says if older ones exist (page through them with ListStreams).
// Amounts are integers in the asset's smallest unit; "decimals" and "symbol"
// say how to show them. An invalid address gives {"error":"..."}.
func DashboardJSON(raw string) string {
	addr := address(raw)
	if !addr.IsValid() {
		return `{"error":"not a valid address"}`
	}
	t := now()
	var b strings.Builder
	b.WriteString(`{"now":` + strconv.FormatInt(t, 10))
	b.WriteString(`,"count":` + strconv.Itoa(streams.Size()))
	b.WriteString(`,"address":` + jsonString(addr.String()))
	more := make([]bool, 2)
	for i, side := range []struct {
		name string
		idx  *avl.Tree
	}{{"receiving", &byRecipient}, {"sending", &bySender}} {
		list, hasMore := newestStreams(side.idx, addr.String()+"/", DashboardLimit)
		more[i] = hasMore
		b.WriteString(`,"` + side.name + `":[`)
		for j, s := range list {
			if j > 0 {
				b.WriteString(",")
			}
			writeStreamJSON(&b, s, t)
		}
		b.WriteString("]")
	}
	b.WriteString(`,"moreReceiving":` + strconv.FormatBool(more[0]))
	b.WriteString(`,"moreSending":` + strconv.FormatBool(more[1]) + "}")
	return b.String()
}

// newestStreams returns up to limit streams of an address index, newest
// first, and whether older ones were left out.
func newestStreams(idx *avl.Tree, prefix string, limit int) ([]*stream, bool) {
	var out []*stream
	more := false
	idx.ReverseIterate(prefix, prefix+"\xff", func(k string, _ any) bool {
		if len(out) == limit {
			more = true
			return true
		}
		if v := streams.Get(strings.TrimPrefix(k, prefix)); v != nil {
			out = append(out, v.(*stream))
		}
		return false
	})
	return out, more
}

func writeStreamJSON(b *strings.Builder, s *stream, t int64) {
	symbol, decimals := assetMeta(s.kind, s.asset)
	num := func(key string, v int64) { b.WriteString(`,"` + key + `":` + strconv.FormatInt(v, 10)) }
	b.WriteString(`{"id":` + s.idString())
	b.WriteString(`,"sender":` + jsonString(s.sender.String()))
	b.WriteString(`,"recipient":` + jsonString(s.recipient.String()))
	b.WriteString(`,"kind":` + jsonString(s.kind.String()))
	b.WriteString(`,"asset":` + jsonString(s.asset))
	b.WriteString(`,"assetKey":` + jsonString(s.assetKey()))
	b.WriteString(`,"symbol":` + jsonString(symbol))
	num("decimals", int64(decimals))
	num("total", s.sched.Total())
	num("vested", s.vestedAt(t))
	num("withdrawn", s.withdrawn)
	num("withdrawable", s.withdrawableAt(t))
	num("refunded", s.refunded)
	num("start", s.sched.Start())
	num("cliff", s.sched.Cliff())
	num("end", s.sched.End())
	num("period", s.sched.Period())
	b.WriteString(`,"shape":` + jsonString(s.sched.Shape().String()))
	if s.sched.Shape() == schedule.Tranches {
		b.WriteString(`,"tranches":[`)
		offs, cum := s.sched.TrancheOffsets(), s.sched.TrancheCumulative()
		for i := range offs {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString("[" + strconv.FormatInt(offs[i], 10) + "," + strconv.FormatInt(cum[i], 10) + "]")
		}
		b.WriteString("]")
	}
	num("cancelUntil", s.cancelUntil)
	num("canceledAt", s.canceledAt)
	b.WriteString(`,"canceled":` + strconv.FormatBool(s.canceled))
	b.WriteString(`,"cancelOpen":` + strconv.FormatBool(s.cancelOpen(t)))
	b.WriteString(`,"status":` + jsonString(s.status(t)) + "}")
}

// assetMeta returns the display symbol and decimals of an asset.
func assetMeta(kind assetKind, asset string) (string, int) {
	switch {
	case kind == kindCoin && asset == "ugnot":
		return "GNOT", 6
	case kind == kindGRC20:
		if tok := grc20reg.Get(asset); tok != nil {
			return tok.GetSymbol(), tok.GetDecimals()
		}
	}
	return asset, 0
}

// jsonString quotes s as a JSON string. Quotes, backslashes and control
// characters are escaped; everything else passes through as UTF-8.
func jsonString(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20 || c == 0x7f:
			b.WriteString(`\u00`)
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
