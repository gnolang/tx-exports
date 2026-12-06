package lastcall

// Every trade emits a chain event, so an indexer, gnoweb or an agent can rebuild
// an account's history without replaying the realm's state. Amounts are
// integers at 6 dp, like the rest of the desk.

import (
	"chain"
	"strconv"
)

func num(v int64) string { return strconv.FormatInt(v, 10) }

func ref(v uint64) string { return strconv.FormatUint(v, 10) }

func sideOf(isLong bool) string {
	if isLong {
		return "L"
	}
	return "S"
}

func emitSpot(kind string, owner address, ticker string, size, price, usd int64) {
	chain.Emit(kind, "owner", owner.String(), "ticker", ticker, "size", num(size), "price", num(price), "usd", num(usd))
}

func emitPerpOpen(p *perp, fee int64) {
	chain.Emit("PerpOpen", "owner", p.owner.String(), "id", ref(p.id), "ticker", p.ticker, "side", sideOf(p.isLong),
		"size", num(p.size), "price", num(p.entry), "margin", num(p.margin), "fee", num(fee))
}

func emitPerpClose(p *perp, kind string, size, mark, payout int64) {
	chain.Emit("PerpClose", "owner", p.owner.String(), "id", ref(p.id), "ticker", p.ticker, "side", sideOf(p.isLong),
		"size", num(size), "price", num(mark), "usd", num(payout), "kind", kind)
}

func emitOrder(kind string, o *order, extra ...string) {
	attrs := []string{"owner", o.owner.String(), "id", ref(o.id), "kind", o.kind, "ticker", o.ticker, "side", sideOf(o.isLong),
		"size", num(o.size), "price", num(o.limit), "margin", num(o.margin)}
	chain.Emit(kind, append(attrs, extra...)...)
}

func emitPerp(kind string, p *perp, extra ...string) {
	attrs := []string{"owner", p.owner.String(), "id", ref(p.id), "ticker", p.ticker, "side", sideOf(p.isLong)}
	chain.Emit(kind, append(attrs, extra...)...)
}

func emitPool(kind string, owner address, usd, shares int64) {
	chain.Emit(kind, "owner", owner.String(), "usd", num(usd), "shares", num(shares))
}
